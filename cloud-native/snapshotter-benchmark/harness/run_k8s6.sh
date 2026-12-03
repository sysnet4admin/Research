#!/usr/bin/env bash
# run_k8s5.sh 의 사본(2026-10-28, 5차 체인의 쿠버네티스 블록, 판정 10 의 E5). 바뀐 것: 파드 import 가 모두 끝난 뒤 워커의 sd, dm-, loop 장치의
#   read_ahead_kb 를 readahead 로 남긴다(devmapper-bs512-ra128 의 규칙이 파드 장치에 실제로 먹었는지). 조건 기본값은 5차 6개, 마감 기본값은 10-29 08:30.
# 원래 설명(2026-10-26, run_k8s5.sh): run_k8s4.sh 의 사본(2026-10-26, 4차 체인의 쿠버네티스 블록). 판정 6 의 J5-4 와 4차 설계(_INTERNAL_NOTES/focus4-1026/design.md) 반영. 바뀐 것:
#   (a) 조건 기본값은 overlayfs, devmapper, zfs, zfs-arc4g(CONDS 로 바꾼다). 조건 시작 한도 K4_DEADLINE 의 기본값은 10-27 08:30 이다(판정 7).
#   (b) vLLM 을 받기 전(pre_arcstats.txt), 파드 8개를 만들기 직전, import 가 모두 끝나고 30초 뒤에 워커의 arcstats(size, c, c_min, c_max,
#       data_size, metadata_size, mru_size, mfu_size, anon_size)를 남기고, 뒤의 두 시점에는 /proc/diskstats 의 sd, dm-, loop 줄 전체와 스냅샷터 장치의
#       읽기 요청 수, 읽기 바이트를 남긴다(arcstats_pre, arcstats_before, arcstats_after, diskstats_before, diskstats_after, pods_dev_reads,
#       pods_dev_read_bytes). 측정 순서와 다른 항목은 그대로다.
#   (c) 조건 준비의 sysready 를 300초에서 600초로 늘렸다. 업무 시간에는 시스템 이미지 다운로드가 느릴 수 있다(판정 7).
# 원래 설명(2026-10-23, run_k8s4.sh): run_k8s3.sh 의 사본( 주말 후속 체인의 쿠버네티스 경로 전 조건). 10-23 저자 결정으로 다음 주에 하려던 전 조건을 이번 주말로 당겼다.
# 바뀐 것:
#   (1) 조건은 3차와 같은 6개(CONDS)다. 스냅샷터 루트는 워커 포트 3 의 스냅샷터 디스크(cache2, 체인이 측정 VM 에서 옮겨 붙인다)다.
#       전환은 10-22 확인(_INTERNAL_NOTES/focus3-1022/k8s-probe-1022.md)에서 정한 순서다: kubelet 정지, 파드 샌드박스 정리, 남은 pause 종료,
#       snap2-disk-k, snap2-mode-k, kubelet 시작. snap2-disk-k 가 이미지, 스냅샷, 콘텐츠를 모두 지우므로 시스템 이미지(calico, kube-proxy, pause)는
#       전환마다 인터넷에서 다시 받는다(10-23 확인에서 파드 Running 까지 20~50초).
#   (2) snap2-disk-k 는 zfs 조건에서 zfs 모듈을 다시 올린다(재부팅 없이 zfs-arc4g 다음 zfs 의 ARC 상한이 4GiB 로 남았다). 결과에 snap2-disk-k 의
#       끝 줄(zfs 는 cmax)을 snap_disk 로, 회차 안 순서를 order_pos 로 남긴다.
#   (3) sysready 는 API 상태가 아니라 워커의 crictl 로 kube-proxy, calico-node 컨테이너가 실행 중인지 본다. 재부팅 직후에는 API 상태가 이전 값으로 남는다.
#   (4) 조건 준비가 실패하면 1번 더 하고, 그래도 실패하면 그 조건을 건너뛰었다고 결과 파일에 남긴다.
#   (5) 시작할 때 harness 의 snap2-disk-k, snap2-mode-k 를 워커에 설치하고, 끝나면 이미지와 스냅샷을 지운 뒤 k8s-node mode overlayfs off 로 되돌린다.
#   (6) 판정 4(_INTERNAL_NOTES/focus3-1022/adjudication4-weekend-addons-fable51.md) 반영: 시스템 파드가 뜬 뒤 vLLM 을 받기 전에 기준값
#       (summary, 노드 이미지, meminfo, crictl images --digests, uname -r, containerd 버전)을 *.raw/pre_* 로 남긴다. K4_DEADLINE(기본 10-24 18:00)이
#       지나면 남은 조건을 시작하지 않는다. 순서는 3차처럼 회차 r 이 r-1 칸 돌린 순서다(1회차는 zfs 가 zfs-arc4g 앞).
# 조건 순서는 ORDER(rotate 면 회차마다 2칸씩 돌림, fixed 면 CONDS 순서). 파드와 m2 측정, 결과 형식은 run_k8s3.sh 와 같다.
# 사용: CONDS="overlayfs erofs devmapper blockfile zfs zfs-arc4g" M2_REPS=3 M2_PODS=8 ./harness/run_k8s4.sh runs/k8s4-1024
set -uo pipefail
OUT_REL="$1"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; STUDY="$(cd "$DIR/.." && pwd)"; OUT="$STUDY/$OUT_REL"; mkdir -p "$OUT"
CONDS="${CONDS:-overlayfs devmapper devmapper-bs256 devmapper-bs512 devmapper-bs1024 devmapper-bs512-ra128}"; ORDER="${ORDER:-rotate}"; K4_DEADLINE="${K4_DEADLINE:-2026-10-29 08:30}"
CTX=erofs-k8s; NODE=w1-erofs-k8s; REG=192.168.1.154:5000; REF="$REG/vllm-openai:v0.29.0-cu129"
KEY="$STUDY/k8s/.vagrant/machines/$NODE/virtualbox/private_key"
w() { ssh -n -i "$KEY" -p 60283 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ServerAliveInterval=30 vagrant@127.0.0.1 "$@"; }
k() { kubectl --context "$CTX" "$@"; }
devst_w() { w "sudo awk -v d=\$(basename \$(readlink -f /dev/disk/by-path/pci-0000:00:03.0-scsi-0:0:3:0)) '\$3==d{print \$4, \$6*512}' /proc/diskstats"; }
dsl_w() { w "awk '\$3 ~ /^(sd|dm-|loop)/{printf \"%s:%s,%s,%s,%s,%s,%s;\", \$3, \$4, \$5, \$6, \$7, \$8, \$10}' /proc/diskstats"; }
arcst_w() { w "awk '\$1~/^(size|c|c_min|c_max|data_size|metadata_size|mru_size|mfu_size|anon_size)\$/{printf \"%s=%s \", \$1, \$3}' /proc/spl/kstat/zfs/arcstats 2>/dev/null; true"; }
log() { echo "[$(date '+%m-%d %H:%M:%S')] $*" | tee -a "$OUT/progress.log"; }
commit() { ( cd "$STUDY/.." && git add -f "snapshotter-benchmark/$OUT_REL" >/dev/null 2>&1 && git commit -qm "snapshotter-benchmark: $OUT_REL $1" >/dev/null 2>&1 \
  && env -u GITHUB_TOKEN git pull -q --rebase --autostash origin main >/dev/null 2>&1 && env -u GITHUB_TOKEN git push -q origin main >/dev/null 2>&1 ) || true; }
