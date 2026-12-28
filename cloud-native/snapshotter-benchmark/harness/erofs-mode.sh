#!/usr/bin/env bash
# 측정 노드에서 실행. 사용: erofs-mode <overlayfs|erofs-native|erofs-tarindex> [immutable=false] [unpacks=1]
# containerd 설정을 다시 쓰고 재시작한다. 셀마다 부른다.
set -euo pipefail
MODE="$1"; IMM="${2:-false}"; UNP="${3:-1}"
case "$MODE" in
  overlayfs) SNAP=overlayfs; TARIDX=false ;;
  erofs-native) SNAP=erofs; TARIDX=false ;;
  erofs-tarindex) SNAP=erofs; TARIDX=true ;;
  *) echo "모드 오류: $MODE"; exit 2 ;;
esac
cat > /etc/containerd/config.toml <<C
version = 3
[plugins."io.containerd.cri.v1.images"]
  snapshotter = "$SNAP"
  [plugins."io.containerd.cri.v1.images".registry]
    config_path = "/etc/containerd/certs.d"
[plugins."io.containerd.transfer.v1.local"]
  max_concurrent_unpacks = $UNP
[plugins."io.containerd.service.v1.diff-service"]
  default = ["erofs", "walking"]
[plugins."io.containerd.differ.v1.erofs"]
  mkfs_options = ["-T0", "--mkfs-time", "--sort=none"]
  enable_tar_index = $TARIDX
[plugins."io.containerd.snapshotter.v1.erofs"]
  set_immutable = $IMM
C
systemctl restart containerd
for i in $(seq 1 30); do ctr version >/dev/null 2>&1 && break; sleep 1; done
echo "mode=$MODE snapshotter=$SNAP tar_index=$TARIDX immutable=$IMM unpacks=$UNP"
