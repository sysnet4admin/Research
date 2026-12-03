#!/usr/bin/env bash
# snap2-disk.sh 의 GCP amd64 사본(2026-10-23, HPSF 요청 2). 사용: snap2-disk-gcp <조건>
# 바뀐 것: 스냅샷터 디스크를 VirtualBox 포트 3(by-path) 대신 GCP device-name cache2(/dev/disk/by-id/google-cache2)에서 찾고, 크기 확인을
#   120GiB 대신 SNAP_GB(기본 100, pd-ssd 100GB)로 한다(판정: cache2 역할의 전용 pd-ssd).
# snap-disk.sh 의 사본(2026-10-21, 2차 필터). 사용: snap2-disk <조건>
# 바뀐 것: 조건 이름에 변형을 받는다. overlayfs-xfs, native-xfs(xfs reflink=1 ftype=1), overlayfs-btrfs(btrfs), devmapper-xfs(디스크는
#   devmapper 와 같다. 내부 fs 는 snap2-mode 가 정한다), zfs-arc4g(zfs 와 같고 zfs_arc_max 를 4GiB 로 둔다). zfs 는 zfs_arc_max 를 0(기본)으로
#   되돌린다. 끝 줄에 zfs 압축 설정과 ARC 상한 실효값(c_max)을 남긴다.
#   10-21 리허설 2b 뒤: 상한에 끊긴 셀이 남긴 컨테이너가 디스크를 붙잡아 wipefs 가 실패했다(Device or resource busy). 지우기 전에
#   남은 태스크와 컨테이너, shim, 스냅샷터 루트 아래 파일에 붙은 loop 장치를 먼저 정리하고, 마운트는 안 풀리면 lazy 로 푼다.
# 원래 설명(2026-10-20): 사용: snap-disk <overlayfs|erofs|native|btrfs|zfs|devmapper|blockfile>
# 포트 3 디스크(w1-erofs-cache2.vdi, 120GB)를 후보에 맞게 지우고 다시 만든다. 스냅샷터 루트는 /var/lib/snaproot 이다.
# 이 디스크만 건드린다. by-path 로 포트 3 을 찾고 크기(120GB)와 마운트 위치를 확인한 뒤에 지운다.
# devmapper 는 containerd 문서처럼 dmsetup 으로 thin-pool(containerd-pool)을 직접 만든다(메타데이터 1GB 파티션, 나머지는 데이터).
# 러너는 작업 디스크를 다시 만든 직후(VM 재부팅 직후)에 부른다. 재부팅 없이 다시 불러도 되도록 이전 후보의 흔적을 지운다.
set -euo pipefail
COND="$1"; CAND="${COND%%-*}"
DEV=$(readlink -f /dev/disk/by-id/google-cache2)
MNT=/var/lib/snaproot; POOL=ctrdz; DMPOOL=containerd-pool
size=$(blockdev --getsize64 "$DEV")
[ "$size" -eq $((${SNAP_GB:-100}*1024*1024*1024)) ] || { echo "snap-disk: $DEV 크기 $size 가 ${SNAP_GB:-100}GiB 가 아님"; exit 2; }
if findmnt -rn -o SOURCE,TARGET | awk -v d="$DEV" 'index($1,d)==1 && ($2=="/" || $2 ~ /^\/boot/ || $2=="/var/lib/containerd")' | grep -q .; then
  echo "snap-disk: $DEV 가 시스템 경로에 마운트돼 있음"; exit 2
fi

for ns in k8s.io diag; do
  for t in $(ctr -n $ns tasks ls -q 2>/dev/null); do ctr -n $ns tasks kill -s KILL "$t" >/dev/null 2>&1 || true; done
  sleep 1
  for t in $(ctr -n $ns tasks ls -q 2>/dev/null); do ctr -n $ns tasks rm -f "$t" >/dev/null 2>&1 || true; done
  for c in $(ctr -n $ns containers ls -q 2>/dev/null); do ctr -n $ns containers rm "$c" >/dev/null 2>&1 || true; done
done
# 디스크를 지우면 스냅샷터 데이터만 사라지고 containerd 메타데이터(작업 디스크)의 이미지와 스냅샷 기록은 남아 다음 pull 이
# "unable to prepare extraction snapshot" 으로 실패한다(10-21 리허설 2c). 지우기 전에 기록을 먼저 지운다
crictl rmi --all >/dev/null 2>&1 || true
for ns in k8s.io diag; do
  ctr -n $ns images ls -q 2>/dev/null | xargs -r ctr -n $ns images rm >/dev/null 2>&1 || true
  for sn in overlayfs native erofs btrfs zfs devmapper blockfile; do
    for i in 1 2 3; do ctr -n $ns snapshots --snapshotter $sn ls 2>/dev/null | awk 'NR>1{print $1}' | xargs -r -n1 ctr -n $ns snapshots --snapshotter $sn rm >/dev/null 2>&1 || true; done
  done
  ctr -n $ns content ls -q 2>/dev/null | xargs -r ctr -n $ns content rm >/dev/null 2>&1 || true
