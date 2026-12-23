#!/usr/bin/env python3
"""snapshotter-benchmark 결과 그림(2026-12-03). agentic-ai/agentgateway-study/harness/chart.py 의 형식(흰 바탕, Helvetica, SVG 직접 작성)을 따른다.

값은 README_ko.md 의 표에서 읽는다. 손으로 옮기지 않으므로 README 표를 고치면 그림도 다시 만들면 된다.
tradeoff 의 4차 항목(언팩, 디스크, 읽기, import, 삭제)은 원자료 runs/focus4-1026 이 있으면 셀 JSON 의 중앙값으로 차이를 계산한다.
README 본문의 % 는 원자료에서 계산한 값이라 반올림한 표 값으로 계산하면 1%p 어긋나는 칸이 생긴다(2026-12-03 확인). 원자료는 공개 저장소에 없다.

사용: python3 harness/chart.py <tradeoff|kubelet|goconv> <ko|en> > figures/<kind>-<lang>.svg
  tradeoff: 후보마다 overlayfs 대비 차이(README 요약 아래)
  kubelet:  같은 vLLM 파드 8개 뒤 남은 메모리, kubelet 기준과 커널 기준(README 요약 아래)
  goconv:   erofs 언팩 시간, 2.4.1 과 출시 전 main(블로그 전용)
  overview: 측정 구조. containerd 에서 스냅샷터가 하는 일과 후보 7종(블로그 도입부). 로고는 figures/_containerd-logo.svg(CNCF artwork)
"""
import glob
import json
import os
import re
import statistics
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
README = os.path.join(HERE, "..", "README_ko.md")
RAW = os.path.join(HERE, "..", "runs", "focus4-1026")
RAWKEY = {"언팩": "pull_s", "디스크(GB)": "disk_bytes", "읽기 라이브러리": "libread_s", "읽기 torch": "torchread_s",
          "읽기 import torch": "import_torch_s", "삭제": "del_rmi_s"}
RAWIMG = {"CUDA": "cuda", "vLLM": "vllm", "NeMo": "nemo"}


def raw(key, img, snap):
    """원자료가 있으면 (중앙값, 최솟값, 최댓값). 없으면 None."""
    if key not in RAWKEY or not os.path.isdir(RAW):
        return None
    v = []
    for f in glob.glob(os.path.join(RAW, "r*", snap, f"s*-{RAWIMG[img]}.json")):
        x = json.load(open(f)).get(RAWKEY[key])
        if isinstance(x, (int, float)):
            v.append(float(x))
    return (statistics.median(v), min(v), max(v)) if len(v) >= 3 else None

BLUE, BLUE_L = "#2f6db5", "#b9d0ef"   # 나음
RED, RED_L = "#c8483d", "#f2b8b0"     # 나쁨
NEUTRAL = "#f0efec"
GREEN, ORANGE = "#2e8b57", "#d9762b"
INK, INK2, GRID = "#222", "#555", "#d9d9d9"

