#!/usr/bin/env bash
# run_memimpact.sh 의 사본(2026-12-04, 무인 창). 바뀐 것: m3 퇴출 시연을 M3_REPS 회(기본 1) 반복하고 회차마다 O, N 순서를 뒤집는다.
#   결과는 m3/r<회차>/<조건>.json 이다. 문턱값(m2 두 조건 중앙값의 가운데)은 처음 한 번 정하고 모든 회차에 같은 값을 쓴다.
# 페이지 캐시 중복의 영향 측정(2026-10-15, 호스트 M4, 클러스터 erofs-k8s). run_k8s.sh 의 도우미 함수 형식을 따른다.
# 파드는 vLLM 이미지로 python 이 import torch 뒤에 살아 있게 한다(IMPORT <초> 를 찍고 sleep). 조건 O=overlayfs, N=erofs 기본 구성.
#   m1 메모리 제한: 제한 768Mi, 1Gi, 1536Mi 인 파드 1개. import 시간, 파드 상태(OOMKilled 여부), cgroup memory.events(max, oom_kill),
#      memory.peak, memory.stat(file, anon). 조건 2 x 제한 3 x M1_REPS.
#   m2 kubelet 이 보는 남은 메모리: 파드 8개(제한 없음)가 import 를 마친 뒤 kubelet summary 의 node memory(availableBytes, workingSetBytes).
#      조건 2 x M2_REPS.
#   m3 퇴출 시연(1회): evictionHard memory.available 을 m2 에서 잰 두 조건 값의 가운데에 두고 파드 8개를 띄워 퇴출된 파드 수를 센다. 끝나면 되돌린다.
# 사용: ./harness/run_memimpact.sh runs/memimpact-1015 ["m1 m2 m3"]
set -uo pipefail
OUT_REL="$1"; STAGES="${2:-m1 m2 m3}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; STUDY="$(cd "$DIR/.." && pwd)"; OUT="$STUDY/$OUT_REL"; mkdir -p "$OUT"
CTX=erofs-k8s; NODE=w1-erofs-k8s; REG=192.168.1.154:5000; REF="$REG/vllm-openai:v0.29.0-cu129"
KEY="$STUDY/k8s/.vagrant/machines/$NODE/virtualbox/private_key"
w() { ssh -n -i "$KEY" -p 60283 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ServerAliveInterval=30 vagrant@127.0.0.1 "$@"; }
k() { kubectl --context "$CTX" "$@"; }
log() { echo "[$(date '+%m-%d %H:%M:%S')] $*" | tee -a "$OUT/progress.log"; }
commit() { ( cd "$STUDY/.." && git add -f "snapshotter-benchmark/$OUT_REL" >/dev/null 2>&1 && git commit -qm "snapshotter-benchmark: $OUT_REL $1" >/dev/null 2>&1 \
  && env -u GITHUB_TOKEN git pull -q --rebase --autostash origin main >/dev/null 2>&1 && env -u GITHUB_TOKEN git push -q origin main >/dev/null 2>&1 ) || true; }
