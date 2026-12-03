#!/usr/bin/env bash
# snapshotter-benchmark 2단계 2차 필터 러너(2026-10-21). run_screen.sh 의 사본이며 바뀐 것은 조건 목록, 조건별 단계, 재시도, 마감이다.
# 설계: _INTERNAL_NOTES/filter2-research-1021/synthesis-v2.md(G1~G6), PLAN-snapshotters.md.
#   순회: 조건마다 (작업 디스크 재생성 -> snap2-disk 로 포트 3 디스크 준비 -> 조건별 단계).
#   기존 5개(overlayfs erofs devmapper blockfile zfs): vLLM 완주(G1, G3) -> CUDA 페이지 캐시 3회(G2). zfs 는 G4 콜드 절차 확인.
#   10-22 판정 2(adjudication2-g5-fable51.md): overlayfs, devmapper, zfs 는 그 뒤에 CUDA 와 NeMo 셀을 더 한다(G5 같은 밤 기준 값).
#   변형(overlayfs-xfs zfs-arc4g devmapper-xfs overlayfs-btrfs native-xfs): nginx -> CUDA -> 페이지 캐시 3회 -> vLLM -> NeMo. zfs-arc4g 는 G4.
#   btrfs 진단(btrfs-diag): CUDA 를 CRI 기본 통계 주기와 3600초로 1번씩, CRI 를 거치지 않는 ctr pull 1번, 끊고 다시 받기 1번.
#   G1 재시도: pull 셀이 실패하면 스냅샷터 디스크를 다시 만들고(완전 초기화) 1번 더 한다. 첫 실패 파일은 .failN 으로 남는다.
#   NeMo 는 감시 취소(Canceled)일 때만 다시 한다(그 밖의 실패는 시간이 90분 더 들어서). s0 nginx 가 실패하면 그 조건의 나머지를 건너뛴다.
#   DEADLINE(기본 10-23 03:00)이 지나면 남은 조건을 시작하지 않는다.
#   10-21 v3 판정 반영(_INTERNAL_NOTES/filter2-research-1021/adjudication-fable51.md): pull 셀 성공은 pull_rc 0 과 start_rc 0 이 모두일 때.
#   vLLM 셀은 VLLM_SPLIT=1(기본)이면 ctr content fetch 뒤 crictl pull 로 다운로드와 언팩을 나눠 잰다(A3). NeMo 재시도와 변형 조건 시작에
#   남은 시간 검사(마감까지 NeMo 재시도 5400초, 변형 60분, native-xfs 110분 미만이면 하지 않는다). blockfile 은 vLLM 셀 뒤 재포맷 없이
#   CUDA 셀을 1번 더(정리 누적, J4). 기준(overlayfs, erofs)의 vLLM 이 실패하면 "비교 보류" 를 기록한다. 순서는 V2 > V1 > V3 > V4 > 진단 > V5.
#   리허설에서 실패 경로를 보려면 TMO_OVERRIDE(초)로 셀 상한을 강제로 줄인다.
#   10-22: 일정이 하루 밀려 마감 기본값을 10-23 03:00 으로 바꿨다. 30초마다 호스트 부하와 전원을 host-load.txt 에 남기고,
#   배터리면 AC 가 돌아올 때까지 셀을 시작하지 않는다(10-08 배터리 전환 선례).
#   실패 파일 끝줄에 러너가 받은 종료 코드(runner_rc, 255 는 ssh 실패, 124 는 셀 상한)를 남기고 셀 시작 줄을 progress.log 에 남긴다(재실행 규칙 판정 J13).
# 사용: ./run_filter2.sh runs/screen2-1021 ["조건 목록"]
#   리허설: S0_IMG=nginx:alpine S1_IMG=nginx:alpine S2_IMG=nginx:alpine SV_IMG=nginx:alpine S3_IMG=nginx:alpine G3_W1=3 G3_W2=3 GC_CUT=1 \
#           NO_HALT=1 ./run_filter2.sh runs/screen2-reh-1021
set -uo pipefail
OUT_REL="$1"; CONDS="${2:-overlayfs erofs devmapper blockfile zfs zfs-arc4g overlayfs-xfs devmapper-xfs overlayfs-btrfs btrfs-diag native-xfs}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; STUDY="$(cd "$DIR/.." && pwd)"
OUT="$STUDY/$OUT_REL"; mkdir -p "$OUT"
VMDIR="$STUDY/vm"
DL_EPOCH=$(date -j -f "%Y-%m-%d %H:%M" "${DEADLINE:-2026-10-23 03:00}" +%s)
S0_IMG="${S0_IMG:-nginx:alpine}"; S1_IMG="${S1_IMG:-cuda:13.3.1-cudnn-devel}"; S2_IMG="${S2_IMG:-cuda:13.3.1-cudnn-devel}"
SV_IMG="${SV_IMG:-vllm-openai:v0.29.0-cu129}"; S3_IMG="${S3_IMG:-nemo:26.08}"
NODE_ENV="G3_W1=${G3_W1:-30} G3_W2=${G3_W2:-90}"
KEY="$VMDIR/.vagrant/machines/w1-erofs/virtualbox/private_key"
w1() { ssh -n -i "$KEY" -p 60281 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
         -o ServerAliveInterval=30 vagrant@127.0.0.1 "$@"; }
