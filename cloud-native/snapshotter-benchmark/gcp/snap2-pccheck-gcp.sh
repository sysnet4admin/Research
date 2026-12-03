#!/usr/bin/env bash
# snap2-pccheck.sh 의 GCP amd64 사본(2026-10-23, HPSF 요청 2). 사용: snap2-pccheck-gcp <조건> <image>
# 바뀐 것: (1) 모드는 snap2-mode-gcp. (2) 이미지는 실험실 레지스트리 대신 공개 레지스트리 태그로 받는다. CUDA 는 M4 레지스트리 사본
#   (arm64 매니페스트 sha256:454c5aba...)과 같은 Docker Hub 인덱스(10-23 기준 sha256:4d1953db...)의 amd64 매니페스트(sha256:231c9259...)이고
#   실제로 받은 다이제스트는 진행 스크립트가 남긴다. (3) 디스크 읽기는 device-name cache2.
#   측정 방법(컨테이너 A, B 차례 읽기, A 는 B 가 읽는 동안 실행 중, Cached 증가, 장치 읽기, idle 대조, pgsteal, pswpout)은 원본 그대로다.
# snap-pccheck.sh 의 사본(2026-10-21, 2차 필터 G2). 사용: snap2-pccheck <조건> <image>
# 바뀐 것(측정은 그대로, 더한 것만): 조건 이름에서 스냅샷터를 뽑고 모드는 snap2-mode. 첫 컨테이너를 만든 뒤 읽기 전에 10초 기다려
#   읽지 않는 동안의 Cached 변화(idle_kb, 대조)를 남긴다. /proc/vmstat 의 pgsteal 과 pswpout 증가(회수와 스왑, 있으면 오염)를 남긴다.
#   zfs 는 ARC 의 data_size 와 metadata_size 도 남긴다. 러너가 같은 조건에서 3번 부른다(회차 사이에 컨테이너를 지우고 캐시를 비운다).
#   10-21 v3(검토 반영): 읽기마다 스냅샷터 디스크에서 실제로 읽은 바이트(dev_read_a, dev_read_b)와, 컨테이너 2개가 실행 중일 때 loop 장치
#   수와 direct I/O 가 켜진 수를 남긴다. 컨테이너 A 는 B 가 읽는 동안 실행 중이다(1단계 파드 8개 동시와 같은 조건).
#   10-21 리허설 2a 뒤(G4): zfs 는 drop_caches 만으로 ARC 가 비지 않아 2, 3회째 읽기가 콜드가 아니었다. ZFS_COLD=1(기본)이면 zfs 에서
#   컨테이너를 만들기 전에 containerd 를 멈추고 pool 을 export/import 한다(ARC 데이터 485MB -> 134KB 로 확인).
# 원래 설명(2026-10-20): 2단계 스냅샷터 비교의 페이지 캐시 간이 확인. 사용: snap-pccheck <후보> <image>
# 같은 이미지로 컨테이너 2개(pcA, pcB)를 차례로 띄우고 같은 디렉터리를 전부 읽힌다. 읽기마다 노드 Cached 가 얼마나 느는지 본다.
# 1단계 dupcheck(k8s-1013)의 쿠버네티스 없는 간이판이다. 둘째 컨테이너가 캐시를 더 늘리면 컨테이너끼리 캐시를 공유하지 않는 것이다.
# 읽는 곳: CUDA 이미지면 CUDA 라이브러리(targets), 없으면 /usr/lib(리허설용 nginx). zfs 는 캐시가 ARC 라 ARC 크기도 같이 남긴다.
# 2026-10-20 리허설 뒤 추가: native 는 컨테이너를 만들 때 부모를 복사하고 btrfs 도 둘째 컨테이너를 만들 때 캐시가 늘어서, 읽기 전후만 보면
#   이 증가가 빠진다. 컨테이너 생성과 읽기를 합친 증가(first_total_kb, second_total_kb)도 남긴다. 첫 컨테이너 값에는 shim 같은 실행 파일이
#   처음 캐시에 올라오는 몫이 섞이므로 비교는 second_total_kb 로 한다.
# 이미지가 없으면 먼저 받는다(시간은 재지 않는다). 끝나면 컨테이너만 지우고 이미지는 남긴다.
set -uo pipefail
COND="$1"; CAND="${COND%%-*}"; IMG="$2"; case "$IMG" in
  cuda:13.3.1-cudnn-devel) REF=docker.io/nvidia/cuda:13.3.1-cudnn-devel-ubuntu24.04 ;;
  nginx:alpine) REF=docker.io/library/nginx:alpine ;;
  *) echo "{\"error\":\"image\"}"; exit 1 ;;
