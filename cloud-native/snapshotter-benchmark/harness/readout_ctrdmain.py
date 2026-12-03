#!/usr/bin/env python3
"""containerd main 의 erofs Go 변환기 측정(2026-12-02) 판독표. 사용: python3 readout_ctrdmain.py <OUT> [기준 OUT]

<OUT>/r*/<조건>/<셀>.json 을 읽어 조건 x 이미지별 회차 중앙값을 Markdown 으로 쓴다. 회차 이름이 -rerun 으로 끝나면 같은 회차의
본 값 대신 사용한다(4차와 같은 규칙). 두 번째 인자를 주면 그 OUT(예: runs/focus4-1026)의 erofs 중앙값을 참고 열로 붙인다.
비율은 같은 밤의 erofs(공식 2.4.1)를 1 로 본다.
"""
import glob
import json
import os
import statistics as st
import sys

CONDS = ["erofs", "erofs-main", "erofs-gomain"]
CELLS = ["s1-cuda", "s2v-vllm", "s3-nemo", "s0-nginx"]
METRICS = [
    ("pull_s", "언팩(초)", 1),
    ("containerd_cpu_s", "containerd CPU(초)", 1),
    ("mem_drop_gb", "가용 메모리 감소(GB)", 2),
    ("disk_gb", "디스크(GB)", 2),
    ("start_s", "첫 시작(초)", 3),
    ("libread_s", "lib 읽기(초)", 3),
    ("torchread_s", "torch 읽기(초)", 3),
    ("import_torch_s", "import torch(초)", 3),
    ("del_s", "삭제(초)", 3),
]


def load(out):
    runs = {}
    for f in glob.glob(os.path.join(out, "r*", "*", "*.json")):
        rnd, cond, cell = f.split(os.sep)[-3], f.split(os.sep)[-2], os.path.basename(f)[:-5]
        try:
            d = json.load(open(f))
        except ValueError:
            continue
        if d.get("error") or d.get("pull_rc") not in (0, None):
            continue
        base = rnd.replace("-rerun", "")
        key = (base, cond, cell)
        if key in runs and not rnd.endswith("-rerun"):
            continue
        d["mem_drop_gb"] = (d.get("mem0_kb", 0) - d.get("mem_available_min_kb", 0)) / 1048576
        d["disk_gb"] = d.get("disk_bytes", 0) / 1e9
        d["del_s"] = sum(d.get(k, 0) or 0 for k in ("del_rmi_s", "del_snapshots_s", "del_content_s", "del_async_s"))
        runs[key] = d
    return runs


def med(runs, cond, cell, k):
    v = [d[k] for (r, c, e), d in runs.items() if c == cond and e == cell and isinstance(d.get(k), (int, float))]
    return (st.median(v), len(v)) if v else (None, 0)


def main():
    out = sys.argv[1]
    ref = load(sys.argv[2]) if len(sys.argv) > 2 else None
    runs = load(out)
    vers = sorted({(c, d.get("containerd"), d.get("mkfs_seen")) for (r, c, e), d in runs.items() if e != "s0-nginx"})
    print(f"# containerd main erofs Go 변환기 판독 ({out})\n")
    print("조건별 containerd 버전과 pull 동안 mkfs.erofs 관측(mkfs_seen): " + "; ".join(f"{c} {v} mkfs_seen={m}" for c, v, m in vers) + "\n")
    for cell in CELLS:
        if not any(e == cell for (_, _, e) in runs):
            continue
        print(f"## {cell}\n")
        head = "| 지표 | " + " | ".join(CONDS) + " | main/2.4.1 | gomain/2.4.1 | gomain/main |"
        if ref:
            head += " 10월 4차 erofs |"
        print(head)
        print("|" + "---|" * (head.count("|") - 1))
        for k, name, nd in METRICS:
            vals = [med(runs, c, cell, k) for c in CONDS]
            if all(v is None for v, _ in vals):
                continue
            cells = [f"{v:.{nd}f} (n={n})" if v is not None else "-" for v, n in vals]
            a, b, g = (v for v, _ in vals)
            ratio = lambda x, y: f"{x / y:.2f}" if (x is not None and y) else "-"
            row = f"| {name} | " + " | ".join(cells) + f" | {ratio(b, a)} | {ratio(g, a)} | {ratio(g, b)} |"
            if ref:
                rv, rn = med(ref, "erofs", cell, k)
                row += f" {rv:.{nd}f} (n={rn}) |" if rv is not None else " - |"
            print(row)
        print()
    n_ok = len(runs)
    n_all = len(glob.glob(os.path.join(out, "r*", "*", "*.json")))
    print(f"성공 셀 {n_ok}/{n_all}(재실행으로 대체한 본 값 포함).")


if __name__ == "__main__":
    main()
