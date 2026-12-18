#!/usr/bin/env bash
# 레이어를 1개로 합친 zstd 이미지를 만든다(2026-12-04, 무인 창 조건 -flatzst). 측정 노드(w1-erofs) 안에서 root 로 돈다.
#   메인테이너 의견("하나의 큰 레이어를 받아 푸는 효율")을 문자 그대로 시험하려고 만든다.
#   1) overlayfs 로 원래 이미지(gzip)를 받고 맨 위 chainID 의 view 를 마운트해 합친 보기를 연다. overlayfs 가 whiteout 을 처리하므로 보이는 것이 합친 결과다.
#   2) 합친 보기를 tar(posix, 숫자 소유자, xattr 전부)로 묶어 zstd -3 으로 압축한다. diff_id 는 그 tar 의 sha256 이다.
#   3) 원래 config 의 rootfs.diff_ids 를 그 하나로 바꾸고 history 를 한 줄로 줄인 뒤 OCI 매니페스트로 <태그>-flatzst 에 올린다(레지스트리 HTTP API, curl).
# 사용(노드): sudo flat_zst.sh <저장소:태그> [...]   전제: snap2-disk overlayfs 와 snap4-mode overlayfs 를 먼저 돌려 둔다.
set -euo pipefail
REG="${REG:-192.168.1.154:5000}"; NS=flat; MNT=/mnt/flat; WORK=/var/lib/containerd/flatout
hdr_m='Accept: application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json'
up_blob() { # up_blob <저장소> <파일> <sha256 16진>
  local repo="$1" f="$2" d="sha256:$3" loc sep
  curl -fsS -o /dev/null -I "http://$REG/v2/$repo/blobs/$d" 2>/dev/null && { echo "  blob 있음 $d"; return 0; }
  loc=$(curl -fsS -X POST -D - -o /dev/null "http://$REG/v2/$repo/blobs/uploads/" | awk 'tolower($1)=="location:"{print $2}' | tr -d '\r')
  case "$loc" in http*) ;; *) loc="http://$REG$loc" ;; esac
  case "$loc" in *\?*) sep="&" ;; *) sep="?" ;; esac
  curl -fsS -o /dev/null -X PUT -H "Content-Type: application/octet-stream" -T "$f" "$loc${sep}digest=$d"
  echo "  blob 올림 $d ($(stat -c %s "$f") 바이트)"
}
for ref in "$@"; do
  repo="${ref%%:*}"; tag="${ref#*:}"; src="$REG/$ref"; t0=$(date +%s)
  echo "== $ref"
  umount "$MNT" 2>/dev/null || true; ctr -n $NS snapshots --snapshotter overlayfs rm flatview >/dev/null 2>&1 || true; ctr -n $NS images rm --sync "$src" >/dev/null 2>&1 || true; rm -rf "$WORK"; mkdir -p "$WORK" "$MNT"
  ctr -n $NS images pull --plain-http --snapshotter overlayfs "$src" >/dev/null
  curl -fsS -H "$hdr_m" "http://$REG/v2/$repo/manifests/$tag" > "$WORK/src-manifest.json"
  cdig=$(python3 -c "import json;print(json.load(open('$WORK/src-manifest.json'))['config']['digest'])")
  curl -fsS "http://$REG/v2/$repo/blobs/$cdig" > "$WORK/src-config.json"
  # ctr images mount 는 CUDA 에서 "failed to get active mount" 로 실패했다(12-04). 맨 위 chainID 의 view 를 만들어 직접 마운트한다.
  chain=$(python3 -c "
import json,hashlib
d=json.load(open('$WORK/src-config.json'))['rootfs']['diff_ids']; c=d[0]
for x in d[1:]: c='sha256:'+hashlib.sha256((c+' '+x).encode()).hexdigest()
print(c)")
  ctr -n $NS snapshots --snapshotter overlayfs rm flatview >/dev/null 2>&1 || true
  ctr -n $NS snapshots --snapshotter overlayfs view flatview "$chain" >/dev/null
  mcmd=$(ctr -n $NS snapshots --snapshotter overlayfs mounts "$MNT" flatview)
  # view 는 lowerdir 목록을 얻는 데만 쓰고 바로 지운다. lease 없는 view 는 GC 가 지울 수 있다(12-04 NeMo, 레이어 100개라 받는 동안
  # 변경 횟수가 GC 기준을 넘었다). 마운트하는 커밋 스냅샷 폴더는 이미지가 참조하므로 GC 가 지우지 않는다.
  ctr -n $NS snapshots --snapshotter overlayfs rm flatview >/dev/null 2>&1 || true
  case "$mcmd" in
    "mount -t overlay"*) # 레이어 100개면 lowerdir 이 4KiB 를 넘으므로 스냅샷 폴더에서 상대 경로로 마운트한다(containerd 와 같은 방식)
      sdir=/var/lib/snaproot/overlayfs/snapshots; lower=$(echo "$mcmd" | sed -E 's/.*lowerdir=([^ ,]*).*/\1/' | sed "s#$sdir/##g")
      ( cd "$sdir" && mount -t overlay overlay -o "lowerdir=$lower" "$MNT" ) ;;
    *) sh -c "$mcmd" ;;
  esac
  tar --format=posix --numeric-owner --xattrs --xattrs-include='*' --one-file-system -C "$MNT" -cf - . | zstd -3 -T4 -q -o "$WORK/layer.tar.zst"
  umount "$MNT"
  diffid=$(zstd -dc "$WORK/layer.tar.zst" | sha256sum | awk '{print $1}')
  ldig=$(sha256sum "$WORK/layer.tar.zst" | awk '{print $1}'); lsize=$(stat -c %s "$WORK/layer.tar.zst")
  python3 - "$WORK" "$diffid" "$ldig" "$lsize" "$ref" <<'PY'
