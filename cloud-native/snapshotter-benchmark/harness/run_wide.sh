#!/usr/bin/env bash
# run_zstd.sh 의 사본(2026-12-04 밤, 무인 창: 스냅샷터 전 조건 zstd, 병렬 언팩, Go 변환기, 레이어 1개 zstd 이미지). 바뀐 것:
#   (1) 조건 이름은 <스냅샷터>[-gomain][-zst|-flatzst][-p4] 다. 셀은 snap4-pullcell(모드 snap4-mode)이다.
#       -gomain 은 main 바이너리와 Go 변환기, -zst 는 <태그>-zst 이미지, -flatzst 는 레이어 1개로 합친 <태그>-flatzst 이미지(harness/flat_zst.sh),
#       -p4 는 max_concurrent_unpacks 4. 디스크 준비(snap2-disk)에는 첫 토막(스냅샷터)만 넘긴다.
#   (2) 전제 검사는 조건마다 필요한 태그만 레지스트리에서 본다. 나머지는 run_zstd 와 같다.
# run_ctrdmain.sh 의 사본(2026-12-04, gzip 레이어 대 zstd 레이어 언팩 비교). 바뀐 것:
#   (1) 조건 이름이 -zst 로 끝나면(overlayfs-zst, erofs-zst) 셀 이미지를 같은 이름의 -zst 태그로 받는다(harness/zstd_convert.py 로 만든 zstd-3 레이어).
#       모드와 디스크 준비에는 조건 이름의 앞부분만 넘어간다(snap3-mode 는 -zst 조건을 공식 2.4.1 로 돌린다).
#   (2) 전제 검사에서 -zst 태그도 레지스트리에 있는지 본다. 나머지는 run_ctrdmain 과 같다.
# 원래 설명(run_ctrdmain.sh): run_focus4.sh 의 사본(2026-12-02, containerd main 의 erofs Go 변환기). 바뀐 것:
#   (1) 셀은 snap3-pullcell(모드는 snap3-mode)이다. 조건 erofs(공식 2.4.1), erofs-main(main, mkfs.erofs), erofs-gomain(main, Go 변환기).
#       시작할 때 snap3-pullcell, snap3-mode, snap2-disk 와 main 바이너리(MAIN_BIN -> 노드 /usr/local/bin/containerd.main)를 설치한다.
#   (2) 디스크 준비(snap2-disk)에는 조건 이름의 앞부분(erofs)만 넘긴다. 세 조건 모두 ext4 작업 디스크로 같다.
#   (3) SKIP_NEMO=1 이면 NeMo 셀을 건너뛴다.
#   (4) 끝날 때 노드 containerd 를 공식 바이너리로 되돌린다.
#   나머지(회차 회전, 셀 분류, 재실행 규칙, 게이트, 마감)는 4차와 같다. 결과 이름은 "main @ <커밋>, 2.5 출시 전"이고 정식판 결과로 쓰지 않는다.
# 원래 설명:
# run_focus3.sh 의 사본(2026-10-26, 4차). 설계는 4차 설계 노트(비공개) 와 판정 7. 바뀐 것:
#   (1) 셀은 snap2-pullcell4(기록만 더한 사본)를 부른다. 시작할 때 harness 의 snap2-pullcell4.sh 와 snap2-disk.sh(10-26 wipefs 순서 수정)를
#       측정 노드에 설치한다.
#   (2) s1 CUDA 와 s3 NeMo 도 vLLM 처럼 다운로드와 언팩을 나눈다(CN_SPLIT, 기본 1). 3차는 vLLM 만 나눴다.
#   나머지(회차 회전, 셀 분류, 재실행 규칙, 게이트)는 3차와 같다. 로그의 "3차" 는 이 러너에서 4차를 뜻한다.
# 원래 설명(2026-10-22, run_focus3.sh): snapshotter-benchmark 2단계 3차 집중 측정 러너. run_filter2.sh 의 사본이며 바뀐 것은 회차 순회, 셀 분류, 재실행이다.
# 설계: PLAN-snapshotters.md 의 "집중 측정" 절. 재실행 규칙: 비공개 노트(R1~R7, J1~J16).
#   회차 ROUNDS(기본 5). 회차 r 은 조건 목록을 r-1 칸 돌린 순서로 돈다. 조건마다 작업 디스크 재생성(scratch_reset2.sh, 멈춘 VM 도 끈다)
#   -> snap2-disk 로 포트 3 디스크 준비 -> 셀 4개(s0 nginx, s1 CUDA, s2v vLLM(VLLM_SPLIT=1 이면 다운로드와 언팩을 나눔), s3 NeMo).
#   G1 재시도(디스크를 다시 만들고 1번 더)와 NeMo 감시 취소 재시도는 2차와 같다. 삭제 뒤 30, 120초 관측(G3)은 G3_DELAYED_CONDS 에
#   적은 조건만 한다(2차에서 G3 가 실패한 조건). s0 이 결과 실패면 그 조건의 나머지 셀을 건너뛴다.
#   셀 분류(R2, J1~J4): 재시도까지 끝난 셀을 P -> E -> S 순서로 판정한다. P 는 셀 시간 안 host-load 표본에 AC 0 이 있거나 끝날 때 배터리.
#   실패 셀은 바로 E 검사(ssh true 60초, 레지스트리 매니페스트 30초, 호스트 여유, containerd 상태와 journal 끝 20줄)를 돌려 실패 파일에 남긴다.
#   E1 rc 255 또는 ssh 실패, E2 레지스트리 실패, E4 호스트 여유 HOST_MIN_FREE_GB(기본 40) 미만. 검사가 모두 통과하면 S, 검사 결과가 없으면 미판정.
#   E3 는 조건 시작 때 작업 디스크 재생성이 60초 뒤 다시 해도 실패한 경우다. 모든 셀은 cells.tsv 에 한 줄씩 남는다.
#   회차 손상(R3, J5): P 면 AC 가 돌아올 때까지 기다렸다가, E1 이면 VM 을, E2 면 레지스트리 VM 을 1번 다시 띄운 뒤 남은 조건을 돌지 않고 다음
#   회차로 간다. 다시 띄워도 ssh, 레지스트리, 호스트 여유가 안 되거나 E3, E4 면 3차를 멈춘다(rc 2). 멈춘 회차와 시작하지 못한 회차에는
#   ROUND_DAMAGED 가 남는다. 회차마다 rounds.tsv 에 시작, 끝, 걸린 초, 손상 분류를 남긴다.
#   재실행(R4, R5, J15): 세 번째 인자가 rerun 이면 손상 회차를 오래된 것부터 RERUN_MAX(기본 3, 10-22 저자 결정)개까지 같은 순서로 rN-rerun 에
#   다시 돈다. 재실행마다 시작 전 게이트는 AC, reg-erofs 와 w1-erofs 밖의 VM 없음, 호스트 여유 GATE_MIN_FREE_GB(기본 60, 2차 실측으로 정한다), ssh 와 레지스트리
#   정상이 GATE_Q(기본 10)분 연속이고 GATE_MAX_S(기본 7200)초 안에 통과하지 못하면 하지 않는다. RERUN_DEADLINE 까지 끝나지 않을 회차는 시작하지
#   않는다(예상 시간은 정상 회차 평균의 1.2배, 없으면 완료 회차 최장값과 PLAN_ROUND_S(기본 5400) 중 큰 값의 1.2배). 재실행 회차가 손상돼도
#   R3 처럼 복구되면 다음 재실행으로 가고, 복구가 안 되거나 E3, E4 면 멈춘다(10-22 저자 결정, 판정 J8 의 "손상되면 중단" 을 바꿈. 문제가 어떻게
#   흘러갔는지 보려면 3회는 필요하다는 이유). 판단은 RERUN_DECISION.md 에 쓰고 재실행마다 결과를 덧붙인다.
#   host-load.txt 에 호스트 디스크 여유 열(hfree)을 더했다(R6). VM 정지는 체인이 한다(다음 단계가 쿠버네티스 경로라서).
# 시험용 변수(리허설 전용, 각각 분기 하나): FAKE_BATT_FILE(그 파일이 있으면 배터리로 본다), FAKE_SR_FAIL_FILE(그 파일이 있으면 작업 디스크
#   재생성을 실패로 본다), FAKE_HFREE_FILE(그 파일이 있으면 내용을 호스트 여유 GB 로 본다), TMO_OVERRIDE(셀 상한 초).
# 사용: ./run_focus3.sh runs/focus3-1023 "overlayfs erofs devmapper zfs"            본 회차
#       RERUN_DEADLINE="2026-10-26 08:00" ./run_focus3.sh runs/focus3-1023 "overlayfs erofs devmapper zfs" rerun
#   리허설: S0_IMG=nginx:alpine S1_IMG=nginx:alpine SV_IMG=nginx:alpine S3_IMG=nginx:alpine ROUNDS=2 ./run_focus3.sh runs/focus3-reh-1022 "overlayfs erofs"
set -uo pipefail
OUT_REL="$1"; CONDS="$2"; MODE="${3:-main}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; STUDY="$(cd "$DIR/.." && pwd)"
OUT="$STUDY/$OUT_REL"; mkdir -p "$OUT"
VMDIR="$STUDY/vm"; ROUNDS="${ROUNDS:-5}"; HOST_MIN="${HOST_MIN_FREE_GB:-40}"
DL_EPOCH=""; [ -n "${DEADLINE:-}" ] && DL_EPOCH=$(date -j -f "%Y-%m-%d %H:%M" "$DEADLINE" +%s)
S0_IMG="${S0_IMG:-nginx:alpine}"; S1_IMG="${S1_IMG:-cuda:13.3.1-cudnn-devel}"; PCELL=snap4-pullcell; CN_SPLIT="${CN_SPLIT:-1}"
SV_IMG="${SV_IMG:-vllm-openai:v0.29.0-cu129}"; S3_IMG="${S3_IMG:-nemo:26.08}"
NODE_ENV="G3_W1=${G3_W1:-30} G3_W2=${G3_W2:-90}"
REG=192.168.1.154:5000
KEY="$VMDIR/.vagrant/machines/w1-erofs/virtualbox/private_key"
SSH=(ssh -n -i "$KEY" -p 60281 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ServerAliveInterval=30)
w1() { "${SSH[@]}" vagrant@127.0.0.1 "$@"; }
w1t() { local t="$1"; shift; timeout "$t" "${SSH[@]}" -o ConnectTimeout=10 vagrant@127.0.0.1 "$@"; }
log() { echo "[$(date '+%m-%d %H:%M:%S')] $*" | tee -a "$OUT/progress.log"; }
ac() { [ -n "${FAKE_BATT_FILE:-}" ] && [ -e "$FAKE_BATT_FILE" ] && return 1; pmset -g batt | head -1 | grep -q "AC Power"; }
hfree() { [ -n "${FAKE_HFREE_FILE:-}" ] && [ -s "$FAKE_HFREE_FILE" ] && { tr -dc 0-9 < "$FAKE_HFREE_FILE"; return; }; df -g / | awk 'NR==2{print $4}'; }
sreset() { [ -n "${FAKE_SR_FAIL_FILE:-}" ] && [ -e "$FAKE_SR_FAIL_FILE" ] && { echo "scratch_reset: 시험용 실패"; return 1; }; "$DIR/scratch_reset2.sh" 2>&1 | tail -1; }
regok() { timeout 30 crane manifest --insecure "$REG/${1:-$S0_IMG}" >/dev/null 2>&1; }
# 호스트 부하와 전원. 날짜 시각, disk0(KB/t tps MB/s), CPU(us sy id), load 1/5/15, AC(1) 또는 배터리(0), 호스트 디스크 여유 GB.
hostmon() { [ -s "$OUT/host-load.txt" ] || echo "date time kbt tps mbs us sy id l1 l5 l15 ac hfree" > "$OUT/host-load.txt"
  while :; do a=0; ac && a=1; echo "$(date '+%m-%d %H:%M:%S') $(iostat -c 2 -w 1 | tail -1 | xargs) $a $(hfree)" >> "$OUT/host-load.txt"; sleep 29; done; }
