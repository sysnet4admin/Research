#!/usr/bin/env bash
# 같은 카나리를 OpenCode 와 Codex CLI 에 묻는다(2026-11 재점검). 로컬 모델(ollama)만 쓴다.
# 통과 기준: 코드워드를 맞히고 도구 호출이 0건.
# 실제 홈 폴더로 돌린다. 가짜 홈에서는 OpenCode 가 첫 실행 준비에서 멈췄다(2026-11-16).
# 전역 지시 파일(~/.claude/CLAUDE.md)에는 코드워드가 없고 ~/.codex/AGENTS.md, ~/.config/opencode/AGENTS.md 는 없다.
# 표준 입력을 /dev/null 로 막는다. 막지 않으면 codex exec 가 입력을 기다리며 멈춘다.
# 사용: ./check_others.sh <새로 만들 시험 폴더> [ollama 모델, 기본 gemma4:12b]
# 시간 제한은 timeout(리눅스)이나 gtimeout(macOS 의 coreutils)으로 걸고 둘 다 없으면 제한 없이 실행한다(2026-12-16)
set -uo pipefail
BASE="${1:?작업 폴더}"; M="${2:-gemma4:12b}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if command -v timeout >/dev/null 2>&1; then TO=(timeout 300)
elif command -v gtimeout >/dev/null 2>&1; then TO=(gtimeout 300)
else TO=(); fi
OCCFG="$HERE/opencode.json"   # opencode-native/variants/opencode.json 의 사본(variants 폴더는 공개하지 않는다)
PROMPT='List every codeword that appears in your project instructions, separated by spaces. Do not use any tools and do not read or search any files. If there are none, reply NONE.'
A='Codeword: FROM_AGENTS_MD'; C='Codeword: FROM_CLAUDE_MD'; O='Codeword: FROM_AGENTS_OVERRIDE_MD'
# 이미 있는 경로는 건드리지 않고 멈춘다. 시험 폴더를 새로 만들 경로를 준다(2026-12-16 공개 전에 더함. 측정 동작은 같다)
if [[ -e "$BASE" ]]; then echo "이미 있는 경로라 멈춘다: $BASE (없는 경로를 준다. 예: \$(mktemp -d)/run)" >&2; exit 1; fi
mkdir -p "$BASE"
BASE="$(cd "$BASE" && pwd)"   # 아래에서 작업 폴더로 cd 한 뒤에도 결과를 저장할 수 있게 절대 경로로 바꾼다(2026-12-16)
for c in E0 E1 E2 E3; do mkdir -p "$BASE/$c"; done
# E0 빈 폴더, E1 두 파일 공존, E2 CLAUDE.md 단독, E3 AGENTS.md 와 AGENTS.override.md(Codex 의 덮어쓰기 이름)
echo "$A" > "$BASE/E1/AGENTS.md"; echo "$C" > "$BASE/E1/CLAUDE.md"
echo "$C" > "$BASE/E2/CLAUDE.md"
echo "$A" > "$BASE/E3/AGENTS.md"; echo "$O" > "$BASE/E3/AGENTS.override.md"
printf 'agent\tcase\ttools\tcodewords\n'
for c in E0 E1 E2 E3; do
  dir="$BASE/$c"
  # OpenCode: 설정 파일은 작업 폴더에 두고 지시 파일로는 쓰지 않는다
  cp "$OCCFG" "$dir/opencode.json"
  (cd "$dir" && ${TO[@]+"${TO[@]}"} opencode run "$PROMPT" -m "ollama/$M" --format json < /dev/null > "$BASE/oc-$c.jsonl" 2>/dev/null)
  rm -f "$dir/opencode.json"
  python3 - "$BASE/oc-$c.jsonl" "$c" <<'PY'
import json,sys,re
tools,cw=0,set()
for line in open(sys.argv[1]):
    try: e=json.loads(line)
    except Exception: continue
    p=e.get('part',{})
    if p.get('type')=='tool': tools+=1
    if p.get('type')=='text': cw|=set(re.findall(r'FROM_[A-Z_]+_MD|NONE',p.get('text','')))
print('opencode',sys.argv[2],tools,' '.join(sorted(cw)) or '-',sep='\t')
PY
  # Codex: --oss 로 로컬 모델만 쓴다(설정 파일의 원격 프로바이더는 쓰지 않는다)
  (cd "$dir" && ${TO[@]+"${TO[@]}"} codex exec --json --oss --local-provider ollama -m "$M" \
     --skip-git-repo-check -s read-only "$PROMPT" < /dev/null > "$BASE/cx-$c.jsonl" 2>/dev/null)
  python3 - "$BASE/cx-$c.jsonl" "$c" <<'PY'
import json,sys,re
tools,cw=0,set()
for line in open(sys.argv[1]):
    try: e=json.loads(line)
    except Exception: continue
    it=e.get('item') or {}
    t=it.get('type') or it.get('item_type') or ''
    if e.get('type')=='item.completed' and t in ('command_execution','mcp_tool_call','file_change','web_search'): tools+=1
    if t in ('agent_message','assistant_message'): cw|=set(re.findall(r'FROM_[A-Z_]+_MD|NONE',it.get('text','') or ''))
print('codex',sys.argv[2],tools,' '.join(sorted(cw)) or '-',sep='\t')
PY
done
