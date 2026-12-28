#!/usr/bin/env bash
# snapshotter-benchmark 캐시 축 러너(2026-10-12). run_window.sh 의 사본이며 바뀐 것은 셀과 단계다.
#   셀: erofs-pullcell <mode> <cache> <image> (콜드에서 crictl pull 하나를 끝까지). 조건 O=overlayfs 캐시 끔,
#       N=erofs 네이티브 캐시 끔, C=erofs 네이티브 캐시 켬(/var/lib/erofs-cache 에 네 이미지 전부).
#   단계 c1: O N C x 이미지 4 x 회차 ROUNDS_C(기본 10). 단계 cb: 캐시 만들기 비용(cache-build), 이미지마다 CB_REPS(기본 3)회,
#       작업 디스크의 /var/lib/containerd/cbuild 에 만들고 지운다(본 캐시는 건드리지 않는다).
# 캐시 셀(C)은 캐시에서 온 스냅샷이 0 이면 실패로 센다(캐시가 안 붙은 채 도는 것을 막는다).
# 사용: DEADLINE="2026-10-13 08:00" ./run_cache.sh runs/cache-1012 ["c1 cb"]
set -uo pipefail
OUT_REL="$1"; STAGES="${2:-c1 cb}"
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

# run_cell <단계> <회차> <조건 O|N|C> <이미지>
run_cell() {
  local st="$1" r="$2" cond="$3" img="$4" m c
  case "$cond" in O) m=overlayfs; c=off ;; N) m=erofs-native; c=off ;; C) m=erofs-native; c=on ;; F) m=erofs-native; c=fsverity ;; D) m=erofs-native; c=dmverity ;; L) m=erofs-native; c=lz4hc ;; Z) m=erofs-native; c=zstd ;; K) m=erofs-native; c=cache-lz4hc ;; Q) m=erofs-native; c=cache-zstd ;; esac
  local f="$OUT/stage$st/r$r/$cond--${img//[:\/]/_}.json"
  [ -s "$f" ] && grep -q '"pull_rc": 0' "$f" && return 0
  if [ $(( DL_EPOCH - $(date +%s) )) -lt "$(need_s "$img")" ]; then log "마감 임박. 셀 건너뜀: $f"; return 3; fi
  local hfree; hfree=$(df -g / | awk 'NR==2{print $4}')
  if [ "${hfree:-0}" -lt "${HOST_MIN_FREE_GB:-60}" ]; then log "호스트 디스크 여유 ${hfree}GB. 멈춘다: $f"; return 4; fi
  mkdir -p "$(dirname "$f")"
  local try res
  for try in 1 2; do
    res=$(w1 "sudo timeout $CELL_TIMEOUT erofs-pullcell $m $c $img 1" 2>>"$OUT/ssh.err" | tail -1)
    if echo "$res" | grep -q '"pull_rc": 0' && { case "$cond" in C|K|Q) ! echo "$res" | grep -q '"cache_sourced_snapshots": 0,' ;; *) true ;; esac; } && { [ "$cond" != F ] || ! echo "$res" | grep -q '"fsverity_files": 0,'; } && { [ "$cond" != D ] || ! echo "$res" | grep -q '"dmverity_sidecars": 0,'; }; then
      echo "$res" > "$f"
      log "  ok  s$st r$r $cond $img $(echo "$res" | python3 -c 'import sys,json;d=json.load(sys.stdin);print("pull=",d["pull_s"],"rx=",d["pull_rx_bytes"],"cache=",d["cache_sourced_snapshots"],"start=",d.get("start_s"),"lib=",d.get("libread_s"),"torch=",d.get("torchread_s"),"import=",d.get("import_torch_s"),"del=",d.get("del_rmi_s"),"ino=",d.get("inodes_after_pull"))')"
      return 0
    fi
    log "  실패(시도 $try) s$st r$r $cond $img: ${res:0:200}"
    echo "$res" > "$f.fail$try"; sleep 30
  done
  return 1
}

# run_build <회차>: 이미지마다 캐시 만들기 1회(작업 디스크에 만들고 지운다)
# 2026-10-13: 캐시 만들기는 회차마다 작업 디스크를 다시 만들고 셀마다 호스트 디스크 여유를 본다(10/12 밤 작업 VDI 가 345GB 까지 커져
# 호스트 여유 3GB, 3회차 I/O 오류. run_cell 에만 있던 두 장치를 여기에 빠뜨렸다)
run_build() {
  local r="$1" img f res sr hfree
  sr=$("$DIR/scratch_reset.sh" 2>&1 | tail -1); log "  작업 디스크 재생성 cb r$r: $sr"; echo "$sr" | grep -q ': ok' || return 2
  for img in "${IMAGES[@]}"; do
    hfree=$(df -g / | awk 'NR==2{print $4}')
    if [ "${hfree:-0}" -lt "${HOST_MIN_FREE_GB:-60}" ]; then log "호스트 디스크 여유 ${hfree}GB. 캐시 만들기를 멈춘다"; return 2; fi
    f="$OUT/stagecb/r$r/${img//[:\/]/_}.json"; [ -s "$f" ] && grep -q '"build_rc":0' "$f" && continue
    if [ $(( DL_EPOCH - $(date +%s) )) -lt $(( $(need_s "$img") * 4 )) ]; then log "마감 임박. 캐시 만들기 건너뜀: $f"; return 3; fi
    mkdir -p "$(dirname "$f")"
    res=$(w1 "sudo rm -rf /var/lib/containerd/cbuild; sudo timeout 7200 cache-build $img /var/lib/containerd/cbuild; sudo rm -rf /var/lib/containerd/cbuild" 2>>"$OUT/ssh.err" | tail -1)
    echo "$res" > "$f"; log "  build r$r $img ${res:0:160}"
  done
}

