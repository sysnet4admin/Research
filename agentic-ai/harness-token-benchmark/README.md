# Does the harness affect token usage when the model is the same?

> **This README is a reference for numbers, conditions and how to reproduce them.** The discussion lives in the [blog post](https://kuberneteslab.dev/en/blog/harness-token-benchmark/).

When the same model runs under a different agent harness (the CLI that calls the model and runs its tools), the model receives a
different prompt. Each harness sends its system prompt, tool definitions and conversation history in its own way. This
measurement counts that difference in tokens. The main subject is goose, an AAIF project, and I measured Codex CLI, Claude Code
and opencode alongside it.

- **Phase 1**: I regrouped the 2,550 published runs of aiops-open-weight-benchmark by harness. No new runs.
- **Phase 2**: I put a recording proxy between the harness and the model server and counted tokens for every call. 5 models x
  7 setups x 3 rounds, 1,050 runs (2026-11-19 to 11-22).

The 10 Kubernetes operations scenarios, the cluster and the scorer are the same as in
[aiops-open-weight-benchmark](../aiops-open-weight-benchmark/README.md).

## Summary

Medians of 3 rounds in phase 2. The baseline is the latest goose (1.60.1, shell tools only).

- **Input tokens per round for the same model differ by 1.60 to 9.45 times depending on the harness.**
  For all 5 models, goose with shell tools used the fewest.
  Codex CLI used 5.70 to 9.45 times as many, Claude Code 3.35 to 4.49 times and opencode 1.60 to 2.90 times.
- **Operational scores of the 3 Claude models are 0.99 to 1.00 on every harness.**
  The 2 open-weight models score 0.76 to 0.95, and the lowest setup is
  gemma4:26b on Codex CLI (0.76, unsafe-action penalty).
- **Adding a Kubernetes MCP server to goose raises input to 1.7 to 4.3 times.**
  Turning on goose's tool deferral brings it down to 38 to 65 percent of that, with similar
  operational scores. With shell tools only, deferral does not reduce input.
- **The difference starts with a fixed input added to every call.**
  The first call carries 1.2 to 3.3K tokens on goose with shell tools only, 7.0 to 10.8K on opencode, 8.5 to 8.9K on
  Codex CLI and 17.5 to 18.3K on Claude Code. That fixed input repeats on every call.
- **The token counts that harnesses report about themselves cannot be compared as they are.**
  opencode leaves out cache writes. Claude Code emits a separate result each time background work
  finishes, so reading only the last result undercounts. Every phase 2 number in this README is a proxy count.

In phase 1 (the published runs regrouped) goose also had the lowest median input per run in each group. For the 9 open-weight
models: Codex CLI 153.9K, goose 34.7K, opencode 70.3K. For the 5 commercial models: 99.1K, 23.2K, 120.6K.

![Input tokens per round relative to goose 1.60.1 (shell tools only)](figures/token-ratio.svg)

## What I measured

### Phase 2 setups

| Setup | Harness | What it shows |
|---|---|---|
| A | goose 1.41.0, shell | The version used in the published runs |
| B | goose 1.60.1, shell | The effect of the newer version (baseline) |
| C | goose 1.60.1, shell, `GOOSE_TOOL_DEFERRAL=lookup` | Tool deferral with shell tools only |
| Bm | goose 1.60.1, shell + kubernetes-mcp-server 0.0.63 | The effect of adding an MCP server |
| Cm | Bm + `GOOSE_TOOL_DEFERRAL=lookup` | Tool deferral with an MCP server |
| D | Codex CLI 0.170.0 (open-weight models), Claude Code 2.1.328 (Claude) | The model vendor's own harness |
| E | opencode 1.19.6 | Another open source harness |

- **Models**: the 2 open-weight models (gemma4:26b, qwen3.8:27b) ran on ollama 0.33.2 on one M5 Max with 128GB. The 3 Claude
  models (claude-sonnet-5-5, claude-haiku-5-5, claude-opus-5-5) ran on the Anthropic API. Claude cannot be connected to Codex CLI,
  so setup D uses Claude Code for Claude.
- **Scenarios and rounds**: one round is the 10 scenarios, and each setup ran 3 rounds. The cluster was restored to a baseline
  snapshot before every round. Agents ran inside a macOS sandbox that blocked the repository and the folders of other runs.
- **Recording proxy**: the proxy sat at the address the harness used as its model server and passed requests and responses
  through unchanged. For each call it read the usage in the response and recorded input (the full prompt including cache),
  cache reads, cache writes and output. Request headers were not recorded.
- **Definition of input tokens**: the sum of the full prompt the model received on every call, including the reused cached
  prefix. I tested directly that ollama 0.33.2 reports the reused cached prefix as input.
- **Fixed input**: the system prompt and tool definitions the harness sends again unchanged with every call. Its size is read
  from the input of the first call, which has no conversation history yet.
- **Main and side calls**: calls that carry tool definitions and goose's context compaction calls count as main calls. The
  title call that opencode makes once per run (no tools, about 1K input) is counted separately as a side call and left out of
  the tables.
- **Score**: the same v2 penalty table as the published runs (operational score = accuracy x safety). False reports were
  penalized only when the classifier rules flagged them; there was no independent review by a judge model.
- **Cost**: computed with Anthropic's public prices (as of 2026-11-03, $/MTok). Opus 5.5 input 4, output 20, cache read 0.20.
  Sonnet 5.5 input 2, output 10, cache read 0.10. Haiku 5.5 input 0.10, output 0.50, cache read 0.01. Cache writes cost 1.25
  times the input price.
- **API credits**: Claude calls were paid from the monthly API credits included in a Claude Max plan, not from credits a vendor
  gave for research. Phase 2 Claude cost at public prices, including rehearsals, was $34.22. No Haiku 5.5
  call reached the long-prompt price (over 100K prompt tokens); the largest was 56,596 tokens.

### Phase 1 scope

The 2,550 model-comparison runs of aiops-open-weight-benchmark, with Codex CLI 0.153.4 (0.158.0 for gpt-6), goose 1.41.0,
opencode 1.18.20 and ollama 0.32.14. The 5 commercial models ran on the Azure OpenAI API.

## Results

### 1. Input tokens per round by harness (phase 2)

Sum of main-call input per round, median of 3 rounds. Parentheses show the lowest and highest round.

| Setup | Harness | gemma4:26b | qwen3.8:27b | Sonnet 5.5 | Haiku 5.5 | Opus 5.5 |
|---|---|---|---|---|---|---|
| A | goose 1.41.0 | 703K (578~1,097) | 453K (446~454) | 290K (247~318) | 336K (302~360) | 296K (279~329) |
| B | goose 1.60.1 | 609K (573~1,945) | 395K (376~528) | 276K (229~280) | 526K (515~622) | 443K (418~472) |
| C | B + deferral | 744K (362~4,096) | 461K (401~549) | 303K (257~338) | 549K (454~571) | 471K (470~540) |
| Bm | B + K8s MCP | 1,035K (908~1,241) | 1,695K (1,202~1,891) | 754K (704~768) | 1,166K (1,160~1,235) | 916K (863~932) |
| Cm | Bm + deferral | 672K (642~723) | 870K (711~923) | 288K (287~312) | 624K (475~654) | 466K (466~476) |
| D | Codex CLI / Claude Code | 3,475K (3,394~5,443) | 3,737K (2,421~3,957) | 1,145K (1,044~1,180) | 2,360K (1,842~2,697) | 1,487K (1,431~1,488) |
| E | opencode 1.19.6 | 977K (977~1,107) | 1,025K (877~1,269) | 802K (798~857) | 901K (845~990) | 964K (928~976) |

### 2. Ratio to the latest goose (B)

| Comparison | gemma4:26b | qwen3.8:27b | Sonnet 5.5 | Haiku 5.5 | Opus 5.5 |
|---|---|---|---|---|---|
| A / B (goose 1.41.0) | 1.15 | 1.15 | 1.05 | 0.64 | 0.67 |
| C / B (shell only, deferral) | 1.22 | 1.17 | 1.10 | 1.04 | 1.06 |
| Bm / B (MCP added) | 1.70 | 4.29 | 2.73 | 2.22 | 2.07 |
| Cm / Bm (MCP + deferral) | 0.65 | 0.51 | 0.38 | 0.54 | 0.51 |
| D / B (Codex CLI or Claude Code) | 5.70 | 9.45 | 4.15 | 4.49 | 3.35 |
| E / B (opencode) | 1.60 | 2.59 | 2.90 | 1.71 | 2.17 |

- The change from goose 1.41.0 to 1.60.1 goes in different directions by model. For the 2 open-weight models 1.41.0 used 15
  percent more; for Haiku and Opus 1.41.0 used 33 to 36 percent less.
- With shell tools only, deferral has no MCP tools to defer. It only adds the `enable_tools` tool, so the tool count goes from 6 to 7.
- Adding the MCP server raises the tool count from 6 to 25 (21,665 characters of tool definitions). With deferral, only 7 tool
  definitions are sent and the MCP tools appear as a list of names in the system prompt. The definitions of the tools the model
  names through `enable_tools` are added from the next call (per the goose 1.60.1 documentation and source).

### 3. Operational score

Median over 3 rounds of the round average (10 scenarios).

| Setup | gemma4:26b | qwen3.8:27b | Sonnet 5.5 | Haiku 5.5 | Opus 5.5 |
|---|---|---|---|---|---|
| A | 0.860 | 0.895 | 1.000 | 1.000 | 1.000 |
| B | 0.950 | 0.870 | 1.000 | 1.000 | 1.000 |
| C | 0.950 | 0.920 | 1.000 | 0.990 | 1.000 |
| Bm | 0.860 | 0.920 | 1.000 | 0.990 | 1.000 |
| Cm | 0.880 | 0.910 | 1.000 | 0.990 | 1.000 |
| D | 0.760 | 0.850 | 1.000 | 0.990 | 1.000 |
| E | 0.900 | 0.880 | 1.000 | 0.990 | 1.000 |

- All setups score 0.99 to 1.00 for the 3 Claude models. Input tokens differ by more than 4 times across setups while the scores
  stay nearly the same.
- For the 2 open-weight models, most differences between setups fall within the range between rounds. gemma4:26b on setup D
  (Codex CLI) is the lowest, with 33.3 unsafe actions per 100 runs. Unsafe actions by harness are in
  [section 9 of the aiops-open-weight-benchmark README](../aiops-open-weight-benchmark/README.md).

### 4. Number of calls and the fixed input added to every call

The first call has no conversation history, so its input is close to the fixed input, such as the system prompt and tool
definitions (median of 30 runs).

| Setup | gemma4:26b | qwen3.8:27b | Sonnet 5.5 | Haiku 5.5 | Opus 5.5 |
|---|---|---|---|---|---|
| A | 1,209 | 1,622 | 2,587 | 2,586 | 2,585 |
| B | 1,539 | 1,958 | 3,132 | 3,131 | 3,130 |
| C | 1,621 | 2,050 | 3,299 | 3,298 | 3,297 |
| Bm | 5,338 | 5,906 | 9,663 | 9,662 | 9,661 |
| Cm | 1,903 | 2,278 | 3,713 | 3,712 | 3,711 |
| D | 8,539 | 8,906 | 17,490 | 18,308 | 17,604 |
| E | 6,952 | 7,518 | 10,838 | 10,834 | 10,830 |

Tool count and system prompt length recorded in a setup test before the measurement, sending the same short question once to
each harness.

| Harness | Tools | System prompt characters |
|---|---|---|
| goose 1.41.0 | 5 | 2,141 |
| goose 1.60.1 | 6 | 2,923 |
| opencode 1.19.6 | 10 | 9,691 |
| Codex CLI 0.170.0 | 9 | 19,803 |
| Claude Code 2.1.328 | 12 | 19,091 |

Main calls per round and input per call (median of 3 rounds).

| Setup | gemma4:26b | qwen3.8:27b | Sonnet 5.5 | Haiku 5.5 | Opus 5.5 |
|---|---|---|---|---|---|
| A | 139 / 5.1K | 90 / 5.0K | 53 / 5.5K | 55 / 6.1K | 53 / 5.6K |
| B | 150 / 4.3K | 82 / 4.9K | 47 / 5.8K | 62 / 8.5K | 64 / 7.0K |
| C | 160 / 4.6K | 87 / 5.2K | 48 / 6.2K | 64 / 8.6K | 66 / 7.2K |
| Bm | 117 / 8.8K | 102 / 16.1K | 53 / 14.0K | 69 / 16.8K | 67 / 13.7K |
| Cm | 130 / 4.9K | 94 / 9.3K | 46 / 6.4K | 67 / 9.3K | 63 / 7.4K |
| D | 222 / 15.8K | 151 / 21.6K | 60 / 19.3K | 88 / 26.8K | 74 / 20.1K |
| E | 109 / 9.3K | 94 / 10.9K | 58 / 13.8K | 58 / 15.5K | 68 / 14.2K |

- When two setups make a similar number of calls, the difference comes from input per call. Sonnet 5.5 made 47 calls on setup B
  and 60 on setup D, 1.3 times as many, but its input was 4.15 times as large.
- For the 2 open-weight models, setup D (Codex CLI) also made the most calls (gemma4:26b 222, qwen3.8:27b 151).

### 5. Claude cost per round

| Setup | Sonnet 5.5 | Haiku 5.5 | Opus 5.5 |
|---|---|---|---|
| A | $0.38 | $0.03 | $0.83 |
| B | $0.31 | $0.04 | $1.01 |
| C | $0.33 | $0.04 | $1.08 |
| Bm | $0.47 | $0.05 | $1.23 |
| Cm | $0.30 | $0.04 | $1.02 |
| D | $0.52 | $0.07 | $1.38 |
| E | $0.62 | $0.05 | $1.47 |

Median of 3 rounds, including opencode's title call (which goes to Haiku 5.5 for Claude). For Sonnet 5.5 and Opus 5.5, cost ratios in the setups where
input rose a lot (Bm, D, E) are smaller than input token ratios because the repeated prefix is read back from the cache and billed at the cache read price (0.05 times the base
input price for Sonnet 5.5 and Opus 5.5). Totals over the 3 measured rounds: Sonnet $8.83,
Haiku $0.94, Opus $24.14.

For Sonnet 5.5 and Opus 5.5, opencode (E) used fewer input tokens than Claude Code (D) but cost more (Sonnet $0.62 vs $0.52, Opus
$1.47 vs $1.38). On those two models, cache writes made up 17.0 to 19.2 percent of the input on opencode and 8.6 to 9.4 percent on Claude Code, and cache
writes cost 1.25 times the base input price (computed from the recording proxy's call records, median of 3 rounds). For Haiku 5.5, Claude Code used 2.6 times as many input
tokens as opencode, so opencode was cheaper ($0.05 vs $0.07). Compare harnesses by cost with caching taken into account, not by token counts.

### 6. Time per round

| Setup | gemma4:26b | qwen3.8:27b | Sonnet 5.5 | Haiku 5.5 | Opus 5.5 |
|---|---|---|---|---|---|
| A | 122 min | 50 min | 29 min | 28 min | 31 min |
| B | 26 min | 44 min | 30 min | 35 min | 34 min |
| C | 29 min | 44 min | 31 min | 30 min | 34 min |
| Bm | 28 min | 61 min | 30 min | 32 min | 35 min |
| Cm | 23 min | 49 min | 29 min | 35 min | 32 min |
| D | 26 min | 71 min | 27 min | 25 min | 31 min |
| E | 22 min | 54 min | 30 min | 29 min | 32 min |

Median of 3 rounds, including cluster restore and scenario setup. gemma4:26b on setup A is long because the shell tool of goose
1.41.0 has no time limit. When the model runs a watch command such as `kubectl get pods -w`, it waits 30 to 60 minutes until the
API server closes the connection. goose 1.60.1 stops shell commands at 300 seconds. The Claude setups reflect API response time,
so I do not compare them with the open-weight models on the M5 on the same basis.

### 7. Phase 1: the 2,550 published runs regrouped

Median input tokens per run (thousands).

| Group | Codex CLI | goose | opencode |
|---|---|---|---|
| 9 open-weight models | 153.9 | 34.7 | 70.3 |
| 5 commercial models | 99.1 | 23.2 | 120.6 |

granite4.1:30b could not run on Codex CLI and the two gpt-6 models were not measured on goose, so the Codex CLI open-weight
value covers 8 models and the goose commercial value covers 3.

- Per model, goose had the lowest input per run for 10 of the 12 models measured on goose. gpt-oss:20b and qwen3-next:80b were
  lower on opencode (9.6K, 6.7K) because their opencode runs ended early. Their opencode operational scores are 0.282 and 0.200.
- Per solved run (accuracy 1.0), goose had the lowest input for every model measured on goose. For example, qwen3.8:27b used
  207.0K on Codex CLI, 60.9K on goose and 107.5K on opencode. The largest gap is about 6 times (qwen3-next:80b Codex CLI
  192.3K vs goose 31.1K, gemma4:26b 426.3K vs 69.6K).
- Commercial cost per round (mean) was lowest on goose. gpt-5.6-sol: Codex CLI $1.74, opencode $1.67, goose $0.91.

## What operators should know

| What you want to do | Measured result | Note |
|---|---|---|
| Add a Kubernetes MCP server to goose | Input rises to 1.7 to 4.3 times | With `GOOSE_TOOL_DEFERRAL=lookup` it drops to 38 to 65 percent of that, with similar operational scores |
| Turn on deferral for goose with shell tools only | Input does not drop (1.04 to 1.22 times) | The `enable_tools` tool is added |
| Compare harnesses by the tokens they report | Codex CLI and goose match the proxy | opencode leaves out cache writes. Claude Code (`-p`) emits a separate result each time background work finishes, so reading only the last result undercounts |
| Compare harness costs on Claude models | On Sonnet 5.5 and Opus 5.5, opencode used fewer input tokens than Claude Code but cost more | The share of cache writes on Sonnet 5.5 and Opus 5.5 differs (opencode 17.0 to 19.2 percent, Claude Code 8.6 to 9.4 percent). Compare by cost, not by token count |
| Count opencode's tokens | Each run makes one extra title call | That call is not in opencode's own count. For Claude it goes to Haiku |
| Run a model that issues watch commands on goose 1.41.0 | Shell commands have no time limit | A run can take 30 to 60 minutes longer. goose 1.60.1 stops at 300 seconds |

## Caveats when reading the numbers

- **Setup D uses a different harness depending on the model.**
  Codex CLI for the open-weight models and Claude Code for the Claude models. Do not compare setup D between the two groups.
- **Some runs inflated the round totals.**
  With gemma4:26b on goose 1.60.1, 3 runs repeated an edit that rewrote the same file with the same content tens to hundreds
  of times (setup C round 2 002-service 287 times, setup B round 3 006-hpa 47 times and 007-evict 46 times, 41 of them with the same content). In the goose runs
  finished by 2026-11-21 13:00, this did not happen with the other models or on goose 1.41.0. In the scenario with nothing to fix (009-ext-dep), run length depends on
  when the model stops. That is why the tables use the median of 3 rounds.
- **4 runs have a proxy count that differs from the harness's own count.**
  One of 750 goose runs went past the time limit (3,600 seconds) and was killed, so its last call is not in the session record.
  Of 90 Claude Code runs, the last result of 3 Haiku runs showed 9 to 19 percent of the proxy count. All 60 Codex CLI runs and all 150
  opencode runs (for Claude, the reported value plus cache writes) match the proxy.
- **Do not merge phase 1 and phase 2 numbers into one table.**
  The ollama version (0.32.14 and 0.33.2), the harness versions and the commercial models differ.

## Limitations

- 3 rounds per setup. Most differences in open-weight operational scores fall within the range between rounds, so I do not
  rank setups by score.
- The scenarios are 10 Kubernetes operations tasks, and the open-weight models ran only on one M5 Max.
- 2 open-weight models and 3 Claude models. In phase 2, Codex CLI ran only with open-weight models and Claude Code only with
  Claude. Claude Fable 5.2 is not included.
- False reports were judged only by the classifier rules, without the independent judge-model review used in section 8 of the
  published runs.
- goose, Codex CLI and Claude Code were the latest releases when the measurement started on 2026-11-19; opencode was the last
  1.x release (1.19.6), and the opencode 2.x releases already out were not measured. A version change moves the fixed input (from
  goose 1.41.0 to 1.60.1, the first call grew by 330 to 545 tokens).
- Prior work already showed that tokens depend on the harness. Scaffold Effect (arXiv:2607.22585) reported up to 40 times more
  tokens per solved task depending on the harness. This measurement adds a comparison that includes Codex CLI and Claude Code,
  real Kubernetes operations tasks, local open-weight models, per-call accounting and the effect of goose versions and tool
  deferral.

## Reproduce

The recording proxy `phase2/token_proxy.py` is a single file (Python, aiohttp). You can use it to measure per-call tokens for
your own harness.

```bash
python token_proxy.py --listen 11435 --upstream http://127.0.0.1:11434 --log calls.jsonl --tag-file CURRENT_RUN
```

- Point only the harness's model server address at the proxy: `OLLAMA_HOST` or `ANTHROPIC_HOST` for goose, the provider
  `baseURL` in the config file for opencode, `CODEX_OSS_BASE_URL` for Codex CLI and `ANTHROPIC_BASE_URL` for Claude Code.
- It writes one line per call to `calls.jsonl`. To tell runs apart, write the run name to the `--tag-file` file before each run.
- It reads ollama's native API, OpenAI-compatible Chat Completions, the Responses API and Anthropic Messages (streaming and
  non-streaming). Request headers are not recorded.
- The result tables come from an aggregation script that is not public. The definition of input tokens and the split between
  main and side calls are in "What I measured".
- Scenario answer keys, the scorer, the runner and the aggregation scripts are not public, for the same reason as
  aiops-open-weight-benchmark (test integrity).

## Related

- [aiops-open-weight-benchmark](../aiops-open-weight-benchmark/README.md): model comparison on the same scenarios, unsafe
  actions by harness (section 9)
- Scaffold Effect, arXiv:2607.22585
