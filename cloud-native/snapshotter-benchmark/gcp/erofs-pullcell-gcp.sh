#!/usr/bin/env bash
# GCP amd64 사본(2026-10-13): 이미지 주소를 공개 레지스트리로(실험실 레지스트리 대신), 플랫폼 amd64. 나머지는 erofs-pullcell.sh 와 같다.
# erofs-cell.sh 의 사본(2026-10-12, 캐시 축). 사용: erofs-pullcell <overlayfs|erofs-native> <cache on|off> <image> [unpacks]
# 바뀐 것: (1) 다운로드 구간을 따로 재지 않는다. 콜드 정리 뒤 내용이 없는 상태에서 crictl pull 하나를 처음부터 끝까지 잰다
#   (캐시 적중은 레이어 다운로드까지 건너뛰므로 둘을 나눠 재면 효과의 절반이 안 보인다).
# (2) 모드는 erofs-mode-c 로 바꾼다. (3) 캐시 지표(containerd_erofs_layer_cache_*) 의 pull 전후 값과 스냅샷 layer.erofs 중
#   캐시에서 온 스냅샷 수(레이블 기준)를 함께 남긴다. 캐시 디렉터리(/var/lib/erofs-cache)는 콜드 정리에서 건드리지 않는다.
# 2026-10-12 오후 추가(무인 창 A): (4) pull 전후 작업 디스크 inode 사용량 (5) 실행 중 읽기. 웜 뒤에 페이지 캐시를 비우고
#   컨테이너를 새로 띄워 잰다: 시작(true), CUDA 라이브러리 전체 읽기, torch 디렉터리 전체 읽기, import torch. 이미지에 없는 것은 -1.
#   (6) 셀 끝 삭제: crictl rmi, 스냅샷 명시 삭제, 내용 삭제 시간을 따로 잰다(containerd GC 를 기다리지 않으려고 명시 삭제).
# 원래 머리말:
# 측정 노드에서 실행하는 셀 1개. 사용: erofs-cell <mode> <image> [immutable] [unpacks]
# 콜드: 이미지, 스냅샷(모든 스냅샷터), 내용을 지우고 페이지 캐시를 비운 뒤
#   (1) 다운로드 구간 = ctr content fetch 로 내용만 받는 시간
#   (2) 언팩 구간 = 내용이 있는 상태의 crictl pull(네트워크로 다시 받지 않음, 2026-10-02 수신 764B 로 확인)
# 웜: 바로 이어 crictl pull 을 한 번 더.
# 함께 재는 것: containerd cgroup CPU 사용량(mkfs.erofs 는 containerd 의 자식), 스냅샷터 디렉터리 크기 차이,
# 언팩 동안 MemAvailable 최저값(0.5초 샘플), 다운로드 바이트(eth1 rx). 결과는 JSON 한 줄.
set -uo pipefail
MODE="$1"; CACHE="$2"; IMG="$3"; IMM=false; UNP="${4:-1}"
case "$IMG" in nginx:alpine) REF=docker.io/library/nginx:alpine ;; cuda:13.3.1-cudnn-devel) REF=docker.io/nvidia/cuda:13.3.1-cudnn-devel-ubuntu24.04 ;;
  vllm-openai:v0.29.0-cu129) REF=docker.io/vllm/vllm-openai:v0.29.0-cu129 ;; nemo:26.08) REF=nvcr.io/nvidia/nemo:26.08 ;; *) echo '{"error":"image"}'; exit 1 ;; esac