done
systemctl stop containerd
pkill -9 -f containerd-shim >/dev/null 2>&1 || true; sleep 1
for l in $(losetup -l -n -O NAME,BACK-FILE 2>/dev/null | awk -v m="$MNT" 'index($2,m)==1{print $1}'); do losetup -d "$l" 2>/dev/null || true; done
umount -R "$MNT" 2>/dev/null || umount -R -l "$MNT" 2>/dev/null || true
umount /var/lib/erofs-cache2 2>/dev/null || true
if command -v zpool >/dev/null && zpool list -H -o name 2>/dev/null | grep -qx "$POOL"; then zpool destroy -f "$POOL"; fi
# containerd 가 만든 thin 장치(containerd-pool-snap-*)를 먼저, 풀을 마지막에 지운다. 다른 dm 장치(ubuntu--vg)는 건드리지 않는다
for d in $(dmsetup ls 2>/dev/null | awk -v p="$DMPOOL-" 'index($1,p)==1{print $1}'); do dmsetup remove "$d"; done
dmsetup info "$DMPOOL" >/dev/null 2>&1 && dmsetup remove "$DMPOOL"
rm -rf /var/lib/containerd/io.containerd.snapshotter.v1.devmapper   # devmapper 메타데이터(작업 디스크 쪽)
# 10-26 판정 6 의 J3: glob("$DEV"*) 이 전체 디스크를 먼저 지우면 wipefs 가 파티션 표를 다시 읽게 해 뒤의 파티션 장치가 사라질 수 있다
# (10-24 3차에서 zfs 계열 뒤 전환 10번 가운데 2번이 /dev/sdd9 없음으로 실패). 파티션 장치를 먼저, 전체 디스크를 나중에 지우고 하위 장치와
# 서명이 남지 않았는지 확인한다. 남았으면 settle 뒤 1번 더 한다.
wipe_dev() { local p; for p in "$DEV"[0-9]*; do [ -b "$p" ] && wipefs -a -q "$p"; done; wipefs -a -q "$DEV"
  partprobe "$DEV" 2>/dev/null || true; udevadm settle
  [ "$(lsblk -n -o NAME "$DEV" | wc -l | tr -d ' ')" = 1 ] && [ -z "$(blkid -p -o value -s TYPE "$DEV" 2>/dev/null)" ] && [ -z "$(blkid -p -o value -s PTTYPE "$DEV" 2>/dev/null)" ]; }
wipe_dev || { echo "snap-disk: 디스크 지우기 다시(settle 뒤)" >&2; sleep 2; udevadm settle; wipe_dev; } || { echo "snap-disk: 디스크 지우기 실패($(lsblk -n -o NAME "$DEV" | tr '\n' ' '))"; exit 1; }
mkdir -p "$MNT"
case "$COND" in
  overlayfs-xfs|native-xfs) mkfs.xfs -q -f -m reflink=1 -n ftype=1 -L snaproot "$DEV"; mount -o noatime "$DEV" "$MNT" ;;
  overlayfs-btrfs) mkfs.btrfs -q -f -L snaproot "$DEV"; mount -o noatime "$DEV" "$MNT" ;;
  zfs-arc4g) modprobe zfs; echo $((4*1024*1024*1024)) > /sys/module/zfs/parameters/zfs_arc_max
       zpool create -f -o cachefile=none -O atime=off -m none "$POOL" "$DEV"
       zfs create -o mountpoint="$MNT" "$POOL/snap" ;;
  devmapper-xfs) CAND=devmapper ;&
  *) case "$CAND" in
  overlayfs|erofs|native) mkfs.ext4 -q -F -L snaproot "$DEV"; mount -o noatime "$DEV" "$MNT" ;;
  btrfs) mkfs.btrfs -q -f -L snaproot "$DEV"; mount -o noatime "$DEV" "$MNT" ;;
  zfs) modprobe zfs; echo 0 > /sys/module/zfs/parameters/zfs_arc_max
       zpool create -f -o cachefile=none -O atime=off -m none "$POOL" "$DEV"   # cachefile=none: 재부팅 때 자동으로 가져오지 않는다
       zfs create -o mountpoint="$MNT" "$POOL/snap" ;;
  devmapper)
       # sgdisk 에는 -q 가 없다(10-20 리허설: -q 를 주면 파티션을 만들지 않고 0 으로 끝났다)
       sgdisk -Z "$DEV" >/dev/null; sgdisk -n1:0:+1G -n2:0:0 "$DEV" >/dev/null; partprobe "$DEV"; udevadm settle
       META="${DEV}1"; DATA="${DEV}2"
       [ -b "$META" ] && [ -b "$DATA" ] || { echo "snap-disk: 파티션이 안 생김"; exit 2; }
       dd if=/dev/zero of="$META" bs=4096 count=1 conv=fsync status=none
       # 데이터 블록 128 섹터(64KiB), low water mark 32768 블록: containerd 문서가 안내하는 thin-pool 스크립트 값
       dmsetup create "$DMPOOL" --table "0 $(blockdev --getsz "$DATA") thin-pool $META $DATA 128 32768 1 skip_block_zeroing" ;;
  blockfile)
       mkfs.xfs -q -f -m reflink=1 -L snaproot "$DEV"; mount -o noatime "$DEV" "$MNT"
       # 스냅샷마다 부모 블록 파일을 copy_file_range 로 복사한다. xfs reflink 위라 블록을 실제로 복사하지 않는다
       truncate -s 64G "$MNT/scratch-src.img"; mkfs.ext4 -q -F "$MNT/scratch-src.img" ;;
  *) echo "snap-disk: 후보 오류 $CAND"; exit 2 ;;
esac ;;
esac
fst=$(findmnt -n -o FSTYPE "$MNT" 2>/dev/null || true)
zinfo=""
if [ "$CAND" = zfs ]; then zinfo=" compression=$(zfs get -H -o value compression "$POOL/snap") cmax=$(awk '$1=="c_max"{print $3}' /proc/spl/kstat/zfs/arcstats)"; fi
echo "snap-disk: ok $COND dev=$DEV fs=${fst:-dm-thin-pool}$zinfo"