# run_stage <라벨> <결과 폴더 단계 이름> <회차 시작> <회차 끝> <조건 목록>
run_stage() {
  local lb="$1" st="$2" r0="$3" r1="$4" modes="$5" total=0 fail=0 r m img rc
  [ -f "$OUT/.stage$lb.done" ] && { log "단계 $lb 이미 완료"; return 0; }
  log "== 단계 $st 시작 (회차 $r0~$r1, 조건 [$modes])"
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
    local first_img=1
    for img in "${IMAGES[@]}"; do
      # 2026-10-13: RESET_PER_IMAGE=1 이면 이미지마다 작업 디스크를 다시 만든다(C 축 한 회차에서 VDI 가 134GB 까지 커져 호스트 여유 60GB 아래로 멈춤)
      if [ -n "${RESET_PER_IMAGE:-}" ] && [ "$first_img" = 0 ] && [ -z "${NO_SCRATCH_RESET:-}" ]; then
        local sr2; sr2=$("$DIR/scratch_reset.sh" 2>&1 | tail -1); log "  작업 디스크 재생성 s$st r$r $img: $sr2"
        echo "$sr2" | grep -q ': ok' || { log "단계 $st 작업 디스크 재생성 실패로 중단"; return 2; }
      fi; first_img=0
      for m in "${ord[@]}"; do
        total=$((total+1)); run_cell "$st" "$r" "$m" "$img"; rc=$?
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
    c1) run_stage c1 c1 1 "${ROUNDS_C:-10}" "O N C" ;;
    v1) run_stage v1 v1 1 "${ROUNDS_V:-5}" "N F D" ;;
    z1) run_stage z1 z1 1 "${ROUNDS_Z:-5}" "N L Z" ;;   # 2026-10-14 압축 EROFS 블롭: 압축 없음, lz4hc, zstd
    cbz) for algo in lz4hc zstd; do for img in "${IMAGES[@]}"; do   # 2026-10-14 압축 캐시 만들기(1회씩, /var/lib/erofs-cache2/<algo>)
           f="$OUT/stagecbz/$algo/${img//[:\/]/_}.json"; [ -s "$f" ] && grep -q '"build_rc":0' "$f" && continue; mkdir -p "$(dirname "$f")"
           # 2026-10-15: 10/14 밤 이 단계에 호스트 디스크 검사와 작업 디스크 재생성이 없어 호스트 여유가 2GB 까지 떨어졌다. 이미지마다 둘 다 한다
           hfree=$(df -g / | awk 'NR==2{print $4}'); [ "${hfree:-0}" -ge "${HOST_MIN_FREE_GB:-60}" ] || { log "호스트 디스크 여유 ${hfree}GB. 압축 캐시 만들기를 멈춘다"; status=2; break 2; }
           log "  작업 디스크 재생성 cbz $algo $img: $("$DIR/scratch_reset.sh" 2>&1 | tail -1)"
           res=$(w1 "sudo timeout 7200 cache-build $img /var/lib/erofs-cache2/$algo $algo" 2>>"$OUT/ssh.err" | tail -1); echo "$res" > "$f"; log "  build $algo $img ${res:0:170}"
         done; done; [ "${status:-0}" = 2 ] && break; continue ;;
    cz) run_stage cz cz 1 "${ROUNDS_CZ:-5}" "C K Q" ;;   # 2026-10-14 압축 캐시: 압축 없는 캐시, lz4hc 캐시, zstd 캐시   # 2026-10-13 C 무결성 축: 무결성 없음, fs-verity, dm-verity
    cb) rc=0; for r in $(seq 1 "${CB_REPS:-3}"); do run_build "$r" || { rc=$?; break; }; done; [ $rc -eq 2 ] && { status=2; break; }; [ $rc -eq 3 ] && break; continue ;;
  esac
  rc=$?
  [ $rc -eq 2 ] && { status=2; break; }
  [ $rc -eq 3 ] && break
done
w1 "sudo erofs-mode-c overlayfs off >/dev/null" || true
log "== 러너 종료 (status=$status)"
if [ "$status" = 0 ] && [ -z "${NO_HALT:-}" ]; then
  ( cd "$VMDIR" && vagrant halt ) >> "$OUT/vagrant.log" 2>&1 && log "VM 정지" || log "VM 정지 실패"
else
  [ "$status" = 0 ] && log "VM 을 켜 둔다(NO_HALT)" || log "실패로 멈춤. VM 을 켜 둔다"
fi
( cd "$STUDY/.." && git add "snapshotter-benchmark/$OUT_REL" >/dev/null 2>&1 && git commit -qm "snapshotter-benchmark: $OUT_REL 러너 종료" >/dev/null 2>&1 \
  && env -u GITHUB_TOKEN git pull -q --rebase origin main >/dev/null 2>&1 && env -u GITHUB_TOKEN git push -q origin main >/dev/null 2>&1 ) || true