log() { echo "[$(date '+%m-%d %H:%M:%S')] $*" | tee -a "$OUT/progress.log"; }
# 호스트 부하와 전원(10-22). 시각, disk0(KB/t tps MB/s), CPU(us sy id), load 1/5/15, AC(1) 또는 배터리(0).
hostmon() { [ -s "$OUT/host-load.txt" ] || echo "time kbt tps mbs us sy id l1 l5 l15 ac" > "$OUT/host-load.txt"
  while :; do echo "$(date '+%m-%d %H:%M:%S') $(iostat -c 2 -w 1 | tail -1 | xargs) $(pmset -g batt | head -1 | grep -c 'AC Power')" >> "$OUT/host-load.txt"; sleep 29; done; }
ac_wait() { pmset -g batt | head -1 | grep -q "AC Power" && return 0
  log "  전원: 배터리. AC 가 돌아올 때까지 셀을 시작하지 않는다"; while ! pmset -g batt | head -1 | grep -q "AC Power"; do sleep 60; done; log "  전원: AC 로 돌아옴"; }
# 셀 상한(초). 이미지 이름으로 정한다(1차 러너와 같다). 페이지 캐시와 진단 셀은 CUDA 상한을 쓴다.
tmo() { [ -n "${TMO_OVERRIDE:-}" ] && { echo "$TMO_OVERRIDE"; return; }; case "$1" in nginx*) echo 600 ;; cuda*) echo 2400 ;; vllm*) echo 3600 ;; nemo*) echo 5400 ;; *) echo 2400 ;; esac; }
push() { ( cd "$STUDY/.." && git add "snapshotter-benchmark/$OUT_REL" >/dev/null 2>&1 && git commit -qm "snapshotter-benchmark: $OUT_REL $1" >/dev/null 2>&1 \
  && env -u GITHUB_TOKEN git pull -q --rebase origin main >/dev/null 2>&1 && env -u GITHUB_TOKEN git push -q origin main >/dev/null 2>&1 ) || true; }
is_base() { case "$1" in overlayfs|erofs|devmapper|blockfile|zfs) return 0 ;; *) return 1 ;; esac; }

# 전제 검사
w1 "true" || { log "중단: 측정 노드 ssh 불가"; exit 1; }
w1 "sudo ctr version >/dev/null && uname -r | grep -q '^7\.' && cmp -s /usr/local/bin/containerd /usr/local/bin/containerd.official && for b in snap2-disk snap2-mode snap2-pullcell snap2-pccheck snap2-zfscold snap2-ctrpull snap2-gcretry sgdisk zpool mkfs.btrfs mkfs.xfs dmsetup losetup; do command -v \$b >/dev/null || exit 1; done" \
  || { log "중단: 노드 전제 실패(containerd 공식 바이너리, 커널 7, snap2-* 와 디스크 도구)"; exit 1; }
for img in "$S0_IMG" "$S1_IMG" "$S2_IMG" "$SV_IMG" "$S3_IMG"; do
  crane manifest --insecure "192.168.1.154:5000/$img" >/dev/null 2>&1 || { log "중단: 레지스트리에 $img 없음"; exit 1; }
done
hostmon & HM=$!; trap 'kill $HM 2>/dev/null' EXIT
log "전제 검사 통과. 조건 [$CONDS], 이미지 s0=$S0_IMG s1=$S1_IMG pc=$S2_IMG vllm=$SV_IMG nemo=$S3_IMG, 노드 $NODE_ENV"

