#!/usr/bin/env bash
# 2단계 스냅샷터 비교(2026-10-20). 측정 노드에서 root 로 실행. 사용: snap-disk <overlayfs|erofs|native|btrfs|zfs|devmapper|blockfile>
# 포트 3 디스크(w1-erofs-cache2.vdi, 120GB)를 후보에 맞게 지우고 다시 만든다. 스냅샷터 루트는 /var/lib/snaproot 이다.
# 이 디스크만 건드린다. by-path 로 포트 3 을 찾고 크기(120GB)와 마운트 위치를 확인한 뒤에 지운다.
# devmapper 는 containerd 문서처럼 dmsetup 으로 thin-pool(containerd-pool)을 직접 만든다(메타데이터 1GB 파티션, 나머지는 데이터).
# 러너는 작업 디스크를 다시 만든 직후(VM 재부팅 직후)에 부른다. 재부팅 없이 다시 불러도 되도록 이전 후보의 흔적을 지운다.
set -euo pipefail
CAND="$1"
DEV=$(readlink -f /dev/disk/by-path/pci-0000:00:03.0-scsi-0:0:3:0)
MNT=/var/lib/snaproot; POOL=ctrdz; DMPOOL=containerd-pool
size=$(blockdev --getsize64 "$DEV")
[ "$size" -eq $((120*1024*1024*1024)) ] || { echo "snap-disk: $DEV 크기 $size 가 120GB 가 아님"; exit 2; }
if findmnt -rn -o SOURCE,TARGET | awk -v d="$DEV" 'index($1,d)==1 && ($2=="/" || $2 ~ /^\/boot/ || $2=="/var/lib/containerd")' | grep -q .; then
  echo "snap-disk: $DEV 가 시스템 경로에 마운트돼 있음"; exit 2
fi

systemctl stop containerd
umount -R "$MNT" 2>/dev/null || true
umount /var/lib/erofs-cache2 2>/dev/null || true
if command -v zpool >/dev/null && zpool list -H -o name 2>/dev/null | grep -qx "$POOL"; then zpool destroy -f "$POOL"; fi
# containerd 가 만든 thin 장치(containerd-pool-snap-*)를 먼저, 풀을 마지막에 지운다. 다른 dm 장치(ubuntu--vg)는 건드리지 않는다
for d in $(dmsetup ls 2>/dev/null | awk -v p="$DMPOOL-" 'index($1,p)==1{print $1}'); do dmsetup remove "$d"; done
dmsetup info "$DMPOOL" >/dev/null 2>&1 && dmsetup remove "$DMPOOL"
rm -rf /var/lib/containerd/io.containerd.snapshotter.v1.devmapper   # devmapper 메타데이터(작업 디스크 쪽)
wipefs -a -q "$DEV"*
partprobe "$DEV" 2>/dev/null || true; udevadm settle
mkdir -p "$MNT"
case "$CAND" in
  overlayfs|erofs|native) mkfs.ext4 -q -F -L snaproot "$DEV"; mount -o noatime "$DEV" "$MNT" ;;
  btrfs) mkfs.btrfs -q -f -L snaproot "$DEV"; mount -o noatime "$DEV" "$MNT" ;;
  zfs) modprobe zfs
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
esac
fst=$(findmnt -n -o FSTYPE "$MNT" 2>/dev/null || true)
echo "snap-disk: ok $CAND dev=$DEV fs=${fst:-dm-thin-pool}"
