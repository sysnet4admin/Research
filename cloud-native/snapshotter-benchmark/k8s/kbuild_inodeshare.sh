#!/usr/bin/env bash
# 페이지 캐시 공유 실험용 커널 빌드(2026-10-14, w1-erofs-k8s 안에서 root 로 실행). 측정 전용 구성이며 배포판 커널이 아니다.
# 메인라인 linux-7.0 + 지금 돌고 있는 Ubuntu 7.0.0-38-generic 설정 + CONFIG_EROFS_FS_PAGE_CACHE_SHARE=y.
# 빌드 시간을 줄이려고 지금 올라와 있는 모듈만 넣는다(localmodconfig). 결과 deb 를 설치하고 grub 기본값으로 둔다(재부팅은 하지 않는다).
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
LOG=/var/lib/containerd/kbuild.log; exec > >(tee -a $LOG) 2>&1
echo "[$(date '+%H:%M:%S')] 시작"
apt-get update -qq; apt-get install -y -qq build-essential flex bison libssl-dev libelf-dev bc dwarves cpio rsync kmod zstd debhelper libdw-dev >/dev/null
for m in erofs overlay br_netfilter dm_verity loop ip_tunnel ipip vxlan nf_conntrack xt_set ip_set veth; do modprobe $m 2>/dev/null || true; done
W=/var/lib/containerd/kbuild; rm -rf $W; mkdir -p $W; cd $W
curl -fsSLO https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-7.0.tar.xz; tar xf linux-7.0.tar.xz; cd linux-7.0
cp /boot/config-$(uname -r) .config
set +o pipefail; yes '' | make localmodconfig >/dev/null; set -o pipefail   # yes 가 SIGPIPE 로 끝나는 것을 실패로 보지 않게
scripts/config --enable EROFS_FS --enable EROFS_FS_XATTR --enable EROFS_FS_PAGE_CACHE_SHARE --enable EROFS_FS_BACKED_BY_FILE \
  --disable SYSTEM_TRUSTED_KEYS --disable SYSTEM_REVOCATION_KEYS --set-str SYSTEM_TRUSTED_KEYS "" --set-str SYSTEM_REVOCATION_KEYS "" \
  --disable DEBUG_INFO --disable DEBUG_INFO_BTF --enable DEBUG_INFO_NONE --set-str LOCALVERSION "-erofsshare"
make olddefconfig >/dev/null
grep -E "EROFS_FS_PAGE_CACHE_SHARE|EROFS_FS=|EROFS_FS_ONDEMAND" .config
echo "[$(date '+%H:%M:%S')] 빌드"
make -j"$(nproc)" bindeb-pkg >/dev/null 2>$W/make.err || { tail -30 $W/make.err; exit 1; }
cd $W; ls *.deb
dpkg -i linux-image-7.0.0-erofsshare_*.deb >/dev/null
V=$(ls /boot/vmlinuz-*erofsshare* | sed 's#/boot/vmlinuz-##')
sed -i "s/^GRUB_DEFAULT=.*/GRUB_DEFAULT=\"Advanced options for Ubuntu>Ubuntu, with Linux $V\"/" /etc/default/grub; update-grub >/dev/null 2>&1
echo "[$(date '+%H:%M:%S')] 끝 $V"; touch /var/lib/containerd/kbuild.DONE
