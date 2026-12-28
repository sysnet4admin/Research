#!/usr/bin/env bash
# 2단계 스냅샷터 비교(2026-10-20)의 페이지 캐시 간이 확인. 측정 노드에서 root 로 실행. 사용: snap-pccheck <후보> <image>
# 같은 이미지로 컨테이너 2개(pcA, pcB)를 차례로 띄우고 같은 디렉터리를 전부 읽힌다. 읽기마다 노드 Cached 가 얼마나 느는지 본다.
# 1단계 dupcheck(k8s-1013)의 쿠버네티스 없는 간이판이다. 둘째 컨테이너가 캐시를 더 늘리면 컨테이너끼리 캐시를 공유하지 않는 것이다.
# 읽는 곳: CUDA 이미지면 CUDA 라이브러리(targets), 없으면 /usr/lib(리허설용 nginx). zfs 는 캐시가 ARC 라 ARC 크기도 같이 남긴다.
# 2026-10-20 리허설 뒤 추가: native 는 컨테이너를 만들 때 부모를 복사하고 btrfs 도 둘째 컨테이너를 만들 때 캐시가 늘어서, 읽기 전후만 보면
#   이 증가가 빠진다. 컨테이너 생성과 읽기를 합친 증가(first_total_kb, second_total_kb)도 남긴다. 첫 컨테이너 값에는 shim 같은 실행 파일이
#   처음 캐시에 올라오는 몫이 섞이므로 비교는 second_total_kb 로 한다.
# 이미지가 없으면 먼저 받는다(시간은 재지 않는다). 끝나면 컨테이너만 지우고 이미지는 남긴다.
set -uo pipefail
CAND="$1"; IMG="$2"; REF="192.168.1.154:5000/$IMG"; NS=k8s.io
snap-mode "$CAND" >/tmp/snapmode.out 2>&1 || { echo "{\"error\":\"mode\"}"; exit 1; }
crictl pull "$REF" >/dev/null 2>/tmp/pc-pull.err || { echo "{\"error\":\"pull\",\"detail\":\"$(tail -c 200 /tmp/pc-pull.err | tr '\n"' ' ')\"}"; exit 1; }
cached() { awk '/^Cached:/{print $2}' /proc/meminfo; }
arc() { if [ -r /proc/spl/kstat/zfs/arcstats ]; then awk '$1=="size"{print int($3/1024)}' /proc/spl/kstat/zfs/arcstats; else echo 0; fi; }
clean() { for c in pcA pcB; do ctr -n $NS tasks kill -s KILL $c >/dev/null 2>&1; sleep 1; ctr -n $NS tasks rm -f $c >/dev/null 2>&1; ctr -n $NS containers rm $c >/dev/null 2>&1; done; }
# 2026-10-20 사전 점검: CUDA 라이브러리 전체를 읽으면 erofs, blockfile 처럼 읽은 양의 2~2.5배를 캐시에 올리는 후보는 컨테이너 2개에서
#   노드 메모리(16GB)를 넘어 캐시가 밀려나고 둘째 증가가 작게 나온다. 경로 순으로 정렬한 .so 파일을 1GiB 까지만 읽는다(1단계 dupcheck 의
#   import torch 1.2GB 와 비슷한 양). nginx(리허설)는 /usr/lib 전체.
RD='C=$(readlink -f /usr/local/cuda 2>/dev/null); if [ -d "$C/targets" ]; then find "$C/targets" -type f -name "*.so*" -printf "%s %p\n" | sort -k2 | awk "{s+=\$1; print \$2; if (s>=1073741824) exit}" | xargs cat | wc -c; else find /usr/lib -type f -print0 | xargs -0 cat | wc -c; fi'
clean
sync; echo 3 > /proc/sys/vm/drop_caches; sleep 2
c0=$(cached); a0=$(arc)
ctr -n $NS run -d --snapshotter "$CAND" "$REF" pcA sleep 3600 >/dev/null 2>/tmp/pc.err; sleep 2; cs0=$(cached)
bA=$(ctr -n $NS tasks exec --exec-id rA pcA sh -c "$RD" </dev/null 2>>/tmp/pc.err | tail -1)
sync; sleep 1; c1=$(cached); a1=$(arc)
ctr -n $NS run -d --snapshotter "$CAND" "$REF" pcB sleep 3600 >/dev/null 2>>/tmp/pc.err; sleep 2; cs1=$(cached)
bB=$(ctr -n $NS tasks exec --exec-id rB pcB sh -c "$RD" </dev/null 2>>/tmp/pc.err | tail -1)
sync; sleep 1; c2=$(cached); a2=$(arc)
clean
python3 - <<P
import json
print(json.dumps({"snapshotter":"$CAND","image":"$IMG","read_bytes_a":int("${bA:-0}" or 0),"read_bytes_b":int("${bB:-0}" or 0),
 "cached_kb":[$c0,$cs0,$c1,$cs1,$c2],"arc_kb":[$a0,$a1,$a2],
 "first_read_kb":($c1-$cs0)+($a1-$a0),"second_read_kb":($c2-$cs1)+($a2-$a1),
 "first_total_kb":($c1-$c0)+($a1-$a0),"second_total_kb":($c2-$c1)+($a2-$a1),
 "err":open("/tmp/pc.err").read()[-300:]}))
P
