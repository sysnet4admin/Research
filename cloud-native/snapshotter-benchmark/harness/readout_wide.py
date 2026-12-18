#!/usr/bin/env python3
"""무인 창(2026-12-04~05) 18조건 판독표. 사용: python3 readout_wide.py <OUT>

readout_zstd.py 의 사본이다. 바뀐 것: 조건이 18개(스냅샷터 5종 x gzip/zstd, overlayfs 와 erofs 의 병렬 언팩 -p4, 레이어 1개 zstd
-flatzst, Go 변환기 -gomain)이고 항목에 시작과 읽기 시간을 더했다. <OUT>/r*/<조건>/<셀>.json 을 읽어 조건 x 이미지별 회차 중앙값
(최솟값~최댓값)을 Markdown 으로 쓴다. 회차 이름이 -rerun 으로 끝나면 같은 회차의 본 값 대신 사용한다. 실패 셀(pull_rc 가 0 이 아님)은 뺀다.
"""
import glob, json, os, statistics as st, sys

OUT = sys.argv[1]
SNAPS = ["overlayfs", "erofs", "devmapper", "blockfile", "zfs"]
CONDS = (SNAPS + [s + "-zst" for s in SNAPS] + ["overlayfs-p4", "erofs-p4", "overlayfs-zst-p4", "erofs-zst-p4",
         "overlayfs-flatzst", "erofs-flatzst", "erofs-gomain", "erofs-gomain-zst"])
CELLS = [("s1-cuda", "CUDA"), ("s2v-vllm", "vLLM"), ("s3-nemo", "NeMo")]
MET = [("fetch_s", "다운로드(초)", 1), ("pull_s", "언팩(초)", 1), ("containerd_cpu_s", "containerd CPU(초)", 1),
       ("mem", "언팩 중 메모리 소비(GiB)", 2), ("disk", "디스크(GB)", 2), ("start_s", "시작(초)", 2),
       ("libread_s", "CUDA 라이브러리 읽기(초)", 2), ("torchread_s", "torch 읽기(초)", 2), ("import_torch_s", "import torch(초)", 2)]

rounds = {}
for rd in sorted(d for d in glob.glob(os.path.join(OUT, "r*")) if os.path.isdir(d)):
    b = os.path.basename(rd); key = b.replace("-rerun", "")
    if b.endswith("-rerun") or key not in rounds:
        rounds[key] = rd


def vals(cond, cell, m):
    v = []
    for rd in rounds.values():
        f = os.path.join(rd, cond, cell + ".json")
        if not os.path.exists(f):
            continue
        try:
            d = json.load(open(f))
        except Exception:
            continue
        if d.get("pull_rc") not in (0, None) or "error" in d:
            continue
        if m == "mem":
            x = (d.get("mem0_kb", 0) - d.get("mem_available_min_kb", 0)) / 1048576
        elif m == "disk":
            x = d.get("disk_bytes", 0) / 1e9
        else:
            x = d.get(m)
        if isinstance(x, (int, float)):
            v.append(float(x))
    return v


def med(cond, cell, m):
    v = vals(cond, cell, m)
    return st.median(v) if v else None


fmt = lambda v, n: (f"{st.median(v):.{n}f} ({min(v):.{n}f}~{max(v):.{n}f})" if len(v) > 1 else (f"{v[0]:.{n}f}" if v else "-"))
pct = lambda a, b: (f"{(a / b - 1) * 100:+.0f}%" if a and b else "-")

print(f"# 무인 창 18조건 판독표 (자동, {OUT})\n")
print(f"회차: {', '.join(sorted(rounds))}. 값은 회차 중앙값(최솟값~최댓값). -zst 는 zstd-3 으로 다시 압축한 같은 이미지, -flatzst 는 레이어")
print("1개로 합친 zstd 이미지, -p4 는 max_concurrent_unpacks 4, -gomain 은 containerd main(2.5 출시 전)과 Go 변환기다.\n")
for cell, nm in CELLS:
    print(f"## {nm}\n")
    print("| 조건 | " + " | ".join(lab for _, lab, _ in MET) + " |")
    print("|---" * (1 + len(MET)) + "|")
    for c in CONDS:
        print(f"| {c} | " + " | ".join(fmt(vals(c, cell, m), n) for m, _, n in MET) + " |")
    print()

print("## 비교 (언팩 중앙값 기준 변화율)\n")
print("| 이미지 | 비교 | " + " | ".join(SNAPS) + " |")
print("|---" * (2 + len(SNAPS)) + "|")
for cell, nm in CELLS:
    print(f"| {nm} | zstd / gzip | " + " | ".join(pct(med(s + "-zst", cell, "pull_s"), med(s, cell, "pull_s")) for s in SNAPS) + " |")
    print(f"| {nm} | 스냅샷터 / overlayfs (gzip) | " + " | ".join(pct(med(s, cell, "pull_s"), med("overlayfs", cell, "pull_s")) for s in SNAPS) + " |")
    print(f"| {nm} | 스냅샷터 / overlayfs (zstd) | " + " | ".join(pct(med(s + "-zst", cell, "pull_s"), med("overlayfs-zst", cell, "pull_s")) for s in SNAPS) + " |")
print()
print("| 이미지 | 비교 | overlayfs | erofs |")
print("|---|---|---|---|")
for cell, nm in CELLS:
    for lab, a, b in [("p4 / 기본 (gzip)", "{s}-p4", "{s}"), ("p4 / 기본 (zstd)", "{s}-zst-p4", "{s}-zst"),
                      ("레이어 1개 zstd / zstd", "{s}-flatzst", "{s}-zst")]:
        print(f"| {nm} | {lab} | " + " | ".join(pct(med(a.format(s=s), cell, "pull_s"), med(b.format(s=s), cell, "pull_s")) for s in ("overlayfs", "erofs")) + " |")
    print(f"| {nm} | Go 변환기 / 2.4.1 mkfs (gzip, zstd) | - | {pct(med('erofs-gomain', cell, 'pull_s'), med('erofs', cell, 'pull_s'))}, "
          f"{pct(med('erofs-gomain-zst', cell, 'pull_s'), med('erofs-zst', cell, 'pull_s'))} |")
