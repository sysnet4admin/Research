#!/usr/bin/env python3
"""gzip 레이어 이미지를 zstd 레이어 이미지로 바꾼다(2026-12-04, gzip 대 zstd 언팩 비교).

사용: python3 harness/zstd_convert.py <src OCI layout> <dst OCI layout> [level=3]
- 레이어마다 `gzip -dc | zstd -<level>` 로 다시 압축한다. 풀린 tar 는 그대로라 config 의 diff_ids 는 바뀌지 않는다.
- Docker v2 매니페스트를 OCI 매니페스트로 바꾸고 레이어 미디어 타입을 application/vnd.oci.image.layer.v1.tar+zstd 로 둔다.
  zstd 레이어는 OCI 미디어 타입에만 있다. config 블롭은 바이트 그대로 두고 미디어 타입만 OCI config 로 적는다.
- 올리기: crane push --insecure <dst> 192.168.1.154:5000/<이름>-zst
"""
import concurrent.futures as cf
import hashlib
import json
import os
import shutil
import subprocess
import sys

src, dst = sys.argv[1], sys.argv[2]
level = int(sys.argv[3]) if len(sys.argv) > 3 else 3
B = lambda root, d: os.path.join(root, "blobs", "sha256", d.split(":")[1])

idx = json.load(open(os.path.join(src, "index.json")))
mdesc = idx["manifests"][0]
man = json.load(open(B(src, mdesc["digest"])))
os.makedirs(os.path.join(dst, "blobs", "sha256"), exist_ok=True)


def sha_file(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest(), os.path.getsize(p)


def conv(layer):
    assert layer["mediaType"].endswith("gzip"), layer["mediaType"]
    tmp = os.path.join(dst, "blobs", "tmp-" + layer["digest"].split(":")[1])
    with open(B(src, layer["digest"]), "rb") as fin, open(tmp, "wb") as fout:
        g = subprocess.Popen(["gzip", "-dc"], stdin=fin, stdout=subprocess.PIPE)
        z = subprocess.Popen(["zstd", f"-{level}", "-T2", "-q", "-c"], stdin=g.stdout, stdout=fout)
        g.stdout.close()
        rz, rg = z.wait(), g.wait()
    assert rz == 0 and rg == 0, (rz, rg, layer["digest"])
    h, n = sha_file(tmp)
    os.replace(tmp, os.path.join(dst, "blobs", "sha256", h))
    return {"mediaType": "application/vnd.oci.image.layer.v1.tar+zstd", "digest": "sha256:" + h, "size": n}


# 같은 레이어(빈 레이어 등)가 매니페스트에 여러 번 나오므로 digest 마다 한 번만 바꾼다(2026-12-04 NeMo 에서 임시 파일 충돌)
uniq = {}
for l in man["layers"]:
    uniq.setdefault(l["digest"], l)
with cf.ThreadPoolExecutor(max_workers=6) as ex:
    done = dict(zip(uniq, ex.map(conv, uniq.values())))
new_layers = [done[l["digest"]] for l in man["layers"]]

cfg = man["config"]
shutil.copyfile(B(src, cfg["digest"]), B(dst, cfg["digest"]))
newman = {"schemaVersion": 2, "mediaType": "application/vnd.oci.image.manifest.v1+json",
          "config": {"mediaType": "application/vnd.oci.image.config.v1+json", "digest": cfg["digest"], "size": cfg["size"]},
          "layers": new_layers}
mb = json.dumps(newman, separators=(",", ":")).encode()
mh = hashlib.sha256(mb).hexdigest()
open(os.path.join(dst, "blobs", "sha256", mh), "wb").write(mb)
json.dump({"schemaVersion": 2, "mediaType": "application/vnd.oci.image.index.v1+json",
           "manifests": [{"mediaType": "application/vnd.oci.image.manifest.v1+json", "digest": "sha256:" + mh, "size": len(mb)}]},
          open(os.path.join(dst, "index.json"), "w"))
open(os.path.join(dst, "oci-layout"), "w").write('{"imageLayoutVersion":"1.0.0"}')
gz = sum(l["size"] for l in man["layers"]); zs = sum(l["size"] for l in new_layers)
print(f"{os.path.basename(src)}: layers {len(new_layers)}, gzip {gz/1e9:.2f}GB -> zstd-{level} {zs/1e9:.2f}GB ({zs/gz*100:.0f}%)")
