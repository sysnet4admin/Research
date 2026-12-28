#!/usr/bin/env bash
# snap3-pullcell.sh 의 사본(2026-12-04, 무인 창 run_wide). 바뀐 것: 모드는 snap4-mode, 조건 이름이 -p4 로 끝나면 max_concurrent_unpacks 4.
# snap2-pullcell4.sh 의 사본(2026-12-02). 바뀐 것: 모드는 snap3-mode 로 바꾸고(containerd 바이너리 선택), pull 동안 mkfs.erofs 프로세스가
#   떴는지 0.5초마다 보고 mkfs_seen 으로 남긴다(Go 변환기 조건에서 0 이어야 한다). 측정 항목과 순서는 그대로다.
# snap2-pullcell.sh 의 사본(2026-10-26, 4차). 사용: snap2-pullcell4 <조건> <image> [unpacks]. 측정 항목과 순서는 그대로이고 기록만 더했다.
#   (h) 읽기 3가지(라이브러리, torch, import)마다 컨테이너 직전과 직후의 노드 Cached 와 스냅샷터 장치의 읽기 바이트, 읽기 요청 수를 남긴다
#       (*_cached_pre_kb, *_cached_post_kb, *_dev_read_bytes2, *_dev_reads). 페이지 캐시를 비운 뒤에 잰다(blockfile torch 읽기의 2개 값 진단).
#       기존 lib_dev_read_bytes 는 정의(비우기 전부터 잼)를 바꾸지 않고 그대로 남긴다.
#       라이브러리와 torch 읽기 전후의 /proc/diskstats 중 sd, dm-, loop 줄 전체를 문자열로 남기고(diskstats_*), torch 구간의 ARC 적중, 미스도 남긴다.
#   (i) import 뒤 삭제 앞에 시간을 재지 않는 컨테이너를 따로 띄워(포그라운드 --rm, sleep 5) 2초 뒤 sd, dm-, loop 장치의 read_ahead_kb 와 컨테이너
#       rootfs 마운트의 원본 장치를 readahead 로 남긴다(devmapper 읽기 지연 진단, 판정 7 의 D4).
#   (j) 언팩 전과 언팩 중 MemAvailable 최저 시점의 Cached, Buffers, Slab, SReclaimable, SUnreclaim, KReclaimable, Dirty, Writeback, AnonPages,
#       Unevictable 을 mem0_detail, memmin_detail 로 남긴다(xfs 변형의 메모리 소비 진단).
#   (k) SPLIT=1 에서 ctr content fetch 가 실패하면 {"error":"fetch"} 로 끝낸다. 다운로드가 언팩 시간에 섞이지 않게 러너의 재시도 경로로 보낸다(판정 7).
# 원래 설명(2026-10-21, snap2-pullcell.sh): snap-pullcell.sh 의 사본(2차 필터). 사용: snap2-pullcell <조건> <image> [unpacks]
# 바뀐 것(측정 항목은 그대로, 더한 것만):
#   (a) 조건 이름(overlayfs-xfs 등)에서 스냅샷터를 뽑고 모드는 snap2-mode 로 바꾼다.
#   (b) G3 정리 유효성: 삭제 뒤 0, 30, 120초의 장치 사용량, 스냅샷 수, loop 장치 수, 스냅샷터 루트 아래의 지웠지만 열린 파일 수, 루트 du.
#       DELAYED=0 이면 30, 120초 측정을 건너뛴다. 리허설은 G3_W1, G3_W2(기본 30, 90초)로 기다리는 시간을 줄인다.
#   (c) 언팩 전 MemAvailable(mem0_kb)을 남겨 언팩 중 메모리 소비(mem0 - 최저)를 계산할 수 있게 한다.
#   (d) 디스크 보호: pull 동안 스냅샷터 디스크 사용률이 80% 를 넘으면 pull 을 끊고 disk_guard=1 로 남긴다(G1).
#   (e) zfs 는 pull 뒤 compression, compressratio 와 읽기 직전 ARC 데이터 크기(arc_data_kb_before_reads)를 남긴다.
#   (f) 10-21 v3(검토 반영): SPLIT=1 이면 1단계 erofs-cell 처럼 ctr content fetch(다운로드) 뒤 crictl pull(언팩만)을 잰다(A3).
#       컨테이너 시작 성공(start_rc), 읽기 셀 동안 스냅샷터 디스크에서 실제로 읽은 바이트(G4), zfs ARC 데이터 적중·미스,
#       pull 동안 노드 전체 CPU(/proc/stat), zfs 버전, 스냅샷터 디스크 inode 사용률, thin-pool 상태를 더 남긴다.
#   (g) 10-21 리허설 2a 뒤(G4): zfs 는 ZFS_COLD=1(기본)이면 읽기 컨테이너마다 그 앞에 pool 을 export/import 해 ARC 를 비운다.
# 원래 설명(2026-10-20): erofs-pullcell.sh 의 사본. 사용: snap-pullcell <후보> <image> [unpacks]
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
COND="$1"; CAND="${COND%%-*}"; IMG="$2"; UNP="${3:-1}"; case "$COND" in *-p4) UNP=4 ;; esac
REF="192.168.1.154:5000/$IMG"
NS=k8s.io; ROOT=/var/lib/containerd; MNT=/var/lib/snaproot
snap4-mode "$COND" "$UNP" >/tmp/snapmode.out 2>&1 || { echo "{\"error\":\"mode\",\"detail\":\"$(tr '\n"' ' ' < /tmp/snapmode.out | cut -c1-200)\"}"; exit 1; }
SNAP=$CAND
now() { date +%s.%N; }
cg_cpu() { awk '/usage_usec/{print $2}' /sys/fs/cgroup/system.slice/containerd.service/cpu.stat; }
rx() { cat /sys/class/net/eth1/statistics/rx_bytes; }
SDEV=$(basename "$(readlink -f /dev/disk/by-path/pci-0000:00:03.0-scsi-0:0:3:0)")
devrd() { awk -v d="$SDEV" '$3==d{print $6*512}' /proc/diskstats; }
devst() { awk -v d="$SDEV" '$3==d{print $4, $6*512}' /proc/diskstats; }
cachedkb() { awk '/^Cached:/{print $2}' /proc/meminfo; }
dsl() { awk '$3 ~ /^(sd|dm-|loop)/{printf "%s:%s,%s,%s,%s,%s,%s;", $3, $4, $5, $6, $7, $8, $10}' /proc/diskstats; }
memdet() { awk '/^(Cached|Buffers|Slab|SReclaimable|SUnreclaim|KReclaimable|Dirty|Writeback|AnonPages|Unevictable):/{sub(":","",$1); printf "%s=%s ", $1, $2}' /proc/meminfo; }
nodecpu() { awk '/^cpu /{print $2+$3+$4+$7+$8+$9}' /proc/stat; }
arcdm() { if [ -r /proc/spl/kstat/zfs/arcstats ]; then awk '$1=="demand_data_hits"{h=$3} $1=="demand_data_misses"{m=$3} END{print h+0, m+0}' /proc/spl/kstat/zfs/arcstats; else echo "0 0"; fi; }
devused() { case "$CAND" in
  zfs) zfs get -Hp -o value used ctrdz ;;
  devmapper) bs=$(dmsetup table containerd-pool | awk '{print $6}'); dmsetup status containerd-pool | awk -v bs="${bs:-128}" '{split($6,a,"/"); print a[1]*bs*512}' ;;   # 10-26: 블록 크기를 풀 테이블에서 읽는다(128 고정이던 것)
  *) df -B1 --output=used "$MNT" | tail -1 | tr -d ' ' ;; esac; }
