#!/usr/bin/env bash
# GCP amd64 페이지 캐시 측정 러너(2026-10-23, HPSF 요청 2와 3, 판정은 _INTERNAL_NOTES/gcp-pc-1023.md). M4 에서 실행한다.
# 사용: gcp/run_gcp_snapbench.sh runs/gcp-pc-1024
# VM 1대(n2-standard-8, Ubuntu 24.04 amd64)를 만든다. 부트 50GB pd-balanced, 작업 디스크 100GB pd-balanced(device-name scratch,
# /var/lib/containerd), 스냅샷터 디스크 100GB pd-ssd(device-name cache2, M4 의 cache2 역할). VM 은 시작 스크립트(gcp/vm_startup.sh)로 혼자
# 돌고(gcp/vm_pc.sh all) 셀이 끝날 때마다 결과를 버킷에 올리며 끝나면 스스로 지운다. M4 는 POLL_S 마다 VM 상태와 버킷의 진행 기록만 본다.
# 상한은 두 겹이다. VM 은 --max-run-duration(MAXRUN, 기본 5h) 뒤 GCP 가 지우고, M4 는 WATCHDOG_S(기본 21600초) 뒤 이름으로 지운다.
# 시작 뒤 NOPROG_S(기본 1800초) 안에 버킷에 진행 기록이 없어도 지운다. 지우기는 이 러너가 만든 정확한 이름(VM, VM-scratch, VM-cache2)으로만
# 하고 필터로 지우지 않는다. 같은 프로젝트의 다른 자원(GKE 클러스터, 그 IP 와 디스크)에는 어떤 명령도 보내지 않는다. gcloud 는 묻지 않게
# --quiet 와 --project, --zone 을 늘 붙인다.
# 환경 변수: VM(기본 snapbench-pc-<월일>, snapbench- 로 시작해야 함), PROJECT(필수), ZONES, MTYPE(n2-standard-8), BUCKET(필수),
#   CONDS("overlayfs erofs blockfile devmapper"), REPS(3), APT_MODES("suid-shared suid-noshared userns"), IMG(cuda:13.3.1-cudnn-devel),
#   APPT_V(1.5.4), MAXRUN(5h), WATCHDOG_S(21600), NOPROG_S(1800), POLL_S(600), NO_COMMIT(1 이면 커밋하지 않음)
set -uo pipefail
OUT_REL="$1"; DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; STUDY="$(cd "$DIR/.." && pwd)"; OUT="$STUDY/$OUT_REL"; mkdir -p "$OUT"
VM="${VM:-snapbench-pc-$(date +%m%d)}"; PROJECT="${PROJECT:?PROJECT 에 GCP 프로젝트 ID 를 지정한다}"
ZONES="${ZONES:-asia-northeast3-a asia-northeast3-b asia-northeast3-c}"; MTYPE="${MTYPE:-n2-standard-8}"; BUCKET="${BUCKET:?BUCKET 에 결과를 올릴 버킷 이름을 지정한다}"
CONDS="${CONDS:-overlayfs erofs blockfile devmapper}"; REPS="${REPS:-3}"; APT_MODES="${APT_MODES:-suid-shared suid-noshared userns}"
IMG="${IMG:-cuda:13.3.1-cudnn-devel}"; APPT_V="${APPT_V:-1.5.4}"; MAXRUN="${MAXRUN:-5h}"
WATCHDOG_S="${WATCHDOG_S:-21600}"; NOPROG_S="${NOPROG_S:-1800}"; POLL_S="${POLL_S:-600}"
RUN="$VM-$(date +%Y%m%d-%H%M)"; GS="gs://$BUCKET/$RUN"; T0=$(date +%s); ZONE=""
log() { echo "[$(date '+%m-%d %H:%M:%S')] $*" | tee -a "$OUT/runner.log"; }
g() { gcloud --quiet --project "$PROJECT" "$@" </dev/null; }
rt() { local n="$1" s="$2" i; shift 2; for i in $(seq 1 "$n"); do "$@" && return 0; [ "$i" -lt "$n" ] && sleep "$s"; done; return 1; }
case "$VM" in snapbench-*) ;; *) log "중단: VM 이름은 snapbench- 로 시작해야 한다($VM)"; exit 2 ;; esac
vmstat() { g compute instances describe "$VM" --zone "$ZONE" --format='value(status)' 2>/dev/null; }
gone() { local i; for i in 1 2 3; do [ -n "$(vmstat)" ] && return 1; sleep 20; done; return 0; }   # 일시적인 API 오류를 없어진 것으로 보지 않는다
fetch() { mkdir -p "$OUT/vm"; g storage cp -r "$GS/out/*" "$OUT/vm/" >/dev/null 2>&1; }
cleanup() {
  local rc=$?; trap - EXIT INT TERM HUP
  [ -n "$ZONE" ] && { rt 3 20 fetch && log "결과 받음 ($(find "$OUT/vm" -name '*.json' 2>/dev/null | wc -l | tr -d ' ')개 json)" || log "경고: 결과 받기 실패($GS/out)"; }
  # VM 이 스스로 지우는 중이면 끝날 때까지 기다리고, 남아 있으면 이름으로 지운다
  if [ -n "$ZONE" ]; then
    for i in $(seq 1 20); do [ -z "$(vmstat)" ] && break; [ "$i" -gt 6 ] && g compute instances delete "$VM" --zone "$ZONE" --delete-disks=all >/dev/null 2>&1; sleep 15; done
    for dn in "$VM" "$VM-scratch" "$VM-cache2"; do
      g compute disks describe "$dn" --zone "$ZONE" >/dev/null 2>&1 && rt 3 20 g compute disks delete "$dn" --zone "$ZONE" >/dev/null 2>&1
    done
    local left=""; [ -n "$(vmstat)" ] && left="VM"
    for dn in "$VM" "$VM-scratch" "$VM-cache2"; do g compute disks describe "$dn" --zone "$ZONE" >/dev/null 2>&1 && left="$left $dn"; done
    [ -z "$left" ] && log "정리 확인: $VM 과 디스크 3개 없음($ZONE)" || log "경고: 남은 자원 [$left]"
  fi
  log "== 러너 종료 rc=$rc, $(( ($(date +%s) - T0) / 60 ))분. 버킷 $GS 는 남겨 둔다"
  if [ "${NO_COMMIT:-0}" != 1 ]; then
    ( cd "$STUDY/.." && git add "snapshotter-benchmark/$OUT_REL" >/dev/null 2>&1 && git commit -qm "snapshotter-benchmark: $OUT_REL 러너 종료" >/dev/null 2>&1 \
      && env -u GITHUB_TOKEN git pull -q --rebase --autostash origin main >/dev/null 2>&1 && env -u GITHUB_TOKEN git push -q origin main >/dev/null 2>&1 ) || true
  fi
  exit "$rc"
}
trap cleanup EXIT INT TERM HUP