T = {
    "ko": {
        "t_title": "후보마다 overlayfs와 비교한 결과",
        "t_sub1": "overlayfs 대비 차이. containerd 2.4.1, 2026-10-26~27, 5회 중앙값(파드 8개는 2026-10-24, 3회 중앙값).",
        "t_sub2": "칸 하나가 이미지 하나입니다. C = CUDA, V = vLLM, N = NeMo.",
        "groups": [("언팩", "시간"), ("디스크", "사용량"), ("큰 파일 읽기", "CUDA 라이브러리"), ("작은 파일 읽기", "torch 패키지"),
                   ("import torch", ""), ("이미지 삭제", "시간"), ("파드 8개 뒤", "kubelet 남은 메모리")],
        "better2": "좋음 25% 이상", "better1": "좋음 5~25%", "same": "차이 없음", "worse1": "나쁨 5~25%", "worse2": "나쁨 25% 이상",
        "note1": "차이 없음: 시간은 5% 미만이거나 회차 범위가 겹침, 디스크는 1% 미만, 파드 8개는 5% 미만.",
        "note2": "blockfile의 작은 파일 읽기는 회차에 따라 2개 값으로 나뉘었고 두 값 모두 overlayfs보다 짧았습니다.",
        "bimodal": "2개 값",
        "k_title": "같은 vLLM 파드 8개를 만든 뒤 남은 메모리: kubelet 기준과 커널 기준",
        "k_sub1": "2026-10-24, 3회 중앙값, 노드 메모리 16GB. 파드를 만들기 전 kubelet availableBytes는 모든 조건이 15.99~16.19GB였습니다.",
        "k_sub2": "zfs의 커널 MemAvailable이 낮은 것은 ARC로 보이지만 이 측정에서는 ARC 크기를 기록하지 않았습니다.",
        "k_kubelet": "kubelet availableBytes", "k_kernel": "커널 MemAvailable", "k_axis": "GB",
        "g_title": "erofs 언팩 시간: containerd 2.4.1과 출시 전 main",
        "g_sub1": "main @ 9f3f084b43b2(2.5 출시 전, 정식 버전 결과 아님), 2026-12-02, 5회 중앙값. overlayfs는 같은 밤에 측정하지 않았습니다.",
        "g_sub2": "main + mkfs.erofs는 이 연구의 기존 설정(mkfs_options 있음), main + Go 변환기는 mkfs_options를 뺀 main의 기본값입니다.",
        "g_c": ["2.4.1 (mkfs.erofs 1.9.4)", "main + mkfs.erofs", "main + Go 변환기"], "g_axis": "초",
    },
    "en": {
        "t_title": "Each candidate compared with overlayfs",
        "t_sub1": "Difference from overlayfs. containerd 2.4.1, 2026-10-26~27, median of 5 rounds (8 pods: 2026-10-24, median of 3).",
        "t_sub2": "Each cell is one image. C = CUDA, V = vLLM, N = NeMo.",
        "groups": [("Unpack", "time"), ("Disk", "usage"), ("Large-file read", "CUDA libraries"), ("Small-file read", "torch package"),
                   ("import torch", ""), ("Image delete", "time"), ("After 8 pods", "kubelet memory left")],
        "better2": "Better by 25%+", "better1": "Better by 5~25%", "same": "No difference", "worse1": "Worse by 5~25%", "worse2": "Worse by 25%+",
        "note1": "No difference: time under 5% or round ranges overlap, disk under 1%, 8 pods under 5%.",
        "note2": "blockfile small-file reads split into 2 values across rounds; both were shorter than overlayfs.",
        "bimodal": "2 values",
        "k_title": "Memory left after creating the same 8 vLLM pods: kubelet view and kernel view",
        "k_sub1": "2026-10-24, median of 3, 16GB node. Before the pods, kubelet availableBytes was 15.99~16.19GB in every condition.",
        "k_sub2": "zfs shows lower kernel MemAvailable, likely because of the ARC; this run did not record the ARC size.",
        "k_kubelet": "kubelet availableBytes", "k_kernel": "kernel MemAvailable", "k_axis": "GB",
        "g_title": "erofs unpack time: containerd 2.4.1 and pre-release main",
        "g_sub1": "main @ 9f3f084b43b2 (before 2.5, not a release result), 2026-12-02, median of 5. overlayfs was not measured that night.",
        "g_sub2": "main + mkfs.erofs keeps this study's settings (mkfs_options set); main + Go converter removes mkfs_options (main's default).",
        "g_c": ["2.4.1 (mkfs.erofs 1.9.4)", "main + mkfs.erofs", "main + Go converter"], "g_axis": "s",
    },
}


# ---------- README 표 읽기 ----------
def section(md, heading):
    i = md.index(heading)
    j = md.find("\n## ", i + len(heading))
    k = md.find("\n### ", i + len(heading))
    ends = [x for x in (j, k) if x != -1]
    return md[i:min(ends) if ends else len(md)]


def tables(text):
    out, cur = [], []
    for line in text.split("\n"):
        if line.startswith("|"):
            cells = [c.strip() for c in line.strip().strip("|").split("|")]
            if not all(re.fullmatch(r"-+", c) for c in cells):
                cur.append(cells)
        elif cur:
            out.append(cur)
            cur = []
    if cur:
        out.append(cur)
    return out


