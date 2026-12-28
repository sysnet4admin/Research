#!/usr/bin/env bash
# 2차 필터 btrfs 진단(2026-10-21): CRI pull 이 중간에 끊긴 뒤 스냅샷과 블롭이 남는지, 다시 받을 때 이어 받는지. 사용: snap2-gcretry <조건> <image> [끊을 초]
# 10-20 선별의 btrfs 웜 pull 은 이어 받았고(받은 바이트 0) 10-21 진단은 취소 뒤 3초 안에 스냅샷이 남지 않았다. kubelet 은 다시 시도하기 전에
# 기다리므로 그사이 정리가 도는지가 재시도 결과를 정한다. 끊은 뒤 1, 5, 30초의 커밋된 스냅샷 수와 블롭 수를 보고, 30초 뒤 다시 받는다.
set -uo pipefail
COND="$1"; CAND="${COND%%-*}"; IMG="$2"; CUT="${3:-40}"; REF="192.168.1.154:5000/$IMG"; NS=k8s.io
snap2-mode "$COND" >/tmp/snapmode.out 2>&1 || { echo "{\"error\":\"mode\"}"; exit 1; }
crictl rmi --all >/dev/null 2>&1; ctr -n $NS images ls -q | xargs -r ctr -n $NS images rm >/dev/null 2>&1
for i in 1 2 3; do ctr -n $NS snapshots --snapshotter $CAND ls 2>/dev/null | awk 'NR>1{print $1}' | xargs -r -n1 ctr -n $NS snapshots --snapshotter $CAND rm >/dev/null 2>&1; done
ctr -n $NS content ls -q | xargs -r ctr -n $NS content rm >/dev/null 2>&1
sync; echo 3 > /proc/sys/vm/drop_caches; sleep 2
rx() { cat /sys/class/net/eth1/statistics/rx_bytes; }
cnt() { echo "$(ctr -n $NS snapshots --snapshotter $CAND ls 2>/dev/null | awk 'NR>1 && $3=="Committed"{print $1}' | sort | md5sum | cut -c1-8)/$(ctr -n $NS content ls -q 2>/dev/null | sort | md5sum | cut -c1-8)/$(ctr -n $NS snapshots --snapshotter $CAND ls 2>/dev/null | awk 'NR>1 && $3=="Committed"' | wc -l):$(ctr -n $NS content ls -q 2>/dev/null | wc -l)"; }
timeout "$CUT" crictl pull "$REF" >/dev/null 2>&1; crc=$?
s0=$(cnt); sleep 1; s1=$(cnt); sleep 4; s5=$(cnt); sleep 25; s30=$(cnt)
r0=$(rx); t0=$(date +%s.%N); crictl pull "$REF" >/dev/null 2>/tmp/gcr.err; prc=$?; t1=$(date +%s.%N); r1=$(rx)
ok=false; [ "$prc" = 0 ] && ok=true
echo "{\"cond\":\"$COND\",\"image\":\"$IMG\",\"ok\": $ok,\"cut_s\":$CUT,\"cut_rc\":$crc,\"snaphash/contenthash/committed:content_at_0_1_5_30s\":[\"$s0\",\"$s1\",\"$s5\",\"$s30\"],\"repull_s\":$(python3 -c "print(round($t1-$t0,3))"),\"repull_rc\":$prc,\"repull_rx_bytes\":$((r1-r0)),\"err\":\"$(tail -c 200 /tmp/gcr.err | tr '\n"' ' ')\"}"
