# Research

[한국어](README_ko.md)

Benchmarks and proof-of-concept studies on Kubernetes, Cloud Native, and AI, the research backing for [kuberneteslab.dev](https://kuberneteslab.dev/en/).

---

## About

**[KubernetesLab](https://kuberneteslab.dev/en/)** is a research, consulting, and education platform focused on Kubernetes, Cloud Native, and AI. Each project in this repository is a hands-on study published as a blog post on the site. The research covers three areas:

- **AI / AIOps**: benchmarking AI coding agents, open-weight models, and agent harnesses on real Kubernetes operations and incident-response tasks
- **Agent protocols**: what MCP, A2A, and the gateways in front of them actually enforce, observe, and cost, measured rather than read off the spec
- **Kubernetes**: Gateway API implementations, CNI standing cost, cluster optimization, observability
- **FinOps**: cost reduction studies on EKS and AKS (49% and 48% savings)

---

## Projects

### [AIOps-Agent-Benchmark](./agentic-ai/aiops-agent-benchmark)

Compares nine AI coding agents (Claude, Gemini, Codex) on identical Kubernetes incident-response scenarios, measuring quality, safety, and efficiency.

→ [Blog post](https://kuberneteslab.dev/en/blog/aiops-agent-benchmark/) | [README (EN)](./agentic-ai/aiops-agent-benchmark/README.md) | [README (KO)](./agentic-ai/aiops-agent-benchmark/README_ko.md) | [Methodology](./agentic-ai/aiops-agent-benchmark/GUIDANCE.md)

---

### [agentic-ai/aiops-open-weight-benchmark](./agentic-ai/aiops-open-weight-benchmark)

Runs 9 open-weight models and 5 commercial models through 3 agent harnesses (opencode, Codex CLI, goose) on the same 10 Kubernetes incident scenarios and cluster as AIOps-Agent-Benchmark, over 2,970 runs. Key findings: all 5 commercial models (0.920 to 0.994) score above all 9 open-weight models (0.490 to 0.893), the top 3 open-weight models match the commercial models on the 7 routine incidents, and the gap comes from incidents where the agent has to trace the cause to the end or leave the fix to another team.

→ [Blog post](https://kuberneteslab.dev/en/blog/aiops-open-weight-benchmark/) | [README (EN)](./agentic-ai/aiops-open-weight-benchmark/README.md) | [README (KO)](./agentic-ai/aiops-open-weight-benchmark/README_ko.md)

---

### [agentic-ai/harness-token-benchmark](./agentic-ai/harness-token-benchmark)

Measures how many tokens the same model uses on different agent harnesses (goose 1.41.0 and 1.60.1, goose with a Kubernetes MCP server and deferred tool loading, Codex CLI or Claude Code, opencode), recording every call through a proxy between the harness and the model server, over 1,050 runs (5 models x 7 setups x 3 rounds). Key findings: input tokens per round differ by 1.60 to 9.45 times by harness for the same model, the gap starts from the system prompt and tool definitions sent again with every call and grows with the number of calls and the history they carry, and the Claude models score 0.99 to 1.00 on every setup even where input tokens differ by more than 4 times.

→ [Blog post](https://kuberneteslab.dev/en/blog/harness-token-benchmark/) | [README (EN)](./agentic-ai/harness-token-benchmark/README.md) | [README (KO)](./agentic-ai/harness-token-benchmark/README_ko.md)

---

### [agentic-ai/mcp-gateway-soak-benchmark](./agentic-ai/mcp-gateway-soak-benchmark)

Sends the same load for three days to two AAIF gateways, agentgateway v1.8.1 and Agent Router v1.3.0, in front of one MCP server, and measures the latency they add, recovery after a backend restart, and backend requests per call separately. Key findings: gateway memory grew by less than 0.2 MiB per day and p50 latency changed by at most 0.11 ms, the MCP server behind them restarted 13 times because of a known Python MCP SDK defect that agentgateway's non-default Stateless mode made worse, and whether sessions opened before a restart recover depends on the gateway and its settings.

→ [Blog post](https://kuberneteslab.dev/en/blog/mcp-gateway-soak/) | [README (EN)](./agentic-ai/mcp-gateway-soak-benchmark/README.md) | [README (KO)](./agentic-ai/mcp-gateway-soak-benchmark/README_ko.md)

---

### [gateway-PoC](./cloud-native/gateway-poc)

Validates seven Kubernetes Gateway API implementations across 17 test cases (routing, TLS, traffic management) with 100 rounds each.

→ [Blog post](https://kuberneteslab.dev/en/blog/gateway-api-poc/) | [README (EN)](./cloud-native/gateway-poc/README.md) | [README (KO)](./cloud-native/gateway-poc/README_ko.md)

---

### [agents-md-migration](./agentic-ai/agents-md-migration)

Measures whether moving a project context file from CLAUDE.md to AGENTS.md (via import or symlink) slows Claude Code down or costs more tokens, across 5 model configurations on Kubernetes incident-response tasks. Result: no penalty on either axis.

→ [Blog post](https://kuberneteslab.dev/en/blog/agents-md-migration/) | [README (EN)](./agentic-ai/agents-md-migration/README.md) | [README (KO)](./agentic-ai/agents-md-migration/README_ko.md)

---

### [cni-benchmark](./cloud-native/cni-benchmark)

Measures the standing resource cost of five CNIs (Calico, Cilium, Flannel, Antrea, kube-router) across 14 configurations and 6 load phases: CPU, memory, and eBPF map kernel memory, over a campaign spanning nine days. Key findings: memory (not CPU) separates the conditions, and switching kube-proxy to nftables mode alone cuts its memory usage by 70%.

→ [Blog post](https://kuberneteslab.dev/en/blog/cni-standing-cost/) | [README (EN)](./cloud-native/cni-benchmark/README.md) | [README (KO)](./cloud-native/cni-benchmark/README_ko.md)

---

### [cloud-native/snapshotter-benchmark](./cloud-native/snapshotter-benchmark)

Asks whether large AI images (CUDA, vLLM and NeMo, 4.9 to 20.0GB compressed) have a better option than containerd's default overlayfs, using the 7 snapshotters in the containerd 2.4.1 release binary. It compares unpack, disk, reads, image deletion and the memory left after creating 8 Kubernetes pods. Key findings: no snapshotter beats overlayfs on every item; on a 100-layer image btrfs and native could not pull it and compressed erofs could not create its container; erofs, devmapper and blockfile left 1.51 to 4.31GB less kubelet available memory while kernel MemAvailable stayed the same.

→ [Blog post](https://kuberneteslab.dev/en/blog/snapshotter-benchmark/) | [README (EN)](./cloud-native/snapshotter-benchmark/README.md) | [README (KO)](./cloud-native/snapshotter-benchmark/README_ko.md)

---

### [mcp-migration](./agentic-ai/mcp-migration)

Measures what the MCP 2026-07-28 stateless revision changes for a server running on Kubernetes. The same workload runs on a session-based server and on a port to the new spec, under scale-out, pod replacement, and three handle designs. Key findings: the old spec loses throughput as replicas are added (median 199.9 to 33.2 rps at four replicas, with 37,844 session losses out of 78,000 requests) and varies run to run, the new spec holds the offered rate in every condition measured, and a port that leaves handle state in pod memory reproduces the old failure behind HTTP 200.

→ [Blog post](https://kuberneteslab.dev/en/blog/mcp-stateless-migration/) | [README (EN)](./agentic-ai/mcp-migration/README.md) | [README (KO)](./agentic-ai/mcp-migration/README_ko.md)

---

### [mcp-server-benchmark](./agentic-ai/mcp-server-benchmark)

Compares six Kubernetes MCP servers on one scale: the probe model, the ten incident scenarios, the harness, the cluster, and the scoring are held fixed and only the MCP server is swapped, over 240 runs. Key findings: plugging in an MCP server is not free quality, since four of the six score below the plain-shell baseline (0.9167), and every general-purpose server costs more tokens than shell because tool definitions ship into the context window. The top two are close enough that cost, not score, should decide.

→ [Blog post](https://kuberneteslab.dev/en/blog/mcp-server-benchmark/) | [README (EN)](./agentic-ai/mcp-server-benchmark/README.md) | [README (KO)](./agentic-ai/mcp-server-benchmark/README_ko.md)

---

### [agentgateway-study](./agentic-ai/agentgateway-study)

Measures whether agentgateway (v1.5.0 on Kubernetes 1.37; first round on v1.4.1) actually enforces and observes what its docs say when fronting MCP servers. Key findings: an authorization rule conditioned on tool arguments passes validation yet locks the whole backend (reported upstream as #3092), policies evaluate the original tool name rather than the renamed one, traceparent propagates in both the header and `_meta`, the gateway costs under 1 ms at p50 per tool call and does not lower the tail at any backend processing time, and allowlist filtering of `tools/list` is free at the gateway but saves no latency. The A2A surface (card rewriting, no A2A authorization) is a section of the same study.

→ [README (EN)](./agentic-ai/agentgateway-study/README.md) | [README (KO)](./agentic-ai/agentgateway-study/README_ko.md)

---

### [agentgateway-study/a2a](./agentic-ai/agentgateway-study/a2a)

Measures what agentgateway (v1.5.0) actually enforces and observes when fronting an A2A agent. Key findings: agent card rewriting is opt-in and a mixed-format card (v0.3 `url` plus v1.0 `supportedInterfaces`, the official Python SDK's default) keeps advertising the direct backend address even with the switch on, so a v0.3 client bypasses the gateway; the A2A surface has no request-authorization policy (observation without enforcement); JSON-RPC errors ride HTTP 200 but land in the access log; the gateway hop costs +0.8 to 3.0 ms p50 depending on connection mode, with A2A protocol processing itself at +0.0 to 0.2 ms.

→ [README (EN)](./agentic-ai/agentgateway-study/a2a/README.md) | [README (KO)](./agentic-ai/agentgateway-study/a2a/README_ko.md)

---

### [a2a-study](./agentic-ai/a2a-study)

Asks when and how A2A is actually useful, rather than what the spec says. Stage 1 measures three things: what the spec declares against what the official SDK does by default, how A2A compares with MCP and with plain HTTP for the same handoff, and what the protocol itself costs. Stage 2 will cover interoperability across the two generations and passing through a gateway. This is a separate study from the A2A surface of agentgateway above, which measures what a gateway enforces; this one measures the protocol.

→ [README (EN)](./agentic-ai/a2a-study/README.md) | [README (KO)](./agentic-ai/a2a-study/README_ko.md)

---

## Author

**Hoon Jo** / CNCF Ambassador / AAIF Ambassador / Kubestronaut / [@sysnet4admin](https://github.com/sysnet4admin) / [kuberneteslab.dev](https://kuberneteslab.dev/en/)
