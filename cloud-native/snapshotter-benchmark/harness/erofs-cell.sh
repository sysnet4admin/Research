#!/usr/bin/env bash
# 측정 노드에서 실행하는 셀 1개. 사용: erofs-cell <mode> <image> [immutable] [unpacks]
# 콜드: 이미지, 스냅샷(모든 스냅샷터), 내용을 지우고 페이지 캐시를 비운 뒤
#   (1) 다운로드 구간 = ctr content fetch 로 내용만 받는 시간
#   (2) 언팩 구간 = 내용이 있는 상태의 crictl pull(네트워크로 다시 받지 않음, 2026-10-02 수신 764B 로 확인)
# 웜: 바로 이어 crictl pull 을 한 번 더.
# 함께 재는 것: containerd cgroup CPU 사용량(mkfs.erofs 는 containerd 의 자식), 스냅샷터 디렉터리 크기 차이,
# 언팩 동안 MemAvailable 최저값(0.5초 샘플), 다운로드 바이트(eth1 rx). 결과는 JSON 한 줄.
set -uo pipefail
MODE="$1"; IMG="$2"; IMM="${3:-false}"; UNP="${4:-1}"
REF="192.168.1.154:5000/$IMG"
NS=k8s.io; ROOT=/var/lib/containerd
erofs-mode "$MODE" "$IMM" "$UNP" >/dev/null || { echo '{"error":"mode"}'; exit 1; }
SNAP=$([ "$MODE" = overlayfs ] && echo overlayfs || echo erofs)
SDIR="$ROOT/io.containerd.snapshotter.v1.$SNAP"
now() { date +%s.%N; }
cg_cpu() { awk '/usage_usec/{print $2}' /sys/fs/cgroup/system.slice/containerd.service/cpu.stat; }
rx() { cat /sys/class/net/eth1/statistics/rx_bytes; }
dusz() { du -sb "$1" 2>/dev/null | awk '{print $1}'; }
memmin_start() { ( m=999999999; while :; do a=$(awk '/MemAvailable/{print $2}' /proc/meminfo); [ "$a" -lt "$m" ] && m=$a && echo "$m" > /tmp/memmin; sleep 0.5; done ) & MP=$!; }
memmin_stop() { kill $MP 2>/dev/null; wait $MP 2>/dev/null; cat /tmp/memmin; }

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
du0=$(dusz "$SDIR")

# (1) 다운로드
rx0=$(rx); t0=$(now)
ctr -n $NS content fetch --hosts-dir /etc/containerd/certs.d --platform linux/arm64 "$REF" >/dev/null 2>/tmp/fetch.err; frc=$?
t1=$(now); rx1=$(rx)

# (2) 언팩
c0=$(cg_cpu); memmin_start; rx2=$(rx); t2=$(now)
crictl pull "$REF" >/dev/null 2>/tmp/pull.err; prc=$?
t3=$(now); rx3=$(rx); mm=$(memmin_stop); c1=$(cg_cpu)
sync; du1=$(dusz "$SDIR")
layers=$(find "$SDIR/snapshots" -maxdepth 2 -name layer.erofs 2>/dev/null | wc -l)

# 웜
t4=$(now); crictl pull "$REF" >/dev/null 2>&1; wrc=$?; t5=$(now)

python3 - "$@" <<P
import json
print(json.dumps({"mode":"$MODE","image":"$IMG","immutable":"$IMM","unpacks":$UNP,
 "cold_leftover_content":$left_c,"cold_leftover_snapshots":$left_s,
 "download_s":round($t1-$t0,3),"download_rc":$frc,"download_bytes":$rx1-$rx0,
 "unpack_s":round($t3-$t2,3),"unpack_rc":$prc,"unpack_rx_bytes":$rx3-$rx2,
 "containerd_cpu_s":round(($c1-$c0)/1e6,3),"disk_bytes":$du1-$du0,"mem_available_min_kb":int("$mm" or 0),
 "erofs_layer_files":$layers,"warm_s":round($t5-$t4,3),"warm_rc":$wrc,
 "kernel":"$(uname -r)","containerd":"$(containerd --version | awk '{print $3}')",
 "erofs_utils":"$(mkfs.erofs --version 2>&1 | head -1 | awk '{print $NF}')",
 "fetch_err":open("/tmp/fetch.err").read()[-300:],"pull_err":open("/tmp/pull.err").read()[-300:]}))
P
