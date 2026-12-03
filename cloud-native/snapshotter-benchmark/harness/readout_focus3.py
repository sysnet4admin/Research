# 3차와 변형 보강의 판독 표(중앙값, 최솟값~최댓값)를 마크다운으로 출력한다. 조건 목록을 인자로 받는다(2026-10-26).
# 사용: cd runs && python3 ../harness/readout_focus3.py focus3-1023 "overlayfs erofs devmapper blockfile zfs zfs-arc4g"
import json, glob, os, sys, statistics as st
run = sys.argv[1]; conds = sys.argv[2].split()
cells = {'s1-cuda':'CUDA','s2v-vllm':'vLLM','s3-nemo':'NeMo'}
def get(d,k):
    if k=='mem': return (d['mem0_kb']-d['mem_available_min_kb'])/1048576
    if k=='disk': return d['disk_bytes']/1e9
    if k=='inode': v=d.get('snap_inodes_after_pull'); return None if v in (None,-1,'') else v
    v=d.get(k); return v if isinstance(v,(int,float)) and v!=-1 else None
def vals(c,cell,k):
    out=[]
    for r in sorted(glob.glob(f'{run}/r[0-9]')):
        p=f'{r}/{c}/{cell}.json'
        if os.path.exists(p):
            v=get(json.load(open(p)),k)
            if v is not None: out.append(v)
    return out
def f(v,dec):
    if not v: return '-'
    m=st.median(v); lo,hi=min(v),max(v)
    s=f'{m:.{dec}f}'
    if dec>=0 and (round(lo,dec)!=round(hi,dec)): s+=f' ({lo:.{dec}f}~{hi:.{dec}f})'
    return s
spec=[('pull_s','pull(초)',1),('fetch_s','다운로드(초)',1),('containerd_cpu_s','containerd CPU(초)',1),('mem','메모리 소비(GiB)',2),('disk','디스크(GB)',2),('inode','스냅샷터 inode',0),('start_s','시작(초)',2),('libread_s','라이브러리 읽기(초)',2),('torchread_s','torch 읽기(초)',2),('import_torch_s','import torch(초)',2),('del_rmi_s','삭제(초)',2)]
for k,name,dec in spec:
    print(f'\n#### {name}\n')
    print('| 이미지 | '+' | '.join(conds)+' |'); print('|---|'+'---|'*len(conds))
    for cell,lab in cells.items():
        row=[f(vals(c,cell,k),dec) for c in conds]
        if all(x=='-' for x in row): continue
        print(f'| {lab} | '+' | '.join(row)+' |')
