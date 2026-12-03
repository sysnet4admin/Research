#!/usr/bin/env bash
# GCP amd64 측정 노드용 사본(2026-10-13): ../vm/node_runtime.sh 에서 바이너리 아키텍처만 arm64 -> amd64 로 바꿨다.
# 레지스트리(http) 설정, 스냅샷터 전환 도우미(/usr/local/bin/erofs-mode). 쿠버네티스는 설치하지 않는다.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
CTRD=2.4.1; RUNC=1.5.2; CRICTL=1.37.0; EROFS=v1.9.4; REG=192.168.1.154:5000
cd /tmp
apt-get update -qq
apt-get install -y -qq build-essential autoconf automake libtool pkg-config git uuid-dev \
  liblz4-dev liblzma-dev zlib1g-dev libzstd-dev sysstat jq >/dev/null

curl --retry 5 --retry-all-errors --retry-delay 5 -fsSLO "https://github.com/containerd/containerd/releases/download/v${CTRD}/containerd-${CTRD}-linux-amd64.tar.gz"
tar -C /usr/local -xzf "containerd-${CTRD}-linux-amd64.tar.gz"
curl --retry 5 --retry-all-errors --retry-delay 5 -fsSL -o /etc/systemd/system/containerd.service "https://raw.githubusercontent.com/containerd/containerd/v${CTRD}/containerd.service"
curl --retry 5 --retry-all-errors --retry-delay 5 -fsSL -o /usr/local/sbin/runc "https://github.com/opencontainers/runc/releases/download/v${RUNC}/runc.amd64"; chmod 755 /usr/local/sbin/runc
curl --retry 5 --retry-all-errors --retry-delay 5 -fsSLO "https://github.com/kubernetes-sigs/cri-tools/releases/download/v${CRICTL}/crictl-v${CRICTL}-linux-amd64.tar.gz"
tar -C /usr/local/bin -xzf "crictl-v${CRICTL}-linux-amd64.tar.gz"
printf 'runtime-endpoint: unix:///run/containerd/containerd.sock\nimage-endpoint: unix:///run/containerd/containerd.sock\ntimeout: 3600\n' > /etc/crictl.yaml

rm -rf erofs-utils && git -c http.lowSpeedLimit=1000 clone -q --depth 1 --branch "$EROFS" https://github.com/erofs/erofs-utils.git
cd erofs-utils && ./autogen.sh >/dev/null && ./configure --quiet --enable-lz4 --enable-lzma --with-zlib --with-libzstd >/dev/null
make -s -j"$(nproc)" >/dev/null && make -s install >/dev/null && cd /tmp
echo erofs > /etc/modules-load.d/erofs.conf; modprobe erofs

mkdir -p "/etc/containerd/certs.d/$REG"
cat > "/etc/containerd/certs.d/$REG/hosts.toml" <<H
server = "http://$REG"
[host."http://$REG"]
  capabilities = ["pull", "resolve"]
H

cat > /usr/local/bin/erofs-mode <<'M'
#!/usr/bin/env bash
# 사용: erofs-mode <overlayfs|erofs-native|erofs-tarindex> [immutable=false]
# containerd 설정을 다시 쓰고 재시작한다. 측정 셀마다 부른다.
set -euo pipefail
MODE="$1"; IMM="${2:-false}"
case "$MODE" in
  overlayfs) SNAP=overlayfs; TARIDX=false ;;
  erofs-native) SNAP=erofs; TARIDX=false ;;
  erofs-tarindex) SNAP=erofs; TARIDX=true ;;
  *) echo "모드 오류: $MODE"; exit 2 ;;
esac
mkdir -p /etc/containerd
cat > /etc/containerd/config.toml <<C
version = 3
[plugins."io.containerd.cri.v1.images"]
  snapshotter = "$SNAP"
  [plugins."io.containerd.cri.v1.images".registry]
    config_path = "/etc/containerd/certs.d"
[plugins."io.containerd.service.v1.diff-service"]
  default = ["erofs", "walking"]
[plugins."io.containerd.differ.v1.erofs"]
  mkfs_options = ["-T0", "--mkfs-time", "--sort=none"]
  enable_tar_index = $TARIDX
[plugins."io.containerd.snapshotter.v1.erofs"]
  set_immutable = $IMM
C
systemctl restart containerd
for i in \$(seq 1 30); do ctr version >/dev/null 2>&1 && break; sleep 1; done
echo "mode=$MODE snapshotter=$SNAP tar_index=$TARIDX immutable=$IMM"
M
sed -i 's/\\\$(seq/$(seq/' /usr/local/bin/erofs-mode
chmod 755 /usr/local/bin/erofs-mode
systemctl daemon-reload; systemctl enable containerd >/dev/null 2>&1
/usr/local/bin/erofs-mode overlayfs
echo "containerd $(containerd --version | awk '{print $3}'), runc $(runc --version | head -1 | awk '{print $3}'), crictl $(crictl --version | awk '{print $3}'), $(mkfs.erofs --version 2>&1 | head -1)"
ctr plugins ls | grep -E "erofs" || true
