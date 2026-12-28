#!/usr/bin/env bash
# GCP amd64 측정 러너(2026-10-13, VM 안에서 root 로 실행). 결과 /root/gcp-1013. 끝나면 DONE 파일을 만든다.
#  1 원인 확인: vLLM amd64 의 가장 큰 레이어를 받아 디렉터리 항목 수를 세고, 압축 풀기만(A), mkfs.erofs --tar=f(B, differ 와 같은 옵션),
#    tar 풀기(C) 시간을 잰다. 합성 tar(한 디렉터리 1만/4만/7만, 7만을 70 디렉터리로)로 mkfs.erofs 시간을 잰다.
#  2 캐시 만들기: vLLM, NeMo 를 /var/lib/erofs-cache 로 1회씩(cache-build-gcp).
#  3 pull 셀: 조건 O N C x 이미지 vLLM, NeMo x 3회(erofs-pullcell-gcp). 회차마다 조건 순서를 돌린다.
set -uo pipefail
OUT=/root/gcp-1013; mkdir -p "$OUT"; W=/var/lib/containerd/gcpwork
log() { echo "[$(date '+%m-%d %H:%M:%S')] $*" | tee -a "$OUT/progress.log"; }
now() { date +%s.%N; }
el() { python3 -c "print(round($2-$1,3))"; }
fresh() { rm -rf "$W/x" "$W/layer.erofs"; sync; echo 3 > /proc/sys/vm/drop_caches; sleep 2; }
log "시작 $(uname -r) $(nproc)cpu"
# 1
mkdir -p "$W"
python3 /tmp/layer_check.py "$W/layer.tar.gz" > "$OUT/layer.json" 2>"$OUT/layer.err" && log "레이어: $(cat "$OUT/layer.json")" || log "레이어 받기 실패"
if [ -s "$W/layer.tar.gz" ]; then
  for k in 1 2; do
    fresh; a=$(now); zcat "$W/layer.tar.gz" > /dev/null; b=$(now)
    fresh; c=$(now); zcat "$W/layer.tar.gz" | mkfs.erofs --tar=f --aufs --quiet -Enoinline_data -b4096 -T0 --mkfs-time --sort=none "$W/layer.erofs"; sync; d=$(now)
    fresh; mkdir -p "$W/x"; e=$(now); zcat "$W/layer.tar.gz" | tar -x --numeric-owner -C "$W/x"; sync; f=$(now)
    echo "{\"rep\":$k,\"A_zcat_s\":$(el $a $b),\"B_mkfs_s\":$(el $c $d),\"C_tar_s\":$(el $e $f)}" | tee -a "$OUT/layer_abc.jsonl" >/dev/null
    log "레이어 시간 r$k $(tail -1 "$OUT/layer_abc.jsonl")"
  done
fi
fresh; rm -f "$W/layer.tar.gz"
cd "$W"
for spec in "one10k 1 10000" "one40k 1 40000" "one70k 1 70000" "spread70k 70 1000"; do
  set -- $spec
  python3 - "$@" <<'P'
import tarfile,io,sys
name,nd,nf=sys.argv[1],int(sys.argv[2]),int(sys.argv[3])
with tarfile.open(name+'.tar','w') as t:
    for d in range(nd):
        di=tarfile.TarInfo(f'd{d}'); di.type=tarfile.DIRTYPE; di.mode=0o755; t.addfile(di)
        for f in range(nf):
            b=b'x'*2048; ti=tarfile.TarInfo(f'd{d}/kernel_{f:08d}.cubin'); ti.size=len(b); t.addfile(ti,io.BytesIO(b))
P
  sync; echo 3 > /proc/sys/vm/drop_caches; s=$(now); mkfs.erofs --tar=f --aufs --quiet -Enoinline_data -b4096 -T0 --mkfs-time --sort=none $1.erofs < $1.tar; e=$(now)
  echo "$1 디렉터리 $2 x 파일 $3: $(el $s $e)s" >> "$OUT/dirsize-synthetic.txt"; rm -f $1.tar $1.erofs
done
log "합성: $(tr '\n' ';' < "$OUT/dirsize-synthetic.txt")"
cd /; rm -rf "$W"
# 2
for img in vllm-openai:v0.29.0-cu129 nemo:26.08; do
  r=$(cache-build-gcp "$img" /var/lib/erofs-cache | tail -1); echo "$r" >> "$OUT/cache-build.jsonl"; log "캐시 $img ${r:0:220}"
done
log "캐시 블롭 $(find /var/lib/erofs-cache -name '*.erofs' | wc -l)개, $(du -sh /var/lib/erofs-cache | cut -f1)"
# 3
for r in 1 2 3; do
  ML=(O N C); k=$(( (r - 1) % 3 )); ord=("${ML[@]:$k}" "${ML[@]:0:$k}")
  for img in vllm-openai:v0.29.0-cu129 nemo:26.08; do for cond in "${ord[@]}"; do
    case $cond in O) m=overlayfs; c=off ;; N) m=erofs-native; c=off ;; C) m=erofs-native; c=on ;; esac
    f="$OUT/cells/r$r/$cond--${img//[:\/]/_}.json"; mkdir -p "$(dirname "$f")"
    timeout 3600 erofs-pullcell-gcp $m $c "$img" 1 | tail -1 > "$f"
    log "  r$r $cond $img $(python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print("pull=",d["pull_s"],"rc=",d["pull_rc"],"rx=",d["pull_rx_bytes"],"cache=",d["cache_sourced_snapshots"],"torch=",d["torchread_s"],"del=",d["del_rmi_s"])' "$f" 2>&1 | tail -1)"
  done; done
done
erofs-mode-c overlayfs off >/dev/null
log "끝"; touch "$OUT/DONE"
