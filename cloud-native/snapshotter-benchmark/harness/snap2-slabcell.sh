#!/usr/bin/env bash
# kmalloc 할당 위치 셀(2026-10-30, 7차 블록 B). 사용: snap2-slabcell <조건> <image>. 설계는 _INTERNAL_NOTES/focus7-1030/design.md 의 B4 와 판정 15.
# 10-28 slab 진단에서 xfs 변형의 차이가 kmalloc-rnd-*-1k, -512 캐시였고 커널 7.0 이 kmalloc 캐시를 무작위로 나눠(CONFIG_RANDOM_KMALLOC_CACHES) 이름으로는
# 할당한 코드를 알 수 없었다. 언팩(crictl pull, 내용을 먼저 받은 뒤) 구간에만 kmem:kmalloc 에 hist 트리거(keys=call_site.sym,bytes_alloc, 거름 257~1,024 바이트)를
# 걸어 할당 함수별 할당 횟수와 바이트를 남긴다. 할당 총량이고 해제는 빼지 않는다. 언팩 전후의 SUnreclaim 과 kmalloc-rnd-* 캐시 크기도 남긴다.
# 성공이면 "ok": true, 실패면 "error" 를 낸다. 셀이 도중에 끝나도 트리거를 지우고 이미지를 지운다.
set -uo pipefail
COND="$1"; CAND="${COND%%-*}"; IMG="$2"
REF="192.168.1.154:5000/$IMG"; NS=k8s.io; T=/sys/kernel/tracing; EV=$T/events/kmem/kmalloc
TRIG='hist:keys=call_site.sym,bytes_alloc:vals=hitcount,bytes_alloc:sort=bytes_alloc.descending:size=16384 if bytes_alloc > 256 && bytes_alloc <= 1024'
snap2-mode "$COND" 1 >/tmp/snapmode.out 2>&1 || { echo "{\"error\":\"mode\",\"detail\":\"$(tr '\n"' ' ' < /tmp/snapmode.out | cut -c1-200)\"}"; exit 1; }
SNAP=$CAND
now() { date +%s.%N; }
nsnap() { ctr -n $NS snapshots --snapshotter $SNAP ls 2>/dev/null | awk 'NR>1' | wc -l; }
cold() { crictl rmi --all >/dev/null 2>&1; ctr -n $NS images ls -q | xargs -r ctr -n $NS images rm >/dev/null 2>&1
  for i in 1 2 3; do ctr -n $NS snapshots --snapshotter $SNAP ls 2>/dev/null | awk 'NR>1{print $1}' | xargs -r -n1 ctr -n $NS snapshots --snapshotter $SNAP rm >/dev/null 2>&1; done
  ctr -n $NS content ls -q | xargs -r ctr -n $NS content rm >/dev/null 2>&1; sync; }
troff() { echo "!$TRIG" > $EV/trigger 2>/dev/null; true; }
DONE=0
cleanup() { [ "$DONE" = 1 ] && return 0; DONE=1; troff; cold >/dev/null 2>&1; }
trap cleanup EXIT; trap 'cleanup; exit 3' TERM INT HUP
fail() { echo "{\"error\":\"$1\",\"detail\":\"$(echo "${2:-}" | tr '\n"' ' ' | cut -c1-200)\"}"; exit 1; }
sunr() { awk '/^SUnreclaim:/{print $2}' /proc/meminfo; }
krnd() { awk '$1 ~ /^kmalloc-rnd-/ {s[$1]=$3*$4} END{for (k in s) printf "%s=%d ", k, s[k]}' /proc/slabinfo; }

cold; left0=$(nsnap); sync; echo 3 > /proc/sys/vm/drop_caches; sleep 2
t0=$(now); ctr -n $NS content fetch --hosts-dir /etc/containerd/certs.d --platform linux/arm64 "$REF" >/dev/null 2>/tmp/sfetch.err; frc=$?; t1=$(now)
[ "$frc" = 0 ] || fail fetch "$(tail -c 200 /tmp/sfetch.err)"
sync; echo 3 > /proc/sys/vm/drop_caches; sleep 1
troff; echo "$TRIG" > $EV/trigger || fail trigger "hist"
s0=$(sunr); k0=$(krnd); t2=$(now)
crictl pull "$REF" >/dev/null 2>/tmp/spull.err; prc=$?; t3=$(now)
s1=$(sunr); k1=$(krnd)
cat $EV/hist > /tmp/khist.txt 2>/dev/null; troff
[ "$prc" = 0 ] || fail pull "$(tail -c 200 /tmp/spull.err)"
DONE=1; cold; left1=$(nsnap)
python3 - /tmp/khist.txt <<P
import re,sys,json
txt=open(sys.argv[1],errors='replace').read()
R=re.compile(r'\{ call_site: \[[0-9a-f]+\] (\S+)\s*(\[\w+\])?\s*, bytes_alloc:\s*(\d+) \} hitcount:\s*(\d+)\s+bytes_alloc:\s*(\d+)')
rows=[]
for m in R.finditer(txt):
    fn=m.group(1).split('+')[0]+(' '+m.group(2) if m.group(2) else '')
    rows.append((fn,int(m.group(3)),int(m.group(4)),int(m.group(5))))
agg={}
for fn,sz,h,b in rows:
    a=agg.setdefault(fn,{"hits":0,"bytes":0,"sizes":{}}); a["hits"]+=h; a["bytes"]+=b; a["sizes"][str(sz)]=a["sizes"].get(str(sz),0)+h
top=sorted(agg.items(),key=lambda x:-x[1]["bytes"])[:40]
tot=re.search(r'Hits:\s*(\d+)',txt); ent=re.search(r'Entries:\s*(\d+)',txt); drp=re.search(r'Dropped:\s*(\d+)',txt)
def kv(s): return {k:int(v) for k,v in (x.split('=') for x in s.split())}
k0,k1=kv("""$k0"""),kv("""$k1""")
print(json.dumps({"ok":True,"cond":"$COND","snapshotter":"$CAND","image":"$IMG","fetch_s":round($t1-$t0,3),"pull_s":round($t3-$t2,3),"pull_rc":$prc,
 "sunreclaim_kb_before":$s0,"sunreclaim_kb_after":$s1,"kmalloc_rnd_bytes_delta":{k:k1.get(k,0)-k0.get(k,0) for k in sorted(set(k0)|set(k1)) if k1.get(k,0)-k0.get(k,0)!=0},
 "hist_hits":int(tot.group(1)) if tot else -1,"hist_entries":int(ent.group(1)) if ent else -1,"hist_dropped":int(drp.group(1)) if drp else -1,
 "top_call_sites":[{"fn":k,**v} for k,v in top],"snapshots_before":$left0,"snapshots_after":$left1,
 "kernel":"$(uname -r)","containerd":"$(containerd --version | awk '{print $3}')"}))
P
