#!/usr/bin/env bash
# GCP amd64 사본(2026-10-13): 이미지 주소를 공개 레지스트리로, 플랫폼 amd64. 나머지는 cache-build.sh 와 같다.
# 측정 노드에서 실행(2026-10-12, 캐시 축). 사전 변환 캐시를 만들고 비용을 잰다. 사용: cache-build <image> <cache_dir>
# 별도 네임스페이스(cachebuild)에 내용을 받고(fetch_s) build-erofs-cache 로 변환한다(build_s). 변환 동안 ctr 와 자식(mkfs.erofs)의
# CPU 는 /usr/bin/time, containerd 의 CPU 는 cgroup 으로 잰다. 끝나면 cachebuild 의 내용을 지운다. 결과는 JSON 한 줄.
set -uo pipefail
IMG="$1"; OUTD="$2"; case "$IMG" in nginx:alpine) REF=docker.io/library/nginx:alpine ;; cuda:13.3.1-cudnn-devel) REF=docker.io/nvidia/cuda:13.3.1-cudnn-devel-ubuntu24.04 ;;
  vllm-openai:v0.29.0-cu129) REF=docker.io/vllm/vllm-openai:v0.29.0-cu129 ;; nemo:26.08) REF=nvcr.io/nvidia/nemo:26.08 ;; *) echo '{"error":"image"}'; exit 1 ;; esac
NS=cachebuild
now() { date +%s.%N; }
cg_cpu() { awk '/usage_usec/{print $2}' /sys/fs/cgroup/system.slice/containerd.service/cpu.stat; }
mkdir -p "$OUTD"; sync; echo 3 > /proc/sys/vm/drop_caches
t0=$(now); ctr -n $NS content fetch --hosts-dir /etc/containerd/certs.d --platform linux/amd64 "$REF" >/dev/null 2>/tmp/cb-fetch.err; frc=$?; t1=$(now)
sync; echo 3 > /proc/sys/vm/drop_caches; b0=$(du -sb "$OUTD" | cut -f1)
c0=$(cg_cpu); t2=$(now)
/usr/bin/time -f "%U %S %M" -o /tmp/cb-time ctr -n $NS images build-erofs-cache --platform linux/amd64 --mkfs-options "-T0 --mkfs-time --sort=none" "$REF" "$OUTD" >/dev/null 2>/tmp/cb-build.err; brc=$?
sync; t3=$(now); c1=$(cg_cpu); b1=$(du -sb "$OUTD" | cut -f1)
read -r u s m < /tmp/cb-time
ctr -n $NS images ls -q | xargs -r ctr -n $NS images rm >/dev/null 2>&1
ctr -n $NS content ls -q | xargs -r ctr -n $NS content rm >/dev/null 2>&1
echo "{\"image\":\"$IMG\",\"fetch_s\":$(python3 -c "print(round($t1-$t0,3))"),\"fetch_rc\":$frc,\"build_s\":$(python3 -c "print(round($t3-$t2,3))"),\"build_rc\":$brc,\"ctr_user_s\":$u,\"ctr_sys_s\":$s,\"ctr_maxrss_kb\":$m,\"containerd_cpu_s\":$(python3 -c "print(round(($c1-$c0)/1e6,3))"),\"cache_bytes_added\":$((b1-b0)),\"blobs\":$(find "$OUTD" -name '*.erofs' | wc -l),\"build_err\":\"$(tail -c 200 /tmp/cb-build.err | tr '\"\n' "' ")\"}"