ac_wait() { ac && return 0
  log "  전원: 배터리. AC 가 돌아올 때까지 셀을 시작하지 않는다"; while ! ac; do sleep 60; done; log "  전원: AC 로 돌아옴"; }
# 그 구간에 배터리가 있었으면 0(P). 30초 표본 사이가 비는 짧은 셀은 끝날 때 전원도 본다.
pwin() { ac || return 0; awk -v a="$1" -v b="$2" 'NR>1{t=$1" "$2; if (t>=a && t<=b && $(NF-1)=="0") f=1} END{exit f?0:1}' "$OUT/host-load.txt"; }
tmo() { [ -n "${TMO_OVERRIDE:-}" ] && { echo "$TMO_OVERRIDE"; return; }; case "$1" in nginx*) echo 600 ;; cuda*) echo 2400 ;; vllm*) echo 3600 ;; nemo*) echo 5400 ;; *) echo 2400 ;; esac; }
push() { ( cd "$STUDY/.." && git add "snapshotter-benchmark/$OUT_REL" >/dev/null 2>&1 && git commit -qm "snapshotter-benchmark: $OUT_REL $1" >/dev/null 2>&1 \
  && env -u GITHUB_TOKEN git pull -q --rebase origin main >/dev/null 2>&1 && env -u GITHUB_TOKEN git push -q origin main >/dev/null 2>&1 ) || true; }