def val(cell):
    """'22.9 (21.9~23.6)' -> (22.9, 21.9, 23.6), '0.06' -> (0.06, 0.06, 0.06)."""
    m = re.match(r"([\d,.]+)\s*\(([\d,.]+)~([\d,.]+)\)", cell)
    f = lambda s: float(s.replace(",", ""))
    if m:
        return f(m.group(1)), f(m.group(2)), f(m.group(3))
    m = re.match(r"([\d,.]+)$", cell)
    if m:
        v = f(m.group(1))
        return v, v, v
    return None


def load():
    md = open(README).read()
    d = {}
    t = tables(section(md, "### 언팩, 다운로드, containerd CPU"))[0]
    hdr = t[0]
    for r in t[1:]:
        for ci, snap in enumerate(hdr[2:], start=2):
            d[(r[0], r[1], snap)] = val(r[ci])
    t = tables(section(md, "### 디스크와 inode"))[0]
    hdr = t[0]
    for r in t[1:]:
        for ci, snap in enumerate(hdr[2:], start=2):
            d[(r[0], r[1], snap)] = val(r[ci])
    t = tables(section(md, "### 실행 중 읽기"))[0]
    hdr = t[0]
    for r in t[1:]:
        for ci, snap in enumerate(hdr[2:], start=2):
            d[("읽기 " + r[0], r[1], snap)] = val(r[ci]) or ("bimodal", r[ci])
    t = tables(section(md, "### 이미지 삭제"))[0]
    hdr = t[0]
    for r in t[1:]:
        for ci, snap in enumerate(hdr[1:], start=1):
            d[("삭제", r[0], snap)] = val(r[ci])
    t = tables(section(md, "### 쿠버네티스 경로"))[0]
    hdr = t[0]
    for r in t[1:]:
        for ci, snap in enumerate(hdr[1:], start=1):
            d[("k8s " + r[0], "vLLM", snap)] = val(r[ci])
    t = [x for x in tables(section(md, "## 다음 버전 예비 측정")) if x[0][0] == "이미지"][0]
    for r in t[1:]:
        if r[1] == "언팩(초)":
            d[("goconv", r[0])] = [float(x) for x in r[2:5]]
    return d


# ---------- SVG ----------
def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


class S:
    def __init__(self, w, h):
        self.w, self.h, self.e = w, h, []

    def text(self, x, y, s, size=12, fill=INK, anchor="start", bold=False):
        b = ' font-weight="bold"' if bold else ""
        self.e.append(f'<text x="{x:.1f}" y="{y:.1f}" font-size="{size}" fill="{fill}" text-anchor="{anchor}"{b}>{esc(s)}</text>')

    def rect(self, x, y, w, h, fill, rx=0, stroke=None):
        st = f' stroke="{stroke}" stroke-width="1"' if stroke else ""
        self.e.append(f'<rect x="{x:.1f}" y="{y:.1f}" width="{w:.1f}" height="{h:.1f}" rx="{rx}" fill="{fill}"{st}/>')

    def line(self, x1, y1, x2, y2, color=GRID, w=1, dash=None):
        d = f' stroke-dasharray="{dash}"' if dash else ""
        self.e.append(f'<line x1="{x1:.1f}" y1="{y1:.1f}" x2="{x2:.1f}" y2="{y2:.1f}" stroke="{color}" stroke-width="{w}"{d}/>')

    def out(self):
        return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {self.w} {self.h}" font-family="Helvetica, Arial, sans-serif">\n'
                f'<rect width="{self.w}" height="{self.h}" fill="white"/>\n' + "\n".join(self.e) + "\n</svg>\n")


def classify(delta, lo_better, distinct, thr):
    """delta = 후보/overlayfs - 1. 좋음/나쁨과 세기."""
    if not distinct or abs(delta) < thr:
        return 0
    good = (delta < 0) if lo_better else (delta > 0)
    strong = abs(delta) >= 0.25
    return (2 if strong else 1) * (1 if good else -1)


FILL = {2: (BLUE, "white"), 1: (BLUE_L, INK), 0: (NEUTRAL, INK), -1: (RED_L, INK), -2: (RED, "white")}


