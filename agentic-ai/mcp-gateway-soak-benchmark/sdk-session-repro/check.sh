#!/usr/bin/env bash
# Does the Python MCP SDK drop a session after the client closes it with DELETE?
#   ./check.sh               mcp 2.0.0 (affected) and 2.2.0 (fixed)
#   ./check.sh 2.1.1 2.2.0   other 2.x versions
# Runs the MCP server of this study (../../mcp-migration/studies/stateless-scaleout/b-server/server.py) without Kubernetes
# or a gateway, opens and closes SESSIONS sessions, and shows how many the SDK still holds. Needs bash and Python 3.10+.
# The first run creates one virtual environment per version in WORK. Everything listens on 127.0.0.1. macOS or Linux.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; SERVER="$HERE/../../mcp-migration/studies/stateless-scaleout/b-server/server.py"
WORK="${WORK:-${TMPDIR:-/tmp}/mcp-sdk-session-repro}"; SESSIONS="${SESSIONS:-5000}"; PORT="${PORT:-19500}"; PYTHON="${PYTHON:-python3}"
[ $# -gt 0 ] || set -- 2.0.0 2.2.0
[ -f "$SERVER" ] || { echo "server.py of mcp-migration not found. Run this from a clone of the whole repository."; exit 1; }
[ "$SESSIONS" -gt 500 ] || { echo "SESSIONS must be larger than 500 (the warm-up)."; exit 1; }
"$PYTHON" -c 'import sys; sys.exit(sys.version_info < (3, 10))' || { echo "Python 3.10 or later is needed: PYTHON=python3.12 ./check.sh"; exit 1; }
for v in "$@"; do
  "$WORK/venv-$v/bin/python" -c 'import mcp, uvicorn' 2>/dev/null && continue
  echo "Creating a virtual environment (mcp $v)"; "$PYTHON" -m venv "$WORK/venv-$v"
  PIP_DISABLE_PIP_VERSION_CHECK=1 "$WORK/venv-$v/bin/python" -m pip install -q "mcp==$v" uvicorn
done
RUN=$(mktemp -d); trap 'cat "$RUN"/*.pid 2>/dev/null | xargs kill -9 2>/dev/null || true; rm -rf "$RUN"' EXIT

cell() { # port, SDK version, server mode
  local py="$WORK/venv-$2/bin/python"
  "$py" "$HERE/server.py" "$SERVER" "$1" "$3" > "$RUN/$1.log" 2>&1 & echo $! > "$RUN/$1.pid"
  "$py" "$HERE/client.py" "$1" "$(cat "$RUN/$1.pid")" "$SESSIONS" "$2" "$3" > "$RUN/$1.out" 2>&1 ||
    { echo "failed: mcp $2, $3"; tail -5 "$RUN/$1.log"; } >> "$RUN/$1.out"; }

echo "Opening and closing $SESSIONS sessions on each server ($("$PYTHON" -V), $(uname -sm))"
# The servers use their own ports, and session counts and memory do not depend on speed, so they run at the same time.
n=0; pids=()
for v in "$@"; do cell $((PORT + n)) "$v" stateful & pids+=($!); n=$((n + 1)); done
cell $((PORT + n)) "$1" stateless & pids+=($!)
wait "${pids[@]}"
echo; printf '%-8s %-10s %8s %8s %11s %25s %13s\n' "mcp" "server" "opened" "closed" "still held" "RSS, 500 -> $SESSIONS" "per session"
cat "$RUN"/*.out
! grep -q "^failed" "$RUN"/*.out