# cell <조건> <파일 이름> <노드 명령> <이미지> <시도 수> [추가 인자] [노드 환경]
# 성공 판정: pull 셀은 pull_rc 0, 페이지 캐시 셀은 first_read_kb, 그 밖은 "ok": true. 실패하면 디스크를 다시 만들고 다시 한다(G1).
cell() {
  local cond="$1" name="$2" cmd="$3" img="$4" tries="$5" arg="${6:-}" nenv="${7:-}" f res try
  f="$OUT/$cond/$name.json"; mkdir -p "$OUT/$cond"
  [ -s "$f" ] && return 0
  for try in $(seq 1 "$tries"); do
    ac_wait; log "  셀 시작 $cond $name(시도 $try)"
    res=$(w1 "sudo $NODE_ENV $nenv timeout $(tmo "$img") $cmd ${cond%-diag} $img $arg" 2>>"$OUT/ssh.err" | tail -1); local rc=$?   # pipefail 이라 ssh(또는 timeout 124) 종료 코드가 남는다
    pmset -g batt | head -1 | grep -q "AC Power" || log "  전원: $cond $name 셀이 끝날 때 배터리(구간은 host-load.txt)"
    local good=0
    if [ "$cmd" = snap2-pullcell ]; then echo "$res" | grep -q '"pull_rc": 0' && echo "$res" | grep -q '"start_rc": 0' && good=1
    else echo "$res" | grep -qE '"first_read_kb"|"ok": true' && good=1; fi
    if [ "$good" = 1 ] && ! echo "$res" | grep -q '"error"'; then
      echo "$res" > "$f"; log "  ok  $cond $name ${res:0:230}"; return 0
    fi
    { echo "$res"; echo "{\"runner_rc\": $rc, \"t_end\": \"$(date '+%m-%d %H:%M:%S')\"}"; } > "$f.fail$try"; log "  실패(시도 $try, rc=$rc) $cond $name: ${res:0:300}"
    if [ "$try" -lt "$tries" ]; then
      dr=$(w1 "sudo snap2-disk ${cond%-diag}" 2>&1 | tail -1); log "  재시도 전 디스크 다시 만들기: $dr"; sleep 10
    fi
  done
  return 1
}
# NeMo 는 감시 취소일 때만 다시 한다
nemo_cell() {
  local cond="$1"
  cell "$cond" s3-nemo snap2-pullcell "$S3_IMG" 1 && return 0
  if [ $((DL_EPOCH - $(date +%s))) -lt 5400 ]; then log "  NeMo 재시도 안 함(마감까지 5400초 미만)"; return 1; fi
  if grep -q 'Canceled' "$OUT/$cond/s3-nemo.json.fail1" 2>/dev/null && ! grep -q '"disk_guard": 1' "$OUT/$cond/s3-nemo.json.fail1"; then
    mv "$OUT/$cond/s3-nemo.json.fail1" "$OUT/$cond/s3-nemo.json.fail1-canceled"
    dr=$(w1 "sudo snap2-disk $cond" 2>&1 | tail -1); log "  NeMo 감시 취소로 1번 더(디스크 다시 만들기: $dr)"
    cell "$cond" s3-nemo snap2-pullcell "$S3_IMG" 1 && return 0
  fi
  return 1
}

