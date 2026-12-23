#!/usr/bin/env bash
# How many requests does an MCP backend receive for one tools/call through agentgateway?
#   ./check.sh                              agentgateway v1.8.1
#   AGW_VERSION=v1.9.0-alpha.1 ./check.sh   another release
# Needs bash, curl and Python 3.10+. The first run downloads the official agentgateway binary (checksum verified)
# and creates a virtual environment in WORK. Everything listens on 127.0.0.1. macOS (arm64) or Linux.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; V="${AGW_VERSION:-v1.8.1}"; SDK="${MCP_VERSION:-2.2.0}"
WORK="${WORK:-${TMPDIR:-/tmp}/agentgateway-stateless-repro}"; CALLS="${CALLS:-1000}"; PORT="${PORT:-19400}"
os=$(uname -s | tr '[:upper:]' '[:lower:]'); arch=$(uname -m); [ "$arch" = x86_64 ] && arch=amd64; [ "$arch" = aarch64 ] && arch=arm64
BIN="agentgateway-$os-$arch"; GW="$WORK/$V/$BIN"; PY="$WORK/venv-$SDK/bin/python"
if [ ! -x "$GW" ]; then
  echo "Downloading $BIN $V"; mkdir -p "$WORK/$V"; url="https://github.com/agentgateway/agentgateway/releases/download/$V/$BIN"
  curl -fsSL -o "$GW.part" "$url"; want=$(curl -fsSL "$url.sha256" | awk '{print $1}')
  got=$( (command -v sha256sum >/dev/null && sha256sum "$GW.part" || shasum -a 256 "$GW.part") | awk '{print $1}')
  [ "$want" = "$got" ] || { echo "checksum mismatch for $BIN $V"; exit 1; }
  chmod +x "$GW.part"; mv "$GW.part" "$GW"
fi
[ -x "$PY" ] || { echo "Creating a virtual environment (mcp $SDK)"; python3 -m venv "$WORK/venv-$SDK"; PIP_DISABLE_PIP_VERSION_CHECK=1 "$PY" -m pip install -q "mcp==$SDK" uvicorn; }
RUN=$(mktemp -d); trap 'cat "$RUN"/*.pid 2>/dev/null | xargs kill -9 2>/dev/null || true; rm -rf "$RUN"' EXIT

config() { # port, stateful|stateless. The backend listens on port+1.
  cat <<Y
config: {adminAddr: "127.0.0.1:$(($1 + 2))", statsAddr: "127.0.0.1:$(($1 + 3))", readinessAddr: "127.0.0.1:$(($1 + 4))"}
binds:
- port: $1
  listeners:
  - routes:
    - backends:
      - mcp:
          statefulMode: $2
          targets:
          - name: demo
            mcp:
              host: http://127.0.0.1:$(($1 + 1))/mcp
Y
}
cell() { # port, gateway mode, server mode, client script, calls, label
  config "$1" "$2" > "$RUN/$1.yaml"
  "$PY" "$HERE/server.py" $(($1 + 1)) "$3" > "$RUN/$1.server.log" 2>&1 & echo $! > "$RUN/$1a.pid"
  "$GW" -f "$RUN/$1.yaml" > "$RUN/$1.gw.log" 2>&1 & echo $! > "$RUN/$1b.pid"
  for _ in $(seq 100); do "$PY" -c "import socket,sys; [socket.create_connection(('127.0.0.1', p), 1).close() for p in ($1, $1 + 1)]" 2>/dev/null && break; sleep .2; done
  "$PY" "$HERE/$4" "$1" $(($1 + 1)) "$5" "$6" "$2" > "$RUN/$1.out" 2>&1 || echo "failed: $6, $2" >> "$RUN/$1.out"; }

echo; echo "agentgateway $V, mcp $SDK"; echo; echo "One curl tools/call in Stateless mode. The backend received:"
config "$PORT" stateless > "$RUN/one.yaml"
"$PY" "$HERE/minimal-server.py" $((PORT + 1)) > "$RUN/one.log" 2>&1 & echo $! > "$RUN/one-a.pid"
"$GW" -f "$RUN/one.yaml" > "$RUN/one.gw.log" 2>&1 & echo $! > "$RUN/one-b.pid"
for _ in $(seq 100); do curl -s -o /dev/null "http://127.0.0.1:$PORT/" && curl -s -o /dev/null "http://127.0.0.1:$((PORT + 1))/" && break; sleep .2; done
curl -s -m 10 -o /dev/null "http://127.0.0.1:$PORT/mcp" -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' -H 'MCP-Protocol-Version: 2025-06-18' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get-sum","arguments":{"a":1,"b":2}}}'; sleep 1
grep -oE '"(POST|DELETE) /mcp[^"]*" [0-9]+.*' "$RUN/one.log" | sed 's/^/    /'
echo; printf '%-12s %-10s %-26s %7s %9s %9s\n' "client" "gateway" "backend" "calls" "received" "per call"
# The five cells use their own ports and only count requests, so they run at the same time.
pids=()
cell $((PORT + 10)) stateful  stateful  client.py "$CALLS" "issues session IDs" & pids+=($!)
cell $((PORT + 20)) stateless stateful  client.py "$CALLS" "issues session IDs" & pids+=($!)
cell $((PORT + 30)) stateless stateless client.py "$CALLS" "no session IDs" & pids+=($!)
cell $((PORT + 40)) stateful  stateful  modern.py 300 "issues session IDs" & pids+=($!)
cell $((PORT + 50)) stateless stateful  modern.py 300 "issues session IDs" & pids+=($!)
wait "${pids[@]}"; cat "$RUN"/*.out
! grep -q "^failed" "$RUN"/*.out
