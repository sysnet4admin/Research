#!/usr/bin/env bash
# 추가 디스크(두 번째 VirtIO 디스크)를 ext4 로 만들어 $1 에 마운트한다. 이미 되어 있으면 건너뛴다.
set -euo pipefail
MNT="$1"
DEV=$(lsblk -dpno NAME,TYPE | awk '$2=="disk"{print $1}' | while read d; do
  [ -z "$(lsblk -no MOUNTPOINT "$d" | tr -d '[:space:]')" ] && ! lsblk -no NAME "$d" | grep -q '[0-9]$' && echo "$d"; done | head -1)
grep -q " $MNT " /proc/mounts && { echo "이미 마운트됨: $MNT"; exit 0; }
[ -n "$DEV" ] || { echo "빈 추가 디스크를 못 찾음"; lsblk; exit 1; }
mkfs.ext4 -q -L "$(basename "$MNT")" "$DEV"
mkdir -p "$MNT"
echo "LABEL=$(basename "$MNT") $MNT ext4 defaults,noatime 0 2" >> /etc/fstab
mount "$MNT"
df -h "$MNT"