snapino() { [ "$CAND" = devmapper ] && echo -1 || df --output=iused "$MNT" | tail -1 | tr -d ' '; }
arc() { if [ -r /proc/spl/kstat/zfs/arcstats ]; then awk '$1=="size"{print int($3/1024)}' /proc/spl/kstat/zfs/arcstats; else echo 0; fi; }
bgfree() { case "$CAND" in
  btrfs) btrfs subvolume sync "$MNT" >/dev/null 2>&1 ;;
  zfs) for i in $(seq 1 900); do [ "$(zpool get -Hp -o value freeing ctrdz 2>/dev/null)" = 0 ] && break; sleep 1; done ;; esac; }
memmin_start() { echo 0 > /tmp/arcmax; : > /tmp/memmin_detail; ( m=999999999; z=0; while :; do a=$(awk '/MemAvailable/{print $2}' /proc/meminfo); [ "$a" -lt "$m" ] && m=$a && echo "$m" > /tmp/memmin && memdet > /tmp/memmin_detail
  c=$(arc); [ "$c" -gt "$z" ] && z=$c && echo "$z" > /tmp/arcmax; sleep 0.5; done ) & MP=$!; }
memmin_stop() { kill $MP 2>/dev/null; wait $MP 2>/dev/null; cat /tmp/memmin; }
arcdata() { if [ -r /proc/spl/kstat/zfs/arcstats ]; then awk '$1=="data_size"{print int($3/1024)}' /proc/spl/kstat/zfs/arcstats; else echo 0; fi; }
ploop() { losetup -a 2>/dev/null | wc -l; }
pdel() { ls -l /proc/[0-9]*/fd 2>/dev/null | grep -F "$MNT" | grep -c '(deleted)' || true; }
rootdu() { [ "$CAND" = devmapper ] && echo -1 || du -sxB1 "$MNT" 2>/dev/null | awk '{print $1}'; }
guard_start() { rm -f /tmp/diskguard /tmp/crun.* /tmp/dsl0.* /tmp/dsl1.* /tmp/arc.* /tmp/ra.txt; GP=""; [ "$CAND" = devmapper ] && return 0; ( while sleep 5; do u=$(df --output=pcent "$MNT" 2>/dev/null | tail -1 | tr -dc 0-9); [ -n "$u" ] && [ "$u" -ge 80 ] && { echo "$u" > /tmp/diskguard; pkill -f "crictl pull" ; break; }; done ) & GP=$!; }
guard_stop() { [ -n "$GP" ] && { kill $GP 2>/dev/null; wait $GP 2>/dev/null; }; [ -s /tmp/diskguard ] && echo 1 || echo 0; }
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