hostfree_ok() { local h; h=$(df -g / | awk 'NR==2{print $4}'); [ "${h:-0}" -ge "${HOST_MIN_FREE_GB:-60}" ] || { log "호스트 디스크 여유 ${h}GB. 멈춘다"; exit 2; }; }
sysready() { # sysready <초>: 워커에서 kube-proxy, calico-node 컨테이너가 실행 중이 될 때까지 기다린다
  local end=$(( $(date +%s) + $1 ))
  while [ "$(date +%s)" -lt "$end" ]; do
    [ "$(w "sudo crictl ps --state running -q --name '^(kube-proxy|calico-node)\$' 2>/dev/null | wc -l" | tr -d ' ')" -ge 2 ] && return 0
    sleep 10
  done; return 1; }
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
# switch <조건>: 스냅샷터를 바꾸고 snap2-disk-k 의 끝 줄과 모드 결과를 SDLINE 에 둔다
switch() {
  SDLINE=$(w "sudo bash -c 'systemctl stop kubelet; for p in \$(crictl pods -q 2>/dev/null); do crictl stopp \$p >/dev/null 2>&1; done; crictl rmp -fa >/dev/null 2>&1; pkill -9 -x pause; snap2-disk-k $1 2>&1 | tail -1; snap2-mode-k $1 >/dev/null 2>&1 && echo mode-ok || echo mode-fail; systemctl start kubelet'" 2>&1 | tr '\n' ' ')
}
# prep <조건> <raw 폴더>: 스냅샷터를 바꾸고 시스템 파드를 기다리고 기준값을 남기고 이미지를 미리 받고(시간 재지 않음) 페이지 캐시를 비운다
prep() {
  hostfree_ok; del_pods; switch "$1"
  case "$SDLINE" in *"snap-disk: ok"*mode-ok*) ;; *) log "  전환 실패 $1: $SDLINE"; return 1 ;; esac
  k wait --for=condition=Ready "node/$NODE" --timeout=180s >/dev/null
  sysready 600 || { log "  $1: kube-proxy, calico-node 가 600초 안에 실행되지 않음"; return 1; }
  sleep 20; k get --raw "/api/v1/nodes/$NODE/proxy/stats/summary" > "$2/pre_summary.json" 2>/dev/null; k get node "$NODE" -o json > "$2/pre_node.json" 2>/dev/null
  w "awk '/^(MemAvailable|Cached|AnonPages):/{printf \"%s=%s \",\$1,\$2}' /proc/meminfo; echo; sudo crictl images --digests 2>/dev/null; uname -r; containerd --version" > "$2/pre_worker.txt" 2>&1
  arcst_w > "$2/pre_arcstats.txt" 2>&1
  w "sudo crictl pull $REF" >/dev/null 2>&1 || { log "  $1: 이미지 미리 받기 실패"; return 1; }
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
order_of() { # order_of <회차>: 그 회차의 조건 순서
  local a=($CONDS) n i s; n=${#a[@]}; s=0; [ "$ORDER" = rotate ] && s=$(( ($1 - 1) % n ))
  for i in $(seq 0 $((n - 1))); do printf '%s ' "${a[$(( (i + s) % n ))]}"; done; }

stage_m2() {
  local cond r f i ok n="${M2_PODS:-8}" d pos
  for r in $(seq 1 "${M2_REPS:-3}"); do pos=0; log "== r$r 순서 [$(order_of "$r")]"; for cond in $(order_of "$r"); do
    pos=$((pos+1)); f="$OUT/m2/r$r/$cond.json"; [ -s "$f" ] && continue; d="$OUT/m2/r$r/$cond.raw"; mkdir -p "$d"
    [ "$(date +%s)" -lt "$(date -j -f "%Y-%m-%d %H:%M" "$K4_DEADLINE" +%s)" ] || { log "== 마감 $K4_DEADLINE 이 지나 r$r $cond 부터 시작하지 않는다"; return 0; }
    if ! prep "$cond" "$d"; then log "  $cond 준비 1번 더"; if ! prep "$cond" "$d"; then
      python3 -c 'import json,sys; print(json.dumps({"cond":sys.argv[1],"rep":int(sys.argv[2]),"skipped":True,"snap_disk":sys.argv[3],"order_pos":int(sys.argv[4])}))' "$cond" "$r" "$SDLINE" "$pos" > "$f"
      log "  m2 r$r $cond 건너뜀"; continue; fi; fi
    k get --raw "/api/v1/nodes/$NODE/proxy/stats/summary" > "$d/summary0.json"
    k get node "$NODE" -o json > "$d/node0.json"
    arcst_w > "$d/arcstats0.txt" 2>&1; devst_w > "$d/devst0.txt" 2>&1; dsl_w > "$d/dsl0.txt" 2>&1
    for i in $(seq 1 "$n"); do pod_yaml "mp-$i" ""; echo "---"; done | k apply -f - >/dev/null
    ok=0; : > "$d/imports.txt"
    for i in $(seq 1 "$n"); do v=$(wait_import "mp-$i"); echo "mp-$i $v" >> "$d/imports.txt"; case "$v" in TERM*|TIME*) ;; *) ok=$((ok+1)) ;; esac; done
    sleep 30
    k get --raw "/api/v1/nodes/$NODE/proxy/stats/summary" > "$d/summary1.json"
    arcst_w > "$d/arcstats1.txt" 2>&1; devst_w > "$d/devst1.txt" 2>&1; dsl_w > "$d/dsl1.txt" 2>&1
    w "for x in /sys/block/sd* /sys/block/dm-* /sys/block/loop*; do [ -r \$x/queue/read_ahead_kb ] && printf '%s=%s ' \$(basename \$x) \$(cat \$x/queue/read_ahead_kb); done; printf '| '; sudo dmsetup ls 2>/dev/null | awk '/containerd-pool-snap/{n++} END{printf \"snap_devices=%d\", n}'" > "$d/ra.txt" 2>&1
    k get pods -l app=memimp -o json > "$d/pods.json"
    k get node "$NODE" -o json > "$d/node1.json"
    w "awk '/^(MemAvailable|Cached|AnonPages):/{printf \"%s=%s \",\$1,\$2}' /proc/meminfo" > "$d/meminfo.txt"
    del_pods
    SDLINE="$SDLINE" POS="$pos" \
    python3 - "$f" "$d" "$cond" "$r" "$ok" "$REF" <<'P'