hostfree_ok() { local h; h=$(df -g / | awk 'NR==2{print $4}'); [ "${h:-0}" -ge "${HOST_MIN_FREE_GB:-60}" ] || { log "호스트 디스크 여유 ${h}GB. 멈춘다"; exit 2; }; }
cond_mode() { case "$1" in O) echo "overlayfs off" ;; N) echo "erofs-native off" ;; esac; }
del_pods() { k delete pod -l app=memimp --wait=true --grace-period=0 --force >/dev/null 2>&1; k wait --for=delete pod -l app=memimp --timeout=180s >/dev/null 2>&1; }
pod_yaml() { # pod_yaml <이름> <메모리 제한 또는 빈 값>
  local res=""; [ -n "$2" ] && res="    resources: {requests: {memory: $2}, limits: {memory: $2}}"
  cat <<Y
apiVersion: v1
kind: Pod
metadata: {name: $1, labels: {app: memimp}}
spec:
  nodeName: $NODE
  restartPolicy: Never
  terminationGracePeriodSeconds: 0
  containers:
  - name: c
    image: $REF
    imagePullPolicy: IfNotPresent
    command: ["python3", "-c", "import time; t=time.time(); import torch; print('IMPORT', round(time.time()-t, 3), flush=True); time.sleep(3600)"]
$res
Y
}
# prep <조건>: 모드를 바꾸고 이미지를 미리 받고(시간 재지 않음) 페이지 캐시를 비운다. 작업 디스크는 150GB 상한이라 재생성하지 않는다
prep() {
  hostfree_ok
  w "sudo k8s-node mode $(cond_mode "$1")" >/dev/null; sleep 5; k wait --for=condition=Ready "node/$NODE" --timeout=180s >/dev/null
  del_pods; w "sudo k8s-node clean $REF" >/dev/null; w "sudo crictl pull $REF" >/dev/null 2>&1
  w "sync; echo 3 | sudo tee /proc/sys/vm/drop_caches >/dev/null"; sleep 3
}
# wait_import <파드>: IMPORT 값 또는 종료 사유를 낸다(최대 300초)
wait_import() {
  local end=$(( $(date +%s) + 300 )) v r
  while [ "$(date +%s)" -lt "$end" ]; do
    v=$(k logs "$1" 2>/dev/null | awk '/^IMPORT/{print $2}'); [ -n "$v" ] && { echo "$v"; return; }
    r=$(k get pod "$1" -o jsonpath='{.status.containerStatuses[0].state.terminated.reason}' 2>/dev/null); [ -n "$r" ] && { echo "TERMINATED:$r"; return; }
    sleep 1
  done; echo "TIMEOUT"
}
cg_of() { # cg_of <파드>: 컨테이너 cgroup 의 memory.events, peak, stat
  local cid; cid=$(k get pod "$1" -o jsonpath='{.status.containerStatuses[0].containerID}' 2>/dev/null | sed 's#containerd://##')
  [ -z "$cid" ] && { echo '{}'; return; }
  w "d=\$(sudo find /sys/fs/cgroup -type d -name 'cri-containerd-$cid*.scope' | head -1); [ -z \"\$d\" ] && { echo '{}'; exit; }
     ev=\$(sudo awk '{printf \"\\\"%s\\\":%s,\", \$1, \$2}' \$d/memory.events); pk=\$(sudo cat \$d/memory.peak 2>/dev/null || echo -1)
     fi=\$(sudo awk '\$1==\"file\"{print \$2}' \$d/memory.stat); an=\$(sudo awk '\$1==\"anon\"{print \$2}' \$d/memory.stat)
     echo \"{\${ev}\\\"peak\\\":\$pk,\\\"file\\\":\$fi,\\\"anon\\\":\$an}\""
}

stage_m1() {
  local cond lim r f res cg st
  for r in $(seq 1 "${M1_REPS:-3}"); do for cond in O N; do
    prep "$cond"
    for lim in 768Mi 1Gi 1536Mi; do
      f="$OUT/m1/r$r/$cond--$lim.json"; [ -s "$f" ] && continue; mkdir -p "$(dirname "$f")"
      w "sync; echo 3 | sudo tee /proc/sys/vm/drop_caches >/dev/null"; sleep 2
      pod_yaml mi "$lim" | k apply -f - >/dev/null; res=$(wait_import mi); sleep 5
      cg=$(cg_of mi); st=$(k get pod mi -o jsonpath='{.status.phase}/{.status.containerStatuses[0].state.terminated.reason}/{.status.containerStatuses[0].restartCount}' 2>/dev/null)
      del_pods
      python3 - "$f" <<P
import json,sys
cg=json.loads('''$cg''' or '{}'); res="$res"
d={"cond":"$cond","limit":"$lim","rep":$r,"import_s":float(res) if res.replace('.','',1).isdigit() else None,"result":res,"pod_status":"$st","cgroup":cg}
open(sys.argv[1],"w").write(json.dumps(d)+"\n"); print(d["result"], cg.get("max"), cg.get("oom_kill"), cg.get("peak"), cg.get("file"))
P
      log "  m1 r$r $cond $lim -> $(tail -c 300 "$f" | cut -c1-200)"
    done
  done; commit "m1 r$r"; done
}

stage_m2() {
  local cond r f i ok s
  for r in $(seq 1 "${M2_REPS:-3}"); do for cond in O N; do
    f="$OUT/m2/r$r/$cond.json"; [ -s "$f" ] && continue; mkdir -p "$(dirname "$f")"
    prep "$cond"
    s=$(k get --raw "/api/v1/nodes/$NODE/proxy/stats/summary" | python3 -c 'import json,sys;m=json.load(sys.stdin)["node"]["memory"];print(m["availableBytes"],m["workingSetBytes"])')
    for i in 1 2 3 4 5 6 7 8; do pod_yaml "mp-$i" "" | k apply -f - >/dev/null; done
    ok=0; for i in 1 2 3 4 5 6 7 8; do v=$(wait_import "mp-$i"); case "$v" in TERM*|TIME*) ;; *) ok=$((ok+1)) ;; esac; done
    sleep 30
    local s1; s1=$(k get --raw "/api/v1/nodes/$NODE/proxy/stats/summary" | python3 -c '
import json,sys
d=json.load(sys.stdin); m=d["node"]["memory"]; ws=sum(p["memory"].get("workingSetBytes",0) for p in d["pods"] if p["podRef"]["name"].startswith("mp-"))
print(m["availableBytes"],m["workingSetBytes"],ws)')
    local mi; mi=$(w "awk '/^(MemAvailable|Cached|AnonPages):/{printf \"%s=%s \",\$1,\$2}' /proc/meminfo")
    del_pods
    python3 - "$f" <<P
import json,sys
a0,w0="$s".split(); a1,w1,pws="$s1".split()
d={"cond":"$cond","rep":$r,"pods_imported":$ok,"kubelet_available_before":int(a0),"kubelet_workingset_before":int(w0),
   "kubelet_available_after":int(a1),"kubelet_workingset_after":int(w1),"pods_workingset_sum":int(pws),"meminfo_after":"$mi"}
open(sys.argv[1],"w").write(json.dumps(d)+"\n"); print({k:d[k] for k in ["pods_imported","kubelet_available_after","kubelet_workingset_after","pods_workingset_sum"]})
P
    log "  m2 r$r $cond $(cut -c1-220 "$f")"
  done; commit "m2 r$r"; done
}

