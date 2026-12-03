#!/usr/bin/env bash
# 읽기 추적 셀(2026-10-30, 7차 블록 B). 사용: snap2-tracecell <조건> <image>. 설계는 _INTERNAL_NOTES/focus7-1030/design.md 의 B1, B2 와 판정 15.
# snap2-pullcell4 와 같은 순서로 받기(ctr content fetch)와 언팩(crictl pull)을 한 뒤 페이지 캐시를 비우고 라이브러리 읽기 컨테이너 1개를 돌리는 동안
# 블록 계층을 추적한다. 이벤트는 block_rq_issue, block_rq_complete(스냅샷터 디스크 sdd 로 거름), block_bio_queue, block_split, block_bio_remap(거르지 않음)이다.
# 컨테이너 안에서 읽기 직전과 직후에 trace_marker 로 표지를 남겨 그 사이만 요약한다. trace_pipe 는 /dev/shm 으로 흘린다(디스크에 기록하면 그 쓰기도 추적되므로).
# 추적이 시간을 늘리므로 libread_s 는 판독에 사용하지 않는다(판정 15). RAW=1 이면 원본 추적을 /tmp/trace-raw.gz 로 남긴다(러너가 가져간다).
# 판정 15 반영: (가) AUXDD_CONDS(기본 devmapper-bs512-ra128, devmapper-bs256)에서는 추적 뒤 캐시를 비우고 같은 파일을 dd bs=1M 로 읽는 보조 컨테이너를 1번 돌려
#   그 구간의 sdd 읽기 요청 수와 바이트만 남긴다(컨테이너 안에서 /proc/diskstats 를 읽는다. 추적은 꺼져 있다). (나) 컨테이너의 cat --version 첫 줄을 남긴다.
# 성공이면 "ok": true, 실패면 "error" 를 낸다. 셀이 도중에 끝나도 추적을 끄고 이미지를 지운다.
set -uo pipefail
COND="$1"; CAND="${COND%%-*}"; IMG="$2"
REF="192.168.1.154:5000/$IMG"; NS=k8s.io; ROOT=/var/lib/containerd; T=/sys/kernel/tracing
snap2-mode "$COND" 1 >/tmp/snapmode.out 2>&1 || { echo "{\"error\":\"mode\",\"detail\":\"$(tr '\n"' ' ' < /tmp/snapmode.out | cut -c1-200)\"}"; exit 1; }
SNAP=$CAND
now() { date +%s.%N; }
SDEV=$(basename "$(readlink -f /dev/disk/by-path/pci-0000:00:03.0-scsi-0:0:3:0)"); SMM=$(cat /sys/block/$SDEV/dev); SMAJ=${SMM%%:*}; SMIN=${SMM##*:}
SDEVT=$(( (SMAJ << 20) | SMIN ))
nsnap() { ctr -n $NS snapshots --snapshotter $SNAP ls 2>/dev/null | awk 'NR>1' | wc -l; }
bgfree() { case "$CAND" in
  btrfs) btrfs subvolume sync /var/lib/snaproot >/dev/null 2>&1 ;;
  zfs) for i in $(seq 1 900); do [ "$(zpool get -Hp -o value freeing ctrdz 2>/dev/null)" = 0 ] && break; sleep 1; done ;; esac; }
cold() { crictl rmi --all >/dev/null 2>&1; ctr -n $NS images ls -q | xargs -r ctr -n $NS images rm >/dev/null 2>&1
  for i in 1 2 3; do ctr -n $NS snapshots --snapshotter $SNAP ls 2>/dev/null | awk 'NR>1{print $1}' | xargs -r -n1 ctr -n $NS snapshots --snapshotter $SNAP rm >/dev/null 2>&1; done
  ctr -n $NS content ls -q | xargs -r ctr -n $NS content rm >/dev/null 2>&1; bgfree; sync; }
troff() { echo 0 > $T/tracing_on 2>/dev/null; for e in block_rq_issue block_rq_complete block_bio_queue block_split block_bio_remap; do
  echo 0 > $T/events/block/$e/enable 2>/dev/null; echo 0 > $T/events/block/$e/filter 2>/dev/null; done; }