NS=k8s.io; ROOT=/var/lib/containerd
erofs-mode-c "$MODE" "$CACHE" "$UNP" >/dev/null || { echo '{"error":"mode"}'; exit 1; }
SNAP=$([ "$MODE" = overlayfs ] && echo overlayfs || echo erofs)
SDIR="$ROOT/io.containerd.snapshotter.v1.$SNAP"
now() { date +%s.%N; }
cg_cpu() { awk '/usage_usec/{print $2}' /sys/fs/cgroup/system.slice/containerd.service/cpu.stat; }
IFACE=$(ip route show default | awk '{print $5; exit}'); rx() { cat /sys/class/net/$IFACE/statistics/rx_bytes; }   # GCP: 기본 경로 인터페이스
dusz() { du -sb "$1" 2>/dev/null | awk '{print $1}'; }
memmin_start() { ( m=999999999; while :; do a=$(awk '/MemAvailable/{print $2}' /proc/meminfo); [ "$a" -lt "$m" ] && m=$a && echo "$m" > /tmp/memmin; sleep 0.5; done ) & MP=$!; }
memmin_stop() { kill $MP 2>/dev/null; wait $MP 2>/dev/null; cat /tmp/memmin; }
cmet() { curl -s 127.0.0.1:1338/v1/metrics | awk '/^containerd_erofs_layer_cache/{gsub(/"/,"'"'"'");print}' | tr '\n' ';'; }

# 콜드 정리
crictl rmi --all >/dev/null 2>&1
ctr -n $NS images ls -q | xargs -r ctr -n $NS images rm >/dev/null 2>&1
for s in overlayfs erofs; do
  for i in 1 2 3; do ctr -n $NS snapshots --snapshotter $s ls 2>/dev/null | awk 'NR>1{print $1}' | xargs -r -n1 ctr -n $NS snapshots --snapshotter $s rm >/dev/null 2>&1; done
done
ctr -n $NS content ls -q | xargs -r ctr -n $NS content rm >/dev/null 2>&1
left_c=$(ctr -n $NS content ls -q | wc -l); left_s=$(ctr -n $NS snapshots --snapshotter $SNAP ls 2>/dev/null | awk 'NR>1' | wc -l)
sync; fstrim /var/lib/containerd >/dev/null 2>&1 || true   # 2026-10-06: 지운 블록을 호스트 VDI 로 돌려준다(데이터 디스크 discard on)
sync; echo 3 > /proc/sys/vm/drop_caches; sleep 2
du0=$(dusz "$SDIR"); in0=$(df --output=iused /var/lib/containerd | tail -1 | tr -d " ")

# (1) 다운로드 구간 없음. 아래 pull 이 받기와 풀기를 함께 한다
t0=0; t1=0; rx0=0; rx1=0; frc=0; : > /tmp/fetch.err
m0=$(cmet)

# (2) 언팩
c0=$(cg_cpu); memmin_start; rx2=$(rx); t2=$(now)
crictl pull "$REF" >/dev/null 2>/tmp/pull.err; prc=$?
t3=$(now); rx3=$(rx); mm=$(memmin_stop); c1=$(cg_cpu)
sync; du1=$(dusz "$SDIR")
layers=$(find "$SDIR/snapshots" -maxdepth 2 -name layer.erofs 2>/dev/null | wc -l)
# 2026-10-12 리허설: 2.4.1 은 캐시 적중을 심볼릭 링크가 아니라 스냅샷 레이블(io.containerd.erofs.v1/blob.source=cache)로 남긴다
links=0; for k in $(ctr -n $NS snapshots --snapshotter $SNAP ls 2>/dev/null | awk 'NR>1{print $1}'); do
  ctr -n $NS snapshots --snapshotter $SNAP info "$k" 2>/dev/null | grep -q '"io.containerd.erofs.v1/blob.source": "cache"' && links=$((links+1)); done
dmv_side=$(find "$SDIR/snapshots" -maxdepth 2 -name "*.dmverity" 2>/dev/null | wc -l); fsv_files=$(find "$SDIR/snapshots" -maxdepth 2 -name layer.erofs -type f -exec lsattr {} + 2>/dev/null | awk '$1 ~ /V/' | wc -l)
m1=$(cmet); in1=$(df --output=iused /var/lib/containerd | tail -1 | tr -d " ")

# 웜
t4=$(now); crictl pull "$REF" >/dev/null 2>&1; wrc=$?; t5=$(now)

# (5) 실행 중 읽기
SNAPF=$([ "$SNAP" = erofs ] && echo "--snapshotter erofs" || echo "--snapshotter overlayfs")
crun() { sync; echo 3 > /proc/sys/vm/drop_caches; sleep 1
  ctr -n $NS run --rm $SNAPF "$REF" rd$RANDOM sh -c "$1" 2>/dev/null | tail -1; }