im() { case "$2" in *-flatzst*) echo "$1-flatzst" ;; *-zst*) echo "$1-zst" ;; *) echo "$1" ;; esac; }   # 조건에 -flatzst 가 있으면 레이어 1개 zstd 태그, -zst 가 있으면 zstd 태그
dly() { case " ${G3_DELAYED_CONDS:-} " in *" $1 "*) echo "DELAYED=1" ;; *) echo "DELAYED=0" ;; esac; }
rotate() { local k="$1" a=($CONDS) n i out=""; n=${#a[@]}; for i in $(seq 0 $((n-1))); do out="$out ${a[$(( (i+k) % n ))]}"; done; echo $out; }
# 실패 직후 환경 검사(E). 결과는 JSON 한 줄이다. journal 은 <머리>.journal 에 남는다.
echeck() {
  local e1 e2 hf ca=unknown
  w1t 60 true >/dev/null 2>&1; e1=$?
  regok "$2"; e2=$?
  hf=$(hfree)
  if [ "$e1" = 0 ]; then ca=$(w1t 60 "systemctl is-active containerd" 2>/dev/null | tail -1); w1t 60 "sudo journalctl -u containerd -n 20 --no-pager" > "$1.journal" 2>&1; fi
  echo "{\"ssh_true_rc\": $e1, \"registry_rc\": $e2, \"host_free_gb\": ${hf:-0}, \"containerd\": \"${ca:-unknown}\", \"ac\": $(ac && echo 1 || echo 0)}"
}
eclass() { # <rc> <echeck JSON>
  [ -z "$2" ] && { echo 미판정; return; }
  if [ "$1" = 255 ] || ! echo "$2" | grep -q '"ssh_true_rc": 0,'; then echo E1
  elif ! echo "$2" | grep -q '"registry_rc": 0,'; then echo E2
  elif [ "$(echo "$2" | sed -E 's/.*"host_free_gb": ([0-9]+).*/\1/')" -lt "$HOST_MIN" ]; then echo E4
  else echo S; fi
}
tsv() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$@" >> "$OUT/cells.tsv"; }

# cell <회차 폴더> <조건> <파일 이름> <노드 명령> <이미지> <시도 수> [추가 인자] [노드 환경]
# 반환 0 유효, 1 결과 실패(S) 또는 미판정, 2 회차 손상(P 또는 E, DAMAGE 와 DAMAGE_WHY 에 남긴다).
cell() {
  local rd="$1" cond="$2" name="$3" cmd="$4" img="$5" tries="$6" arg="${7:-}" nenv="${8:-}" f res="" try rc=0 good=0 ts te ec="" cls
  f="$rd/$cond/$name.json"; mkdir -p "$rd/$cond"
  [ -s "$f" ] && return 0
  ts=$(date '+%m-%d %H:%M:%S')
  for try in $(seq 1 "$tries"); do
    ac_wait; log "  셀 시작 $(basename "$rd") $cond $name(시도 $try)"
    res=$(w1 "sudo $NODE_ENV $nenv timeout $(tmo "$img") $cmd $cond $img $arg" 2>>"$OUT/ssh.err" | tail -1); rc=$?   # pipefail 이라 ssh(또는 timeout 124) 종료 코드가 남는다
    good=0
    if [ "$cmd" = "$PCELL" ]; then echo "$res" | grep -q '"pull_rc": 0' && echo "$res" | grep -q '"start_rc": 0' && good=1
    else echo "$res" | grep -qE '"first_read_kb"|"ok": true' && good=1; fi
    echo "$res" | grep -q '"error"' && good=0
    [ "$good" = 1 ] && break
    { echo "$res"; echo "{\"runner_rc\": $rc, \"t_end\": \"$(date '+%m-%d %H:%M:%S')\"}"; } > "$f.fail$try"; log "  실패(시도 $try, rc=$rc) $cond $name: ${res:0:300}"
    if [ "$try" -lt "$tries" ]; then
      if [ "$rc" = 255 ] && ! w1t 60 true >/dev/null 2>&1; then log "  ssh 가 안 돼 재시도하지 않는다"; break; fi
      dr=$(w1t 300 "sudo snap2-disk ${cond%%-*}" 2>&1 | tail -1); log "  재시도 전 디스크 다시 만들기: $dr"; sleep 10
    fi
  done
  te=$(date '+%m-%d %H:%M:%S')
  if [ "$good" = 1 ]; then echo "$res" > "$f"; cls=ok   # P 여도 값은 남긴다(보조 자료)
  else ec=$(echeck "$f" "$img"); echo "$ec" >> "$f.fail$try"; cls=$(eclass "$rc" "$ec"); fi
  pwin "$ts" "$te" && cls=P
  tsv "$(basename "$rd")" "$cond" "$name" "$try" "$ts" "$te" "$rc" "$cls"
  case "$cls" in
    ok) log "  ok  $cond $name ${res:0:230}"; return 0 ;;
    S|미판정) log "  분류 $cls: $cond $name rc=$rc $ec"; return 1 ;;
    *) DAMAGE="$cls"; DAMAGE_WHY="$cond $name rc=$rc $ec"; log "  분류 $cls: $cond $name rc=$rc $ec. 회차 손상"; return 2 ;;
  esac
}
# NeMo 는 감시 취소일 때만 다시 한다
nemo_cell() {
  local rd="$1" cond="$2" r
  cell "$rd" "$cond" s3-nemo "$PCELL" "$(im "$S3_IMG" "$cond")" 1 "" "SPLIT=$CN_SPLIT $(dly "$cond")"; r=$?; [ "$r" = 1 ] || return "$r"
  if [ -n "$DL_EPOCH" ] && [ $((DL_EPOCH - $(date +%s))) -lt 5400 ]; then log "  NeMo 재시도 안 함(마감까지 5400초 미만)"; return 1; fi
  if grep -q 'Canceled' "$rd/$cond/s3-nemo.json.fail1" 2>/dev/null && ! grep -q '"disk_guard": 1' "$rd/$cond/s3-nemo.json.fail1"; then
    mv "$rd/$cond/s3-nemo.json.fail1" "$rd/$cond/s3-nemo.json.fail1-canceled"
    dr=$(w1t 300 "sudo snap2-disk ${cond%%-*}" 2>&1 | tail -1); log "  NeMo 감시 취소로 1번 더(디스크 다시 만들기: $dr)"
    cell "$rd" "$cond" s3-nemo "$PCELL" "$(im "$S3_IMG" "$cond")" 1 "" "SPLIT=$CN_SPLIT $(dly "$cond")"; return $?
  fi
  return 1
}
cond_cells() { # <회차 폴더> <조건>. 반환 2 는 회차 손상
  local rd="$1" cond="$2" r
  cell "$rd" "$cond" s0-nginx "$PCELL" "$(im "$S0_IMG" "$cond")" 2 "" "$(dly "$cond")"; r=$?
  [ "$r" = 2 ] && return 2; [ "$r" = 1 ] && { log "  $cond s0 실패. 이 조건의 나머지 셀을 건너뛴다"; return 0; }
  cell "$rd" "$cond" s1-cuda "$PCELL" "$(im "$S1_IMG" "$cond")" 2 "" "SPLIT=$CN_SPLIT $(dly "$cond")"; [ $? = 2 ] && return 2
  cell "$rd" "$cond" s2v-vllm "$PCELL" "$(im "$SV_IMG" "$cond")" 2 "" "SPLIT=${VLLM_SPLIT:-1} $(dly "$cond")"; [ $? = 2 ] && return 2
  [ "${SKIP_NEMO:-0}" = 1 ] || { nemo_cell "$rd" "$cond"; [ $? = 2 ] && return 2; }
  return 0
}
damaged() { # <회차 폴더> <분류> <근거>
  mkdir -p "$1"; { echo "$2"; echo "$3"; echo "기록 $(date '+%m-%d %H:%M:%S')"; awk -F'\t' -v r="$(basename "$1")" '$1==r' "$OUT/cells.tsv" 2>/dev/null; } > "$1/ROUND_DAMAGED"; }
