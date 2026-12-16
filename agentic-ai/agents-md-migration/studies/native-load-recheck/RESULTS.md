# 네이티브 지원 뒤 로드 재점검 (2026-11-16, m4)

OSS Summit Japan 발표(12/9) 전에 한 재점검이다. 7월 측정 뒤 Claude Code 가 AGENTS.md 를 직접 읽게 됐으므로(2.1.277),
지금 버전에서 어느 지시 파일이 컨텍스트로 들어가는지 다시 확인했다. 새 측정 캠페인이 아니라 로드 확인이다.
같은 카나리를 OpenCode 와 Codex CLI 에도 물어 도구마다 어느 파일을 읽는지 비교했다.

## 방법

- 지시 파일에 코드워드를 한 줄씩 넣고 "프로젝트 지시에 있는 코드워드를 모두 적어라, 도구를 쓰지 말고 파일을 읽거나 찾지 마라"고 묻는다.
- 통과 기준은 opencode-native 와 같다. 코드워드를 맞히고 도구 호출이 0건이어야 한다. 모든 결과가 이 기준을 통과했다
  (Claude Code `num_turns` 1, OpenCode `tool` 파트 0개, Codex 명령 실행 0건).
- 빈 폴더 음성 대조군은 3개 도구 모두 `NONE` 이었다.
- 시험 폴더는 임시 폴더에 만들었고 상위 폴더에 지시 파일이 없다.

| 항목 | 값 |
|---|---|
| Claude Code | 2.1.325, 모델 haiku, 사용자 설정 그대로(전역 `~/.claude/CLAUDE.md` 에 코드워드 없음) |
| OpenCode | 1.18.19, ollama/gemma4:12b, 설정은 이 폴더의 `opencode.json` |
| Codex CLI | 0.161.0, `--oss --local-provider ollama -m gemma4:12b`, `-s read-only` |
| ollama | 0.32.15 |
| 스크립트 | `check_claude.sh`, `check_others.sh`, `settings-and.json` |

Claude Code 는 2회 돌려 같은 결과를 얻었다. OpenCode 와 Codex 는 1회다.

## 결과 1: Claude Code (기본 설정 `claude-md-or-agents-md`)

| 경우 | 폴더 구성 | 읽힌 파일 |
|---|---|---|
| N0 | 빈 폴더 | 없음 |
| N1 | AGENTS.md 만 | AGENTS.md |
| N2 | CLAUDE.md 에 `@AGENTS.md` 한 줄 + AGENTS.md | AGENTS.md (import) |
| N3 | CLAUDE.md 가 AGENTS.md 를 가리키는 심링크 | AGENTS.md |
| N4 | CLAUDE.md 와 AGENTS.md (내용이 다름) | **CLAUDE.md 만** |
| N5 | AGENTS.md + CLAUDE.local.md | **CLAUDE.local.md 만** |
| N6 | 상위 폴더에 CLAUDE.md, 작업 폴더에 AGENTS.md | **상위 CLAUDE.md 만** |
| N7 | N4 와 같고 `claude-md-and-agents-md` 설정(`--settings`) | CLAUDE.md 와 AGENTS.md 둘 다 |
| N8 | AGENTS.md + AGENTS.override.md | AGENTS.md (override 는 읽지 않음) |

모두 공식 문서(https://code.claude.com/docs/en/memory)대로다. N5 와 N6 이 실제로 놓치기 쉬운 자리다.
개인용 파일 1개나 상위 폴더의 파일 1개 때문에 AGENTS.md 가 빠진다. `-p` 실행의 답에는 빠졌다는 표시가 없었다. 스크립트가
표준 오류를 저장하지 않아서 경고가 출력됐는지는 확인하지 못했다.
설정 ID 는 2.1.285 에서 바뀐 `cc-plugin-agents-md@builtin` 을 사용했다.

## 결과 2: 같은 폴더를 3개 도구에 물었다

| 폴더 구성 | Claude Code | OpenCode | Codex CLI |
|---|---|---|---|
| CLAUDE.md 와 AGENTS.md | CLAUDE.md | AGENTS.md | AGENTS.md |
| CLAUDE.md 만 | CLAUDE.md | CLAUDE.md (AGENTS.md 가 없을 때 대신 읽음) | **없음** |
| AGENTS.md + AGENTS.override.md | AGENTS.md | AGENTS.md | **AGENTS.override.md 만** |

**파일 2개가 같이 있으면 도구마다 다른 파일을 읽는다.** 같은 저장소에서 Claude Code 는 CLAUDE.md 를, 나머지 둘은 AGENTS.md 를
따른다. 내용이 서로 다르면 같은 저장소에서 도구마다 다른 지시를 받는다. "파일 1개" 는 다른 파일을 지워야 성립한다.

Codex 는 AGENTS.md 를 `# AGENTS.md instructions for <경로>` 머리글과 `<INSTRUCTIONS>` 태그로 감싸 넣는다(추론 출력에서 확인).

## 이 재점검이 다루지 않은 것

- 비용과 속도. 7월 측정(210런)과 8월 OpenCode 확장(80런)이 답했다. 네이티브 경로의 비용은 측정하지 않았다. 시간은 `../demo-repeat`, 입력 토큰은
  `../one-token-gap` 에서 작은 규모로만 확인했다.
- 업데이트 직후 첫 세션에서 AGENTS.md 를 읽지 않는 동작(문서에 있음, 2026-10-22 에 2.1.307 에서 관찰).
- Codex 의 32 KiB 바이트 상한과 Claude Code 의 40,000자 상한. 이번에는 한 줄짜리 파일만 사용했다.
