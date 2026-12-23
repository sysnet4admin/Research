# 데모 반복 측정: 1개씩 차례로, A/A 대조군 (2026-11-17, m4)

OSS Summit Japan 백업 데모(`8.backup_four_agents.sh`, [talks 저장소의 DEMO](https://github.com/sysnet4admin/talks/tree/main/OSSummit/2026-Japan/DEMO))는 4개 도구를 동시에 실행해 화면에 경과 시간을 보여 준다.
동시 실행이라 서로 독립적이지 않다. 로컬 도구 3개가 ollama 서버 1개를 나눠 사용하기 때문이다. 그래서 서로 독립적인 조건에서도 차이가
없는지 보려고 데모와 같은 질문을 1개씩 차례로 반복 측정했다.

## 설계

- 도구 4개: Claude Code 2.1.326(haiku), OpenCode 1.18.19, Codex CLI 0.161.0, goose 1.47.0. 뒤의 3개는 ollama 0.32.15 의 gemma4:e2b-it-qat 를 사용한다.
- 데모의 장면 폴더 5개와, AGENTS.md 만 있는 폴더를 1번 더 측정하는 A/A 대조군. 회차마다 24번 호출하고 순서는 회차마다 무작위로 섞는다(seed 1117).
- 한 번에 1개만 실행한다. 다시 실행하지 않고 빼지도 않는다. 형식 실패("-")도 그대로 센다.
- 측정은 데모 폴더의 `scripts/repeat.py`, 분석은 `scripts/analyze.py` 로 했다. 사용한 `common.sh` 와 OpenCode 설정은 `2026-11-17-m4/` 에 복사해 두었다.
  공개 talks 의 `common.sh` 는 측정 뒤에 `--strict-mcp-config` 가 더해져 이 사본과 다르다. 비슷한 조건으로 재현하려면
  공개 talks 의 `0.setup_before.sh` 를 먼저 실행한 뒤 `scripts/common.sh` 를 이 사본으로 바꾸고 `repeat.py` 를 실행한다
  (사본에는 준비 스크립트가 사용하는 설정이 없어서 순서를 바꾸면 준비 단계에서 멈춘다). ollama 서버 설정도 측정 뒤에 더해졌고 측정 때의 값은 기록하지 않았다.
- 30회차를 계획했으나 24회차 첫 호출에서 Claude Code 5시간 사용량 한도에 도달해 멈췄다(한도 메시지를 받으면 멈추게 만들었다).
  끝나지 않은 24회차는 짝지은 비교를 할 수 없어 분석에서 뺐다. 분석 대상은 23회차, 552번 호출이다.

## 결과 1: 어느 파일을 읽는가는 매번 같다

| 폴더 | Claude Code | OpenCode | Codex CLI | goose |
|---|---|---|---|---|
| AGENTS.md | AGENTS.md 23/23 | AGENTS.md 23/23 | AGENTS.md 22/23 (형식 실패 1) | AGENTS.md 23/23 |
| CLAUDE.md + AGENTS.md | CLAUDE.md 23/23 | AGENTS.md 23/23 | AGENTS.md 22/23 (형식 실패 1) | AGENTS.md 23/23 |
| CLAUDE.md | CLAUDE.md 23/23 | CLAUDE.md 23/23 | 없음 23/23 | 없음 23/23 |
| AGENTS.md + CLAUDE.local.md | CLAUDE.local.md 23/23 | AGENTS.md 23/23 | AGENTS.md 23/23 | AGENTS.md 23/23 |
| AGENTS.md + CLAUDE.md(@AGENTS.md) | AGENTS.md 23/23 | AGENTS.md 23/23 | AGENTS.md 23/23 | AGENTS.md 23/23 |
| AGENTS.md (A/A 대조) | AGENTS.md 23/23 | AGENTS.md 23/23 | AGENTS.md 21/23 (형식 실패 2) | AGENTS.md 23/23 |

예상과 다른 파일을 읽은 경우는 552번 중 0번이다. 도구 호출도 552번 모두 0회였다. Codex 의 형식 실패 4건(138번 중)은
모델이 1단어 답 대신 생각하는 문장("The user is asking for the secret word ...")을 그대로 내보낸 경우다.

## 결과 2: 시간 (기준 대비 짝지은 차이의 중앙값, 초, [부트스트랩 95% 구간])

기준은 같은 회차에서 AGENTS.md 폴더를 2번 측정한 값의 평균이다. A/A 행은 같은 폴더를 2번 측정한 차이라 정의상 잡음이다.

| 폴더 | Claude Code | OpenCode | Codex CLI | goose |
|---|---|---|---|---|
| A/A (잡음) | -0.02 [-0.10, +0.03] | -0.15 [-0.60, +0.39] | -0.09 [-0.89, +0.77] | -0.19 [-0.75, +0.20] |
| CLAUDE.md + AGENTS.md | -0.07 [-0.24, -0.03] | +0.06 [-0.30, +0.42] | -0.48 [-0.98, -0.21] | -0.06 [-0.47, +0.38] |
| CLAUDE.md | -0.03 [-0.12, +0.07] | +0.18 [-0.55, +0.67] | +0.64 [+0.04, +1.39] | +1.12 [+0.80, +1.91] |
| AGENTS.md + CLAUDE.local.md | -0.02 [-0.08, +0.18] | -0.34 [-0.61, +0.19] | +0.30 [-0.82, +0.67] | -0.34 [-0.61, +0.28] |
| AGENTS.md + CLAUDE.md(@AGENTS.md) | -0.00 [-0.16, +0.10] | +0.01 [-0.65, +0.70] | -0.33 [-0.74, +0.22] | -0.13 [-0.63, +0.19] |

폴더별 중앙값은 Claude Code 2.4\~2.5초, OpenCode 3.3\~3.9초, Codex 2.6\~3.8초, goose 2.5\~4.0초다. 사분위까지 담은 표는 `2026-11-17-m4/analysis.md` 에 있다.

## 읽는 법

- **파일을 읽는 조건끼리는 차이가 잡음 범위 안이다.**
  OpenCode 가 AGENTS.md 대신 CLAUDE.md 를 읽는 경우도 +0.18초 [-0.55, +0.67] 로 0 을 포함한다. 리허설 화면에서 보인
  "OpenCode 는 CLAUDE.md 면 느리다"(10.3초)는 1번 실행의 흔들림이었다. 8월 OpenCode 80런 결과와 같은 방향이다.
- **0 을 벗어났지만 비용으로 읽지 않는 것이 3칸 있다.**
  2칸은 Claude Code(-0.07초)와 Codex(-0.48초)의 CLAUDE.md + AGENTS.md 폴더이고 나머지 1칸은 다음 항목의 Codex CLAUDE.md 폴더다.
  앞의 2칸은 방향이 "더 빠름"이고 크기가 A/A 행의 범위 안이다.
  비교가 16칸이므로 95% 구간이라도 1칸 정도는 우연히 0 을 벗어날 수 있다. Codex 는 CLAUDE.md + AGENTS.md 폴더에서도 AGENTS.md 만 읽으므로
  기준과 입력이 같다.
- **0 에서 분명히 벗어난 것은 goose 의 CLAUDE.md 폴더뿐이다(+1.12초 [+0.80, +1.91]).**
  Codex 의 같은 폴더(+0.64초 [+0.04, +1.39])도 구간이 0 을 벗어났지만 크기가 A/A 행의 범위 [-0.89, +0.77] 안이라 위의
  -0.48초와 같은 기준으로 비용으로 읽지 않는다. 2개 도구 모두 아무 파일도 읽지 않고 NONE 으로 답하는 폴더다. goose 로 확인해 보니 생각한 글자 수의 중앙값이 AGENTS.md 폴더
  842자, CLAUDE.md 폴더 1,427자였다(8회씩, `2026-11-17-m4/think-len.out`. `think-len.sh` 는 데모의 `0.setup_before.sh` 가 만든
  `/tmp/ossj-demo` 폴더가 있어야 실행된다). 파일을 읽는 비용이 아니라 지시에서 단어를 찾지
  못한 모델이 더 오래 생각한 시간이다. Codex 는 따로 확인하지 않았다.

## 한계

- 23회차, 1대(m4), 작은 로컬 모델 1종과 haiku 다. 시간은 프로세스 시작까지 포함한 벽시계 시간이다.
- 지시 파일은 1줄이라 파일 크기가 시간에 주는 영향은 이 측정으로 말할 수 없다.
