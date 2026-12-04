#!/usr/bin/env python3
"""gzip 대 zstd 레이어 언팩 비교(2026-12-04) 판독표. 사용: python3 readout_zstd.py <OUT>

<OUT>/r*/<조건>/<셀>.json 을 읽어 조건 x 이미지별 회차 중앙값(최솟값~최댓값)을 Markdown 으로 쓴다. 회차 이름이 -rerun 으로 끝나면
같은 회차의 본 값 대신 사용한다. 비율은 같은 스냅샷터의 gzip 조건을 1 로 본 zstd 와, 같은 압축의 overlayfs 를 1 로 본 erofs 다.
"""
import glob, json, os, statistics as st, sys
OUT = sys.argv[1]
CONDS = ["overlayfs", "overlayfs-zst", "erofs", "erofs-zst"]
CELLS = [("s1-cuda", "CUDA"), ("s2v-vllm", "vLLM"), ("s3-nemo", "NeMo")]
MET = [("fetch_s", "다운로드(초)", 1), ("pull_s", "언팩(초)", 1), ("containerd_cpu_s", "containerd CPU(초)", 1),
       ("mem", "언팩 중 메모리 소비(GiB)", 2), ("disk", "디스크(GB)", 2)]
rounds = {}
for rd in sorted(d for d in glob.glob(os.path.join(OUT, "r*")) if os.path.isdir(d)):
    b = os.path.basename(rd); key = b.replace("-rerun", "")
    if b.endswith("-rerun") or key not in rounds: rounds[key] = rd
def vals(cond, cell, m):
    v = []
    for rd in rounds.values():
        f = os.path.join(rd, cond, cell + ".json")
        if not os.path.exists(f): continue
        try: d = json.load(open(f))
        except Exception: continue
        if d.get("pull_rc") not in (0, None) or "error" in d: continue
        if m == "mem": x = (d.get("mem0_kb", 0) - d.get("mem_available_min_kb", 0)) / 1048576
        elif m == "disk": x = d.get("disk_bytes", 0) / 1e9
        else: x = d.get(m)
        if isinstance(x, (int, float)): v.append(float(x))
    return v
fmt = lambda v, n: (f"{st.median(v):.{n}f} ({min(v):.{n}f}~{max(v):.{n}f})" if len(v) > 1 else (f"{v[0]:.{n}f}" if v else "-"))
print(f"# gzip 대 zstd 레이어 언팩 판독표 (자동, {OUT})\n")
print(f"회차: {', '.join(sorted(rounds))}. 값은 회차 중앙값(최솟값~최댓값). zstd 는 zstd-3 으로 다시 압축한 같은 이미지다.\n")
print("| 이미지 | 항목 | " + " | ".join(CONDS) + " | zstd/gzip overlayfs | zstd/gzip erofs | erofs/overlayfs gzip | erofs/overlayfs zstd |")
print("|---" * (2 + len(CONDS) + 4) + "|")
for cell, nm in CELLS:
    for m, lab, n in MET:
        V = {c: vals(c, cell, m) for c in CONDS}
        med = {c: (st.median(V[c]) if V[c] else None) for c in CONDS}
        r = lambda a, b: (f"{(med[a]/med[b]-1)*100:+.0f}%" if med[a] and med[b] else "-")
        print(f"| {nm} | {lab} | " + " | ".join(fmt(V[c], n) for c in CONDS) +
              f" | {r('overlayfs-zst','overlayfs')} | {r('erofs-zst','erofs')} | {r('erofs','overlayfs')} | {r('erofs-zst','overlayfs-zst')} |")
