#!/usr/bin/env bash
# snapshotter-benchmark 무인 창 러너 (호스트 M4 에서 실행). 단계를 순서대로 돌린다.
#   1 기준선        스냅샷터 3 x 이미지 4 x 5회 (셀마다 콜드와 웜)
#   2 병렬 언팩     max_concurrent_unpacks 4, 스냅샷터 3 x 이미지 4 x 5회
#   3 무결성 옵션   set_immutable true, erofs 두 모드 x 이미지 4 x 5회
#   4 기준선 추가   1단계를 6~10회차로
# 회차가 바깥 루프다. 셀 결과 파일이 있으면 건너뛰므로 다시 띄우면 남은 것만 돈다.
# 앞 단계 실패율이 10% 를 넘으면 다음 단계를 열지 않는다. 마감(DEADLINE)을 넘기지 않는다.
# 끝나면 VM 을 정지한다. 실패로 멈추면 원인을 볼 수 있게 켜 둔다.
#
# 사용: DEADLINE="2026-10-06 08:00" BASE_ROUNDS_MAX=10 ./run_window.sh runs/window-1002 [단계 목록, 기본 "1 2 3 4"]
#   확장: BASE_ROUNDS_MAX=20, 단계 "1 2 3 4 5 6". 5 = 병렬 언팩 4와 무결성 6~10회차, 6 = 병렬 언팩 2와 8
set -uo pipefail
OUT_REL="$1"; STAGES="${2:-1 2 3 4}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; STUDY="$(cd "$DIR/.." && pwd)"
OUT="$STUDY/$OUT_REL"; mkdir -p "$OUT"
VMDIR="$STUDY/vm"
DL_EPOCH=$(date -j -f "%Y-%m-%d %H:%M" "${DEADLINE:-2026-10-06 08:00}" +%s)
ROUNDS_BASE="${ROUNDS_BASE:-5}"
IMAGES=(nginx:alpine cuda:13.3.1-cudnn-devel vllm-openai:v0.29.0-cu129 nemo:26.08)
[ -n "${IMAGES_OVERRIDE:-}" ] && read -ra IMAGES <<< "$IMAGES_OVERRIDE"   # 리허설용
CELL_TIMEOUT="${CELL_TIMEOUT:-5400}"
KEY="$VMDIR/.vagrant/machines/w1-erofs/virtualbox/private_key"
w1() { ssh -n -i "$KEY" -p 60281 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
         -o ServerAliveInterval=30 vagrant@127.0.0.1 "$@"; }
log() { echo "[$(date '+%m-%d %H:%M:%S')] $*" | tee -a "$OUT/progress.log"; }

# 이미지 크기에 따른 셀당 최대 예상 시간(초). 마감 판단용.
need_s() { case "$1" in nginx*) echo 120 ;; cuda*) echo 900 ;; vllm*) echo 1800 ;; nemo*) echo 3600 ;; esac; }

# 전제 검사
w1 "true" || { log "중단: 측정 노드 ssh 불가"; exit 1; }
w1 "sudo ctr version >/dev/null && uname -r | grep -q '^7\.' && mkfs.erofs --version | grep -q 1.9.4 && lsmod | grep -q erofs" \
  || { log "중단: 노드 전제 실패(containerd, 커널 7, erofs-utils 1.9.4, erofs 모듈)"; exit 1; }
for img in "${IMAGES[@]}"; do
  crane manifest --insecure "192.168.1.154:5000/$img" >/dev/null 2>&1 || { log "중단: 레지스트리에 $img 없음"; exit 1; }
done
avail=$(w1 "df -B1G --output=avail /var/lib/containerd | tail -1" | tr -d ' ')
[ "${avail:-0}" -ge 150 ] || { log "중단: 데이터 디스크 여유 ${avail}G"; exit 1; }
log "전제 검사 통과. 마감 $(date -r "$DL_EPOCH" '+%m-%d %H:%M'), 단계 [$STAGES], 디스크 여유 ${avail}G"

# run_cell <단계> <회차> <모드> <이미지> <immutable> <unpacks>
run_cell() {
  local st="$1" r="$2" m="$3" img="$4" imm="$5" unp="$6"
  local f="$OUT/stage$st/r$r/$m--${img//[:\/]/_}.json"
  [ -s "$f" ] && grep -q '"unpack_rc": 0' "$f" && return 0
  if [ $(( DL_EPOCH - $(date +%s) )) -lt "$(need_s "$img")" ]; then log "마감 임박. 셀 건너뜀: $f"; return 3; fi
  # 2026-10-06: 호스트 디스크 여유가 60GB 아래면 멈춘다(10/2 창에서 VM 차분 디스크가 호스트를 채운 사고)
  local hfree; hfree=$(df -g / | awk 'NR==2{print $4}')
  if [ "${hfree:-0}" -lt "${HOST_MIN_FREE_GB:-60}" ]; then log "호스트 디스크 여유 ${hfree}GB. 멈춘다: $f"; return 4; fi
  mkdir -p "$(dirname "$f")"
  local try res
  for try in 1 2; do
    res=$(w1 "sudo timeout $CELL_TIMEOUT erofs-cell $m $img $imm $unp" 2>>"$OUT/ssh.err" | tail -1)
    if echo "$res" | grep -q '"unpack_rc": 0' && echo "$res" | grep -q '"download_rc": 0'; then
      echo "$res" > "$f"
      log "  ok  s$st r$r $m $img dl=$(echo "$res" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d["download_s"],"up=",d["unpack_s"],"warm=",d["warm_s"])')"
      return 0
    fi
    log "  실패(시도 $try) s$st r$r $m $img: ${res:0:200}"
    echo "$res" > "$f.fail$try"; sleep 30
  done
  return 1
}

