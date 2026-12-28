#!/usr/bin/env bash
# erofs-pullcell.sh 의 사본(2026-10-20, 2단계 스냅샷터 비교). 측정 노드에서 root 로 실행. 사용: snap-pullcell <후보> <image> [unpacks]
# 바뀐 것: (1) 모드는 snap-mode 로 바꾸고 스냅샷터는 후보 하나다(캐시, 무결성, 압축 축은 없다).
# (2) 스냅샷터 루트가 포트 3 디스크(/var/lib/snaproot)라서 디스크 사용량을 디렉터리 du 가 아니라 장치 기준으로 잰다
#     (btrfs, zfs 는 du 가 공유 블록을 여러 번 세고 devmapper 는 디렉터리가 없다). ext4, xfs, btrfs 는 df 사용량,
#     zfs 는 풀의 used, devmapper 는 thin-pool 의 사용 데이터 블록.
# (3) inode 는 작업 디스크(내용 저장소)와 스냅샷터 디스크를 따로 남긴다. devmapper 는 스냅샷이 thin 장치 안이라 -1.
# (4) 2026-10-20 사전 점검: btrfs 는 서브볼륨 삭제를, zfs 는 데이터셋 삭제 뒤 블록 해제를 뒤에서 이어 한다. 콜드 정리 뒤에 끝날 때까지
#     기다려 다음 pull 과 겹치지 않게 하고, 삭제 뒤 기다린 시간은 del_async_s 로 따로 남긴다. 다른 후보는 0 에 가깝다.
# (5) zfs 는 캐시가 ARC 이고 기본 상한이 노드 메모리의 대부분(c_max 15.5GB)이라 MemAvailable 최저값만 보면 안 된다. pull 동안 ARC 최대값을 남긴다.
# 나머지(콜드 정리, pull 한 번을 처음부터 끝까지, 웜, 실행 중 읽기, 삭제)는 원본과 같다.
set -uo pipefail
CAND="$1"; IMG="$2"; UNP="${3:-1}"
REF="192.168.1.154:5000/$IMG"
NS=k8s.io; ROOT=/var/lib/containerd; MNT=/var/lib/snaproot
snap-mode "$CAND" "$UNP" >/tmp/snapmode.out 2>&1 || { echo "{\"error\":\"mode\",\"detail\":\"$(tr '\n"' ' ' < /tmp/snapmode.out | cut -c1-200)\"}"; exit 1; }
SNAP=$CAND
now() { date +%s.%N; }
cg_cpu() { awk '/usage_usec/{print $2}' /sys/fs/cgroup/system.slice/containerd.service/cpu.stat; }
rx() { cat /sys/class/net/eth1/statistics/rx_bytes; }
devused() { case "$CAND" in
  zfs) zfs get -Hp -o value used ctrdz ;;
  devmapper) dmsetup status containerd-pool | awk '{split($6,a,"/"); print a[1]*128*512}' ;;
  *) df -B1 --output=used "$MNT" | tail -1 | tr -d ' ' ;; esac; }
snapino() { [ "$CAND" = devmapper ] && echo -1 || df --output=iused "$MNT" | tail -1 | tr -d ' '; }
arc() { if [ -r /proc/spl/kstat/zfs/arcstats ]; then awk '$1=="size"{print int($3/1024)}' /proc/spl/kstat/zfs/arcstats; else echo 0; fi; }
bgfree() { case "$CAND" in
  btrfs) btrfs subvolume sync "$MNT" >/dev/null 2>&1 ;;
  zfs) for i in $(seq 1 900); do [ "$(zpool get -Hp -o value freeing ctrdz 2>/dev/null)" = 0 ] && break; sleep 1; done ;; esac; }
memmin_start() { echo 0 > /tmp/arcmax; ( m=999999999; z=0; while :; do a=$(awk '/MemAvailable/{print $2}' /proc/meminfo); [ "$a" -lt "$m" ] && m=$a && echo "$m" > /tmp/memmin
  c=$(arc); [ "$c" -gt "$z" ] && z=$c && echo "$z" > /tmp/arcmax; sleep 0.5; done ) & MP=$!; }
memmin_stop() { kill $MP 2>/dev/null; wait $MP 2>/dev/null; cat /tmp/memmin; }
nsnap() { ctr -n $NS snapshots --snapshotter $SNAP ls 2>/dev/null | awk 'NR>1' | wc -l; }

# 콜드 정리
crictl rmi --all >/dev/null 2>&1
ctr -n $NS images ls -q | xargs -r ctr -n $NS images rm >/dev/null 2>&1
for i in 1 2 3; do ctr -n $NS snapshots --snapshotter $SNAP ls 2>/dev/null | awk 'NR>1{print $1}' | xargs -r -n1 ctr -n $NS snapshots --snapshotter $SNAP rm >/dev/null 2>&1; done
ctr -n $NS content ls -q | xargs -r ctr -n $NS content rm >/dev/null 2>&1
bgfree; left_c=$(ctr -n $NS content ls -q | wc -l); left_s=$(nsnap)
sync; fstrim $ROOT >/dev/null 2>&1 || true
sync; echo 3 > /proc/sys/vm/drop_caches; sleep 2
du0=$(devused); in0=$(df --output=iused $ROOT | tail -1 | tr -d " "); si0=$(snapino)