status=0
for cond in $CONDS; do
  [ -f "$OUT/$cond/.done" ] && { log "$cond 이미 끝남"; continue; }
  [ "$(date +%s)" -lt "$DL_EPOCH" ] || { log "마감 지남. $cond 부터 남은 조건을 시작하지 않는다"; status=3; break; }
  left=$((DL_EPOCH - $(date +%s))); need=0
  is_base "$cond" || need=3600; [ "$cond" = native-xfs ] && need=6600
  [ "$left" -ge "$need" ] || { log "$cond 시작 안 함(마감까지 ${left}초, 필요 ${need}초)"; status=3; continue; }
  hfree=$(df -g / | awk 'NR==2{print $4}')
  if [ "${hfree:-0}" -lt "${HOST_MIN_FREE_GB:-40}" ]; then log "호스트 디스크 여유 ${hfree}GB. 멈춘다"; status=2; break; fi
  log "== $cond 시작 (호스트 여유 ${hfree}GB)"
  if [ -z "${NO_SCRATCH_RESET:-}" ]; then
    sr=$("$DIR/scratch_reset.sh" 2>&1 | tail -1); log "  작업 디스크 재생성: $sr"
    echo "$sr" | grep -q ': ok' || { log "작업 디스크 재생성 실패로 중단"; status=2; break; }
  fi
  mkdir -p "$OUT/$cond"
  dr=$(w1 "sudo snap2-disk ${cond%-diag}" 2>&1 | tail -1); log "  디스크 준비: $dr"; echo "$dr" > "$OUT/$cond/disk.txt"
  if ! echo "$dr" | grep -q 'snap-disk: ok'; then mv "$OUT/$cond/disk.txt" "$OUT/$cond/disk.fail"; log "$cond 디스크 준비 실패. 다음 조건으로"; push "$cond 디스크 준비 실패"; continue; fi
  if [ "$cond" = btrfs-diag ]; then
    cell "$cond" d1-cuda-cri-default snap2-pullcell "$S1_IMG" 1 "" "DELAYED=0" || true
    cell "$cond" d2-cuda-cri-stats3600 snap2-pullcell "$S1_IMG" 1 "" "DELAYED=0 STATS_PERIOD=3600" || true
    cell "$cond" d3-cuda-ctr-nsdiag snap2-ctrpull "$S1_IMG" 1 || true
    cell "$cond" d4-cuda-cut-repull snap2-gcretry "$S1_IMG" 1 "${GC_CUT:-40}" || true
  elif is_base "$cond"; then
    if ! cell "$cond" s2v-vllm snap2-pullcell "$SV_IMG" 2 "" "SPLIT=${VLLM_SPLIT:-1}"; then
      case "$cond" in overlayfs|erofs) log "  기준 조건 $cond 의 vLLM 실패: 비교 보류(저자 확인)"; echo "기준 조건 vLLM 실패" > "$OUT/$cond/BASELINE_FAIL" ;; esac
    fi
    [ "$cond" = blockfile ] && { cell "$cond" g3b-cuda-2nd-cycle snap2-pullcell "$S1_IMG" 1 || true; }
    for r in 1 2 3; do cell "$cond" "g2-pc-r$r" snap2-pccheck "$S2_IMG" 2 || true; done
    [ "$cond" = zfs ] && { cell "$cond" g4-zfscold snap2-zfscold "$S2_IMG" 1 || true; }
    case "$cond" in overlayfs|devmapper|zfs)   # 10-22 판정 2(G5 같은 밤 기준 값): 짝이 있는 기준 3개만 CUDA 와 NeMo 를 더 돈다
      cell "$cond" s1-cuda snap2-pullcell "$S1_IMG" 2 || true
      nemo_cell "$cond" || true ;;
    esac
  else
    if ! cell "$cond" s0-nginx snap2-pullcell "$S0_IMG" 2; then log "$cond s0 실패. 나머지 단계를 건너뛴다"; push "$cond s0 실패"; continue; fi
    cell "$cond" s1-cuda snap2-pullcell "$S1_IMG" 2 || true
    for r in 1 2 3; do cell "$cond" "g2-pc-r$r" snap2-pccheck "$S2_IMG" 2 || true; done
    [ "$cond" = zfs-arc4g ] && { cell "$cond" g4-zfscold snap2-zfscold "$S2_IMG" 1 || true; }
    cell "$cond" s2v-vllm snap2-pullcell "$SV_IMG" 2 "" "SPLIT=${VLLM_SPLIT:-1}" || true
    nemo_cell "$cond" || true
  fi
  touch "$OUT/$cond/.done"; log "== $cond 끝"; push "$cond 끝"
done
w1 "sudo erofs-mode-c overlayfs off >/dev/null" || true
log "== 러너 종료 (status=$status)"
if { [ "$status" = 0 ] || [ "$status" = 3 ]; } && [ -z "${NO_HALT:-}" ]; then   # 3 = 마감으로 남은 조건을 건너뜀. 이때도 VM 을 정지한다
  ( cd "$VMDIR" && vagrant halt w1-erofs reg-erofs ) >> "$OUT/vagrant.log" 2>&1 && log "VM 정지" || log "VM 정지 실패"
else
  [ "$status" = 0 ] && log "VM 을 켜 둔다(NO_HALT)" || log "실패로 멈춤. VM 을 켜 둔다"
fi
push "러너 종료"