stage_m3() {
  local ao an T cond i ev f
  ao=$(python3 -c "import json,glob,statistics as s;print(int(s.median([json.load(open(x))['kubelet_available_after'] for x in glob.glob('$OUT/m2/r*/O.json')])))")
  an=$(python3 -c "import json,glob,statistics as s;print(int(s.median([json.load(open(x))['kubelet_available_after'] for x in glob.glob('$OUT/m2/r*/N.json')])))")
  T=$(( (ao + an) / 2 / 1048576 )); log "== m3 퇴출 시연: m2 남은 메모리 중앙값 O=$((ao/1048576))Mi N=$((an/1048576))Mi -> evictionHard memory.available<${T}Mi"
  w "sudo sed -i '/^evictionHard:/,/^[^ ]/{/^evictionHard:/d;/^  /d}' /var/lib/kubelet/config.yaml; printf 'evictionHard:\n  memory.available: \"${T}Mi\"\n  nodefs.available: \"10%%\"\n  imagefs.available: \"15%%\"\n' | sudo tee -a /var/lib/kubelet/config.yaml >/dev/null; sudo systemctl restart kubelet"
  sleep 10; k wait --for=condition=Ready "node/$NODE" --timeout=180s >/dev/null
  local r ord
  for r in $(seq 1 "${M3_REPS:-1}"); do
  ord="O N"; [ $((r % 2)) = 0 ] && ord="N O"   # 회차마다 순서를 뒤집는다
  for cond in $ord; do
    f="$OUT/m3/r$r/$cond.json"; [ -s "$f" ] && continue; mkdir -p "$OUT/m3/r$r"; prep "$cond"
    for i in 1 2 3 4 5 6 7 8; do pod_yaml "mp-$i" "" | k apply -f - >/dev/null; done
    for i in 1 2 3 4 5 6 7 8; do wait_import "mp-$i" >/dev/null; done
    sleep 120
    ev=$(k get pods -l app=memimp -o jsonpath='{range .items[*]}{.metadata.name}={.status.phase}/{.status.reason} {end}')
    local pres; pres=$(k get node "$NODE" -o jsonpath='{.status.conditions[?(@.type=="MemoryPressure")].status}')
    echo "{\"round\":$r,\"cond\":\"$cond\",\"threshold_mi\":$T,\"pods\":\"$ev\",\"memory_pressure\":\"$pres\",\"evicted\":$(echo "$ev" | grep -o 'Evicted' | wc -l | tr -d ' ')}" > "$f"
    log "  m3 r$r $cond $(cat "$f")"; del_pods
  done; commit "m3 r$r"; done
  w "sudo sed -i '/^evictionHard:/,/^[^ ]/{/^evictionHard:/d;/^  /d}' /var/lib/kubelet/config.yaml; sudo systemctl restart kubelet"; sleep 10
  k wait --for=condition=Ready "node/$NODE" --timeout=180s >/dev/null; log "== m3 끝, evictionHard 기본값으로 되돌림"; commit "m3"
}

k wait --for=condition=Ready "node/$NODE" --timeout=120s >/dev/null || { log "중단: 워커 NotReady"; exit 1; }
w "command -v k8s-node >/dev/null && sudo test -f /sys/fs/cgroup/cgroup.controllers && curl -fsS http://$REG/v2/ >/dev/null" || { log "중단: 워커 전제 실패"; exit 1; }
log "전제 검사 통과. 단계 [$STAGES]"
for st in $STAGES; do case "$st" in m1) stage_m1 ;; m2) stage_m2 ;; m3) stage_m3 ;; esac; done
del_pods; w "sudo k8s-node mode overlayfs off >/dev/null" || true
log "== 러너 종료"; commit "러너 종료"