# run_stage <라벨> <결과 폴더 단계 이름> <회차 시작> <회차 끝> <모드 목록> <immutable> <unpacks>
run_stage() {
  local lb="$1" st="$2" r0="$3" r1="$4" modes="$5" imm="$6" unp="$7" total=0 fail=0 r m img rc
  [ -f "$OUT/.stage$lb.done" ] && { log "단계 $lb 이미 완료"; return 0; }
  log "== 단계 $st 시작 (회차 $r0~$r1, 모드 [$modes], immutable=$imm, unpacks=$unp)"
  for r in $(seq "$r0" "$r1"); do
    # 회차마다 모드 순서를 돌려 순서 효과를 줄인다
    # 2026-10-06: 회차마다 작업 디스크(VDI)를 빈 디스크로 다시 만든다. 지운 블록이 호스트로 돌아오지 않아 회차당 100GB 넘게 커진다
    if [ -z "${NO_SCRATCH_RESET:-}" ]; then
      local sr; sr=$("$DIR/scratch_reset.sh" 2>&1 | tail -1)
      log "  작업 디스크 재생성 s$st r$r: $sr"
      echo "$sr" | grep -q ': ok' || { log "단계 $st 작업 디스크 재생성 실패로 중단"; echo "$total $fail" > "$OUT/.stage$lb.partial"; return 2; }
    fi
    read -ra ML <<< "$modes"; local n=${#ML[@]} k=$(( (r - 1) % ${#ML[@]} ))
    local ord=("${ML[@]:$k}" "${ML[@]:0:$k}")
    for img in "${IMAGES[@]}"; do
      for m in "${ord[@]}"; do
        total=$((total+1)); run_cell "$st" "$r" "$m" "$img" "$imm" "$unp"; rc=$?
        [ $rc -eq 1 ] && fail=$((fail+1))
        [ $rc -eq 3 ] && { log "단계 $st 마감으로 중단 (셀 $total, 실패 $fail)"; echo "$total $fail" > "$OUT/.stage$lb.partial"; return 3; }
        [ $rc -eq 4 ] && { log "단계 $st 호스트 디스크 부족으로 중단"; echo "$total $fail" > "$OUT/.stage$lb.partial"; return 2; }
      done
    done
    log "-- 단계 $st 회차 $r 끝 (누적 셀 $total, 실패 $fail)"
    ( cd "$STUDY/.." && git add "snapshotter-benchmark/$OUT_REL" >/dev/null 2>&1 && git commit -qm "snapshotter-benchmark: $OUT_REL 단계 $st 회차 $r 진행 기록" >/dev/null 2>&1 \
      && env -u GITHUB_TOKEN git pull -q --rebase origin main >/dev/null 2>&1 && env -u GITHUB_TOKEN git push -q origin main >/dev/null 2>&1 ) || true
  done
  echo "$total $fail" > "$OUT/.stage$lb.result"
  if [ "$total" -gt 0 ] && [ $(( fail * 10 )) -gt "$total" ]; then log "단계 $lb 실패율 초과 ($fail/$total). 다음 단계를 열지 않는다"; return 2; fi
  touch "$OUT/.stage$lb.done"; log "== 단계 $lb 완료 (셀 $total, 실패 $fail)"; return 0
}

status=0
for st in $STAGES; do
  case "$st" in
    1) run_stage 1 1 1 "$ROUNDS_BASE" "overlayfs erofs-native erofs-tarindex" false 1 ;;
    2) run_stage 2 2 1 5 "overlayfs erofs-native erofs-tarindex" false 4 ;;
    3) run_stage 3 3 1 5 "erofs-native erofs-tarindex" true 1 ;;
    4) run_stage 4 1 6 "${BASE_ROUNDS_MAX:-10}" "overlayfs erofs-native erofs-tarindex" false 1 ;;   # 기준선 회차 추가(결과는 stage1 폴더)
    5) run_stage 5a 2 6 10 "overlayfs erofs-native erofs-tarindex" false 4 \
         && run_stage 5b 3 6 10 "erofs-native erofs-tarindex" true 1 ;;                          # 병렬 언팩 4와 무결성 6~10회차
    6) run_stage 6a u2 1 5 "overlayfs erofs-native erofs-tarindex" false 2 \
         && run_stage 6b u8 1 5 "overlayfs erofs-native erofs-tarindex" false 8 ;;               # 병렬 언팩 2와 8
  esac
  rc=$?
  [ $rc -eq 2 ] && { status=2; break; }
  [ $rc -eq 3 ] && break
done
w1 "sudo erofs-mode overlayfs >/dev/null" || true
log "== 러너 종료 (status=$status)"
if [ "$status" = 0 ] && [ -z "${NO_HALT:-}" ]; then
  ( cd "$VMDIR" && vagrant halt ) >> "$OUT/vagrant.log" 2>&1 && log "VM 정지" || log "VM 정지 실패"
else
  [ "$status" = 0 ] && log "VM 을 켜 둔다(NO_HALT)" || log "실패로 멈춤. VM 을 켜 둔다"
fi
( cd "$STUDY/.." && git add "snapshotter-benchmark/$OUT_REL" >/dev/null 2>&1 && git commit -qm "snapshotter-benchmark: $OUT_REL 러너 종료" >/dev/null 2>&1 \
  && env -u GITHUB_TOKEN git pull -q --rebase origin main >/dev/null 2>&1 && env -u GITHUB_TOKEN git push -q origin main >/dev/null 2>&1 ) || true
