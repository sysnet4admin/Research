#!/usr/bin/env bash
# snapshotter-benchmark 2단계 1차 선별 러너(2026-10-20). run_cache.sh 의 사본이며 바뀐 것은 셀, 단계, 순회 단위다.
#   순회: 후보마다 (작업 디스크 재생성 -> snap-disk 로 포트 3 디스크 준비 -> s0 nginx -> s1 CUDA -> s2 페이지 캐시 간이 확인 -> s3 NeMo).
#   s0 이 실패하면 그 후보의 나머지 단계를 건너뛰고 다음 후보로 간다. 실패도 결과라 파일로 남긴다.
#   native 는 디스크가 차서 실패할 수 있으므로 재시도하지 않는다(저자 결정: 디스크 보호에 맡긴다). 순서 맨 끝에 둔다.
#   2026-10-20 사전 점검: NeMo 셀은 재시도하지 않는다(시간 상한 90분 x 2회가 되면 창이 새벽을 넘는다). DEADLINE(기본 10-21 02:00)이
#   지나면 남은 후보를 시작하지 않는다.
# 계획: PLAN-snapshotters.md. 사용: ./run_screen.sh runs/screen-1020 ["후보 목록"]
#   리허설: S1_IMG=nginx:alpine S2_IMG=nginx:alpine S3_IMG=nginx:alpine NO_HALT=1 ./run_screen.sh runs/screen-reh-1020
set -uo pipefail
OUT_REL="$1"; CANDS="${2:-overlayfs erofs btrfs devmapper blockfile zfs native}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; STUDY="$(cd "$DIR/.." && pwd)"
OUT="$STUDY/$OUT_REL"; mkdir -p "$OUT"
VMDIR="$STUDY/vm"
DL_EPOCH=$(date -j -f "%Y-%m-%d %H:%M" "${DEADLINE:-2026-10-21 02:00}" +%s)
S0_IMG="${S0_IMG:-nginx:alpine}"; S1_IMG="${S1_IMG:-cuda:13.3.1-cudnn-devel}"; S2_IMG="${S2_IMG:-cuda:13.3.1-cudnn-devel}"; S3_IMG="${S3_IMG:-nemo:26.08}"
KEY="$VMDIR/.vagrant/machines/w1-erofs/virtualbox/private_key"
w1() { ssh -n -i "$KEY" -p 60281 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
         -o ServerAliveInterval=30 vagrant@127.0.0.1 "$@"; }
log() { echo "[$(date '+%m-%d %H:%M:%S')] $*" | tee -a "$OUT/progress.log"; }
tmo() { case "$1" in nginx*) echo 600 ;; cuda*) echo 2400 ;; vllm*) echo 3600 ;; nemo*) echo 5400 ;; esac; }
push() { ( cd "$STUDY/.." && git add "snapshotter-benchmark/$OUT_REL" >/dev/null 2>&1 && git commit -qm "snapshotter-benchmark: $OUT_REL $1" >/dev/null 2>&1 \
  && env -u GITHUB_TOKEN git pull -q --rebase origin main >/dev/null 2>&1 && env -u GITHUB_TOKEN git push -q origin main >/dev/null 2>&1 ) || true; }

# 전제 검사
w1 "true" || { log "중단: 측정 노드 ssh 불가"; exit 1; }
w1 "sudo ctr version >/dev/null && uname -r | grep -q '^7\.' && cmp -s /usr/local/bin/containerd /usr/local/bin/containerd.official && for b in snap-disk snap-mode snap-pullcell snap-pccheck sgdisk zpool mkfs.btrfs mkfs.xfs dmsetup; do command -v \$b >/dev/null || exit 1; done" \
  || { log "중단: 노드 전제 실패(containerd 공식 바이너리, 커널 7, snap-* 와 디스크 도구)"; exit 1; }
for img in "$S0_IMG" "$S1_IMG" "$S2_IMG" "$S3_IMG"; do
  crane manifest --insecure "192.168.1.154:5000/$img" >/dev/null 2>&1 || { log "중단: 레지스트리에 $img 없음"; exit 1; }