import json,sys,os
f,d,cond,r,ok,ref=sys.argv[1:7]
J=lambda n: json.load(open(f"{d}/{n}"))
s0,s1,pods,n0,n1=J("summary0.json"),J("summary1.json"),J("pods.json"),J("node0.json"),J("node1.json")
imp={l.split()[0]:l.split()[1] for l in open(f"{d}/imports.txt") if l.strip()}
ws={p["podRef"]["name"]:p.get("memory",{}).get("workingSetBytes",0) for p in s1["pods"] if p["podRef"]["name"].startswith("mp-")}
fs=lambda s: {k:s["node"].get("runtime",{}).get(k) for k in ("imageFs","containerFs")}
def imgsize(n):
    repo=ref.split("/",1)[1]
    return [{"names":i["names"],"sizeBytes":i["sizeBytes"]} for i in n["status"].get("images",[]) if any(repo in x for x in i["names"])]
per=[]
for p in sorted(pods["items"],key=lambda x:x["metadata"]["name"]):
    nm=p["metadata"]["name"]; cs=(p["status"].get("containerStatuses") or [{}])[0]; st=cs.get("state",{})
    v=imp.get(nm,""); per.append({"pod":nm,"import_s":float(v) if v.replace(".","",1).isdigit() else None,"result":v,
        "created":p["metadata"].get("creationTimestamp"),"started":(st.get("running") or st.get("terminated") or {}).get("startedAt"),"workingset":ws.get(nm)})