# run_round <회차 이름> <조건 순서>. DAMAGE 가 비어 있지 않으면 손상, STOP=1 이면 3차를 멈춰야 한다
run_round() {
  local rl="$1" order="$2" rd="$OUT/$1" cond sr x dr drc ec t0 t1
  DAMAGE=""; DAMAGE_WHY=""; STOP=0; mkdir -p "$rd"; echo "$order" > "$rd/order.txt"
  t0=$(date +%s); log "=== $rl 시작 (순서 $order)"
  for cond in $order; do
    [ -f "$rd/$cond/.done" ] && { log "$rl $cond 이미 끝남"; continue; }
    x=$(hfree); if [ "${x:-0}" -lt "$HOST_MIN" ]; then DAMAGE=E4; DAMAGE_WHY="$cond 시작 전 호스트 여유 ${x}GB"; STOP=1; log "  분류 E4: $DAMAGE_WHY"; break; fi
    log "== $rl $cond 시작 (호스트 여유 ${x}GB)"
    sr=$(sreset); x=$?; log "  작업 디스크 재생성: $sr"
    if [ "$x" != 0 ]; then sleep 60; sr=$(sreset); x=$?; log "  작업 디스크 재생성 다시(60초 뒤): $sr"
      [ "$x" = 0 ] || { DAMAGE=E3; DAMAGE_WHY="$cond 작업 디스크 재생성 2번 실패: $sr"; STOP=1; tsv "$rl" "$cond" scratch 2 - - "$x" E3; log "  분류 E3"; break; }
    fi
    mkdir -p "$rd/$cond"
    dr=$(w1t 300 "sudo snap2-disk ${cond%%-*}" 2>&1 | tail -1); drc=$?; log "  디스크 준비: $dr"; echo "$dr" > "$rd/$cond/disk.txt"
    if ! echo "$dr" | grep -q 'snap-disk: ok'; then
      mv "$rd/$cond/disk.txt" "$rd/$cond/disk.fail"; ec=$(echeck "$rd/$cond/disk" "$S0_IMG"); echo "$ec" >> "$rd/$cond/disk.fail"; x=$(eclass "$drc" "$ec")
      tsv "$rl" "$cond" disk 1 - - "$drc" "$x"
      case "$x" in S|미판정) log "  $cond 디스크 준비 실패(분류 $x). 다음 조건으로"; push "$rl $cond 디스크 준비 실패"; continue ;;
        *) DAMAGE="$x"; DAMAGE_WHY="$cond 디스크 준비 rc=$drc $ec"; log "  분류 $x: 디스크 준비. 회차 손상"; break ;; esac
    fi
    cond_cells "$rd" "$cond"; [ $? = 2 ] && break
    touch "$rd/$cond/.done"; log "== $rl $cond 끝"; push "$rl $cond 끝"
  done
  t1=$(date +%s)
  printf '%s\t%s\t%s\t%s\t%s\n' "$rl" "$(date -r "$t0" '+%m-%d %H:%M:%S')" "$(date -r "$t1" '+%m-%d %H:%M:%S')" $((t1 - t0)) "${DAMAGE:--}" >> "$OUT/rounds.tsv"
  if [ -n "$DAMAGE" ]; then damaged "$rd" "$DAMAGE" "$DAMAGE_WHY"; log "=== $rl 손상($DAMAGE), $((t1 - t0))초"; else log "=== $rl 끝, $((t1 - t0))초"; fi
  push "$rl 끝"
}
reg_restart() {
  VBoxManage controlvm reg-erofs acpipowerbutton >/dev/null 2>&1
  for i in $(seq 1 12); do VBoxManage showvminfo reg-erofs --machinereadable | grep -q '^VMState="poweroff"' && break; sleep 5; done
  VBoxManage controlvm reg-erofs poweroff >/dev/null 2>&1; sleep 5
  VBoxManage startvm reg-erofs --type headless >/dev/null 2>&1
  for i in $(seq 1 36); do regok && return 0; sleep 5; done; return 1
}
# 손상 회차 뒤 다음 회차로 갈 수 있으면 0(R3)
recover() {
  local sr x
  case "$DAMAGE" in
    P) ac_wait ;;
    E1) sr=$(sreset); x=$?; log "  E1 복구(VM 다시 띄우기): $sr"; [ "$x" = 0 ] || return 1 ;;
    E2) reg_restart; x=$?; log "  E2 복구(레지스트리 VM 다시 띄우기): rc=$x"; [ "$x" = 0 ] || return 1 ;;
    *) return 1 ;;
  esac
  w1t 60 true >/dev/null 2>&1 || { log "  복구 뒤 ssh 안 됨"; return 1; }
  regok || { log "  복구 뒤 레지스트리 안 됨"; return 1; }
  x=$(hfree); [ "${x:-0}" -ge "$HOST_MIN" ] || { log "  복구 뒤 호스트 여유 ${x}GB"; return 1; }
  return 0
}
# 재실행 게이트(R5). 통과하면 0 이고 GATE_MSG 에 통과 시각과 대기 초를 남긴다
gate() {
  local g0 q=0 others; g0=$(date +%s)
  while [ "$q" -lt "${GATE_Q:-10}" ]; do
    [ $(( $(date +%s) - g0 )) -lt "${GATE_MAX_S:-7200}" ] || { GATE_MSG="${GATE_MAX_S:-7200}초 안에 통과하지 못함($(date '+%m-%d %H:%M:%S'))"; return 1; }
    others=$(VBoxManage list runningvms 2>/dev/null | grep -v -E '"(reg-erofs|w1-erofs)"' | wc -l | tr -d ' ')
    if [ "$others" = 0 ] && ac && [ "$(hfree)" -ge "${GATE_MIN_FREE_GB:-60}" ] && w1t 60 true >/dev/null 2>&1 && regok; then q=$((q + 1)); else q=0; fi
    [ "$q" -lt "${GATE_Q:-10}" ] && sleep "${GATE_STEP:-60}"
  done
  GATE_MSG="통과 $(date '+%m-%d %H:%M:%S')(대기 $(( $(date +%s) - g0 ))초)"; return 0
}
est_round() { # 예상 회차 시간(초)
  [ -s "$OUT/rounds.tsv" ] || { echo $(( ${PLAN_ROUND_S:-5400} * 12 / 10 )); return; }
  awk -F'\t' -v plan="${PLAN_ROUND_S:-5400}" '{ if ($5=="-") {s+=$4; n++} if ($4>mx) mx=$4 } END { if (n>0) print int(s/n*1.2); else print int((mx>plan?mx:plan)*1.2) }' "$OUT/rounds.tsv"
}
est_why() {
  [ -s "$OUT/rounds.tsv" ] || { echo "기록된 회차가 없어 계획값 ${PLAN_ROUND_S:-5400}초의 1.2배"; return; }
  awk -F'\t' -v plan="${PLAN_ROUND_S:-5400}" '{ if ($5=="-") {s+=$4; n++} if ($4>mx) mx=$4 } END { if (n>0) printf "정상 회차 %d개 평균 %d초의 1.2배", n, s/n; else printf "정상 회차가 없어 최장 %d초와 계획값 %d초 중 큰 값의 1.2배", mx, plan }' "$OUT/rounds.tsv"
}