log "시작 VM=$VM $MTYPE, 조건 [$CONDS] x $REPS, Apptainer $APPT_V [$APT_MODES], 이미지 $IMG, 버킷 $GS, 상한 VM $MAXRUN / M4 ${WATCHDOG_S}초"
for z in $ZONES; do g compute instances describe "$VM" --zone "$z" >/dev/null 2>&1 && { log "중단: 같은 이름의 VM 이 $z 에 있다"; exit 2; }; done
g storage buckets describe "gs://$BUCKET" >/dev/null 2>&1 || rt 3 20 g storage buckets create "gs://$BUCKET" --location=asia-northeast3 --uniform-bucket-level-access >/dev/null 2>&1 \
  || { log "중단: 버킷을 만들지 못했다"; exit 1; }
rt 3 20 g storage cp -q "$DIR/vm_pc.sh" "$DIR/node_runtime_amd64.sh" "$DIR/snap2-disk-gcp.sh" "$DIR/snap2-mode-gcp.sh" "$DIR/snap2-pccheck-gcp.sh" \
  "$DIR/apptainer-pc.sh" "$GS/scripts/" >/dev/null 2>&1 || { log "중단: 스크립트 올리기 실패"; exit 1; }
for z in $ZONES; do
  if rt 2 30 g compute instances create "$VM" --zone "$z" --machine-type "$MTYPE" \
      --image-family ubuntu-2404-lts-amd64 --image-project ubuntu-os-cloud --boot-disk-size 50GB --boot-disk-type pd-balanced \
      --create-disk="name=$VM-scratch,size=100GB,type=pd-balanced,device-name=scratch,auto-delete=yes" \
      --create-disk="name=$VM-cache2,size=100GB,type=pd-ssd,device-name=cache2,auto-delete=yes" \
      --scopes=compute-rw,storage-rw --max-run-duration="$MAXRUN" --instance-termination-action=DELETE \
      --metadata="^|^gs=$GS|conds=$CONDS|reps=$REPS|modes=$APT_MODES|img=$IMG|appt_v=$APPT_V" \
      --metadata-from-file=startup-script="$DIR/vm_startup.sh" --labels=purpose=snapbench-pc >"$OUT/create.log" 2>&1; then ZONE="$z"; break; fi
  log "  $z 에서 만들기 실패: $(tail -c 240 "$OUT/create.log" | tr '\n' ' ')"
done
[ -n "$ZONE" ] || { log "중단: VM 을 만들지 못했다"; exit 1; }
log "VM 생성 $ZONE"
seen=0; lastprog=$(date +%s)
while :; do
  sleep "$POLL_S"; el=$(( $(date +%s) - T0 ))
  g storage cat "$GS/out/progress.log" > "$OUT/progress.tmp" 2>/dev/null && {
    n=$(wc -l < "$OUT/progress.tmp" | tr -d ' ')
    if [ "$n" -gt "$seen" ]; then tail -n $((n - seen)) "$OUT/progress.tmp" | while IFS= read -r l; do log "  vm $l"; done; seen=$n; lastprog=$(date +%s); fi; }
  rm -f "$OUT/progress.tmp"
  if g storage objects describe "$GS/out/DONE" >/dev/null 2>&1; then log "VM 쪽 끝: $(g storage cat "$GS/out/DONE" 2>/dev/null)"; break; fi
  gone && { g storage objects describe "$GS/out/DONE" >/dev/null 2>&1 && continue; log "경고: DONE 없이 VM 이 없어졌다(상한 또는 오류)"; break; }
  [ "$el" -gt "$WATCHDOG_S" ] && { log "중단: M4 상한 ${WATCHDOG_S}초, VM 을 지운다"; g compute instances delete "$VM" --zone "$ZONE" --delete-disks=all >/dev/null 2>&1; exit 3; }
  [ "$seen" = 0 ] && [ $(( $(date +%s) - lastprog )) -gt "$NOPROG_S" ] && { log "중단: ${NOPROG_S}초 동안 진행 기록 없음, VM 을 지운다"; g compute instances delete "$VM" --zone "$ZONE" --delete-disks=all >/dev/null 2>&1; exit 3; }
done
exit 0