def tradeoff(L, d):
    snaps = ["erofs", "zfs", "devmapper", "blockfile"]
    C, V, N = "CUDA", "vLLM", "NeMo"
    # (그룹 번호, 키, 이미지, 낮을수록 좋은가, 기준)
    cols = [(0, "언팩", I, True, "time") for I in (C, V, N)] + \
           [(1, "디스크(GB)", I, True, "disk") for I in (C, V, N)] + \
           [(2, "읽기 라이브러리", C, True, "time")] + \
           [(3, "읽기 torch", I, True, "time") for I in (V, N)] + \
           [(4, "읽기 import torch", I, True, "time") for I in (V, N)] + \
           [(5, "삭제", I, True, "time") for I in (C, V, N)] + \
           [(6, "k8s kubelet availableBytes(GB)", V, False, "k8s")]
    W, x0, y0 = 960, 104, 128
    cw, ch, gap, ggap = 42, 40, 2, 8
    widths = {2: 86, 6: 100}
    xs, x, prev = [], x0, None
    for g, *_ in cols:
        if prev is not None and g != prev:
            x += ggap
        w = widths.get(g, cw)
        xs.append((x, w))
        x += w + gap
        prev = g
    H = y0 + len(snaps) * (ch + gap) + 120
    s = S(W, H)
    s.text(24, 32, L["t_title"], size=17, bold=True)
    s.text(24, 54, L["t_sub1"], size=11, fill=INK2)
    s.text(24, 70, L["t_sub2"], size=11, fill=INK2)
    # 그룹 머리
    for g, (h1, h2) in enumerate(L["groups"]):
        idx = [i for i, c in enumerate(cols) if c[0] == g]
        gx0 = xs[idx[0]][0]
        gx1 = xs[idx[-1]][0] + xs[idx[-1]][1]
        cx = (gx0 + gx1) / 2
        s.text(cx, y0 - 34, h1, size=11.5, anchor="middle", bold=True)
        if h2:
            s.text(cx, y0 - 20, h2, size=10, anchor="middle", fill=INK2)
    for i, (g, key, img, lo, kind) in enumerate(cols):
        x, w = xs[i]
        s.text(x + w / 2, y0 - 6, {"CUDA": "C", "vLLM": "V", "NeMo": "N"}[img], size=10, anchor="middle", fill=INK2)
    for r, snap in enumerate(snaps):
        y = y0 + r * (ch + gap)
        s.text(x0 - 12, y + ch / 2 + 4.5, snap, size=13, anchor="end", bold=True)
        for i, (g, key, img, lo, kind) in enumerate(cols):
            x, w = xs[i]
            b = d[(key, img, "overlayfs")]
            v = d[(key, img, snap)]
            if not (isinstance(v, tuple) and v[0] == "bimodal"):
                rb, rv = raw(key, img, "overlayfs"), raw(key, img, snap)
                if rb and rv:
                    b, v = rb, rv
            if isinstance(v, tuple) and v[0] == "bimodal":
                nums = [float(z) for z in re.findall(r"\d+\.\d+", v[1])]
                hi = max(nums)
                cls = 1 if hi < b[1] and (hi / b[0] - 1) <= -0.05 else 0
                fill, ink = FILL[cls]
                s.rect(x, y, w, ch, fill, rx=3)
                s.text(x + w / 2, y + ch / 2 + 4, L["bimodal"], size=10, anchor="middle", fill=ink)
                continue
            delta = v[0] / b[0] - 1
            if kind == "time":
                distinct = v[2] < b[1] or v[1] > b[2]
                cls = classify(delta, lo, distinct, 0.05)
            elif kind == "disk":
                cls = classify(delta, lo, True, 0.01)
            else:
                cls = classify(delta, lo, True, 0.05)
            fill, ink = FILL[cls]
            s.rect(x, y, w, ch, fill, rx=3)
            if kind == "k8s":
                label = f"{v[0] - b[0]:+.2f}GB"
            else:
                pct = round(delta * 100)
                label = f"{pct:+d}%" if pct != 0 else "0%"
            s.text(x + w / 2, y + ch / 2 + 4, label.replace("-", "−"), size=11, anchor="middle", fill=ink)
    # 범례
    ly = y0 + len(snaps) * (ch + gap) + 26
    lx = x0
    for cls, key in ((2, "better2"), (1, "better1"), (0, "same"), (-1, "worse1"), (-2, "worse2")):
        fill, _ = FILL[cls]
        s.rect(lx, ly - 11, 14, 14, fill, rx=2, stroke="#bbb" if cls == 0 else None)
        s.text(lx + 20, ly, L[key], size=11)
        lx += 20 + len(L[key]) * (11 if L is T["ko"] else 6.2) + 22
    s.text(x0, ly + 26, L["note1"], size=10.5, fill=INK2)
    s.text(x0, ly + 44, L["note2"], size=10.5, fill=INK2)
    return s.out()


