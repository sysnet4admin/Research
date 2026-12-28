#!/usr/bin/env bash
# GCP amd64 측정 노드 디스크(2026-10-13). device-name 으로 붙인 두 디스크를 포맷하고 마운트한다.
#   scratch(300GB) -> /var/lib/containerd (ext4, label containerd)   cache(100GB) -> /var/lib/erofs-cache (ext4, label erofs-cache)
set -euo pipefail
for pair in "scratch:/var/lib/containerd:containerd" "cache:/var/lib/erofs-cache:erofs-cache"; do
  IFS=: read -r dn mnt lb <<< "$pair"; dev=/dev/disk/by-id/google-$dn
  blkid "$dev" >/dev/null 2>&1 || mkfs.ext4 -q -L "$lb" "$dev"
  mkdir -p "$mnt"; grep -q "LABEL=$lb " /etc/fstab || echo "LABEL=$lb $mnt ext4 defaults,noatime,nofail 0 2" >> /etc/fstab
  mountpoint -q "$mnt" || mount "$mnt"
done
df -h /var/lib/containerd /var/lib/erofs-cache | tail -2
