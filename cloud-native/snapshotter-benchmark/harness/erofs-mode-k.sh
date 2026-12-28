#!/usr/bin/env bash
# erofs-mode-c.sh 의 사본(2026-10-13, 쿠버네티스 워커). 바뀐 것: runc SystemdCgroup=true(kubelet 이 systemd cgroup).
# 원래 머리말: erofs-mode.sh 의 사본(2026-10-12, 캐시 축). 사용: erofs-mode-c <overlayfs|erofs-native> <cache on|off> [unpacks=1]
# 바뀐 것: (1) cache on 이면 erofs 스냅샷터에 캐시 디렉터리 /var/lib/erofs-cache (2) 모든 모드에서 지표 주소 127.0.0.1:1338
# set_immutable 은 캐시와 함께 쓸 수 없어 false 고정. tar 인덱스 모드는 이 축에서 쓰지 않는다.
# 원래 머리말: 측정 노드에서 실행. 사용: erofs-mode <overlayfs|erofs-native|erofs-tarindex> [immutable=false] [unpacks=1]
# containerd 설정을 다시 쓰고 재시작한다. 셀마다 부른다.
set -euo pipefail
MODE="$1"; CACHE="$2"; IMM=false; UNP="${3:-1}"
case "$CACHE" in on) CDIRS='["/var/lib/erofs-cache"]' ;; off) CDIRS='[]' ;; *) echo "캐시 인자 오류: $CACHE"; exit 2 ;; esac
case "$MODE" in
  overlayfs) SNAP=overlayfs; TARIDX=false ;;
  erofs-native) SNAP=erofs; TARIDX=false ;;
  erofs-tarindex) SNAP=erofs; TARIDX=true ;;
  *) echo "모드 오류: $MODE"; exit 2 ;;
esac
cat > /etc/containerd/config.toml <<C
version = 3
[metrics]
  address = "127.0.0.1:1338"
[plugins."io.containerd.cri.v1.runtime".containerd.runtimes.runc.options]
  SystemdCgroup = true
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
  layer_content_caches = $CDIRS
C
systemctl restart containerd
for i in $(seq 1 30); do ctr version >/dev/null 2>&1 && break; sleep 1; done
echo "mode=$MODE snapshotter=$SNAP cache=$CACHE unpacks=$UNP"
