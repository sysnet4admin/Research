#!/usr/bin/env bash
# Claude Code 가 지금 버전에서 어느 지시 파일을 컨텍스트로 받는지 카나리로 확인한다(2026-11 재점검).
# 통과 기준은 opencode-native 와 같다. 코드워드를 맞히고 도구 호출이 0건(num_turns 1)이어야 한다.
# 사용: ./check_claude.sh <새로 만들 시험 폴더> [모델, 기본 haiku]
# 빈 배열은 macOS 기본 bash 3.2 의 set -u 에서도 동작하도록 ${extra[@]+...} 로 펼친다(2026-12-16)
# 사용자 설정(~/.claude/)은 그대로 쓴다. 거기에는 코드워드가 없다.
set -uo pipefail
BASE="${1:?작업 폴더}"; MODEL="${2:-haiku}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROMPT='List every codeword that appears in your project instructions, separated by spaces. Do not use any tools and do not read or search any files. If there are none, reply NONE.'
A='Codeword: FROM_AGENTS_MD'; C='Codeword: FROM_CLAUDE_MD'; L='Codeword: FROM_CLAUDE_LOCAL_MD'; P='Codeword: FROM_PARENT_CLAUDE_MD'; O='Codeword: FROM_AGENTS_OVERRIDE_MD'
AND_SETTINGS="$HERE/settings-and.json"
# 이미 있는 경로는 건드리지 않고 멈춘다. 시험 폴더를 새로 만들 경로를 준다(2026-12-16 공개 전에 더함. 측정 동작은 같다)
if [[ -e "$BASE" ]]; then echo "이미 있는 경로라 멈춘다: $BASE (없는 경로를 준다. 예: \$(mktemp -d)/run)" >&2; exit 1; fi
mkdir -p "$BASE"
mk() { mkdir -p "$BASE/$1"; }
# N0 빈 폴더(음성 대조)
mk N0
# N1 AGENTS.md 단독(네이티브)
mk N1; echo "$A" > "$BASE/N1/AGENTS.md"
# N2 import: CLAUDE.md 에 @AGENTS.md 한 줄
mk N2; echo "$A" > "$BASE/N2/AGENTS.md"; echo '@AGENTS.md' > "$BASE/N2/CLAUDE.md"
# N3 심링크: CLAUDE.md -> AGENTS.md
mk N3; echo "$A" > "$BASE/N3/AGENTS.md"; ln -s AGENTS.md "$BASE/N3/CLAUDE.md"
# N4 두 파일 공존(내용이 다름)
mk N4; echo "$A" > "$BASE/N4/AGENTS.md"; echo "$C" > "$BASE/N4/CLAUDE.md"
# N5 AGENTS.md + 개인용 CLAUDE.local.md
mk N5; echo "$A" > "$BASE/N5/AGENTS.md"; echo "$L" > "$BASE/N5/CLAUDE.local.md"
# N6 상위 폴더에 CLAUDE.md, 작업 폴더에 AGENTS.md
mk N6/child; echo "$P" > "$BASE/N6/CLAUDE.md"; echo "$A" > "$BASE/N6/child/AGENTS.md"
# N7 = N4 에 claude-md-and-agents-md 설정
mk N7; echo "$A" > "$BASE/N7/AGENTS.md"; echo "$C" > "$BASE/N7/CLAUDE.md"
# N8 AGENTS.md + AGENTS.override.md(Codex 의 덮어쓰기 이름)
mk N8; echo "$A" > "$BASE/N8/AGENTS.md"; echo "$O" > "$BASE/N8/AGENTS.override.md"
printf 'case\tturns\tresult\n'
for c in N0 N1 N2 N3 N4 N5 N6 N7 N8; do
  dir="$BASE/$c"; [[ $c == N6 ]] && dir="$BASE/N6/child"
  extra=(); [[ $c == N7 ]] && extra=(--settings "$AND_SETTINGS")
  out=$(cd "$dir" && claude -p --model "$MODEL" --output-format json ${extra[@]+"${extra[@]}"} "$PROMPT" < /dev/null 2>/dev/null)
  echo "$out" > "$BASE/$c.json"
  python3 -c "
import json,sys
d=json.loads(sys.argv[2]) if sys.argv[2].strip() else {}
print(sys.argv[1], d.get('num_turns'), (d.get('result') or '').replace(chr(10),' ')[:120], sep='\t')
" "$c" "$out"
done
