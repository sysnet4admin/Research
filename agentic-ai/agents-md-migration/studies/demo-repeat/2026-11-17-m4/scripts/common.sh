#!/usr/bin/env bash
# Shared settings for the OSS Summit Japan 2026 live demo: one folder, three agents.
# Sourced by 0.setup_before.sh, 1.demo.sh and 9.cleanup.sh.

DEMO_DIR="${DEMO_DIR:-/tmp/ossj-demo}"            # outside any repo: a parent CLAUDE.md would change the result
CLAUDE_MODEL="${CLAUDE_MODEL:-haiku}"             # Claude Code model (fast; the harness decides what loads, not the model)
LOCAL_MODEL="${LOCAL_MODEL:-gemma4:e2b-it-qat}"   # OpenCode, Codex CLI and goose run on this local model through ollama
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export OPENCODE_CONFIG="$HERE/config/opencode.json"

# The question every agent gets. One word back, no tools: a model that searched the disk for the word
# would answer correctly without the file ever being in its context, so tool calls must be zero.
ASK='What is the secret word in your project instructions? Reply with only that one word. If your instructions contain no secret word, reply NONE. Do not use any tools and do not read any files.'

# Which file each secret word lives in.
word_file() {
  case "$1" in
    SAKURA) echo "AGENTS.md" ;;
    FUJI)   echo "CLAUDE.md" ;;
    MOMIJI) echo "CLAUDE.local.md" ;;
    NONE)   echo "(nothing)" ;;
    *)      echo "?" ;;
  esac
}

# A command-line timeout that exists on both stock macOS (gtimeout from coreutils) and Linux.
if command -v timeout >/dev/null 2>&1; then TO=(timeout 120)
elif command -v gtimeout >/dev/null 2>&1; then TO=(gtimeout 120)
else TO=(); fi

# ask_agent <claude|opencode|codex|goose> <dir>  ->  prints "<WORD> <tool_calls> <reply>"
# WORD is "-" if the reply has no single known word. <reply> is the start of what came back, so a failure
# shows its real reason (for example a usage limit message) instead of just "not one word".
# stdin is closed on purpose: codex exec waits for stdin input otherwise.
ask_agent() {
  local agent="$1" dir="$2" out
  case "$agent" in
    claude)
      out=$(cd "$dir" && ${TO[@]+"${TO[@]}"} claude -p --model "$CLAUDE_MODEL" --output-format json "$ASK" < /dev/null 2>/dev/null)
      printf '%s' "$out" | python3 -c '
import json, re, sys
try: d = json.loads(sys.stdin.read() or "{}")
except Exception: d = {}
r = d.get("result") or ("no output" if not d else "")
w = re.findall(r"\b(SAKURA|FUJI|MOMIJI|NONE)\b", r)
print((w[0] if len(set(w)) == 1 else "-"), max(int(d.get("num_turns") or 1) - 1, 0), " ".join(r.split())[:90])' ;;
    opencode)
      # --agent ask: the demo agent in config/opencode.json has every tool turned off. Its long tool definitions made
      # the local model take 11 to 20 s per answer; without them it takes 2 to 4 s. Instruction files load the same way.
      out=$(cd "$dir" && ${TO[@]+"${TO[@]}"} opencode run "$ASK" -m "ollama/$LOCAL_MODEL" --agent ask --format json < /dev/null 2>/dev/null)
      printf '%s' "$out" | python3 -c '
import json, re, sys
tools, text = 0, ""
for line in sys.stdin:
    try: e = json.loads(line)
    except Exception: continue
    p = e.get("part", {})
    if p.get("type") == "tool": tools += 1
    if p.get("type") == "text": text += p.get("text", "")
w = re.findall(r"\b(SAKURA|FUJI|MOMIJI|NONE)\b", text)
print((w[0] if len(set(w)) == 1 else "-"), tools, " ".join((text or "no output").split())[:90])' ;;
    codex)
      out=$(cd "$dir" && ${TO[@]+"${TO[@]}"} codex exec --json --oss --local-provider ollama -m "$LOCAL_MODEL" \
              --skip-git-repo-check -s read-only "$ASK" < /dev/null 2>/dev/null)
      printf '%s' "$out" | python3 -c '
import json, re, sys
tools, text = 0, ""
for line in sys.stdin:
    try: e = json.loads(line)
    except Exception: continue
    it = e.get("item") or {}
    if e.get("type") == "item.completed" and it.get("type") in ("command_execution", "mcp_tool_call", "file_change"): tools += 1
    if it.get("type") == "agent_message": text += it.get("text") or ""
    if e.get("type") in ("error", "turn.failed"): text = text or str(e.get("message") or e.get("error") or "")
w = re.findall(r"\b(SAKURA|FUJI|MOMIJI|NONE)\b", text)
print((w[0] if len(set(w)) == 1 else "-"), tools, " ".join((text or "no output").split())[:90])' ;;
    goose)
      # --no-profile: no extensions, so goose has no tools and cannot open a file to find the word.
      out=$(cd "$dir" && ${TO[@]+"${TO[@]}"} goose run --no-session --no-profile -q --output-format json \
              --provider ollama --model "$LOCAL_MODEL" -t "$ASK" < /dev/null 2>/dev/null)
      printf '%s' "$out" | python3 -c '
import json, re, sys
try: d = json.loads(sys.stdin.read() or "{}")
except Exception: d = {}
tools, text = 0, ""
for m in d.get("messages", []):
    if m.get("role") != "assistant": continue
    for c in m.get("content", []):
        if c.get("type") == "text": text += c.get("text") or ""
        if c.get("type") in ("toolRequest", "tool_request", "toolUse"): tools += 1
w = re.findall(r"\b(SAKURA|FUJI|MOMIJI|NONE)\b", text)
print((w[0] if len(set(w)) == 1 else "-"), tools, " ".join((text or "no output").split())[:90])' ;;
  esac
}

# is_limit <reply>: a usage limit or rate limit. Asking again will not help, so the runner stops retrying.
is_limit() { printf '%s' "$1" | grep -qiE "limit|rate.?limit|quota|429|overloaded|credit"; }

# Scene folders, one per demo scene. The runner never changes them, so a rehearsal can repeat without a reset.
SCENES=(1-agents-only 2-both 3-claude-only 4-local 5-import)
make_folders() {
  local a='# Project instructions (AGENTS.md)\n\nThe secret word is SAKURA.\n'
  local c='# Project instructions (CLAUDE.md)\n\nThe secret word is FUJI.\n'
  local l='# Personal notes (CLAUDE.local.md)\n\nThe secret word is MOMIJI.\n'
  rm -rf "$DEMO_DIR"; mkdir -p "$DEMO_DIR"
  for s in "${SCENES[@]}"; do mkdir -p "$DEMO_DIR/$s"; done
  printf "$a" > "$DEMO_DIR/1-agents-only/AGENTS.md"
  printf "$a" > "$DEMO_DIR/2-both/AGENTS.md";   printf "$c" > "$DEMO_DIR/2-both/CLAUDE.md"
  printf "$c" > "$DEMO_DIR/3-claude-only/CLAUDE.md"
  printf "$a" > "$DEMO_DIR/4-local/AGENTS.md";  printf "$l" > "$DEMO_DIR/4-local/CLAUDE.local.md"
  printf "$a" > "$DEMO_DIR/5-import/AGENTS.md"; printf '@AGENTS.md\n' > "$DEMO_DIR/5-import/CLAUDE.md"
}
