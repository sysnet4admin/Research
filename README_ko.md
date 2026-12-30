# Research

[English](README.md)

Kubernetes, 클라우드 네이티브, AI를 직접 측정하고 비교한 연구 저장소입니다. 결과는 [kuberneteslab.dev](https://kuberneteslab.dev/ko/)에 블로그 글로도 발행합니다.

## 프로젝트

이름을 누르면 요약과 링크가 열립니다. 왼쪽은 [agentic-ai](./agentic-ai), 오른쪽은 [cloud-native](./cloud-native) 폴더에 있습니다.

<table>
<tr><th width="50%">Agentic AI</th><th width="50%">Cloud Native</th></tr>
<tr>
<td width="50%" valign="top">

#### 에이전트 규약

<details>
<summary><b>mcp-server-benchmark</b><br>쿠버네티스용 MCP 서버 6종 비교</summary>
<br>

모델, 시나리오 10개, 하네스는 그대로 두고 MCP 서버만 바꿔 240회 측정했습니다. 6종 중 3종은 MCP 서버 없이 셸만 사용한 기준(0.9167)보다 점수가 낮았고 그 차이가 측정 오차보다 컸습니다. 1종은 기준 바로 아래로 측정 오차 안이었습니다.

[블로그](https://kuberneteslab.dev/ko/blog/mcp-server-benchmark/) | [README](./agentic-ai/mcp-server-benchmark/README_ko.md)

</details>

<details>
<summary><b>mcp-migration</b><br>스테이트리스로 바뀐 MCP 스펙이 스케일아웃에 주는 영향</summary>
<br>

이전 스펙은 레플리카를 4개로 늘리자 처리량 중앙값이 199.9rps에서 33.2rps로 줄었습니다. 2026-07-28 스펙으로 옮긴 서버는 측정한 모든 조건에서 목표 처리량을 유지했습니다.

[블로그](https://kuberneteslab.dev/ko/blog/mcp-stateless-migration/) | [README](./agentic-ai/mcp-migration/README_ko.md)

</details>

<details>
<summary><b>a2a-study</b><br>A2A는 어떤 상황에서 유용한지 확인</summary>
<br>

오래 걸리는 일을 다른 에이전트에 넘기고 진행을 확인하거나 취소해야 할 때 유용했습니다. 대신 같은 작업의 응답이 HTTP 80바이트에서 A2A 581바이트로 늘었습니다.

[블로그](https://kuberneteslab.dev/ko/blog/a2a-when-to-use/) | [README](./agentic-ai/a2a-study/README_ko.md)

</details>

#### 에이전트와 작업 지침

<details>
<summary><b>aiops-open-weight-benchmark</b><br>쿠버네티스 장애 대응에서 오픈 웨이트 모델 9종과 상용 모델 5종 비교</summary>
<br>

장애 시나리오 10개를 하네스 3개로 2,970회 측정했습니다. 상용 모델(0.920\~0.994)이 오픈 웨이트 모델(0.490\~0.893)보다 모두 점수가 높았지만 일상 장애 7개에서는 상위 오픈 웨이트 모델 3종도 상용 모델과 점수가 같았습니다.

[블로그: 모델 비교](https://kuberneteslab.dev/ko/blog/aiops-open-weight-benchmark/) | [블로그: 하네스 비교](https://kuberneteslab.dev/ko/blog/aiops-open-weight-harness/) | [README](./agentic-ai/aiops-open-weight-benchmark/README_ko.md)

</details>

<details>
<summary><b>harness-token-benchmark</b><br>같은 모델도 하네스에 따라 토큰 사용량이 달라지는지 확인</summary>
<br>

모델 5종과 하네스 구성 7개를 1,050회 측정했고 gpt-oss:20b를 구성 3개로 230회 추가로 측정했습니다. 같은 모델이라도 하네스에 따라 라운드당 입력 토큰이 1.60\~9.45배 달랐고 그 차이는 호출마다 반복해서 보내는 시스템 프롬프트와 도구 정의에서 시작했습니다.

[블로그](https://kuberneteslab.dev/ko/blog/harness-token-benchmark/) | [README](./agentic-ai/harness-token-benchmark/README_ko.md)

</details>

<details>
<summary><b>aiops-agent-benchmark</b><br>Claude, Gemini, Codex CLI 에이전트 9개 비교</summary>
<br>

같은 쿠버네티스 장애 시나리오와 클러스터에서 품질, 안전성, 효율을 측정했습니다(2026년 5월). 종합 점수는 0.608\~0.733이었고 가장 높은 에이전트는 최상위 모델이 아닌 Sonnet 4.6이었습니다.

[블로그](https://kuberneteslab.dev/ko/blog/aiops-agent-benchmark/) | [README](./agentic-ai/aiops-agent-benchmark/README_ko.md) | [방법론](./agentic-ai/aiops-agent-benchmark/GUIDANCE.md)

</details>

<details>
<summary><b>agents-md-migration</b><br>CLAUDE.md를 AGENTS.md로 옮기면 Claude Code가 느려지는지 확인</summary>
<br>

쿠버네티스 장애 대응 작업을 모델 구성 5개로 측정했습니다. import나 심볼릭 링크로 옮겨도 속도와 토큰 비용에서 손해가 없었습니다.

[블로그: 전환 비용](https://kuberneteslab.dev/ko/blog/agents-md-migration/) | [블로그: 직접 읽기](https://kuberneteslab.dev/ko/blog/agents-md-native/) | [README](./agentic-ai/agents-md-migration/README_ko.md)

</details>

#### 에이전트 게이트웨이

<details>
<summary><b>mcp-gateway-soak-benchmark</b><br>agentgateway와 Agent Router의 3일 부하 시험</summary>
<br>

게이트웨이의 메모리 사용량은 하루 0.2MiB 미만으로 늘었고 지연 p50의 변화는 0.11ms 이하였습니다. 반면 뒤에 있는 MCP 서버는 13번 재시작했습니다.

[블로그](https://kuberneteslab.dev/ko/blog/mcp-gateway-soak/) | [README](./agentic-ai/mcp-gateway-soak-benchmark/README_ko.md)

</details>

<details>
<summary><b>agentgateway-study</b><br>agentgateway가 MCP와 A2A에서 실제로 막고 기록하는 것</summary>
<br>

도구 인자를 조건으로 넣은 MCP 인가 정책은 검증을 통과했지만 모든 호출을 막았습니다(v1.5.0, 업스트림 #3092로 제보). 게이트웨이를 거치는 비용은 도구 호출당 p50 1ms 미만이었습니다.

[블로그](https://kuberneteslab.dev/ko/blog/agentgateway-mcp-enforcement/) | [README](./agentic-ai/agentgateway-study/README_ko.md) | [A2A 측정](./agentic-ai/agentgateway-study/a2a/README_ko.md)

</details>

<details>
<summary><b>agent-router-study</b><br>Agent Router가 MCP에서 실제로 막고 기록하는 것</summary>
<br>

도구 이름뿐 아니라 인자까지 조건으로 넣어 호출을 막을 수 있었습니다(v1.1.0). 기본 설정에서는 응답이 20ms 늦어졌는데 세션 ID 복호화의 반복 횟수를 줄이자 0.5ms가 되었습니다.

[블로그](https://kuberneteslab.dev/ko/blog/agent-router-mcp-gateway/) | [README](./agentic-ai/agent-router-study/README_ko.md)

</details>

</td>
<td width="50%" valign="top">

#### 네트워크

<details>
<summary><b>cni-benchmark</b><br>CNI 5종이 항상 사용하는 CPU와 메모리 비교</summary>
<br>

Calico, Cilium, Flannel, Antrea, kube-router를 구성 14개로 나눠 9일 동안 측정했습니다. 차이는 CPU가 아니라 메모리에서 발생했고 nftables 모드로 바꾼 kube-proxy는 메모리 사용량이 70% 줄었습니다.

[블로그](https://kuberneteslab.dev/ko/blog/cni-standing-cost/) | [README](./cloud-native/cni-benchmark/README_ko.md)

</details>

<details>
<summary><b>gateway-poc</b><br>Gateway API 구현체 7종 비교</summary>
<br>

ingress-nginx에서 옮기는 팀을 위해 Gateway API v1.4를 기준으로 측정했습니다. 7종 모두 필수 기능(Core)을 통과했고 선택 기능(Extended)은 구현체마다 13개 중 6\~13개를 지원했습니다.

[블로그: v1.4 재측정](https://kuberneteslab.dev/ko/blog/gateway-api-poc-v1.4/) | [블로그: 첫 비교](https://kuberneteslab.dev/ko/blog/gateway-api-poc/) | [README](./cloud-native/gateway-poc/README_ko.md)

</details>

#### 컨테이너 런타임

<details>
<summary><b>snapshotter-benchmark</b><br>큰 AI 이미지에 맞는 containerd 스냅샷터 비교</summary>
<br>

CUDA, vLLM, NeMo 이미지(압축 4.9\~20.0GB)를 스냅샷터 7종으로 측정했습니다. 모든 항목에서 기본값인 overlayfs보다 나은 스냅샷터는 없었습니다.

[블로그](https://kuberneteslab.dev/ko/blog/snapshotter-benchmark/) | [README](./cloud-native/snapshotter-benchmark/README_ko.md)

</details>

</td>
</tr>
</table>

## 작성자

**조훈 (Hoon Jo)** / CNCF Ambassador / AAIF Ambassador / Kubestronaut / [@sysnet4admin](https://github.com/sysnet4admin) / [kuberneteslab.dev](https://kuberneteslab.dev/ko/)