# 언팩(받기와 풀기를 함께)
c0=$(cg_cpu); memmin_start; rx2=$(rx); t2=$(now)
crictl pull "$REF" >/dev/null 2>/tmp/pull.err; prc=$?
t3=$(now); rx3=$(rx); mm=$(memmin_stop); c1=$(cg_cpu)
sync; du1=$(devused); in1=$(df --output=iused $ROOT | tail -1 | tr -d " "); si1=$(snapino); ns1=$(nsnap)

# 웜
t4=$(now); crictl pull "$REF" >/dev/null 2>&1; wrc=$?; t5=$(now)

# 실행 중 읽기(웜 뒤에 페이지 캐시를 비우고 컨테이너를 새로 띄운다). pull 이 실패했으면 건너뛴다
crun() { sync; echo 3 > /proc/sys/vm/drop_caches; sleep 1
  ctr -n $NS run --rm --snapshotter $SNAP "$REF" rd$RANDOM sh -c "$1" 2>/tmp/crun.err | tail -1; }
start_s=-3; libread=-3; torchread=-3; importt=-3
if [ "$prc" = 0 ]; then
ts=$(now); crun true >/dev/null; te=$(now); start_s=$(python3 -c "print(round($te-$ts,3))")
libread=$(crun 'C=$(readlink -f /usr/local/cuda 2>/dev/null); [ -d "$C" ] || { echo -1; exit; }; s=$(date +%s.%N); find $C/targets/*/lib -type f -print0 | xargs -0 cat > /dev/null; e=$(date +%s.%N); echo "$e $s" | awk "{printf \"%.3f\", \$1-\$2}"')
torchread=$(crun 'T=$(ls -d /usr/local/lib/python3*/dist-packages/torch 2>/dev/null | head -1); [ -d "$T" ] || { echo -1; exit; }; s=$(date +%s.%N); find $T -type f -print0 | xargs -0 cat > /dev/null; e=$(date +%s.%N); echo "$e $s" | awk "{printf \"%.3f\", \$1-\$2}"')
importt=$(crun 'command -v python3 >/dev/null || { echo -1; exit; }; s=$(date +%s.%N); python3 -c "import torch" >/dev/null 2>&1 || { echo -2; exit; }; e=$(date +%s.%N); echo "$e $s" | awk "{printf \"%.3f\", \$1-\$2}"')
fi
# 삭제
d0=$(now); crictl rmi "$REF" >/dev/null 2>&1; ctr -n $NS images rm "$REF" >/dev/null 2>&1; d1=$(now)
for i in 1 2 3 4 5; do ks=$(ctr -n $NS snapshots --snapshotter $SNAP ls 2>/dev/null | awk 'NR>1{print $1}'); [ -z "$ks" ] && break; echo "$ks" | xargs -r -n1 ctr -n $NS snapshots --snapshotter $SNAP rm >/dev/null 2>&1; done; d2=$(now)
ctr -n $NS content ls -q | xargs -r ctr -n $NS content rm >/dev/null 2>&1; sync; d3=$(now)
bgfree; sync; d4=$(now)
left_after=$(nsnap); du2=$(devused)
in2=$(df --output=iused $ROOT | tail -1 | tr -d " "); si2=$(snapino)

python3 - <<P
import json
print(json.dumps({"snapshotter":"$CAND","image":"$IMG","unpacks":$UNP,
 "cold_leftover_content":$left_c,"cold_leftover_snapshots":$left_s,
 "pull_s":round($t3-$t2,3),"pull_rc":$prc,"pull_rx_bytes":$rx3-$rx2,
 "containerd_cpu_s":round(($c1-$c0)/1e6,3),"disk_bytes":$du1-$du0,"disk_bytes_after_delete":$du2-$du0,"mem_available_min_kb":int("$mm" or 0),
 "snapshots_after_pull":$ns1,"inodes_before":$in0,"inodes_after_pull":$in1,"inodes_after_delete":$in2,
 "snap_inodes_before":$si0,"snap_inodes_after_pull":$si1,"snap_inodes_after_delete":$si2,
 "start_s":$start_s,"libread_s":${libread:--3},"torchread_s":${torchread:--3},"import_torch_s":${importt:--3},
 "del_rmi_s":round($d1-$d0,3),"del_snapshots_s":round($d2-$d1,3),"del_content_s":round($d3-$d2,3),"del_async_s":round($d4-$d3,3),"arc_max_kb":int(open("/tmp/arcmax").read() or 0),"snapshots_left_after_delete":$left_after,
 "warm_s":round($t5-$t4,3),"warm_rc":$wrc,
 "kernel":"$(uname -r)","containerd":"$(containerd --version | awk '{print $3}')",
 "erofs_utils":"$(mkfs.erofs --version 2>&1 | head -1 | awk '{print $NF}')",
 "pull_err":open("/tmp/pull.err").read()[-300:],"crun_err":open("/tmp/crun.err").read()[-300:] if "$prc"=="0" else ""}))
P