def kubelet(L, d):
    snaps = ["overlayfs", "erofs", "devmapper", "blockfile", "zfs"]
    W, x0, y0, xmax = 900, 120, 112, 16.0
    pw = W - x0 - 60
    bh, gap, rgap = 16, 3, 18
    H = y0 + len(snaps) * (2 * bh + gap + rgap) + 70
    s = S(W, H)
    s.text(24, 32, L["k_title"], size=17, bold=True)
    s.text(24, 54, L["k_sub1"], size=11, fill=INK2)
    s.text(24, 70, L["k_sub2"], size=11, fill=INK2)
    sx = lambda v: x0 + v / xmax * pw
    yb = y0 + len(snaps) * (2 * bh + gap + rgap)
    for t in range(0, 17, 4):
        s.line(sx(t), y0 - 8, sx(t), yb - rgap + 4)
        s.text(sx(t), yb + 4, str(t), size=10, anchor="middle", fill=INK2)
    s.text(sx(xmax) + 14, yb + 4, L["k_axis"], size=10, anchor="start", fill=INK2)
    for r, snap in enumerate(snaps):
        y = y0 + r * (2 * bh + gap + rgap)
        s.text(x0 - 12, y + bh + 5, snap, size=13, anchor="end", bold=True)
        for j, (key, color) in enumerate((("k8s kubelet availableBytes(GB)", BLUE), ("k8s 커널 MemAvailable(GB)", GREEN))):
            v = d[(key, "vLLM", snap)][0]
            yy = y + j * (bh + gap)
            s.rect(x0, yy, sx(v) - x0, bh, color, rx=2)
            s.text(sx(v) + 6, yy + bh - 4, f"{v:.2f}", size=11)
    ly = H - 22
    s.rect(x0, ly - 11, 14, 14, BLUE, rx=2)
    s.text(x0 + 20, ly, L["k_kubelet"], size=11)
    s.rect(x0 + 210, ly - 11, 14, 14, GREEN, rx=2)
    s.text(x0 + 230, ly, L["k_kernel"], size=11)
    return s.out()


def goconv(L, d):
    imgs = ["CUDA", "vLLM", "NeMo"]
    colors = [GREEN, BLUE, ORANGE]
    W, x0, y0, xmax = 900, 90, 112, 160.0
    pw = W - x0 - 50
    bh, gap, rgap = 16, 3, 20
    H = y0 + len(imgs) * (3 * bh + 2 * gap + rgap) + 72
    s = S(W, H)
    s.text(24, 32, L["g_title"], size=17, bold=True)
    s.text(24, 54, L["g_sub1"], size=11, fill=INK2)
    s.text(24, 70, L["g_sub2"], size=11, fill=INK2)
    sx = lambda v: x0 + v / xmax * pw
    yb = y0 + len(imgs) * (3 * bh + 2 * gap + rgap)
    for t in range(0, 161, 40):
        s.line(sx(t), y0 - 8, sx(t), yb - rgap + 4)
        s.text(sx(t), yb + 4, str(t), size=10, anchor="middle", fill=INK2)
    s.text(sx(xmax) + 14, yb + 4, L["g_axis"], size=10, anchor="start", fill=INK2)
    for r, img in enumerate(imgs):
        y = y0 + r * (3 * bh + 2 * gap + rgap)
        s.text(x0 - 12, y + 1.5 * bh + gap + 5, img, size=13, anchor="end", bold=True)
        vals = d[("goconv", img)]
        for j, v in enumerate(vals):
            yy = y + j * (bh + gap)
            s.rect(x0, yy, sx(v) - x0, bh, colors[j], rx=2)
            s.text(sx(v) + 6, yy + bh - 4, f"{v:.1f}", size=11)
    ly = H - 22
    lx = x0
    for j, name in enumerate(L["g_c"]):
        s.rect(lx, ly - 11, 14, 14, colors[j], rx=2)
        s.text(lx + 20, ly, name, size=11)
        lx += 20 + len(name) * (8.5 if L is T["ko"] else 6.4) + 26
    return s.out()