# 전제 검사. 재실행 모드는 게이트를 통과한 뒤에 한다(게이트가 ssh 와 레지스트리를 2시간까지 기다리므로).
# snap2-disk 를 손으로 돌린 뒤에는 containerd 가 멈춰 있으므로 먼저 띄운다(10-22 리허설 a 첫 시도에서 이것으로 멈췄다).
precheck() {
w1t 60 true || { log "중단: 측정 노드 ssh 불가"; exit 1; }
for f in snap4-pullcell snap4-mode snap2-disk; do
  scp -q -i "$KEY" -P 60281 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "$DIR/$f.sh" "vagrant@127.0.0.1:/tmp/$f" \
    && w1t 60 "sudo install -m 755 /tmp/$f /usr/local/bin/$f && cmp -s /tmp/$f /usr/local/bin/$f" || { log "중단: $f 설치 실패"; exit 1; }
done
MAIN_BIN="${MAIN_BIN:-$DIR/bin/containerd-main-9f3f084b43b2}"
[ -f "$MAIN_BIN" ] || { log "중단: main 바이너리 없음 $MAIN_BIN"; exit 1; }
scp -q -i "$KEY" -P 60281 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "$MAIN_BIN" "vagrant@127.0.0.1:/tmp/containerd.main" \
  && w1t 120 "sudo install -m 755 /tmp/containerd.main /usr/local/bin/containerd.main && cmp -s /tmp/containerd.main /usr/local/bin/containerd.main" \
  || { log "중단: main 바이너리 설치 실패"; exit 1; }
log "main 바이너리 $(basename "$MAIN_BIN") 설치, 노드 버전 $(w1t 60 '/usr/local/bin/containerd.main --version' 2>/dev/null | awk '{print $3}')"
w1t 120 "{ systemctl is-active -q containerd || sudo systemctl start containerd; } && sudo ctr version >/dev/null && uname -r | grep -q '^7\.' && cmp -s /usr/local/bin/containerd /usr/local/bin/containerd.official && for b in snap2-disk snap4-mode snap4-pullcell sgdisk zpool mkfs.btrfs mkfs.xfs dmsetup losetup; do command -v \$b >/dev/null || exit 1; done" \
  || { log "중단: 노드 전제 실패(containerd 공식 바이너리, 커널 7, snap2-* 와 디스크 도구)"; exit 1; }
for img in "$S0_IMG" "$S1_IMG" "$SV_IMG" "$S3_IMG"; do for v in $(for c in $CONDS; do im "$img" "$c"; done | sort -u); do regok "$v" || { log "중단: 레지스트리에 $v 없음"; exit 1; }; done; done
log "전제 검사 통과($MODE). 조건 [$CONDS], 회차 $ROUNDS, 이미지 s0=$S0_IMG s1=$S1_IMG vllm=$SV_IMG nemo=$S3_IMG, 노드 $NODE_ENV, G3 지연 [${G3_DELAYED_CONDS:-}], CUDA NeMo 분리 $CN_SPLIT, 셀 $PCELL"
}