ts=$(now); crun true >/dev/null; te=$(now); start_s=$(python3 -c "print(round($te-$ts,3))")
libread=$(crun 'C=$(readlink -f /usr/local/cuda 2>/dev/null); [ -d "$C" ] || { echo -1; exit; }; s=$(date +%s.%N); find $C/targets/*/lib -type f -print0 | xargs -0 cat > /dev/null; e=$(date +%s.%N); echo "$e $s" | awk "{printf \"%.3f\", \$1-\$2}"')
torchread=$(crun 'T=$(ls -d /usr/local/lib/python3*/dist-packages/torch 2>/dev/null | head -1); [ -d "$T" ] || { echo -1; exit; }; s=$(date +%s.%N); find $T -type f -print0 | xargs -0 cat > /dev/null; e=$(date +%s.%N); echo "$e $s" | awk "{printf \"%.3f\", \$1-\$2}"')
importt=$(crun 'command -v python3 >/dev/null || { echo -1; exit; }; s=$(date +%s.%N); python3 -c "import torch" >/dev/null 2>&1 || { echo -2; exit; }; e=$(date +%s.%N); echo "$e $s" | awk "{printf \"%.3f\", \$1-\$2}"')
# (6) 삭제
d0=$(now); crictl rmi "$REF" >/dev/null 2>&1; ctr -n $NS images rm "$REF" >/dev/null 2>&1; d1=$(now)
for i in 1 2 3 4 5; do ks=$(ctr -n $NS snapshots --snapshotter $SNAP ls 2>/dev/null | awk 'NR>1{print $1}'); [ -z "$ks" ] && break; echo "$ks" | xargs -r -n1 ctr -n $NS snapshots --snapshotter $SNAP rm >/dev/null 2>&1; done; d2=$(now)
ctr -n $NS content ls -q | xargs -r ctr -n $NS content rm >/dev/null 2>&1; sync; d3=$(now)
left_after=$(ctr -n $NS snapshots --snapshotter $SNAP ls 2>/dev/null | awk 'NR>1' | wc -l)
in2=$(df --output=iused /var/lib/containerd | tail -1 | tr -d " ")   # 삭제 직후. inodes_before 와 같으면 파일까지 지워진 것

python3 - "$@" <<P
import json
print(json.dumps({"mode":"$MODE","cache":"$CACHE","image":"$IMG","immutable":"$IMM","unpacks":$UNP,
 "cache_sourced_snapshots":$links,"cache_metrics_before":"$m0","cache_metrics_after":"$m1",
 "cold_leftover_content":$left_c,"cold_leftover_snapshots":$left_s,
 "pull_s":round($t3-$t2,3),"pull_rc":$prc,"pull_rx_bytes":$rx3-$rx2,
 "containerd_cpu_s":round(($c1-$c0)/1e6,3),"disk_bytes":$du1-$du0,"mem_available_min_kb":int("$mm" or 0),
 "erofs_layer_files":$layers,"inodes_before":$in0,"dmverity_sidecars":$dmv_side,"fsverity_files":$fsv_files,"inodes_after_pull":$in1,
 "start_s":$start_s,"libread_s":${libread:--3},"torchread_s":${torchread:--3},"import_torch_s":${importt:--3},
 "del_rmi_s":round($d1-$d0,3),"del_snapshots_s":round($d2-$d1,3),"del_content_s":round($d3-$d2,3),"snapshots_left_after_delete":$left_after,"inodes_after_delete":$in2,"warm_s":round($t5-$t4,3),"warm_rc":$wrc,
 "kernel":"$(uname -r)","containerd":"$(containerd --version | awk '{print $3}')",
 "erofs_utils":"$(mkfs.erofs --version 2>&1 | head -1 | awk '{print $NF}')",
 "fetch_err":open("/tmp/fetch.err").read()[-300:],"pull_err":open("/tmp/pull.err").read()[-300:]}))
P
