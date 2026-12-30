# Research

[한국어](README_ko.md)

Hands-on measurements and comparisons on Kubernetes, Cloud Native, and AI. The results are also published as blog posts on [kuberneteslab.dev](https://kuberneteslab.dev/en/).

## Projects

Click a name to open its summary and links. The left column is the [agentic-ai](./agentic-ai) folder and the right column is [cloud-native](./cloud-native).

<table>
<tr><th width="50%">Agentic AI</th><th width="50%">Cloud Native</th></tr>
<tr>
<td width="50%" valign="top">

#### Agent protocols

<details>
<summary><b>mcp-server-benchmark</b><br>6 MCP servers for Kubernetes</summary>
<br>

Only the MCP server changes across 240 runs; the model, 10 scenarios and harness stay fixed. 3 of the 6 scored below the baseline that used a plain shell and no MCP server (0.9167) by more than the measurement error, and 1 scored just under it, within that error.

[Blog](https://kuberneteslab.dev/en/blog/mcp-server-benchmark/) | [README](./agentic-ai/mcp-server-benchmark/README.md)

</details>

<details>
<summary><b>mcp-migration</b><br>What the stateless MCP spec changes when you scale out</summary>
<br>

On the old spec, median throughput fell from 199.9 to 33.2 rps at 4 replicas. The server ported to the 2026-07-28 spec held the target rate in every condition measured.

[Blog](https://kuberneteslab.dev/en/blog/mcp-stateless-migration/) | [README](./agentic-ai/mcp-migration/README.md)

</details>

<details>
<summary><b>a2a-study</b><br>When A2A is worth using</summary>
<br>

It helped when long work goes to another agent and you need to check progress or cancel it. The cost is size: the same task returned 80 bytes over HTTP and 581 bytes over A2A.

[Blog](https://kuberneteslab.dev/en/blog/a2a-when-to-use/) | [README](./agentic-ai/a2a-study/README.md)

</details>

#### Agents and instructions

<details>
<summary><b>aiops-open-weight-benchmark</b><br>9 open-weight and 5 commercial models on Kubernetes incidents</summary>
<br>

10 incident scenarios on 3 harnesses, 2,970 runs. Every commercial model (0.920 to 0.994) scored above every open-weight model (0.490 to 0.893), but the top 3 open-weight models matched the commercial ones on the 7 routine incidents.

[Blog: models](https://kuberneteslab.dev/en/blog/aiops-open-weight-benchmark/) | [Blog: harnesses](https://kuberneteslab.dev/en/blog/aiops-open-weight-harness/) | [README](./agentic-ai/aiops-open-weight-benchmark/README.md)

</details>

<details>
<summary><b>harness-token-benchmark</b><br>Whether the harness changes token usage on the same model</summary>
<br>

5 models on 7 harness setups, 1,050 runs, plus gpt-oss:20b on 3 of the setups, 230 runs. Input tokens per round differed by 1.60 to 9.45 times on the same model, starting from the system prompt and tool definitions sent again with every call.

[Blog](https://kuberneteslab.dev/en/blog/harness-token-benchmark/) | [README](./agentic-ai/harness-token-benchmark/README.md)

</details>

<details>
<summary><b>aiops-agent-benchmark</b><br>9 Claude, Gemini and Codex CLI agents on the same incidents</summary>
<br>

Quality, safety and efficiency on the same scenarios and cluster (May 2026). Overall scores ranged from 0.608 to 0.733, and the highest came from Sonnet 4.6 rather than a flagship model.

[Blog](https://kuberneteslab.dev/en/blog/aiops-agent-benchmark/) | [README](./agentic-ai/aiops-agent-benchmark/README.md) | [Methodology](./agentic-ai/aiops-agent-benchmark/GUIDANCE.md)

</details>

<details>
<summary><b>agents-md-migration</b><br>Whether moving CLAUDE.md to AGENTS.md slows Claude Code down</summary>
<br>

Kubernetes incident tasks on 5 model configurations. Moving by import or symlink cost nothing in speed or tokens.

[Blog: migration cost](https://kuberneteslab.dev/en/blog/agents-md-migration/) | [Blog: native loading](https://kuberneteslab.dev/en/blog/agents-md-native/) | [README](./agentic-ai/agents-md-migration/README.md)

</details>

#### Agent gateways

<details>
<summary><b>mcp-gateway-soak-benchmark</b><br>agentgateway and Agent Router under 3 days of load</summary>
<br>

Gateway memory grew by less than 0.2 MiB per day and p50 latency changed by at most 0.11 ms, while the MCP server behind them restarted 13 times.

[Blog](https://kuberneteslab.dev/en/blog/mcp-gateway-soak/) | [README](./agentic-ai/mcp-gateway-soak-benchmark/README.md)

</details>

<details>
<summary><b>agentgateway-study</b><br>What agentgateway actually enforces and records for MCP and A2A</summary>
<br>

An MCP authorization policy conditioned on tool arguments passed validation but blocked every call (v1.5.0, reported upstream as #3092). Going through the gateway cost under 1 ms at p50 per tool call.

[Blog](https://kuberneteslab.dev/en/blog/agentgateway-mcp-enforcement/) | [README](./agentic-ai/agentgateway-study/README.md) | [A2A results](./agentic-ai/agentgateway-study/a2a/README.md)

</details>

<details>
<summary><b>agent-router-study</b><br>What Agent Router actually enforces and records for MCP</summary>
<br>

It could block calls by argument values, not only by tool name (v1.1.0). Default settings added 20 ms per response, which dropped to 0.5 ms after lowering the iteration count used to decrypt session IDs.

[Blog](https://kuberneteslab.dev/en/blog/agent-router-mcp-gateway/) | [README](./agentic-ai/agent-router-study/README.md)

</details>

</td>
<td width="50%" valign="top">

#### Networking

<details>
<summary><b>cni-benchmark</b><br>CPU and memory that 5 CNIs use all the time</summary>
<br>

Calico, Cilium, Flannel, Antrea and kube-router in 14 configurations over 9 days. The gap was in memory, not CPU, and switching kube-proxy to nftables mode cut its memory by 70%.

[Blog](https://kuberneteslab.dev/en/blog/cni-standing-cost/) | [README](./cloud-native/cni-benchmark/README.md)

</details>

<details>
<summary><b>gateway-poc</b><br>7 Gateway API implementations</summary>
<br>

Measured on Gateway API v1.4 for teams moving off ingress-nginx. All 7 passed the Core features, but support for the 13 Extended features ranged from 6 to 13.

[Blog: v1.4 re-scoring](https://kuberneteslab.dev/en/blog/gateway-api-poc-v1.4/) | [Blog: first comparison](https://kuberneteslab.dev/en/blog/gateway-api-poc/) | [README](./cloud-native/gateway-poc/README.md)

</details>

#### Container runtime

<details>
<summary><b>snapshotter-benchmark</b><br>containerd snapshotters for large AI images</summary>
<br>

CUDA, vLLM and NeMo images (4.9 to 20.0 GB compressed) on 7 snapshotters. None of them beat the default overlayfs on every item.

[Blog](https://kuberneteslab.dev/en/blog/snapshotter-benchmark/) | [README](./cloud-native/snapshotter-benchmark/README.md)

</details>

</td>
</tr>
</table>

## Author

**Hoon Jo** / CNCF Ambassador / AAIF Ambassador / Kubestronaut / [@sysnet4admin](https://github.com/sysnet4admin) / [kuberneteslab.dev](https://kuberneteslab.dev/en/)