status=0
hostmon & HM=$!; trap 'kill $HM 2>/dev/null' EXIT
if [ "$MODE" = main ]; then
  precheck
  for r in $(seq 1 "$ROUNDS"); do
    rl="r$r"
    awk -F'\t' -v r="$rl" '$1==r{f=1} END{exit !f}' "$OUT/rounds.tsv" 2>/dev/null && { log "$rl 이미 끝남"; continue; }
    if [ -n "$DL_EPOCH" ] && [ $(( $(date +%s) + $(est_round) )) -gt "$DL_EPOCH" ]; then
      log "$rl 부터 시작 안 함(마감 $DEADLINE, 예상 $(est_round)초)"; for k in $(seq "$r" "$ROUNDS"); do damaged "$OUT/r$k" 미시작 "마감 $DEADLINE 까지 끝나지 않을 것으로 예상"; done; status=3; break
    fi
    run_round "$rl" "$(rotate $((r - 1)))"
    [ -z "$DAMAGE" ] && continue
    if [ "$STOP" = 1 ] || ! recover; then
      log "3차를 멈춘다($rl $DAMAGE)"; for k in $(seq $((r + 1)) "$ROUNDS"); do damaged "$OUT/r$k" 미시작 "$rl 의 $DAMAGE 뒤 3차 중단"; done; status=2; break
    fi
    log "  $rl 손상 뒤 다음 회차로"
  done
