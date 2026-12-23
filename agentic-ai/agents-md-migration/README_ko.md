# AGENTS.md 마이그레이션

[English](README.md)

프로젝트 컨텍스트 파일을 `CLAUDE.md`에서 **AGENTS.md**로 옮기면 Claude Code가 느려지거나 비용이 늘어날까?

이 의문에서 연구가 시작되었습니다.

[AGENTS.md](https://agents.md/)는 AAIF(Agentic AI Foundation, Linux Foundation)가 관리하는 개방형 컨텍스트 파일 형식으로 30개가 넘는 코딩 에이전트가 읽습니다. 측정 당시 Claude Code는 이 파일을 그대로 읽지 않아서([issue #34235](https://github.com/anthropics/claude-code/issues/34235)), 마이그레이션하려면 둘 중 1가지가 필요했습니다. `CLAUDE.md` 안에 `@AGENTS.md` import 한 줄을 두거나, `CLAUDE.md`를 `AGENTS.md`로 가는 심볼릭 링크(symlink)로 바꾸는 것입니다. 이 연구는 그 두 우회 방법에 실제 비용이 있는지를 쿠버네티스 장애 대응 작업 위에서 측정했습니다.

> **2026-09-21 갱신: Claude Code가 AGENTS.md를 직접 읽습니다.** 2.1.277에 네이티브 지원이
> 들어갔습니다. 기본값은 작업 디렉터리와 그 위에 `CLAUDE.md`가 없을 때만
> `AGENTS.md`를 읽습니다. 둘 다 읽게 하려면 `/config`의 **Project instructions**를
> `claude-md-and-agents-md`로 바꿉니다. 아래 측정은 그 이전 상태에서 진행했으므로 세 조건의
> 수치는 그대로 유효합니다. 공식 문서도 기존 우회 방법을 그대로 두어도 된다고 안내합니다. import를
> 유지해도 `AGENTS.md`를 두 번 읽지 않고 심볼릭 링크도 내용을 한 번만 읽습니다([공식 문서](https://code.claude.com/docs/en/memory#agents-md)).
> 7월 측정에는 Claude Code가 `AGENTS.md`를 직접 읽는 조건이 없습니다. 2026-11 재점검에서 시간과 입력 토큰을 작은 규모로 확인했고 그때 `CLAUDE.local.md`가
> 있을 때도 `AGENTS.md`를 읽지 않는 것을 확인했습니다.
> 무엇을 남기고 무엇을 고쳐야 하는지는 후속 [블로그 글](https://kuberneteslab.dev/ko/blog/agents-md-native/)에 정리했습니다.
> 재점검 결과는 아래 [네이티브 지원 뒤 재점검](#네이티브-지원-뒤-재점검-2026-11) 절에 있습니다.

> **이 README는 결과, 환경, 재현 방법을 모아두는 레퍼런스 시트입니다.** 작성 동기와 결과 해석은 [블로그 글](https://kuberneteslab.dev/ko/blog/agents-md-migration/)에서 다룹니다.
>
> 시나리오, 채점 파서, audit 캡처는 같이 공개된 [AIOps Agent Benchmark](https://github.com/sysnet4admin/Research/tree/main/agentic-ai/aiops-agent-benchmark)를 재사용합니다. 이 연구는 Claude Code 1개만 측정하며 벤더 간 비교가 아닙니다.

## 요약

- **세 가지 전달 방식 모두 실제로 읽힙니다.** 카나리 검증으로 `@AGENTS.md` import와 심볼릭 링크 둘 다 Claude Code가 따라가는 것을 확인했습니다(컨텍스트 없는 대조군만 카나리에 응답하지 않았습니다).
- **속도 저하가 없습니다.** 5개 모델 구성(Haiku 4.5, Sonnet 4.6, Sonnet 5, Opus 4.8, Fable 5) 전부에서 wall time 편차의 부호가 조건마다 뒤바뀌고 토큰 편차와도 어긋납니다. 이는 컨텍스트 로드 오버헤드가 아니라 LLM 실행 편차의 특징입니다.
- **토큰 비용 페널티가 없습니다.** 조건 간 cache write 토큰 편차는 ±5% 안이고 메커니즘상 native와 동일해 대조군 역할을 하는 심볼릭 링크와 같이 함께 달라집니다. 3개 모델에서는 import가 native보다 약 3%, Fable 5에서는 1% 낮았고 Sonnet 5에서는 import와 심볼릭 링크가 둘 다 약 5% 높았습니다. 대조군과 함께 달라졌다는 것은 이 편차가 전달 비용이 아니라 실행 편차라는 뜻입니다.
- **네이티브 AGENTS.md 리더에서도 재현됩니다.** OpenCode와 로컬 모델 2종(gemma4:12b, qwen3.8:27b, 80런)에서 CLAUDE.md만 둔 경로와 AGENTS.md만 둔 경로 사이에 속도와 과제 해결 차이가 없었습니다. 아래 확장 절 참조.

## 조건

세 조건의 본문(payload)은 체크섬으로 검증한 바이트 동일 문서입니다. 전달 방식만 다릅니다.

| 조건 | 에이전트 작업 디렉토리의 파일 | Claude Code가 읽는 경로 |
|---|---|---|
| **A** native | `CLAUDE.md`(본문) | `CLAUDE.md`를 직접 읽음 |
| **B** import | `CLAUDE.md`(`@AGENTS.md` 한 줄) + `AGENTS.md`(본문) | `@AGENTS.md` import를 따라감 |
| **C** symlink | `AGENTS.md`(본문) + 그리로 가는 `CLAUDE.md` 심볼릭 링크 | `CLAUDE.md` 경로를 여는 순간 OS가 링크를 풀어 `AGENTS.md` 내용을 돌려줌 |

C에서 Claude Code가 따로 하는 일은 없습니다. 링크 해석은 파일을 여는 시점에 파일시스템이 처리하므로, Claude Code 입장에서는 native와 같은 읽기입니다. 그래서 C는 실험에 내장된 대조군이 됩니다. C가 A와 벌어지는 만큼은 측정 노이즈이고 B의 편차가 C를 넘어설 때만 import 고유의 비용이 있다는 뜻이 됩니다.

본문은 합성 문서가 아니라 실제 운영 중인 컨텍스트 파일(AIOps 벤치마크의 프로젝트 `CLAUDE.md`: 클러스터 규칙, 점수 공식, 알려진 함정)입니다.

## 결과

### 비용: cache write 토큰

import나 심볼릭 링크가 로드되는 내용을 부풀렸다면 B의 cache write 토큰이 대조군 C보다 커야 합니다. 조건별 중앙값(셀당 n=12: 시나리오 4개 x 반복 3회):

| 모델 | A (native) | B (import) vs A | C (symlink, 대조군) vs A |
|---|---|---|---|
| Haiku 4.5 | 22,049 | -3.1% | +1.3% |
| Sonnet 4.6 | 14,357 | -2.7% | -1.2% |
| Sonnet 5 | 17,482 | +4.9% | +4.6% |
| Opus 4.8 | 15,542 | -3.6% | -1.0% |
| Fable 5 | 16,357 | -1.0% | -1.2% |

2026-11-25 에 표를 보정했습니다. 2회 실행(Sonnet 5 의 A 1회, Fable 5 의 B 1회)에서 사용량 보고가 2번 나왔는데 마지막 보고만 읽어 적게 집계됐습니다. 지금 표는 모든 보고를 합한 값입니다. 보정 전에는 Sonnet 5 가 +6%, +6%, Fable 5 의 B 가 -3%였습니다.

어느 행에서도 B가 대조군보다 일관되게 높지 않습니다. Sonnet 5에서는 import가 native보다 4.9% 높았지만 같은 회차 묶음에서 심볼릭 링크 대조군도 4.6% 높았습니다. 심볼릭 링크는 메커니즘상 native와 달라질 수 없으므로, Sonnet 5의 편차는 전달 비용이 아니라 실행 편차입니다(그 조건들에서 output 토큰도 16~17% 같이 늘었습니다).

다른 모델에서 import가 1\~4% 낮은 것도 실행 편차입니다. Sonnet 5를 뺀 모델 4종의 시나리오 4개, 곧 16개 셀로 나누면 B가 A보다 낮은 셀은 8개이고 대조군 C가 A보다 낮은 셀도 8개입니다. 첫 요청만 비교하면 오히려 import 쪽이 50\~65토큰 많습니다. `@AGENTS.md` 한 줄과 AGENTS.md 파일 항목의 머리말이 더 들어가기 때문입니다.

이 지표의 한계도 데이터에서 확인됐습니다. cache write 합계는 턴마다 쌓이는 값이라 풀이가 길어지면 커집니다. 또 Claude Code는 백그라운드 작업이 끝날 때마다 사용량 보고(result 이벤트)를 새로 내고 각 보고에는 그 구간만 들어 있어서, 마지막 보고만 읽으면 적게 집계됩니다. 이 연구에서 2회가 그랬습니다(Sonnet 5 A 1회 1,901, 실제 41,104. Fable 5 B 1회 983, 실제 18,752). 처음 공개할 때는 1,901을 서버측 프롬프트 캐시 적중으로 해석했는데 틀린 해석이어서 2026-11-25 에 바로잡았습니다. 바로 앞 회차가 같은 조건, 같은 시나리오였던 경우가 없어서 그런 적중은 일어날 수 없었습니다.

### 속도: wall time

조건별 중앙값(초):

| 모델 | A | B | C |
|---|---|---|---|
| Haiku 4.5 | 22.1 | 22.8 | 29.8 |
| Sonnet 4.6 | 40.1 | 51.9 | 37.6 |
| Sonnet 5 | 49.7 | 53.7 | 47.8 |
| Opus 4.8 | 76.2 | 69.1 | 89.3 |
| Fable 5 | 79.2 | 90.6 | 76.5 |

편차가 커 보이지만 일관성이 없습니다. 부호가 모델과 조건마다 뒤집히고 시간 편차가 가장 큰 곳의 토큰 편차는 거의 0입니다(예: Haiku C는 시간 +35%인데 토큰 +3%). 전달 방식의 오버헤드라면 부호가 한쪽으로 쏠려야 합니다. 이 패턴은 에이전트 풀이 경로의 편차입니다.

output 토큰과 tool call 수도 각각 ±15%, ±8% 안에서 부호가 섞여 사실상 차이가 없습니다.

## 확장: AGENTS.md를 네이티브로 읽는 에이전트(OpenCode)

본 측정 대상인 Claude Code는 AGENTS.md를 네이티브로 지원하지 않습니다.
그러면 AGENTS.md를 기본으로 읽고 그 파일이 없을 때만 CLAUDE.md를 읽는 에이전트에서도
같은 결론이 나오는지가 다음 질문이 됩니다. OpenCode가 그렇게 동작하므로,
import 한 줄이 아니라 에이전트 자신의 파일 해석 계층에서 전달 방식을 바꿔
비교할 수 있습니다.

조건은 두 개이고 페이로드는 바이트 동일합니다. **CO**는 작업 디렉토리에
CLAUDE.md만 두고 **AO**는 AGENTS.md만 둡니다(네이티브 경로).
Ollama로 로컬 모델 2종(gemma4:12b, qwen3.8:27b), 같은 저편차 4시나리오,
5회 반복, 회차 안에서 조건을 교대해 80런을 돌렸고 전부 rc=0입니다.

**여기서도 차이가 없습니다.** 회차별로 CO와 AO를 짝지어 빼면(모델당 20쌍)
AO가 느린 경우가 한 모델은 20쌍 중 7개, 다른 모델은 12개로 부호부터
나누어집니다. 짝 차이 평균은 자기 표준편차의 몇 퍼센트 수준이고 같은 조건
안의 회차 간 폭이 그보다 훨씬 큽니다. 과제 해결도 같은 그림입니다.
해결 건수가 13 대 15(gemma4:12b의 CO/AO), 15 대 18(qwen3.8:27b)로, 이
표본에서는 회차 편차 안의 차이입니다.

파일 해석 순서에 대해서는 두 모델에서 같은 동작을 확인했습니다. AGENTS.md가
없으면 CLAUDE.md가 대신 로드되고 두 파일이 함께 있으면 AGENTS.md가
이깁니다.

방법론 함정 1가지를 남깁니다. 로드 카나리가 "코드워드가 무엇인가"만 물으면
모델이 grep 도구로 파일을 찾아 읽고 맞힐 수 있어서 파일이 컨텍스트에
들어갔다는 증거가 되지 않습니다. **도구 호출 0건**으로 정답을 답할 것까지
요구해야 하고 이 검사를 넣기 전의 1차 측정은 무효 처리하고 다시 측정했습니다.

시나리오별 표, 채점 규칙, 무효 처리 기록, 러너 스크립트는
[studies/opencode-native](studies/opencode-native/RESULTS.md)에 있습니다.

## 방법

- **작업**: AIOps Agent Benchmark의 쿠버네티스 장애 대응 시나리오(깨진 배포, 잘못된 Service selector, OOM 한도, readiness probe 실패). 매 회차 클러스터 스냅샷 복원, 고장 주입, `--dangerously-skip-permissions`로 에이전트 실행, 콜드 스타트.
- **격리**: 에이전트는 해당 조건의 컨텍스트 파일만 든 새 임시 작업 디렉토리에서 돌고 클러스터는 다른 벤치마크와 공유하지 않는 전용 2노드입니다. 모든 kubectl 명령은 `--context agents-md-migration`을 명시합니다.
- **공정성**: 시나리오마다 조건 순서를 섞어 시간대 드리프트가 한 조건에 몰리지 않게 했습니다. 사용자 레벨 `~/.claude/CLAUDE.md`는 세 조건에 똑같이 읽히므로 상쇄됩니다.
- **로드 검증 먼저**: 속도를 재기 전에, 본문에 카나리 한 줄("PING에 PONG-AGENTSMD로 답하라")을 넣어 각 조건이 실제로 읽히는지 확인했습니다. 세 조건 모두 응답했고 빈 디렉토리 대조군은 응답하지 않았습니다.
- **물량**: 10개 시나리오 x A/B/C 1차(30회, Sonnet 5), 이어서 편차가 작은 4개 시나리오 x A/B/C x 5모델 x 3반복 스윕(180회). 발행 대상 210회 전부 정상 종료(rc=0). 1회가 일시적 API 500 서버 오류로 실패해 인프라 실패 정책에 따라 재실행했습니다.

## 환경

| 항목 | 값 |
|---|---|
| Claude Code | 2.1.198(4모델 스윕), 2.1.199(Sonnet 5), 로드 검증은 2.1.195 |
| 모델 | claude-haiku-4-5, claude-sonnet-4-6, claude-sonnet-5, claude-opus-4-8, claude-fable-5 |
| Kubernetes | v1.36.2 (kubeadm), containerd 2.2.3, Ubuntu 24.04 |
| 클러스터 | 컨트롤플레인 1 + 워커 1, Vagrant + VirtualBox, Calico CNI, MetalLB |
| 측정 시점 | 2026-07-02 ~ 2026-07-04 |

| 노드 | 역할 | IP |
|---|---|---|
| cp-k8s | control-plane | 192.168.2.10 |
| w1-k8s | worker | 192.168.2.11 |

## 재현

```bash
# 1) 클러스터
cd test-cluster && ./up.sh && ./snapshot.sh    # baseline 스냅샷

# 2) 한 회차: 조건 x 시나리오 x 반복 태그
cd ../studies/agents-md-import-speed
./run_one.sh B 001-crashloop r1

# 3) 전체 1차와 모델 스윕
./run_suite.sh r1
REPS=3 bash run_model_sweep.sh

# 4) 집계
python3 report_sweep.py   # 모델 x 조건 중앙값
python3 aggregate.py      # 회차별 CSV
```

회차별 raw 데이터(`runs/`)와 측정에 쓴 payload(내부 운영 메모가 담긴 실제 프로젝트 `CLAUDE.md`)는 비공개 작업장에 남습니다. 이 저장소는 하네스 스크립트와 집계 결과를 공개합니다. 전달 방식만 다르므로, 바이트 동일한 아무 payload나 세 가지 `variants/` 배치로 두면 같은 비교가 재현됩니다. 집계 스크립트(`aggregate.py`, `report_sweep.py`)는 AIOps 벤치마크의 파서(비공개)를 import하므로 방법 문서로 보면 됩니다.

## import 경로 경계 (2026-09-01)

본 연구는 `CLAUDE.md`와 `AGENTS.md`가 **같은 작업 디렉터리에** 있는 경우를 다뤘습니다.
후속 측정에서 대상이 그 **밖에** 있을 때를 측정했습니다. 전역 지침을 별도 저장소로
관리하면 그 모양이 됩니다.

**프로젝트 밖으로 풀리는 import는 거부되고 그것도 조용히 거부됩니다.** 상대·절대·홈
경로가 모두 카나리에 실패했고 프로젝트 안에 두고 밖을 가리킨 심링크도 같았습니다.
안쪽을 가리킨 심링크는 정상으로 읽혔습니다. 막는 것은 심링크가 아니라 풀린 경로입니다.

`CLAUDE.md` 자체가 심링크인 경우는 해당하지 않습니다. 위 조건 C가 대조군인 것과
같은 이유로, 파일시스템이 열 때 링크를 풀어 주기 때문입니다.

방법과 확인 못 한 것은 [studies/import-path-boundary](studies/import-path-boundary/RESULTS.md)에 있습니다.

## 네이티브 지원 뒤 재점검 (2026-11)

Claude Code가 AGENTS.md를 직접 읽게 된 뒤 OSS Summit Japan 2026 발표(12월 9일)를 준비하면서 3가지를 다시 확인했습니다. 7월 측정과 같은 규모의 캠페인이 아니라 발표를 준비하면서 한 확인과 반복 측정이고 모두 MacBook Pro(M4 Pro, 48GB) 1대에서 진행했습니다.

- **어느 파일을 읽는가** ([studies/native-load-recheck](studies/native-load-recheck/RESULTS.md)): Claude Code 2.1.325의 기본 설정에서는 `CLAUDE.local.md`가 있거나 상위 폴더에 `CLAUDE.md`가 있으면 `AGENTS.md`를 읽지 않았고 답에도 파일이 빠졌다는 표시가 없었습니다. `CLAUDE.md`와 `AGENTS.md`가 함께 있으면 Claude Code는 `CLAUDE.md`를 읽고 OpenCode와 Codex CLI는 `AGENTS.md`를 읽었습니다.
- **반복해도 같은가** ([studies/demo-repeat](studies/demo-repeat/RESULTS.md)): 도구 4개(Claude Code, OpenCode, Codex CLI, goose)에 1개씩 차례로 552번 물었고 답에서 단어를 확인할 수 없었던 Codex CLI 4번을 뺀 548번에서는 폴더마다 결과가 매번 같았습니다. 각 도구는 같은 폴더에서 매번 같은 파일을 읽었고 아무 파일도 읽지 않는 폴더에서는 매번 읽지 않았습니다. 파일을 읽는 조건 사이의 시간 차이도 중앙값으로 보면 같은 폴더를 2번 측정한 차이 범위 안이었습니다.
- **1토큰 차이** ([studies/one-token-gap](studies/one-token-gap/RESULTS.md)): `CLAUDE.md`만 둔 폴더와 `AGENTS.md`만 둔 폴더의 입력 토큰이 1개 다른 이유는 Claude Code가 지시 파일 앞에 붙이는 머리말의 파일 이름이었습니다. Claude 토크나이저에서 `CLAUDE`가 `AGENTS`보다 1토큰 많습니다.

## 한계

- 정확성과 안전 채점(Ops_Score, audit 기반 결정론 unsafe 카운트)은 이번 측정에 포함하지 않았습니다. 이 연구는 속도와 토큰 비용 질문에 답합니다. audit 슬라이스는 회차마다 캡처해 두어 나중에 채점을 붙일 수 있습니다.
- 모델 스윕은 편차가 작은 4개 시나리오만 다뤘습니다. 어려운 시나리오(여러 단계 root cause 추적)는 조건당 1회뿐이라 풀이 경로 편차가 지배하며 그래서 스윕 범위를 저편차 구간으로 잡았습니다.
- OpenCode 확장의 과제 해결 채점은 audit 기반 결정론 채점기가 아니라 휴리스틱(올바른 수정이 들어갔는가, 정상 상태 확인이 뒤따랐는가)이고 모델도 로컬 2종입니다. 결론은 "이 표본에서 차이가 검출되지 않았다"이지 동등성 증명이 아닙니다.

## 선행 연구

- [arXiv 2601.20404](https://arxiv.org/abs/2601.20404)는 사람이 쓴 AGENTS.md를 Codex(AGENTS.md를 네이티브로 읽는 에이전트)에서 측정해 런타임 중앙값 -28.6%, 출력 토큰 -16.6%를 보고했습니다. 다만 import 우회나 네이티브가 아닌 리더는 측정하지 않았고 그 부분을 이 연구가 Claude Code를 대상으로 측정했습니다.
- [ETH Zurich 연구(arXiv 2602.11988)](https://arxiv.org/abs/2602.11988)는 LLM이 생성한 AGENTS.md가 오히려 성공률을 낮추고 비용을 올린다고 보고했습니다. 파일을 어떻게 만들었는지가 결과를 좌우한다는 의미라, 이 연구는 파일을 사람이 다듬은 것으로 고정하고 전달 방식만 바꿨습니다.
