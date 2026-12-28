#!/usr/bin/env bash
# erofs-k8s 워커에서 실행하는 도우미(2026-10-13, B 측정). 사용:
#   k8s-node mode <overlayfs|erofs-native> <on|off>   containerd 설정 바꾸고 재시작(erofs-mode-k)
#   k8s-node clean <ref...>                           그 이미지들만 지우고(CRI 동기 삭제) 페이지 캐시를 비운다. pause, calico 는 건드리지 않는다
#   k8s-node stat                                     한 줄 JSON: 메모리, 작업 디스크 사용량과 inode, eth1 수신, erofs 마운트 수
#   k8s-node gcconf <high> <low>                      kubelet 이미지 GC 기준을 바꾸고 kubelet 재시작
set -uo pipefail
case "$1" in
  mode) erofs-mode-k "$2" "$3" 1 ;;
  clean) shift; for r in "$@"; do crictl rmi "$r" >/dev/null 2>&1; ctr -n k8s.io images rm "$r" >/dev/null 2>&1; done
         sync; echo 3 > /proc/sys/vm/drop_caches; sleep 1 ;;
  stat) m() { awk -v k="$1:" '$1==k{print $2}' /proc/meminfo; }
        read -r used iused <<< "$(df --output=used,iused /var/lib/containerd | tail -1)"
        echo "{\"t\":$(date +%s.%N),\"memavail_kb\":$(m MemAvailable),\"cached_kb\":$(m Cached),\"shmem_kb\":$(m Shmem),\"anon_kb\":$(m AnonPages),\"disk_used_kb\":$used,\"inodes_used\":$iused,\"rx\":$(cat /sys/class/net/eth1/statistics/rx_bytes),\"erofs_mounts\":$(grep -c ' erofs ' /proc/mounts),\"overlay_mounts\":$(grep -c ' overlay ' /proc/mounts)}" ;;
  gcconf) f=/var/lib/kubelet/config.yaml
          sed -i '/^imageGCHighThresholdPercent:/d; /^imageGCLowThresholdPercent:/d; /^imageMinimumGCAge:/d' $f
          printf 'imageGCHighThresholdPercent: %s\nimageGCLowThresholdPercent: %s\nimageMinimumGCAge: 30s\n' "$2" "$3" >> $f
          systemctl restart kubelet ;;
  *) echo "사용법 오류"; exit 2 ;;
esac