OV = {
    "ko": {
        "title": "containerd에서 스냅샷터가 하는 일과 이번에 비교한 후보 7종",
        "sub": "containerd 2.4.1 공식 바이너리에 들어 있는 스냅샷터. 이미지는 CUDA, vLLM, NeMo(압축 4.9~20.0GB). containerd 로고는 CNCF artwork 저장소의 것입니다.",
        "reg": ["레지스트리", "이미지 레이어(tar.gz)"], "snap": ["스냅샷터", "containerd 설정에서 선택"], "ctr": ["컨테이너", "rootfs로 마운트"],
        "a1": "다운로드", "a1s": "(측정 범위 밖)", "a2": "언팩", "a2s": "(측정)", "a3": "읽기", "a3s": "(측정)",
        "cards": [("overlayfs", ["레이어마다", "디렉터리"], 0, "기본값"), ("native", ["레이어마다 부모", "전체를 복사"], 0, "선별에서 빠짐"),
                  ("erofs", ["레이어마다", "erofs 이미지 파일"], 1, None), ("zfs", ["데이터셋", "스냅샷"], 2, None),
                  ("btrfs", ["서브볼륨", "스냅샷"], 2, "선별에서 빠짐"), ("devmapper", ["스냅샷마다", "thin 장치 위 ext4"], 3, None),
                  ("blockfile", ["스냅샷마다", "블록 파일 위 ext4"], 3, None)],
        "fam": ["디렉터리", "파일시스템 이미지", "파일시스템 스냅샷", "블록 장치"],
        "note": "btrfs와 native는 레이어가 100개인 NeMo를 받지 못해 선별에서 빠졌고 나머지 5종을 끝까지 측정했습니다.",
    },
    "en": {
        "title": "What the snapshotter does in containerd, and the 7 candidates compared",
        "sub": "Snapshotters in the containerd 2.4.1 release binary. Images: CUDA, vLLM, NeMo (4.9~20.0GB compressed). containerd logo from the CNCF artwork repository.",
        "reg": ["Registry", "image layers (tar.gz)"], "snap": ["Snapshotter", "chosen in containerd config"], "ctr": ["Container", "mounted as rootfs"],
        "a1": "download", "a1s": "(not measured)", "a2": "unpack", "a2s": "(measured)", "a3": "reads", "a3s": "(measured)",
        "cards": [("overlayfs", ["a directory", "per layer"], 0, "default"), ("native", ["full copy of the", "parent per layer"], 0, "screened out"),
                  ("erofs", ["an erofs image", "file per layer"], 1, None), ("zfs", ["dataset", "snapshots"], 2, None),
                  ("btrfs", ["subvolume", "snapshots"], 2, "screened out"), ("devmapper", ["ext4 on a thin", "device per snapshot"], 3, None),
                  ("blockfile", ["ext4 on a block", "file per snapshot"], 3, None)],
        "fam": ["directory", "filesystem image", "filesystem snapshot", "block device"],
        "note": "btrfs and native could not pull the 100-layer NeMo image and were screened out; the other 5 were measured to the end.",
    },
}
FAMC = ["#2e8b57", "#2f6db5", "#d9762b", "#b8438f"]


def logo(x, y, h):
    src = open(os.path.join(HERE, "..", "figures", "_containerd-logo.svg")).read()
    vb = re.search(r'viewBox="([^"]+)"', src).group(1)
    w = h * float(vb.split()[2]) / float(vb.split()[3])
    inner = re.sub(r"<style>.*?</style>", "", src[src.index(">") + 1:src.rindex("</svg>")], flags=re.S)
    return f'<svg x="{x:.1f}" y="{y:.1f}" width="{w:.1f}" height="{h:.1f}" viewBox="{vb}">{inner}</svg>', w