imps=sorted(x["import_s"] for x in per if x["import_s"] is not None)
m0,m1=s0["node"]["memory"],s1["node"]["memory"]
out={"cond":cond,"rep":int(r),"pods":len(per),"pods_imported":int(ok),"import_median_s":imps[len(imps)//2] if imps else None,"import_max_s":imps[-1] if imps else None,
     "kubelet_available_before":m0["availableBytes"],"kubelet_workingset_before":m0["workingSetBytes"],
     "kubelet_available_after":m1["availableBytes"],"kubelet_workingset_after":m1["workingSetBytes"],"pods_workingset_sum":sum(v or 0 for v in ws.values()),
     "meminfo_after":open(f"{d}/meminfo.txt").read().strip(),"runtime_fs_before":fs(s0),"runtime_fs_after":fs(s1),
     "node_image_before":imgsize(n0),"node_image_after":imgsize(n1),"per_pod":per,
     "snap_disk":os.environ.get("SDLINE",""),"order_pos":int(os.environ.get("POS","0"))}
def rd(n):
    try: return open(f"{d}/{n}").read().strip()
    except Exception: return ""
out["arcstats_pre"]=rd("pre_arcstats.txt"); out["arcstats_before"]=rd("arcstats0.txt"); out["arcstats_after"]=rd("arcstats1.txt")
out["diskstats_before"]=rd("dsl0.txt"); out["diskstats_after"]=rd("dsl1.txt"); out["readahead"]=rd("ra.txt")
try:
    a=[int(x) for x in rd("devst0.txt").split()]; b=[int(x) for x in rd("devst1.txt").split()]
    out["pods_dev_reads"]=b[0]-a[0]; out["pods_dev_read_bytes"]=b[1]-a[1]
except Exception:
    out["pods_dev_reads"]=-1; out["pods_dev_read_bytes"]=-1
open(f,"w").write(json.dumps(out)+"\n")
print({k:out[k] for k in ("pods_imported","import_median_s","import_max_s","kubelet_available_after","pods_workingset_sum")})
P
    log "  m2 r$r $cond $(cut -c1-240 "$f")"
  done; commit "m2 r$r"; done
}

k wait --for=condition=Ready "node/$NODE" --timeout=120s >/dev/null || { log "중단: 워커 NotReady"; exit 1; }
sysready 900 || { log "중단: 워커의 kube-proxy, calico-node 가 900초 안에 실행되지 않음"; exit 1; }
for f in snap2-disk-k snap2-mode-k; do
  scp -q -i "$KEY" -P 60283 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "$DIR/$f.sh" "vagrant@127.0.0.1:/tmp/$f" \
    && w "sudo install -m 755 /tmp/$f /usr/local/bin/$f" || { log "중단: $f 설치 실패"; exit 1; }
done
w "command -v zpool >/dev/null && sudo test -b /dev/disk/by-path/pci-0000:00:03.0-scsi-0:0:3:0 && [ \$(sudo blockdev --getsize64 /dev/disk/by-path/pci-0000:00:03.0-scsi-0:0:3:0) -eq $((120*1024*1024*1024)) ] && curl -fsS http://$REG/v2/ >/dev/null" \
  || { log "중단: 워커 전제 실패(zfs 도구, 포트 3 의 120GiB 스냅샷터 디스크, 레지스트리)"; exit 1; }
log "전제 검사 통과. 조건 [$CONDS], 순서 $ORDER, 회차 ${M2_REPS:-3}, 파드 ${M2_PODS:-8}"
stage_m2
del_pods; w "sudo snap2-disk-k overlayfs >/dev/null 2>&1; sudo k8s-node mode overlayfs off >/dev/null" || true
log "== 러너 종료"; commit "러너 종료"