DONE=0
cleanup() { [ "$DONE" = 1 ] && return 0; DONE=1; troff; [ -n "${TP:-}" ] && kill "$TP" 2>/dev/null; cold >/dev/null 2>&1; }
trap cleanup EXIT; trap 'cleanup; exit 3' TERM INT HUP
fail() { echo "{\"error\":\"$1\",\"detail\":\"$(echo "${2:-}" | tr '\n"' ' ' | cut -c1-200)\"}"; exit 1; }
qset() { for d in /sys/block/$SDEV /sys/block/dm-*; do [ -d "$d/queue" ] || continue; q=$d/queue
  printf '%s:%s sched=%s nr=%s maxkb=%s ra=%s; ' "$(basename "$d")" "$(cat $d/dev)" "$(cat $q/scheduler 2>/dev/null | tr -d '[]' | awk '{print $1}')" "$(cat $q/nr_requests 2>/dev/null)" "$(cat $q/max_sectors_kb)" "$(cat $q/read_ahead_kb)"; done; }

cold; left0=$(nsnap); sync; echo 3 > /proc/sys/vm/drop_caches; sleep 2
t0=$(now); ctr -n $NS content fetch --hosts-dir /etc/containerd/certs.d --platform linux/arm64 "$REF" >/dev/null 2>/tmp/tfetch.err; frc=$?; t1=$(now)
[ "$frc" = 0 ] || fail fetch "$(tail -c 200 /tmp/tfetch.err)"
crictl pull "$REF" >/dev/null 2>/tmp/tpull.err; prc=$?; t2=$(now)
[ "$prc" = 0 ] || fail pull "$(tail -c 200 /tmp/tpull.err)"

# 추적 준비. CPU 당 16MB, 거름은 sdd 의 요청 이벤트에만
troff; echo nop > $T/current_tracer; echo > $T/trace; echo 16384 > $T/buffer_size_kb
for e in block_rq_issue block_rq_complete; do echo "dev == $SDEVT" > $T/events/block/$e/filter || fail filter "$e"; done
for e in block_rq_issue block_rq_complete block_bio_queue block_split block_bio_remap; do echo 1 > $T/events/block/$e/enable || fail enable "$e"; done
rm -f /dev/shm/trace.txt /tmp/trace-raw.gz
sync; echo 3 > /proc/sys/vm/drop_caches; sleep 1
cat $T/trace_pipe > /dev/shm/trace.txt & TP=$!
echo 1 > $T/tracing_on
LIBCMD='C=$(readlink -f /usr/local/cuda 2>/dev/null); [ -d "$C" ] || { echo -1; exit; }; v=$(cat --version 2>/dev/null | head -1); echo LIBS > /tm; s=$(date +%s.%N); find $C/targets/*/lib -type f -print0 | xargs -0 cat > /dev/null; e=$(date +%s.%N); echo LIBE > /tm; echo "$e $s" | awk "{printf \"%.3f\", \$1-\$2}"; echo "|$v"'
QS=$(qset)
lout=$(ctr -n $NS run --rm --snapshotter $SNAP --mount type=bind,src=$T/trace_marker,dst=/tm,options=rbind:rw "$REF" tr$RANDOM sh -c "$LIBCMD" 2>/tmp/tcrun.err | tr -d '\n'); lrc=$?
libread="${lout%%|*}"; catv=$(echo "${lout#*|}" | tr -d '"\\' | cut -c1-80)
echo 0 > $T/tracing_on; sleep 2; kill "$TP" 2>/dev/null; wait "$TP" 2>/dev/null; TP=""
ovr=$(cat $T/per_cpu/cpu*/stats 2>/dev/null | awk '/^overrun:/{s+=$2} END{print s+0}')
troff; echo 1408 > $T/buffer_size_kb
aux_n=-1; aux_b=-1
case " ${AUXDD_CONDS:-devmapper-bs512-ra128 devmapper-bs256} " in *" $COND "*)
  sync; echo 3 > /proc/sys/vm/drop_caches; sleep 1
  AUXCMD='C=$(readlink -f /usr/local/cuda); a=$(awk -v d="$1" "\$3==d{print \$4, \$6*512}" /proc/diskstats); find $C/targets/*/lib -type f -print0 | xargs -0 -I{} dd if={} of=/dev/null bs=1M status=none; b=$(awk -v d="$1" "\$3==d{print \$4, \$6*512}" /proc/diskstats); echo "$a $b"'
  aux=$(ctr -n $NS run --rm --snapshotter $SNAP "$REF" ta$RANDOM sh -c "$AUXCMD" sh "$SDEV" 2>>/tmp/tcrun.err | tail -1)
  read an0 ab0 an1 ab1 <<< "$aux"; [ -n "${ab1:-}" ] && { aux_n=$((an1-an0)); aux_b=$((ab1-ab0)); } ;;
esac
[[ "$libread" =~ ^-?[0-9]+(\.[0-9]+)?$ ]] || libread=-3
[ "${RAW:-0}" = 1 ] && gzip -c /dev/shm/trace.txt > /tmp/trace-raw.gz
DONE=1; cold; left1=$(nsnap)
python3 - /dev/shm/trace.txt "$SMAJ,$SMIN" <<P
import re,sys,json,statistics as st
path,sdev=sys.argv[1],sys.argv[2]
L=re.compile(r'\s(\d+\.\d+): (\w+): (.*)$')
mark=re.compile(r'tracing_mark_write: (LIBS|LIBE)')
ev=[]; ts_s=ts_e=None
for line in open(path,errors='replace'):
    m=L.search(line)
    if not m: continue
    t=float(m.group(1)); name=m.group(2); rest=m.group(3)
    if name=='tracing_mark_write' or 'tracing_mark_write' in line:
        mm=mark.search(line)
        if mm:
            if mm.group(1)=='LIBS' and ts_s is None: ts_s=t
            if mm.group(1)=='LIBE': ts_e=t
        continue
    ev.append((t,name,rest))
