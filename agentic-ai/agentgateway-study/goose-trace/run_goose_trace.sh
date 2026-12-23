#!/usr/bin/env bash
# goose 트레이스 셀 러너(2026-11-19). goose 의 트레이스가 agentgateway 를 거쳐 MCP 서버까지 이어지는지 잰다.
#
# 순서: VM 3대를 스냅샷 pre-0928(v1.5.0)에서 켬 -> agentgateway 를 AGW_NEW(기본 v1.7.0)로 올림 -> 수집기와 reflect 라우트 배포
#       -> 셀 C0, G0, G1, G2 를 N 회씩 -> 수집기 로그 받기 -> 판독 -> VM 정지와 스냅샷 pre-0928 복원 -> 결과 경로만 커밋.
# 사용: ./run_goose_trace.sh <OUT_REL(agentgateway-study 기준)> <N> <rehearsal|main>
# 클러스터는 끝나면 항상 pre-0928 로 되돌린다(다른 연구의 재현 환경 보존).
set -uo pipefail

OUT_REL="$1"; N="${2:-5}"; MODE="${3:-main}"
CTX="aaif-benchmark"; NS="mcp-pilot"; AGWNS="agentgateway-system"
VMS=(cp-k8s-1.37.0-aaifbm w1-k8s-1.37.0-aaifbm w2-k8s-1.37.0-aaifbm)
SNAP="pre-0928"
AGW_NEW="${AGW_NEW:-v1.7.0}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STUDY="$(cd "$DIR/.." && pwd)"
REPO="$(cd "$STUDY/../.." && pwd)"
OUT="$STUDY/$OUT_REL"; mkdir -p "$OUT/cells" "$OUT/acp" "$OUT/home"
GOOSE="${GOOSE_BIN:-$HOME/.local/goose-1.60.1/goose}"
ADC="$HOME/.config/gcloud/application_default_credentials.json"
PROJECT="$(gcloud config get-value project 2>/dev/null)"
MODEL="${GT_MODEL:-gemini-3.8-flash}"
LOG="$OUT/run.log"
log() { echo "[gt $(date '+%m-%d %H:%M:%S')] $*" | tee -a "$LOG"; }
note() { echo "$*" >> "$OUT/FINDINGS.md"; }
k() { kubectl --context "$CTX" "$@"; }

restore_cluster() {
  log "클러스터 정지와 스냅샷 $SNAP 복원"
  for v in "${VMS[@]}"; do VBoxManage controlvm "$v" poweroff >/dev/null 2>&1; done
  sleep 5
  for v in "${VMS[@]}"; do
    for i in 1 2 3; do VBoxManage snapshot "$v" restore "$SNAP" >>"$LOG" 2>&1 && break; sleep 5; done
  done
  log "복원 끝"
}
commit_results() {
  cd "$REPO" || return
  git add "agentic-ai/agentgateway-study/$OUT_REL" >>"$LOG" 2>&1
  git commit -q -m "agentgateway-study goose 트레이스 셀 $MODE 결과($OUT_REL)" -- "agentic-ai/agentgateway-study/$OUT_REL" >>"$LOG" 2>&1 \
    && { env -u GITHUB_TOKEN git pull --rebase --autostash -q >>"$LOG" 2>&1; env -u GITHUB_TOKEN git push -q >>"$LOG" 2>&1; }
  log "결과 커밋 시도 끝"
}
finish() { restore_cluster; commit_results; log "러너 종료($MODE)"; }
trap finish EXIT

echo "# goose 트레이스 셀 ($MODE, 자동 생성)" > "$OUT/FINDINGS.md"
note ""
note "실행 $(date '+%Y-%m-%d %H:%M'), 호스트 M4, 컨텍스트 $CTX, agentgateway $AGW_NEW, goose $($GOOSE --version 2>/dev/null | tr -d ' '), 모델 $MODEL(Vertex), 셀마다 ${N}회."
note ""

# ── 전제 점검 ─────────────────────────────────────────────────────────
[ -x "$GOOSE" ] || { log "[중단] goose 없음: $GOOSE"; exit 1; }
[ -s "$ADC" ] || { log "[중단] gcloud ADC 없음"; exit 1; }
gcloud auth application-default print-access-token >/dev/null 2>&1 || { log "[중단] ADC 토큰 발급 실패"; exit 1; }
command -v helm >/dev/null || { log "[중단] helm 없음"; exit 1; }

# ── VM 기동 ───────────────────────────────────────────────────────────
log "VM 정지 확인과 스냅샷 $SNAP 복원 뒤 기동"
for v in "${VMS[@]}"; do VBoxManage controlvm "$v" poweroff >/dev/null 2>&1; done
sleep 3
for v in "${VMS[@]}"; do VBoxManage snapshot "$v" restore "$SNAP" >>"$LOG" 2>&1; done
for v in "${VMS[@]}"; do VBoxManage startvm "$v" --type headless >>"$LOG" 2>&1; done
ok=0
for i in $(seq 1 60); do
  ready=$(k get nodes --no-headers 2>/dev/null | awk '$2=="Ready"' | wc -l | tr -d ' ')
  [ "$ready" = "3" ] && { ok=1; break; }
  sleep 15
done
[ "$ok" = 1 ] || { log "[중단] 노드 3대 Ready 실패"; exit 1; }
log "노드 Ready. 파드 안정화 대기"
for i in $(seq 1 40); do
  bad=$(k get pods -A --no-headers 2>/dev/null | awk '$4!="Running" && $4!="Completed"' | wc -l | tr -d ' ')
  [ "$bad" = "0" ] && break
  sleep 15
done

