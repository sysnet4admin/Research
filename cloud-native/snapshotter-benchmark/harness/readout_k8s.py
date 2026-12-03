# 쿠버네티스 경로 파드 8개 측정(run_k8s3.sh, run_k8s4.sh)의 판독 표를 마크다운으로 출력한다. 조건 목록을 인자로 받는다(2026-10-26).
# 사용: cd runs && python3 ../harness/readout_k8s.py k8s4-1024 "overlayfs erofs devmapper blockfile zfs zfs-arc4g"
import json, glob, sys, statistics as st
run, conds = sys.argv[1], sys.argv[2].split()
def mi(s,k):
    for t in s.split():
        if t.startswith(k+':='): return int(t.split('=')[1])*1024
spec=[('import_median_s','import 중앙값(초)',2,1),('import_max_s','import 최대(초)',2,1),
('kubelet_available_after','kubelet availableBytes(GB)',2,1e9),('ws','kubelet 노드 working set(GB)',2,1e9),('pods_workingset_sum','파드 working set 합(GB)',2,1e9),
('Cached','노드 Cached(GB)',2,1e9),('MemAvailable','커널 MemAvailable(GB)',2,1e9),('imgused','imageFs usedBytes(GB)',1,1e9),('imgcap','imageFs capacityBytes(GB)',1,1e9),('imgavail','imageFs availableBytes(GB)',1,1e9)]
data={c:[json.load(open(f)) for f in sorted(glob.glob(f'{run}/m2/r*/{c}.json'))] for c in conds}
def g(d,k):
    if k=='ws': return d['kubelet_workingset_after']
    if k in ('Cached','MemAvailable'): return mi(d['meminfo_after'],k)
    if k=='imgused': return d['runtime_fs_after']['imageFs']['usedBytes']
    if k=='imgcap': return d['runtime_fs_after']['imageFs']['capacityBytes']
    if k=='imgavail': return d['runtime_fs_after']['imageFs']['availableBytes']
    return d[k]
print('| 항목 | '+' | '.join(conds)+' |'); print('|---|'+'---|'*len(conds))
for k,name,dec,div in spec:
    row=[]
    for c in conds:
        v=[g(d,k)/div for d in data[c]]; m=st.median(v)
        s=f'{m:.{dec}f}'
        if round(min(v),dec)!=round(max(v),dec): s+=f' ({min(v):.{dec}f}~{max(v):.{dec}f})'
        row.append(s)
    print(f'| {name} | '+' | '.join(row)+' |')
print('n', {c:len(data[c]) for c in conds})