win=(ts_s is not None and ts_e is not None)
a,b=(ts_s,ts_e) if win else ((ev[0][0],ev[-1][0]) if ev else (0,0))
B=[4,8,16,32,64,128,256,512,1024,2048,4096]
def hist(sizes):
    h={str(x):0 for x in B}; h['>4096']=0
    for s in sizes:
        k=next((x for x in B if s<=x),None); h[str(k) if k else '>4096']+=1
    return h
def pct(v,p):
    if not v: return -1
    v=sorted(v); return v[min(len(v)-1,int(round(p/100*(len(v)-1))))]
# sdd 요청
iss=[]; comp=[]
dev_re=re.compile(r'^(\d+),(\d+) (\S+) (.*)$')
bio={}; split={}; remap=0; ra_bio={}
for t,name,rest in ev:
    if not (a<=t<=b): continue
    d=dev_re.match(rest)
    if not d: continue
    dev=f"{d.group(1)},{d.group(2)}"; rwbs=d.group(3); r=d.group(4)
    if 'R' not in rwbs: continue
    if name=='block_rq_issue' and dev==sdev:
        m=re.match(r'(\d+) \(.*?\) (\d+) \+ (\d+)',r)
        if m: iss.append((t,int(m.group(2)),int(m.group(3))))
    elif name=='block_rq_complete' and dev==sdev:
        m=re.match(r'\(.*?\) (\d+) \+ (\d+)',r)
        if m: comp.append((t,int(m.group(1)),int(m.group(2))))
    elif name=='block_bio_queue':
        m=re.match(r'(\d+) \+ (\d+)',r)
        if m:
            bio.setdefault(dev,[]).append(int(m.group(2))*512//1024)
            if 'A' in rwbs: ra_bio[dev]=ra_bio.get(dev,0)+1
    elif name=='block_split':
        split[dev]=split.get(dev,0)+1
    elif name=='block_bio_remap':
        remap+=1
# 지연: 섹터로 짝(같은 섹터는 먼저 들어온 것부터)
pend={}
for t,s,n in iss: pend.setdefault(s,[]).append(t)
lat=[]
for t,s,n in comp:
    q=pend.get(s)
    if q: lat.append((t-q.pop(0))*1000)
# 동시 처리 수(시간 가중 평균, 최댓값)
evs=sorted([(t,1) for t,s,n in iss]+[(t,-1) for t,s,n in comp])
cur=0; mx=0; area=0; last=a
for t,dlt in evs:
    area+=cur*(t-last); last=t; cur+=dlt; cur=max(cur,0); mx=max(mx,cur)
area+=cur*(b-last); dur=max(b-a,1e-9)
# 순차 비율(발행 순서에서 앞 요청 끝 섹터와 이어지는 요청)
seq=0
for i in range(1,len(iss)):
    if iss[i][1]==iss[i-1][1]+iss[i-1][2]: seq+=1
sizes=[n*512//1024 for t,s,n in iss]
out={"ok":True,"cond":"$COND","snapshotter":"$CAND","image":"$IMG","fetch_s":round($t1-$t0,3),"pull_s":round($t2-$t1,3),
 "libread_s":$libread,"lib_rc":$lrc,
 "cat_version":"$catv","aux_dd_reads":$aux_n,"aux_dd_read_bytes":$aux_b,
 "marker_window":win,"window_s":round(dur,4),"overrun":$ovr,"events":len(ev),
 "sdd":{"dev":sdev,"issued":len(iss),"completed":len(comp),"bytes":sum(n*512 for t,s,n in iss),"size_kib_hist":hist(sizes),
   "size_kib_median":pct(sizes,50),"size_kib_mean":round(st.mean(sizes),1) if sizes else -1,
   "lat_ms_p50":round(pct(lat,50),3),"lat_ms_p90":round(pct(lat,90),3),"lat_ms_p99":round(pct(lat,99),3),"lat_ms_mean":round(st.mean(lat),3) if lat else -1,"lat_matched":len(lat),
   "inflight_mean":round(area/dur,2),"inflight_max":mx,"seq_fraction":round(seq/max(len(iss)-1,1),4),
   "issue_rate_per_s":round(len(iss)/dur,1)},
 "bio":{k:{"n":len(v),"kib":sum(v),"size_kib_hist":hist(v),"size_kib_median":pct(v,50),"readahead_flagged":ra_bio.get(k,0)} for k,v in bio.items()},
 "split":split,"remap":remap,"queue":"""$QS""","snapshots_before":$left0,"snapshots_after":$left1,
 "kernel":"$(uname -r)","containerd":"$(containerd --version | awk '{print $3}')","crun_err":open("/tmp/tcrun.err").read()[-200:]}
print(json.dumps(out))
P
rm -f /dev/shm/trace.txt