def overview(lang):
    L = OV[lang]
    W, H = 900, 440
    s = S(W, H)
    s.text(24, 32, L["title"], size=17, bold=True)
    s.text(24, 54, L["sub"], size=10.5, fill=INK2)
    # 위 줄: 레지스트리 -> containerd -> 스냅샷터 -> 컨테이너
    y0, bh = 84, 62
    boxes = [(24, 150, L["reg"]), (250, 160, None), (486, 150, L["snap"]), (722, 154, L["ctr"])]
    for x, w, lab in boxes:
        s.rect(x, y0, w, bh, "#f7f7f5", rx=8, stroke="#bbb")
        if lab:
            s.text(x + w / 2, y0 + 27, lab[0], size=13, anchor="middle", bold=True)
            s.text(x + w / 2, y0 + 45, lab[1], size=10.5, anchor="middle", fill=INK2)
    lg, lw = logo(0, 0, 30)
    lx = 250 + (160 - lw) / 2
    s.e.append(lg.replace('x="0.0" y="0.0"', f'x="{lx:.1f}" y="{y0 + 16:.1f}"', 1))
    for (x1, x2, a, sub) in ((174, 250, L["a1"], L["a1s"]), (410, 486, L["a2"], L["a2s"]), (636, 722, L["a3"], L["a3s"])):
        yy = y0 + bh / 2
        dash = "5,4" if sub == L["a1s"] else None
        s.line(x1 + 4, yy, x2 - 8, yy, color="#777", w=1.8, dash=dash)
        s.e.append(f'<polygon points="{x2 - 2},{yy} {x2 - 10},{yy - 5} {x2 - 10},{yy + 5}" fill="#777"/>')
        s.text((x1 + x2) / 2, yy - 10, a, size=11, anchor="middle", bold=True)
        s.text((x1 + x2) / 2, yy + 20, sub, size=9.5, anchor="middle", fill=INK2)
    # 아래 줄: 후보 7종
    cw, gap, cy, chh = 116, 8, 210, 128
    x0 = (W - (7 * cw + 6 * gap)) / 2
    sx_, sy_ = 486 + 75, y0 + bh
    for i, (name, lines, fam, badge) in enumerate(L["cards"]):
        x = x0 + i * (cw + gap)
        out = badge in ("선별에서 빠짐", "screened out")
        s.line(sx_, sy_, x + cw / 2, cy, color="#c9c9c9", w=1.2)
        col = FAMC[fam]
        s.rect(x, cy, cw, chh, "#ffffff", rx=8, stroke="#bbb" if not out else "#ccc")
        s.rect(x, cy, cw, 8, col if not out else "#c9c9c9", rx=3)
        s.text(x + cw / 2, cy + 36, name, size=14, anchor="middle", bold=True, fill=INK if not out else "#888")
        for k, ln in enumerate(lines):
            s.text(x + cw / 2, cy + 62 + k * 16, ln, size=10.5, anchor="middle", fill=INK2 if not out else "#999")
        if badge:
            bw = len(badge) * (10.5 if lang == "ko" else 6.2) + 14
            bc = "#e8f2ea" if not out else "#eeeeee"
            s.rect(x + (cw - bw) / 2, cy + chh - 30, bw, 20, bc, rx=10)
            s.text(x + cw / 2, cy + chh - 16, badge, size=10, anchor="middle", fill=INK2)
    # 범례와 설명
    ly = cy + chh + 34
    lx = x0
    for k, f in enumerate(L["fam"]):
        s.rect(lx, ly - 10, 14, 14, FAMC[k], rx=2)
        s.text(lx + 20, ly + 1, f, size=11)
        lx += 20 + len(f) * (11 if lang == "ko" else 6.4) + 26
    s.text(x0, ly + 30, L["note"], size=10.5, fill=INK2)
    return s.out()


if __name__ == "__main__":
    kind, lang = sys.argv[1], (sys.argv[2] if len(sys.argv) > 2 else "ko")
    if kind == "overview":
        sys.stdout.write(overview(lang))
        sys.exit(0)
    d = load()
    sys.stdout.write({"tradeoff": tradeoff, "kubelet": kubelet, "goconv": goconv}[kind](T[lang], d))
