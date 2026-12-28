#!/usr/bin/env python3
"""GCP amd64(2026-10-13): Docker Hub 의 vLLM amd64 이미지에서 가장 큰 레이어를 받아 파일로 두고 디렉터리별 항목 수를 센다.
사용: layer_check.py <저장 경로>. 출력: 한 줄 JSON(레이어 순서, 다이제스트, 압축 크기, 항목 수, 가장 큰 디렉터리 3개)."""
import json, sys, tarfile, os, collections, urllib.request
OUT = sys.argv[1]; REPO = "vllm/vllm-openai"; TAG = "v0.29.0-cu129"
tok = json.load(urllib.request.urlopen(f"https://auth.docker.io/token?service=registry.docker.io&scope=repository:{REPO}:pull"))["token"]
def get(url, accept):
    return urllib.request.urlopen(urllib.request.Request(url, headers={"Authorization": "Bearer " + tok, "Accept": accept}))
B = f"https://registry-1.docker.io/v2/{REPO}"
idx = json.load(get(f"{B}/manifests/{TAG}", "application/vnd.oci.image.index.v1+json,application/vnd.docker.distribution.manifest.list.v2+json"))
md = [m for m in idx["manifests"] if m.get("platform", {}).get("architecture") == "amd64"][0]["digest"]
man = json.load(get(f"{B}/manifests/{md}", "application/vnd.oci.image.manifest.v1+json,application/vnd.docker.distribution.manifest.v2+json"))
i, L = max(enumerate(man["layers"]), key=lambda x: x[1]["size"])
class Tee:
    def __init__(s, r, f): s.r, s.f = r, f
    def read(s, n=-1):
        b = s.r.read(n); s.f.write(b); return b
d = collections.Counter(); n = 0
with open(OUT, "wb") as f, get(f"{B}/blobs/{L['digest']}", "*/*") as r:
    with tarfile.open(fileobj=Tee(r, f), mode="r|gz") as t:
        for m in t: d[os.path.dirname(m.name.rstrip("/"))] += 1; n += 1
    while True:  # tar 끝 뒤 남은 바이트까지 저장
        b = r.read(1 << 20)
        if not b: break
        f.write(b)
print(json.dumps({"layers": len(man["layers"]), "index": i, "digest": L["digest"], "size": L["size"], "entries": n,
                  "top_dirs": [[k, c] for k, c in d.most_common(3)]}))