esac; NS=k8s.io
snap2-mode-gcp "$COND" >/tmp/snapmode.out 2>&1 || { echo "{\"error\":\"mode\"}"; exit 1; }
crictl pull "$REF" >/dev/null 2>/tmp/pc-pull.err || { echo "{\"error\":\"pull\",\"detail\":\"$(tail -c 200 /tmp/pc-pull.err | tr '\n"' ' ')\"}"; exit 1; }
cached() { awk '/^Cached:/{print $2}' /proc/meminfo; }
arc() { if [ -r /proc/spl/kstat/zfs/arcstats ]; then awk '$1=="size"{print int($3/1024)}' /proc/spl/kstat/zfs/arcstats; else echo 0; fi; }
arcd() { if [ -r /proc/spl/kstat/zfs/arcstats ]; then awk '$1=="data_size"{d=int($3/1024)} $1=="metadata_size"{m=int($3/1024)} END{print d+0","m+0}' /proc/spl/kstat/zfs/arcstats; else echo "0,0"; fi; }
SDEV=$(basename "$(readlink -f /dev/disk/by-id/google-cache2)")
devrd() { awk -v d="$SDEV" '$3==d{print $6*512}' /proc/diskstats; }
zcold() { [ "$CAND" = zfs ] && [ "${ZFS_COLD:-1}" = 1 ] || return 0
  systemctl stop containerd; zpool export ctrdz && zpool import -o cachefile=none -d /dev ctrdz
  systemctl start containerd; for i in $(seq 1 30); do ctr version >/dev/null 2>&1 && break; sleep 1; done; }
vmst() { awk '$1 ~ /^pgsteal_/ {s+=$2} $1=="pswpout"{w=$2} END{print s+0, w+0}' /proc/vmstat; }
clean() { for c in pcA pcB; do ctr -n $NS tasks kill -s KILL $c >/dev/null 2>&1; sleep 1; ctr -n $NS tasks rm -f $c >/dev/null 2>&1; ctr -n $NS containers rm $c >/dev/null 2>&1; done; }
# 2026-10-20 사전 점검: CUDA 라이브러리 전체를 읽으면 erofs, blockfile 처럼 읽은 양의 2~2.5배를 캐시에 올리는 후보는 컨테이너 2개에서
#   노드 메모리(16GB)를 넘어 캐시가 밀려나고 둘째 증가가 작게 나온다. 경로 순으로 정렬한 .so 파일을 1GiB 까지만 읽는다(1단계 dupcheck 의
#   import torch 1.2GB 와 비슷한 양). nginx(리허설)는 /usr/lib 전체.
RD='C=$(readlink -f /usr/local/cuda 2>/dev/null); if [ -d "$C/targets" ]; then find "$C/targets" -type f -name "*.so*" -printf "%s %p\n" | sort -k2 | awk "{s+=\$1; print \$2; if (s>=1073741824) exit}" | xargs cat | wc -c; else find /usr/lib -type f -print0 | xargs -0 cat | wc -c; fi'
clean
sync; echo 3 > /proc/sys/vm/drop_caches; sleep 2
zcold
c0=$(cached); a0=$(arc); d0=$(arcd); read v0s v0w < <(vmst)
ctr -n $NS run -d --snapshotter "$CAND" "$REF" pcA sleep 3600 >/dev/null 2>/tmp/pc.err; sleep 2; cs0=$(cached); sleep 10; ci0=$(cached)
r0=$(devrd); ta0=$(date +%s.%N); bA=$(ctr -n $NS tasks exec --exec-id rA pcA sh -c "$RD" </dev/null 2>>/tmp/pc.err | tail -1); ta1=$(date +%s.%N); r1=$(devrd)
sync; sleep 1; c1=$(cached); a1=$(arc)
ctr -n $NS run -d --snapshotter "$CAND" "$REF" pcB sleep 3600 >/dev/null 2>>/tmp/pc.err; sleep 2; cs1=$(cached)
nloop=$(losetup -a 2>/dev/null | wc -l); ndio=$(losetup -l -n -O DIO 2>/dev/null | grep -c 1 || true)
r2=$(devrd); tb0=$(date +%s.%N); bB=$(ctr -n $NS tasks exec --exec-id rB pcB sh -c "$RD" </dev/null 2>>/tmp/pc.err | tail -1); tb1=$(date +%s.%N); r3=$(devrd)
sync; sleep 1; c2=$(cached); a2=$(arc); d2=$(arcd); read v2s v2w < <(vmst)
clean
python3 - <<P
import json
print(json.dumps({"cond":"$COND","snapshotter":"$CAND","image":"$IMG","idle_kb":$ci0-$cs0,"read_s_a":round($ta1-$ta0,3),"read_s_b":round($tb1-$tb0,3),"dev_read_a":$r1-$r0,"dev_read_b":$r3-$r2,"loops_running":$nloop,"loops_dio_on":$ndio,"pgsteal_delta":$v2s-$v0s,"pswpout_delta":$v2w-$v0w,"arc_data_meta_kb":["$d0","$d2"],"read_bytes_a":int("${bA:-0}" or 0),"read_bytes_b":int("${bB:-0}" or 0),
 "cached_kb":[$c0,$cs0,$c1,$cs1,$c2],"arc_kb":[$a0,$a1,$a2],
 "first_read_kb":($c1-$cs0)+($a1-$a0),"second_read_kb":($c2-$cs1)+($a2-$a1),
 "first_total_kb":($c1-$c0)+($a1-$a0),"second_total_kb":($c2-$c1)+($a2-$a1),
 "err":open("/tmp/pc.err").read()[-300:]}))
P
