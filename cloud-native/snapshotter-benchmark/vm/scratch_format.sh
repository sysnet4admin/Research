#!/usr/bin/env bash
# 측정 노드의 작업 디스크를 /var/lib/containerd 에 마운트한다. 디스크가 비어 있으면 ext4 로 만든다.
# 2026-10-06: 러너가 회차마다 호스트에서 작업 디스크(VDI)를 새로 만들므로 부팅할 때마다 빈 디스크일 수 있다.
# containerd 보다 먼저 도는 systemd 유닛(erofs-scratch.service)이 부른다. 처음 설치는 인자 install.
set -euo pipefail
MNT=/var/lib/containerd

if [ "${1:-}" = "install" ]; then
  install -m 0755 "$0" /usr/local/sbin/erofs-scratch
  cat > /etc/systemd/system/erofs-scratch.service <<'UNIT'
[Unit]
Description=erofs-benchmark scratch disk (format if blank, mount on /var/lib/containerd)
After=local-fs.target
Before=containerd.service
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/erofs-scratch
[Install]
WantedBy=multi-user.target
UNIT
  mkdir -p /etc/systemd/system/containerd.service.d
  printf '[Unit]\nRequires=erofs-scratch.service\nAfter=erofs-scratch.service\n' > /etc/systemd/system/containerd.service.d/scratch.conf
  # 빈 디스크로 부팅해도 maintenance 로 떨어지지 않게 nofail
  sed -i -E "s#^(LABEL=containerd[[:space:]]+$MNT[[:space:]]+ext4[[:space:]]+)defaults,noatime#\1defaults,noatime,nofail,x-systemd.device-timeout=10s#" /etc/fstab
  grep -q "LABEL=containerd" /etc/fstab || echo "LABEL=containerd $MNT ext4 defaults,noatime,nofail,x-systemd.device-timeout=10s 0 2" >> /etc/fstab
  systemctl daemon-reload
  systemctl enable erofs-scratch.service
  exit 0
fi

mountpoint -q "$MNT" && { echo "이미 마운트됨: $MNT"; exit 0; }
# 루트가 아닌 디스크 중 파티션 없고 300GB 이상인 것(작업 디스크 400GB)
# 2026-10-12: 캐시 디스크(100GB, LABEL=erofs-cache)를 붙이면서 크기로 가린다. 둘 다 빈 디스크일 때도 맞게 고르려고.
# 2026-10-13: 기준 크기를 /etc/erofs-scratch.conf 의 MIN_GB 로 바꿀 수 있다(쿠버네티스 워커는 150GB 디스크라 120). 기본 300.
MIN_GB=300; [ -f /etc/erofs-scratch.conf ] && . /etc/erofs-scratch.conf
DEV=$(lsblk -dpbno NAME,TYPE,SIZE | awk -v m="$MIN_GB" '$2=="disk" && $3>=m*1024^3 {print $1}' | while read -r d; do
  lsblk -no NAME "$d" | grep -q '[0-9]$' || echo "$d"; done | head -1)
[ -n "$DEV" ] || { echo "작업 디스크를 못 찾음"; lsblk; exit 1; }
if ! blkid "$DEV" >/dev/null 2>&1; then
  echo "빈 디스크 $DEV 를 ext4(label containerd)로 만든다"
  mkfs.ext4 -q -L containerd ${MKFS_OPTS:-} "$DEV"   # 2026-10-13: /etc/erofs-scratch.conf 의 MKFS_OPTS(C 축은 "-O verity")
fi
mkdir -p "$MNT"
mount -o noatime "$DEV" "$MNT"
df -h "$MNT"
