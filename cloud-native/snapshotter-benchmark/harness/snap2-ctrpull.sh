#!/usr/bin/env bash
# 2차 필터 btrfs 진단(2026-10-21): CRI 를 거치지 않는 pull. 측정 노드에서 root 로 실행. 사용: snap2-ctrpull <조건> <image>
# namespace 를 k8s.io 가 아닌 diag 로 받는다. CRI 의 스냅샷 통계 수집(snapshotsSyncer)은 k8s.io 만 보고 CRI 진행 감시도 없으므로,
# snap2-pullcell(CRI, 같은 이미지)의 pull 시간과 비교하면 두 가지를 뺀 언팩 시간이 나온다. 시간만 남긴다(읽기, 삭제 측정 없음).
set -uo pipefail
COND="$1"; CAND="${COND%%-*}"; IMG="$2"; REF="192.168.1.154:5000/$IMG"; NS=diag
snap2-mode "$COND" >/tmp/snapmode.out 2>&1 || { echo "{\"error\":\"mode\"}"; exit 1; }
clean() { ctr -n $NS images ls -q | xargs -r ctr -n $NS images rm >/dev/null 2>&1
  for i in 1 2 3; do ctr -n $NS snapshots --snapshotter $CAND ls 2>/dev/null | awk 'NR>1{print $1}' | xargs -r -n1 ctr -n $NS snapshots --snapshotter $CAND rm >/dev/null 2>&1; done
  ctr -n $NS content ls -q | xargs -r ctr -n $NS content rm >/dev/null 2>&1; }
clean; [ "$CAND" = btrfs ] && btrfs subvolume sync /var/lib/snaproot >/dev/null 2>&1
cg_cpu() { awk '/usage_usec/{print $2}' /sys/fs/cgroup/system.slice/containerd.service/cpu.stat; }
sync; echo 3 > /proc/sys/vm/drop_caches; sleep 2
c0=$(cg_cpu); t0=$(date +%s.%N); ctr -n $NS images pull --plain-http --snapshotter "$CAND" "$REF" >/dev/null 2>/tmp/ctrpull.err; rc=$?; t1=$(date +%s.%N); c1=$(cg_cpu)
ns=$(ctr -n $NS snapshots --snapshotter $CAND ls 2>/dev/null | awk 'NR>1' | wc -l)
clean
ok=false; [ "$rc" = 0 ] && ok=true
echo "{\"cond\":\"$COND\",\"image\":\"$IMG\",\"ok\": $ok,\"path\":\"ctr-ns-diag\",\"pull_s\":$(python3 -c "print(round($t1-$t0,3))"),\"pull_rc\":$rc,\"containerd_cpu_s\":$(python3 -c "print(round(($c1-$c0)/1e6,3))"),\"stats_period_eff\":\"$(containerd config dump 2>/dev/null | awk -F= '/stats_collect_period/{gsub(/ /,"",$2); print $2; exit}')\",\"snapshots_after_pull\":$ns,\"err\":\"$(tail -c 200 /tmp/ctrpull.err | tr '\n"' ' ')\"}"