import json, sys, hashlib
w, diffid, ldig, lsize, ref = sys.argv[1:]
cfg = json.load(open(f"{w}/src-config.json"))
n = len(cfg["rootfs"]["diff_ids"])
cfg["rootfs"]["diff_ids"] = ["sha256:" + diffid]
cfg["history"] = [{"created": cfg.get("created", "1970-01-01T00:00:00Z"), "created_by": "flatten: snapshotter-benchmark harness/flat_zst.sh",
                   "comment": f"{n} layers of {ref} merged into one zstd-3 layer"}]
cb = json.dumps(cfg, separators=(",", ":")).encode()
open(f"{w}/config.json", "wb").write(cb)
cd = hashlib.sha256(cb).hexdigest()
man = {"schemaVersion": 2, "mediaType": "application/vnd.oci.image.manifest.v1+json",
       "config": {"mediaType": "application/vnd.oci.image.config.v1+json", "digest": "sha256:" + cd, "size": len(cb)},
       "layers": [{"mediaType": "application/vnd.oci.image.layer.v1.tar+zstd", "digest": "sha256:" + ldig, "size": int(lsize)}]}
open(f"{w}/manifest.json", "w").write(json.dumps(man, separators=(",", ":")))
open(f"{w}/config.sha", "w").write(cd)
print(f"  원래 레이어 {n}개 -> 1개, diff_id sha256:{diffid[:12]}, 압축 {int(lsize)/1e9:.2f}GB")
PY
  up_blob "$repo" "$WORK/layer.tar.zst" "$ldig"
  up_blob "$repo" "$WORK/config.json" "$(cat "$WORK/config.sha")"
  curl -fsS -o /dev/null -X PUT -H "Content-Type: application/vnd.oci.image.manifest.v1+json" --data-binary @"$WORK/manifest.json" "http://$REG/v2/$repo/manifests/$tag-flatzst"
  ctr -n $NS images rm --sync "$src" >/dev/null 2>&1 || true; rm -rf "$WORK"
  echo "  $repo:$tag-flatzst 올림 ($(( $(date +%s) - t0 ))초)"
done
echo "flat_zst: ok"
