#!/usr/bin/env bash
# snap3-mode.sh 의 사본(2026-12-04, 무인 창 run_wide). 바뀐 것: 조건 이름에 -gomain 이 들어 있으면(erofs-gomain-zst 등) main 바이너리와 Go 변환기(mkfs_options 없음)를 쓴다.
#   -zst, -flatzst, -p4 같은 뒤붙이는 이미지와 언팩 수에만 쓰이고 여기서는 스냅샷터(첫 토막)와 -gomain 만 본다.
# snap2-mode.sh 의 사본(2026-12-02, containerd main 의 erofs Go 변환기 측정). 사용: snap3-mode <조건> [unpacks=1]
# 바뀐 것: 조건 이름으로 containerd 바이너리와 erofs differ 설정을 고른다. 나머지는 snap2-mode 와 같다.
#   erofs         공식 2.4.1(/usr/local/bin/containerd.official), mkfs_options 그대로(mkfs.erofs 1.9.4)
#   erofs-main    main 빌드(/usr/local/bin/containerd.main), mkfs_options 그대로. main 은 mkfs_options 가 있으면 mkfs.erofs 를 쓴다(use_mkfs 와 같음)
#   erofs-gomain  main 빌드, mkfs_options 를 뺀다. main 의 기본값인 내장 Go 변환기로 레이어를 만든다
#   바이너리가 다르면 containerd 를 멈추고 바꾼 뒤 재시작한다. 재시작 뒤 버전이 조건과 다르면 실패로 끝난다.
# snap-mode.sh 의 사본(2026-10-21, 2차 필터). 사용: snap2-mode <조건> [unpacks=1]
# 바뀐 것: 조건 이름(overlayfs-xfs 등)에서 스냅샷터를 뽑는다. devmapper-xfs 는 devmapper 설정에 fs_type = "xfs" 를 더한다.
#   환경 변수 STATS_PERIOD 가 있으면 CRI 의 stats_collect_period 를 그 값(초)으로 둔다(btrfs 진단용, 기본값은 건드리지 않는다).
# 원래 설명(2026-10-20): erofs-mode-c.sh 의 사본. 사용: snap-mode <후보> [unpacks=1]
# 바뀐 것: CRI 스냅샷터를 후보로 두고 그 스냅샷터의 루트를 포트 3 디스크(/var/lib/snaproot, snap-disk 가 만든다)에 둔다.
# erofs 는 1단계 기본 구성(네이티브, 압축 없음, 캐시 없음, 무결성 없음, immutable 끔)과 같다. 다른 후보는 필수 값만 넣는다.
# overlayfs, erofs 밖의 후보는 전송 설정(unpack_config)에 그 스냅샷터를 넣는다. 2.4.1 의 기본 unpack_config 는 overlayfs 와
# erofs(선택) 둘뿐이라 넣지 않으면 CRI pull 이 "no unpack platforms defined" 로 실패한다(10-20 확인). overlayfs, erofs 는 1단계와 같게
# 기본값을 그대로 둔다(unpack_config 를 적으면 기본값 전체가 대체된다).
# 재시작 뒤 그 스냅샷터 플러그인 상태가 ok 가 아니면 실패로 끝난다(설정이 안 먹은 채 기본 스냅샷터로 도는 것을 막는다).
set -euo pipefail
COND="$1"; CAND="${COND%%-*}"; UNP="${2:-1}"; MNT=/var/lib/snaproot
OFF=/usr/local/bin/containerd.official; MAINB=/usr/local/bin/containerd.main
case "$COND" in erofs-main|*-gomain*) WANT=$MAINB; VPAT=main ;; *) WANT=$OFF; VPAT=v2.4.1 ;; esac
[ -f "$OFF" ] && [ -f "$WANT" ] || { echo "snap3-mode: 바이너리 없음($WANT)"; exit 2; }
if ! cmp -s "$WANT" /usr/local/bin/containerd; then systemctl stop containerd; install -m 755 "$WANT" /usr/local/bin/containerd; fi
MKFS='  mkfs_options = ["-T0", "--mkfs-time", "--sort=none"]'; case "$COND" in *-gomain*) MKFS="" ;; esac
case "$CAND" in
  overlayfs|native) EXTRA="[plugins.\"io.containerd.snapshotter.v1.$CAND\"]
  root_path = \"$MNT/$CAND\"" ;;
  erofs) EXTRA="[plugins.\"io.containerd.snapshotter.v1.erofs\"]
  root_path = \"$MNT/erofs\"
  set_immutable = false
  layer_content_caches = []
  enable_fsverity = false
  dmverity_mode = \"off\"" ;;
  btrfs|zfs) EXTRA="[plugins.\"io.containerd.snapshotter.v1.$CAND\"]
  root_path = \"$MNT\"" ;;
  devmapper) EXTRA='[plugins."io.containerd.snapshotter.v1.devmapper"]
  root_path = "/var/lib/containerd/io.containerd.snapshotter.v1.devmapper"
  pool_name = "containerd-pool"
  base_image_size = "64GB"'
  if [ "$COND" = devmapper-xfs ]; then EXTRA="$EXTRA
  fs_type = \"xfs\""; fi ;;
  blockfile) EXTRA="[plugins.\"io.containerd.snapshotter.v1.blockfile\"]
  root_path = \"$MNT/blockfile\"
  scratch_file = \"$MNT/scratch-src.img\"
  fs_type = \"ext4\"" ;;
  *) echo "모드 오류: $CAND"; exit 2 ;;
esac
SPER=""
if [ -n "${STATS_PERIOD:-}" ]; then SPER="  stats_collect_period = $STATS_PERIOD
"; fi
UNPK=""
case "$CAND" in overlayfs|erofs) ;; *) UNPK="  [[plugins.\"io.containerd.transfer.v1.local\".unpack_config]]
    platform = \"linux/arm64\"
    snapshotter = \"$CAND\"
    differ = \"walking\"" ;; esac
cat > /etc/containerd/config.toml <<C
version = 3
[metrics]
  address = "127.0.0.1:1338"
[plugins."io.containerd.cri.v1.images"]
  snapshotter = "$CAND"
$SPER  [plugins."io.containerd.cri.v1.images".registry]
    config_path = "/etc/containerd/certs.d"
[plugins."io.containerd.transfer.v1.local"]
  max_concurrent_unpacks = $UNP
$UNPK
[plugins."io.containerd.service.v1.diff-service"]
  default = ["erofs", "walking"]
[plugins."io.containerd.differ.v1.erofs"]
$MKFS
  enable_tar_index = false
  enable_dmverity = false
$EXTRA
C
systemctl restart containerd
for i in $(seq 1 30); do ctr version >/dev/null 2>&1 && break; sleep 1; done
st=$(ctr plugins ls | awk -v c="$CAND" '$1=="io.containerd.snapshotter.v1" && $2==c {print $4}')
[ "$st" = ok ] || { echo "snap-mode: $CAND 플러그인 상태 ${st:-없음}"; ctr plugins ls -d id=="$CAND" 2>/dev/null | grep -i error; exit 1; }
VER=$(containerd --version | awk '{print $3}')
case "$VER" in *"$VPAT"*) ;; *) echo "snap3-mode: 버전 $VER 이 조건 $COND 과 다름"; exit 1 ;; esac
echo "mode=$COND snapshotter=$CAND unpacks=$UNP containerd=$VER mkfs_options=$([ -n "$MKFS" ] && echo set || echo none) stats_period=${STATS_PERIOD:-default}" | tee /var/tmp/snap4-mode.txt