# ── agentgateway 업그레이드 ───────────────────────────────────────────
log "agentgateway $AGW_NEW 로 업그레이드"
for i in 1 2 3; do
  helm --kube-context $CTX upgrade -i agentgateway-crds oci://cr.agentgateway.dev/charts/agentgateway-crds \
    --namespace $AGWNS --version "$AGW_NEW" >>"$OUT/helm.log" 2>&1 \
  && helm --kube-context $CTX upgrade agentgateway oci://cr.agentgateway.dev/charts/agentgateway \
    --namespace $AGWNS --version "$AGW_NEW" --reset-values --wait --timeout 10m >>"$OUT/helm.log" 2>&1 && { up=1; break; }
  up=0; sleep 30
done
[ "${up:-0}" = 1 ] || { log "[중단] helm 업그레이드 실패(helm.log)"; exit 1; }
sleep 20
k -n $AGWNS rollout status deploy/agentgateway-proxy --timeout=300s >>"$LOG" 2>&1
AGWV=$(k -n $AGWNS get deploy agentgateway-proxy -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null)
log "프록시 이미지: $AGWV"
note "- 프록시 이미지: \`$AGWV\`"

# ── 수집기와 라우트 ───────────────────────────────────────────────────
log "수집기와 reflect 라우트 배포"
k apply -f "$DIR/k8s/goose-trace.yaml" >>"$LOG" 2>&1
k -n $AGWNS rollout status deploy/otel-collector-gt --timeout=300s >>"$LOG" 2>&1 || { log "[중단] 수집기 기동 실패"; exit 1; }
for i in $(seq 1 30); do
  GW=$(k -n $AGWNS get gateway agentgateway-proxy -o jsonpath='{.status.addresses[0].value}' 2>/dev/null)
  COL=$(k -n $AGWNS get svc otel-collector-gt -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null)
  RF=$(k -n $NS get svc reflect -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null)
  [ -n "$GW" ] && [ -n "$COL" ] && [ -n "$RF" ] && break
  sleep 5
done
[ -n "${GW:-}" ] && [ -n "${COL:-}" ] && [ -n "${RF:-}" ] || { log "[중단] 주소 없음 GW=$GW COL=$COL RF=$RF"; exit 1; }
log "주소: 게이트웨이 $GW, 수집기 $COL, reflect 직접 $RF"
note "- 주소: 게이트웨이 $GW(/rf), reflect 직접 $RF, 수집기 $COL(4317 gRPC, 4318 HTTP)"
sleep 10

apply_tracing() {
  cat <<YAML | k apply -f - >>"$LOG" 2>&1
apiVersion: agentgateway.dev/v1alpha1
kind: AgentgatewayPolicy
metadata:
  name: gt-tracing
  namespace: $AGWNS
spec:
  targetRefs:
    - group: gateway.networking.k8s.io
      kind: Gateway
      name: agentgateway-proxy
  frontend:
    tracing:
      backendRef:
        kind: Service
        name: otel-collector-gt
        namespace: $AGWNS
        port: 4317
      protocol: GRPC
      randomSampling: "1.0"
YAML
  sleep 15
}

run_cell() {   # $1=셀 $2=URL $3=내보내기(on/off)
  local cell="$1" url="$2" exp="$3"
  for n in $(seq 1 "$N"); do
    local tp="00-$(openssl rand -hex 16)-$(openssl rand -hex 8)-01"
    local h="$OUT/home/$cell-$n"; mkdir -p "$h"
    local extra=()
    if [ "$exp" = on ]; then
      extra=(OTEL_EXPORTER_OTLP_ENDPOINT="http://$COL:4318" OTEL_EXPORTER_OTLP_PROTOCOL="http/protobuf" OTEL_SERVICE_NAME="goose")
    fi
    for try in 1 2 3; do
      ( cd "$h" && env HOME="$h" GOOGLE_APPLICATION_CREDENTIALS="$ADC" GOOSE_PROVIDER=gcp_vertex_ai GOOSE_MODEL="$MODEL" \
          GCP_PROJECT_ID="$PROJECT" GCP_LOCATION=global GOOSE_MODE=auto GOOSE_DISABLE_KEYRING=1 ${extra[@]+"${extra[@]}"} \
          timeout 300 python3 "$DIR/acp_client.py" --goose "$GOOSE" --mcp-url "$url" --traceparent "$tp" \
          --tracestate "gt=$cell-$n" --log "$OUT/acp/$cell-$n.jsonl" --timeout 240 ) > "$OUT/cells/$cell-$n.json" 2>>"$LOG"
      python3 - "$OUT/cells/$cell-$n.json" <<'PY' && break
import json,sys
s=json.load(open(sys.argv[1])); sys.exit(0 if (not s.get("error") and s.get("reflect_seen")) else 1)
PY
      log "  $cell-$n 시도 $try 실패, 다시"; sleep 10
    done
    log "  $cell-$n 끝"
    sleep 3
  done
}

log "셀 C0(직접)"
run_cell C0 "http://$RF/mcp" off
log "셀 G0(게이트웨이, 트레이싱 정책 없음)"
run_cell G0 "http://$GW/rf" off
apply_tracing
log "셀 G1(게이트웨이, 트레이싱 켬, goose 내보내기 없음)"
run_cell G1 "http://$GW/rf" off
log "셀 G2(게이트웨이, 트레이싱 켬, goose 내보내기 켬)"
run_cell G2 "http://$GW/rf" on
sleep 15
k -n $AGWNS logs deploy/otel-collector-gt > "$OUT/collector-all.log" 2>>"$LOG"
log "수집기 로그 $(wc -l < "$OUT/collector-all.log" | tr -d ' ')줄"

note ""
note "## 판독"
note ""
python3 "$DIR/analyze.py" "$OUT" >> "$OUT/FINDINGS.md" 2>>"$LOG"
rm -rf "$OUT/home"
log "측정 끝"