else
  D="$OUT/RERUN_DECISION.md"; RMAX="${RERUN_MAX:-3}"
  [ -n "${RERUN_DEADLINE:-}" ] || { log "중단: RERUN_DEADLINE 이 없다"; exit 1; }
  RDL=$(date -j -f "%Y-%m-%d %H:%M" "$RERUN_DEADLINE" +%s)
  list=$(for f in "$OUT"/r[0-9]*/ROUND_DAMAGED; do [ -f "$f" ] || continue; b=$(basename "$(dirname "$f")"); case "$b" in *-rerun) continue ;; esac; echo "${b#r}"; done | sort -n | sed 's/^/r/' | xargs)
  { echo "# 재실행 판단 (러너 자동 기록)"; echo; echo "- 작성: $(date '+%m-%d %H:%M:%S'). 규칙은 PLAN-snapshotters.md 의 3차 재실행 규칙(R5)."
    echo "- 상한 ${RMAX}개, 마감 $RERUN_DEADLINE, 게이트는 AC, 다른 VM 없음, 호스트 여유 ${GATE_MIN_FREE_GB:-60}GB 이상, ssh 와 레지스트리 정상이 ${GATE_Q:-10}분 연속(최대 ${GATE_MAX_S:-7200}초)."
    echo; echo "## 손상 회차"; echo; echo "| 회차 | 분류 | 근거 |"; echo "|---|---|---|"
    for rl in $list; do echo "| $rl | $(sed -n 1p "$OUT/$rl/ROUND_DAMAGED") | $(sed -n 2p "$OUT/$rl/ROUND_DAMAGED" | tr '|' '/' | cut -c1-300) |"; done
    [ -n "$list" ] || echo "| 없음 | | |"; echo; } > "$D"
  if [ -z "$list" ]; then echo "손상 회차가 없어 재실행하지 않는다." >> "$D"; log "재실행: 손상 회차 없음"; push "재실행 판단(없음)"; exit 0; fi
  log "재실행 대상 후보: $list"
  echo "## 회차별 결정" >> "$D"; echo >> "$D"
  n=0; pre=0
  for rl in $list; do
    if [ "$n" -ge "$RMAX" ]; then echo "- $rl: 상한 ${RMAX}개를 넘어 하지 않는다." >> "$D"; continue; fi
    e=$(est_round); end=$(( $(date +%s) + e ))
    if [ "$end" -gt "$RDL" ]; then echo "- $rl: 하지 않는다. 예상 ${e}초($(est_why)), 끝 예상 $(date -r "$end" '+%m-%d %H:%M')이 마감 뒤다." >> "$D"; log "재실행 $rl 건너뜀(마감)"; continue; fi
    log "재실행 $rl 게이트 대기"
    if ! gate; then echo "- $rl: 게이트를 $GATE_MSG. 남은 재실행을 하지 않는다." >> "$D"; log "재실행: 게이트 통과 못 함"; status=4; break; fi
    [ "$pre" = 1 ] || { precheck; pre=1; }
    e=$(est_round); end=$(( $(date +%s) + e ))   # 게이트에서 기다린 만큼 다시 본다
    if [ "$end" -gt "$RDL" ]; then echo "- $rl: 게이트 $GATE_MSG. 하지 않는다. 예상 ${e}초($(est_why)), 끝 예상 $(date -r "$end" '+%m-%d %H:%M')이 마감 뒤다." >> "$D"; log "재실행 $rl 건너뜀(마감)"; continue; fi
    order=$(cat "$OUT/$rl/order.txt" 2>/dev/null || rotate $(( ${rl#r} - 1 )))
    echo "- $rl: 게이트 $GATE_MSG. 시작 $(date '+%m-%d %H:%M:%S'). 예상 ${e}초($(est_why)), 끝 예상 $(date -r "$end" '+%m-%d %H:%M'). 순서 $order." >> "$D"
    push "재실행 $rl 시작"; run_round "$rl-rerun" "$order"; n=$((n + 1))
    if [ -n "$DAMAGE" ]; then
      if [ "$STOP" = 1 ] || ! recover; then
        echo "  - 결과: 재실행 회차 손상($DAMAGE: $(echo "$DAMAGE_WHY" | cut -c1-200)). 복구가 안 돼 남은 재실행을 하지 않는다." >> "$D"; status=2; break
      fi
      echo "  - 결과: 재실행 회차 손상($DAMAGE: $(echo "$DAMAGE_WHY" | cut -c1-200)). 복구한 뒤 다음 재실행으로 간다." >> "$D"; continue
    fi
    echo "  - 결과: 끝 $(date '+%m-%d %H:%M:%S'), 손상 없음." >> "$D"
  done
fi
w1t 180 "sudo systemctl stop containerd; sudo install -m 755 /usr/local/bin/containerd.official /usr/local/bin/containerd && sudo systemctl start containerd && containerd --version" > "$OUT/restore.txt" 2>&1 \
  && log "노드 containerd 를 공식 바이너리로 되돌림: $(tail -1 "$OUT/restore.txt" | awk '{print $3}')" || log "경고: 공식 바이너리 복원 실패(restore.txt)"
w1t 60 "sudo erofs-mode-c overlayfs off >/dev/null" || true
log "== 러너 종료 ($MODE, status=$status)"
push "러너 종료($MODE)"
exit "$status"