done
log "전제 검사 통과. 후보 [$CANDS], 이미지 s0=$S0_IMG s1=$S1_IMG s2=$S2_IMG s3=$S3_IMG"

# cell <후보> <단계 파일 이름> <명령> <이미지> <시도 수>
cell() {
  local cand="$1" name="$2" cmd="$3" img="$4" tries="$5" f res try
  f="$OUT/$cand/$name.json"; mkdir -p "$OUT/$cand"
  [ -s "$f" ] && return 0
  for try in $(seq 1 "$tries"); do
    res=$(w1 "sudo timeout $(tmo "$img") $cmd $cand $img" 2>>"$OUT/ssh.err" | tail -1)
    if echo "$res" | grep -qE '"pull_rc": 0|"first_read_kb"' && ! echo "$res" | grep -q '"error"'; then
      echo "$res" > "$f"; log "  ok  $cand $name ${res:0:230}"; return 0
    fi
    echo "$res" > "$f.fail$try"; log "  실패(시도 $try) $cand $name: ${res:0:300}"; sleep 20
  done
  return 1
}

status=0
for cand in $CANDS; do
  [ -f "$OUT/$cand/.done" ] && { log "$cand 이미 끝남"; continue; }
  [ "$(date +%s)" -lt "$DL_EPOCH" ] || { log "마감 지남. $cand 부터 남은 후보를 시작하지 않는다"; status=3; break; }
  hfree=$(df -g / | awk 'NR==2{print $4}')
  if [ "${hfree:-0}" -lt "${HOST_MIN_FREE_GB:-40}" ]; then log "호스트 디스크 여유 ${hfree}GB. 멈춘다"; status=2; break; fi
  log "== $cand 시작 (호스트 여유 ${hfree}GB)"
  if [ -z "${NO_SCRATCH_RESET:-}" ]; then
    sr=$("$DIR/scratch_reset.sh" 2>&1 | tail -1); log "  작업 디스크 재생성: $sr"
    echo "$sr" | grep -q ': ok' || { log "작업 디스크 재생성 실패로 중단"; status=2; break; }
  fi
  mkdir -p "$OUT/$cand"
  dr=$(w1 "sudo snap-disk $cand" 2>&1 | tail -1); log "  디스크 준비: $dr"
  if ! echo "$dr" | grep -q 'snap-disk: ok'; then echo "$dr" > "$OUT/$cand/disk.fail"; log "$cand 디스크 준비 실패. 다음 후보로"; push "$cand 디스크 준비 실패"; continue; fi
  tries=2; [ "$cand" = native ] && tries=1
  if ! cell "$cand" s0-nginx snap-pullcell "$S0_IMG" "$tries"; then log "$cand s0 실패. 나머지 단계를 건너뛴다"; push "$cand s0 실패"; continue; fi
  cell "$cand" s1-cuda snap-pullcell "$S1_IMG" "$tries" || true
  cell "$cand" s2-pagecache snap-pccheck "$S2_IMG" "$tries" || true
  cell "$cand" s3-nemo snap-pullcell "$S3_IMG" 1 || true
  touch "$OUT/$cand/.done"; log "== $cand 끝"; push "$cand 끝"
done
w1 "sudo erofs-mode-c overlayfs off >/dev/null" || true
log "== 러너 종료 (status=$status)"
if { [ "$status" = 0 ] || [ "$status" = 3 ]; } && [ -z "${NO_HALT:-}" ]; then   # 3 = 마감으로 남은 후보를 건너뜀. 이때도 VM 을 정지한다
  ( cd "$VMDIR" && vagrant halt w1-erofs reg-erofs ) >> "$OUT/vagrant.log" 2>&1 && log "VM 정지" || log "VM 정지 실패"
else
  [ "$status" = 0 ] && log "VM 을 켜 둔다(NO_HALT)" || log "실패로 멈춤. VM 을 켜 둔다"
fi
push "러너 종료"