# SPLIT=1: 다운로드만 먼저(1단계 erofs-cell 과 같은 방법). 아래 pull 은 내용이 있는 상태라 언팩만 잰다
fetch_s=-1; frc=-1; frx=-1
if [ "${SPLIT:-0}" = 1 ]; then
  fx0=$(rx); tf0=$(now); ctr -n $NS content fetch --hosts-dir /etc/containerd/certs.d --platform linux/arm64 "$REF" >/dev/null 2>/tmp/fetch.err; frc=$?; tf1=$(now); fx1=$(rx)
  fetch_s=$(python3 -c "print(round($tf1-$tf0,3))"); frx=$((fx1-fx0))
  [ "$frc" = 0 ] || { echo "{\"error\":\"fetch\",\"fetch_rc\":$frc,\"fetch_s\":$fetch_s,\"detail\":\"$(tr '\n"' ' ' < /tmp/fetch.err | cut -c1-200)\"}"; exit 1; }
fi
# 언팩(SPLIT=0 이면 받기와 풀기를 함께)
mem0=$(awk '/MemAvailable/{print $2}' /proc/meminfo); mem0d=$(memdet)
c0=$(cg_cpu); n0=$(nodecpu); memmin_start; guard_start; rx2=$(rx); t2=$(now)
rm -f /tmp/mkfs_seen; ( while sleep 0.5; do pgrep -x mkfs.erofs >/dev/null && : > /tmp/mkfs_seen; done ) & MKP=$!
crictl pull "$REF" >/dev/null 2>/tmp/pull.err; prc=$?
kill $MKP 2>/dev/null; wait $MKP 2>/dev/null; mks=0; [ -f /tmp/mkfs_seen ] && mks=1
t3=$(now); rx3=$(rx); dg=$(guard_stop); mm=$(memmin_stop); c1=$(cg_cpu); n1=$(nodecpu)
zcomp=""; zratio=""; if [ "$CAND" = zfs ]; then zcomp=$(zfs get -H -o value compression ctrdz/snap); zratio=$(zfs get -H -o value compressratio ctrdz/snap); fi
sync; du1=$(devused); in1=$(df --output=iused $ROOT | tail -1 | tr -d " "); si1=$(snapino); ns1=$(nsnap)

# 웜
t4=$(now); crictl pull "$REF" >/dev/null 2>&1; wrc=$?; t5=$(now)

# 실행 중 읽기(웜 뒤에 페이지 캐시를 비우고 컨테이너를 새로 띄운다). pull 이 실패했으면 건너뛴다
zcold() { [ "$CAND" = zfs ] && [ "${ZFS_COLD:-1}" = 1 ] || return 0
  systemctl stop containerd; zpool export ctrdz && zpool import -o cachefile=none -d /dev ctrdz
  systemctl start containerd; for i in $(seq 1 30); do ctr version >/dev/null 2>&1 && break; sleep 1; done; }
crun() { local m="${2:-x}"; sync; echo 3 > /proc/sys/vm/drop_caches; zcold; sleep 1
  local cp0 st0 ds0 a0; cp0=$(cachedkb); st0=$(devst); ds0=$(dsl); a0=$(arcdm)
  ctr -n $NS run --rm --snapshotter $SNAP "$REF" rd$RANDOM sh -c "$1" 2>/tmp/crun.err | tail -1
  echo "$cp0 $(cachedkb) $st0 $(devst)" > "/tmp/crun.$m"; echo "$ds0" > "/tmp/dsl0.$m"; dsl > "/tmp/dsl1.$m"; echo "$a0 $(arcdm)" > "/tmp/arc.$m"; }
ramark() { # 시간을 재지 않는 컨테이너를 띄우고 2초 뒤 read_ahead_kb 와 rootfs 원본 장치를 기록한다
  ( sleep 2; for d in /sys/block/sd* /sys/block/dm-* /sys/block/loop*; do [ -r "$d/queue/read_ahead_kb" ] && printf '%s=%s ' "$(basename "$d")" "$(cat "$d/queue/read_ahead_kb")"; done
    printf '| rootfs '; findmnt -rn -o SOURCE,FSTYPE,TARGET 2>/dev/null | awk '$3 ~ /\/rootfs$/{printf "%s %s; ", $1, $2}' ) > /tmp/ra.txt 2>/dev/null &
  local p=$!; ctr -n $NS run --rm --snapshotter $SNAP "$REF" ra$RANDOM sh -c 'sleep 5' >/dev/null 2>&1; wait "$p" 2>/dev/null; }
cmeas() { # <이름> -> "cached_pre cached_post reads bytes" 를 JSON 조각으로
  read c0 c1 r0 b0 r1 b1 < "/tmp/crun.$1" 2>/dev/null || { echo "\"${1}_cached_pre_kb\": -1, \"${1}_cached_post_kb\": -1, \"${1}_dev_reads\": -1, \"${1}_dev_read_bytes2\": -1"; return; }
  echo "\"${1}_cached_pre_kb\": $c0, \"${1}_cached_post_kb\": $c1, \"${1}_dev_reads\": $((r1-r0)), \"${1}_dev_read_bytes2\": $((b1-b0))"; }
start_s=-3; libread=-3; torchread=-3; importt=-3; arcd=-1; start_rc=-1; lib_dev_read=-1; lib_arc_hits=-1; lib_arc_misses=-1
if [ "$prc" = 0 ]; then
sync; echo 3 > /proc/sys/vm/drop_caches; sleep 1; arcd=$(arcdata)
zcold; ts=$(now); sync; echo 3 > /proc/sys/vm/drop_caches; sleep 1   # crun true 와 같은 순서(시간 정의는 1차와 같다). 종료 코드를 받으려고 풀어 썼다
ctr -n $NS run --rm --snapshotter $SNAP "$REF" rd$RANDOM true >/dev/null 2>/tmp/crun.err; start_rc=$?; te=$(now); start_s=$(python3 -c "print(round($te-$ts,3))")
ld0=$(devrd); read ah0 am0 < <(arcdm)
libread=$(crun 'C=$(readlink -f /usr/local/cuda 2>/dev/null); [ -d "$C" ] || { echo -1; exit; }; s=$(date +%s.%N); find $C/targets/*/lib -type f -print0 | xargs -0 cat > /dev/null; e=$(date +%s.%N); echo "$e $s" | awk "{printf \"%.3f\", \$1-\$2}"' lib)
ld1=$(devrd); read ah1 am1 < <(arcdm); lib_dev_read=$((ld1-ld0)); lib_arc_hits=$((ah1-ah0)); lib_arc_misses=$((am1-am0))
torchread=$(crun 'T=$(ls -d /usr/local/lib/python3*/dist-packages/torch 2>/dev/null | head -1); [ -d "$T" ] || { echo -1; exit; }; s=$(date +%s.%N); find $T -type f -print0 | xargs -0 cat > /dev/null; e=$(date +%s.%N); echo "$e $s" | awk "{printf \"%.3f\", \$1-\$2}"' torch)
importt=$(crun 'command -v python3 >/dev/null || { echo -1; exit; }; s=$(date +%s.%N); python3 -c "import torch" >/dev/null 2>&1 || { echo -2; exit; }; e=$(date +%s.%N); echo "$e $s" | awk "{printf \"%.3f\", \$1-\$2}"' import)
ramark
fi
# 삭제
d0=$(now); crictl rmi "$REF" >/dev/null 2>&1; ctr -n $NS images rm "$REF" >/dev/null 2>&1; d1=$(now)
for i in 1 2 3 4 5; do ks=$(ctr -n $NS snapshots --snapshotter $SNAP ls 2>/dev/null | awk 'NR>1{print $1}'); [ -z "$ks" ] && break; echo "$ks" | xargs -r -n1 ctr -n $NS snapshots --snapshotter $SNAP rm >/dev/null 2>&1; done; d2=$(now)
ctr -n $NS content ls -q | xargs -r ctr -n $NS content rm >/dev/null 2>&1; sync; d3=$(now)
bgfree; sync; d4=$(now)
left_after=$(nsnap); du2=$(devused); lp0=$(ploop); dl0=$(pdel); rd0=$(rootdu)
du30=-1; du120=-1; lp120=-1; dl120=-1; rd120=-1; sn120=-1
if [ "${DELAYED:-1}" = 1 ]; then sleep "${G3_W1:-30}"; du30=$(devused); sleep "${G3_W2:-90}"; du120=$(devused); lp120=$(ploop); dl120=$(pdel); rd120=$(rootdu); sn120=$(nsnap); fi
in2=$(df --output=iused $ROOT | tail -1 | tr -d " "); si2=$(snapino)

python3 - <<P
import json
print(json.dumps({"cond":"$COND","snapshotter":"$CAND","image":"$IMG","unpacks":$UNP,"mem0_kb":int("$mem0" or 0),"disk_guard":$dg,
 "zfs_compression":"$zcomp","zfs_compressratio":"$zratio","arc_data_kb_before_reads":$arcd,
 "g3":{"du0":$du2-$du0,"du30":($du30-$du0) if $du30>=0 else -1,"du120":($du120-$du0) if $du120>=0 else -1,"snapshots120":$sn120,"loop0":$lp0,"loop120":$lp120,"deleted_open0":$dl0,"deleted_open120":$dl120,"rootdu0":$rd0,"rootdu120":$rd120},
 "cold_leftover_content":$left_c,"cold_leftover_snapshots":$left_s,
 "pull_s":round($t3-$t2,3),"pull_rc":$prc,"pull_rx_bytes":$rx3-$rx2,
 "containerd_cpu_s":round(($c1-$c0)/1e6,3),"disk_bytes":$du1-$du0,"disk_bytes_after_delete":$du2-$du0,"mem_available_min_kb":int("$mm" or 0),
 "snapshots_after_pull":$ns1,"inodes_before":$in0,"inodes_after_pull":$in1,"inodes_after_delete":$in2,
 "snap_inodes_before":$si0,"snap_inodes_after_pull":$si1,"snap_inodes_after_delete":$si2,
 "start_s":$start_s,"start_rc":$start_rc,"lib_dev_read_bytes":$lib_dev_read,"lib_arc_data_hits":$lib_arc_hits,"lib_arc_data_misses":$lib_arc_misses,
 "stats_period_eff":"$(containerd config dump 2>/dev/null | awk -F= '/stats_collect_period/{gsub(/ /,"",$2); print $2; exit}')","split":${SPLIT:-0},"fetch_s":$fetch_s,"fetch_rc":$frc,"fetch_rx_bytes":$frx,"node_cpu_s":round(($n1-$n0)/100,2),
 "snap_ipcent":"$([ "$CAND" = devmapper ] && echo - || df --output=ipcent $MNT 2>/dev/null | tail -1 | tr -d ' ')","thinpool":"$(dmsetup status containerd-pool 2>/dev/null | cut -c1-120)","zfs_version":"$(zfs version 2>/dev/null | tr '\n' ' ')","libread_s":${libread:--3},"torchread_s":${torchread:--3},"import_torch_s":${importt:--3},
 "del_rmi_s":round($d1-$d0,3),"del_snapshots_s":round($d2-$d1,3),"del_content_s":round($d3-$d2,3),"del_async_s":round($d4-$d3,3),"arc_max_kb":int(open("/tmp/arcmax").read() or 0),"snapshots_left_after_delete":$left_after,
 "warm_s":round($t5-$t4,3),"warm_rc":$wrc,
 $(cmeas lib), $(cmeas torch), $(cmeas import), "readahead":"$(cat /tmp/ra.txt 2>/dev/null)",
 "diskstats_lib_before":"$(cat /tmp/dsl0.lib 2>/dev/null)","diskstats_lib_after":"$(cat /tmp/dsl1.lib 2>/dev/null)",
 "diskstats_torch_before":"$(cat /tmp/dsl0.torch 2>/dev/null)","diskstats_torch_after":"$(cat /tmp/dsl1.torch 2>/dev/null)",
 "torch_arc_hits_misses":"$(cat /tmp/arc.torch 2>/dev/null)",
 "mem0_detail":"$mem0d","memmin_detail":"$(cat /tmp/memmin_detail 2>/dev/null)",
 "kernel":"$(uname -r)","containerd":"$(containerd --version | awk '{print $3}')",
 "erofs_utils":"$(mkfs.erofs --version 2>&1 | head -1 | awk '{print $NF}')",
 "mkfs_seen":$mks,
 "pull_err":open("/tmp/pull.err").read()[-300:],"crun_err":open("/tmp/crun.err").read()[-300:] if "$prc"=="0" else ""}))
P
