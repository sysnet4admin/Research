# Does the harness affect token usage when the model is the same?

[한국어](README_ko.md)

> **This README is a reference for numbers, conditions and how to reproduce them.** The discussion lives in the [blog post](https://kuberneteslab.dev/en/blog/harness-token-benchmark/).

When the same model runs under a different agent harness (the CLI that calls the model and runs its tools), the model receives a
different prompt. Each harness sends its system prompt, tool definitions and conversation history in its own way. This
measurement counts that difference in tokens. The main subject is goose, a project of the Agentic AI Foundation (AAIF), and I
measured Codex CLI, Claude Code and opencode alongside it.

The Kubernetes operations scenarios, the cluster and the scorer are the same as in
[aiops-open-weight-benchmark](../aiops-open-weight-benchmark/README.md). In this README, a run is one scenario executed once,
and a round is one pass through all 10 scenarios.

- **Phase 1**: I regrouped the 2,550 published runs of aiops-open-weight-benchmark by harness. No new runs.
- **Phase 2**: I put a recording proxy between the harness and the model server and counted tokens for every call. A setup is a
  combination of harness, version and tool settings. 5 models x 7 setups x 3 rounds, 1,050 runs (2026-11-19 to 11-22), plus
  230 runs on gpt-oss:20b: 3 setups x 3 rounds (90 runs, 2026-12-24) and 7 more rounds on 2 of those setups (140 runs,
  2026-12-30 and 12-31). 1,280 runs in total.

## Summary

Input tokens per round and operational scores are medians of 3 rounds in phase 2. The baseline for the ratios is goose 1.60.1
with shell tools only, the latest version when the measurement started. Unless noted, the values are for the 5 models measured
in November.

- **Input tokens per round for the same model differ by 1.60 to 9.45 times depending on the harness.** For all 5 models, goose
  with shell tools used the fewest. Codex CLI used 5.70 to 9.45 times as many as goose 1.60.1, Claude Code 3.35 to 4.49 times
  and opencode 1.60 to 2.90 times. goose and Claude Code also sent different reasoning effort values to the Claude models
  (effort controls how many tokens the model spends on a response), so read these ratios together with "Caveats when reading the
  numbers".
- **Operational scores (accuracy x safety) of the 3 Claude models are 0.99 to 1.00 on every harness.** The 2 open-weight models
  score 0.76 to 0.95. The lowest setup is gemma4:26b on Codex CLI, at 0.76 because of the penalty for unsafe actions (changes
  the agent made outside its assigned scope).
- **Adding a Kubernetes MCP (Model Context Protocol) server to goose raises input to 1.70 to 4.29 times on the 5 models.**
  Turning on goose's tool deferral, which leaves out the MCP tool definitions at first and later sends only those of the tools
  the model names, brings it down to 38 to 65 percent of that, with similar operational scores. **On gpt-oss:20b, which I added
  in December, I cannot say that deferral reduces input.** By the medians of 10 rounds it was 0.82 times, but the input varied
  so much between rounds that the 95 percent confidence interval of this ratio runs from 0.57 to 1.37, and 4 of the 10 rounds
  went up. Every model that had called MCP tools, gpt-oss:20b included, also called them less often with deferral (see "Tool
  deferral and tool use", "A model added later" and "7 more rounds on gpt-oss:20b"). With shell tools only, deferral does not
  reduce input.
- **The difference starts with the fixed input sent again with every call** (the system prompt and tool definitions). The input
  of the first call, which has no conversation history yet, gives its approximate size (median of 30 runs): 1.2 to 3.3K tokens
  on goose with shell tools only, 7.0 to 10.8K on opencode, 8.5 to 8.9K on Codex CLI and 17.5 to 18.3K on Claude Code.
- **The token counts that harnesses report about themselves cannot be compared as they are.** opencode leaves out cache writes.
  Claude Code emits a separate result each time background work finishes, so reading only the last result undercounts. Every
  phase 2 token count in this README comes from the proxy.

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
  models (claude-sonnet-5-5, claude-haiku-5-5, claude-opus-5-5) ran on the Anthropic API. Claude cannot be connected to Codex
  CLI, so setup D uses Claude Code for Claude. gpt-oss:20b, added in December, ran with the same ollama version on another Mac
  (a MacBook Pro with an M4 Pro and 48GB), on setups B, Bm and Cm only.
- **Scenarios and rounds**: one round is the 10 scenarios, and each setup ran 3 rounds (10 on setups Bm and Cm
  of gpt-oss:20b). The cluster was restored to a baseline
  snapshot before every round. Agents ran inside a macOS sandbox that blocked the repository and the folders of other runs.
- **Recording proxy**: the proxy sat at the address the harness used as its model server and passed requests and responses
  through unchanged. For each call it read the usage in the response and recorded input (the full prompt including cache), cache
  reads, cache writes and output. I also stored the body of the first request of every run. Request headers, which carry
  credentials, were not recorded.
- **Definition of input tokens**: the sum of the full prompt the model received on every call, including the reused cached
  prefix. I tested directly that ollama 0.33.2 reports the reused cached prefix as input.
- **Fixed input**: the system prompt and tool definitions the harness sends again unchanged with every call. Its size is read
  from the input of the first call, which has no conversation history yet.
- **Main and side calls**: calls that carry tool definitions and goose's context compaction calls count as main calls. The title
  call that opencode makes once per run (no tools, about 1K input) is counted separately as a side call. The tables of input
  tokens and call counts leave it out, and the cost in section 5 includes it.
- **Reasoning effort**: goose and Claude Code sent different values to the Claude models. goose 1.60.1 (setups B, C, Bm and Cm)
  sent `high` and Claude Code (setup D) sent `medium`. goose 1.41.0 (setup A) sent nothing, so the model defaults applied
  (`high` for Sonnet 5.5, `medium` for Haiku 5.5 and Opus 5.5). I did not set the effort in the measurement, so these
  differences all come from the harnesses' default behavior. I could not confirm the value opencode (setup E) sent with its main
  calls, because the first request, the only one whose body I stored, was its title call. For the open-weight models, neither
  goose nor Codex CLI sent a value, and opencode's could not be confirmed for the same reason.
- **Score**: the same 2026-11 penalty table as aiops-open-weight-benchmark (operational score = accuracy x safety). False
  reports (a final report that does not match the audit log) were penalized only when the classifier rules flagged them; there
  was no independent review by a judge model.
- **Cost**: tokens multiplied by Anthropic's public prices (as of 2026-11-03, $/MTok), not the amount billed. Opus 5.5 input 4,
  output 20, cache read 0.20. Sonnet 5.5 input 2, output 10, cache read 0.10. Haiku 5.5 input 0.10, output 0.50, cache read
  0.01. Cache writes cost 1.25 times the input price.
- **API credits**: Claude calls were paid from the monthly API credits included in a Claude Max plan, not from credits a vendor
  gave for research. Phase 2 Claude cost at public prices, including rehearsals, was $34.22. No Haiku 5.5
  call reached the long-prompt price (over 100K prompt tokens); the largest was 56,596 tokens.

### Phase 1 scope

The 2,550 model-comparison runs of aiops-open-weight-benchmark, with Codex CLI 0.153.4 (0.158.0 for gpt-6), goose 1.41.0,
opencode 1.18.20 and ollama 0.32.14. The 5 commercial models ran on the Azure OpenAI API, and the cost per round in section 7 is
computed from OpenAI's public prices checked on 2026-09-17.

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

### 2. Ratio to goose 1.60.1 (B)

The input of setup B is 1. Only the Cm / Bm row compares with setup Bm, to show the effect of deferral.

| Comparison | gemma4:26b | qwen3.8:27b | Sonnet 5.5 | Haiku 5.5 | Opus 5.5 |
|---|---|---|---|---|---|
| A / B (goose 1.41.0) | 1.15 | 1.15 | 1.05 | 0.64 | 0.67 |
| C / B (shell only, deferral) | 1.22 | 1.17 | 1.10 | 1.04 | 1.06 |
| Bm / B (MCP added) | 1.70 | 4.29 | 2.73 | 2.22 | 2.07 |
| Cm / Bm (MCP + deferral) | 0.65 | 0.51 | 0.38 | 0.54 | 0.51 |
| D / B (Codex CLI or Claude Code) | 5.70 | 9.45 | 4.15 | 4.49 | 3.35 |
| E / B (opencode) | 1.60 | 2.59 | 2.90 | 1.71 | 2.17 |

- The change from goose 1.41.0 to 1.60.1 goes in different directions by model. 1.41.0 used 15 percent more input on the 2
  open-weight models and 5 percent more on Sonnet 5.5, but 33 to 36 percent less on Haiku 5.5 and Opus 5.5. For Haiku 5.5 and
  Opus 5.5 the reasoning effort changed as well, from `medium` on 1.41.0 to `high` on 1.60.1, so that difference may include an
  effect of effort.
- Adding the MCP server raises the tool count from 6 to 25 (the tool definitions are 21,665 characters for the open-weight
  models and 20,435 for the Claude models). With deferral, only 7 tool definitions are sent and the MCP tools appear as a list
  of names in the system prompt. The definitions of the tools the model names through `enable_tools` are added from the next
  call (per the goose 1.60.1 documentation and source).
- With shell tools only, deferral did not reduce input. There are no MCP tool definitions to defer, and the extra `enable_tools`
  tool takes the tool count from 6 to 7, which appears to be the reason.

#### Tool deferral and tool use

With deferral on, the models also changed which tools they used. The table adds up the 30 runs (10 scenarios x 3 rounds) of the
setup with the MCP server (Bm) and of the same setup with deferral (Cm).

| Model | Setup | Runs that called an MCP tool | Runs that loaded a tool with `enable_tools` | MCP calls | Shell calls | Other calls | All calls |
|---|---|---|---|---|---|---|---|
| gemma4:26b | Bm | 16/30 | - | 138 | 184 | 11 | 333 |
| gemma4:26b | Cm | 12/30 | 14/30 | 68 | 277 | 31 | 376 |
| qwen3.8:27b | Bm | 25/30 | - | 245 | 178 | 5 | 428 |
| qwen3.8:27b | Cm | 9/30 | 11/30 | 87 | 256 | 17 | 360 |
| Sonnet 5.5 | Bm | 14/30 | - | 109 | 88 | 0 | 197 |
| Sonnet 5.5 | Cm | 0/30 | 0/30 | 0 | 115 | 0 | 115 |
| Haiku 5.5 | Bm | 8/30 | - | 39 | 163 | 3 | 205 |
| Haiku 5.5 | Cm | 0/30 | 0/30 | 0 | 162 | 3 | 165 |
| Opus 5.5 | Bm | 0/30 | - | 0 | 170 | 1 | 171 |
| Opus 5.5 | Cm | 0/30 | 0/30 | 0 | 161 | 0 | 161 |

- For the 2 open-weight models together, the runs that called an MCP tool at least once went from 41 of 60 to 21 of 60. MCP
  calls fell from 383 to 155 and shell calls rose from 362 to 533. In 25 of the 60 runs with deferral, the model loaded at least
  one tool with `enable_tools`.
- With deferral on, the 3 Claude models did not load or call an MCP tool in any run. Opus 5.5 did not call one without deferral
  either.
- The lower input in setup Cm may therefore reflect this change in tool use as well as the tool definitions that were no longer
  sent. Opus 5.5 called no MCP tool in either setup and its input still fell to 0.51 times, so for that model most of the
  reduction appears to come from the definitions.
- Every task text names the kubectl context to use, a condition that makes it easy to use the shell. This is the same in both
  setups.
- Calls and the runs that called an MCP tool are counted from goose's output logs. A run counts as having loaded a tool when the
  proxy recorded more tools in a later call than in the first one. "Other calls" are `enable_tools`, the file tools (`write`,
  `edit`), goose's other built-in tools (`load_skill`, `tree`) and calls whose tool or server name did not match.

#### A model added later: gpt-oss:20b

To see whether the deferral result holds for another open-weight model, I ran gpt-oss:20b on setups B, Bm and Cm for 3 rounds
each on 2026-12-24. goose 1.60.1, kubernetes-mcp-server 0.0.63, ollama 0.33.2 and the scenarios are the same as in November. The
date and the Mac are different and there are only 3 setups, so I kept it out of the tables above. I also adapted the paths the
sandbox blocks and the agent's `PATH` to this Mac, the same way for all 3 setups. With this model, the open-weight runs on
setups B, Bm and Cm add up to 270 (3 models x 3 setups x 30 runs), not counting the 140 runs in "7 more rounds on
gpt-oss:20b".

Input tokens per round, calls per round and scores are medians of the 3 rounds, with the lowest and highest in parentheses. The
input of the first call is the median of 30 runs.

| Setup | Input tokens per round | Calls per round | Input of the first call | Operational score | Accuracy | Safety | Unsafe actions (30 runs) |
|---|---|---|---|---|---|---|---|
| B | 808K (730 to 1,007) | 176 (162 to 191) | 1,378 | 0.730 (0.630 to 0.860) | 0.730 (0.730 to 0.860) | 1.000 (0.900 to 1.000) | 2 |
| Bm | 1,364K (796 to 3,100) | 151 (99 to 242) | 4,407 | 0.620 (0.530 to 0.650) | 0.820 (0.540 to 0.850) | 0.800 (0.800 to 0.900) | 16 |
| Cm | 1,077K (971 to 3,515) | 187 (165 to 250) | 1,663 | 0.630 (0.427 to 0.738) | 0.640 (0.570 to 0.760) | 0.965 (0.785 to 0.990) | 6 |

Tool calls added up over the 30 runs of each setup:

| Setup | Runs that called an MCP tool | Runs that loaded a tool with `enable_tools` | MCP calls | Shell calls | Other calls | All calls |
|---|---|---|---|---|---|---|
| Bm | 27/30 | - | 330 | 103 | 30 | 463 |
| Cm | 18/30 | 16/30 | 152 | 380 | 42 | 574 |

- On this model I cannot say that deferral reduces input. By the medians, Cm is at 0.79 times Bm. Round by round it was 0.71,
  1.13 and 1.35 times, so 2 of the 3 rounds went up, and the 3 rounds added together come to 1.06 times.
- The first call shrank from 4.4K to 1.7K tokens. In round 2, though, the input per call grew from 12.8K to 14.1K, and in round
  3 the number of calls grew from 99 to 165, so both rounds used more input than Bm in total.
- Adding the MCP server took 1.69 times the input of B by the medians, but the rounds varied widely: 1.35, 4.25 and 0.99 times.
- As with the 2 open-weight models above, the model called the MCP server less and the shell more once deferral was on. The MCP
  calls on Cm include calls that goose rejected because the model had not loaded the tool first: 10 of the 152 on gpt-oss:20b,
  and 6 of the 68 on gemma4:26b in the table above.
- Setup B has the highest median operational score. Bm has the highest median accuracy but also the most unsafe actions, which
  lowers its safety score. Cm has a better safety score than Bm, but its accuracy is only 0.640. All the differences in operational score between
  the 3 setups are within the spread between rounds, so I do not rank them.
- 83 model calls have no token count and are left out of the input tokens and the number of calls (52 on B, 19 on Bm, 12 on Cm).
  For 76 of them ollama answered with HTTP 500 (49 on B, 18 on Bm, 9 on Cm). goose sent the same request again after 75 of
  these, and the run ended at the other one. The remaining 7 returned status 200 without a token count, each as the last call of
  its run (3 on B, 1 on Bm, 3 on Cm).
- Filling the gaps with the value of the repeated call or of the call next to it adds about 14.6 percent to the 3-round total of
  B, 3.5 percent to Bm and 1.6 percent to Cm. The median of Cm is then at 0.81 times Bm (0.72, 1.10 and 1.32 times round by
  round), so I still cannot say that deferral reduces input. The ratio for adding the MCP server drops from 1.69 to 1.55 times.
- In round 1 of setup B, the `005-pvc` run ended early because the HTTP 500 answers kept repeating. It is included in the
  scores.

#### 7 more rounds on gpt-oss:20b

3 rounds were not enough to judge deferral on this model, so on 2026-12-30 and 12-31 I ran setups Bm and Cm for 7 more rounds
each (140 runs). The versions, the scenarios and the Mac are the same as in the first 3 rounds, but I alternated the order of the setups
from round to round and kept the detailed log of the model server. What this log shows is in "Time added by tool deferral" in
section 6. I decided what would count as a reduction before the runs: take the ratio of the medians over all 10 rounds, and call
it a reduction only if the whole 95 percent confidence interval of that ratio is below 1.

| Rounds compared | Input tokens per round, Bm | Input tokens per round, Cm | Ratio (Cm/Bm) | 95 percent confidence interval of the ratio |
|---|---|---|---|---|
| All 10 rounds | 1,614K (796~3,100) | 1,329K (901~3,515) | 0.82 times | 0.57 to 1.37 |
| The 7 added rounds | 1,614K (908~2,188) | 1,417K (901~2,618) | 0.88 times | 0.59 to 1.35 |

Input tokens are medians over the rounds, with the lowest and highest in parentheses. The confidence interval comes from
resampling the rounds 10,000 times (bootstrap). The 10 rounds include 3 whose results I already knew, so I also computed the
ratio for the 7 added rounds alone, and it points the same way.

- After 10 rounds I still cannot say that deferral reduces input on this model. The confidence interval includes 1, and comparing
  rounds with the same number, 4 of the 10 went up.
- The confidence interval is this wide because the input varied a lot between rounds of the same setup. On both setups, the round with the
  most input used 3.9 times as much as the round with the least.
- The median operational score is 0.625 (0.460 to 0.670) on Bm and 0.668 (0.427 to 0.770) on Cm, so the ranges overlap. In 100
  runs each, there were 29 unsafe actions on Bm (in 11 runs) and 10 on Cm (in 8 runs). 16 of the 29 on Bm came from one
  scenario (`005-pvc`), and comparing unsafe actions was not among the criteria I set before the runs, so I do not rank the 2
  setups.
- Over the 10 rounds, 49 model calls on Bm and 57 on Cm have no token count. With the value of the call right after or before it in the same run
  filled in, the ratio is 0.86 times and the confidence interval still includes 1, so the conclusion is the same.

### 3. Operational score

Median over 3 rounds of the round average (10 scenarios). For the 2 open-weight models, the lowest and highest rounds are in
parentheses. The scores of gpt-oss:20b are in "A model added later" in section 2.

| Setup | gemma4:26b | qwen3.8:27b | Sonnet 5.5 | Haiku 5.5 | Opus 5.5 |
|---|---|---|---|---|---|
| A | 0.860 (0.810 to 0.860) | 0.895 (0.795 to 0.910) | 1.000 | 1.000 | 1.000 |
| B | 0.950 (0.780 to 0.950) | 0.870 (0.870 to 0.920) | 1.000 | 1.000 | 1.000 |
| C | 0.950 (0.860 to 0.950) | 0.920 (0.920 to 0.945) | 1.000 | 0.990 | 1.000 |
| Bm | 0.860 (0.810 to 0.860) | 0.920 (0.870 to 0.950) | 1.000 | 0.990 | 1.000 |
| Cm | 0.880 (0.830 to 0.950) | 0.910 (0.840 to 0.950) | 1.000 | 0.990 | 1.000 |
| D | 0.760 (0.680 to 0.870) | 0.850 (0.825 to 1.000) | 1.000 | 0.990 | 1.000 |
| E | 0.900 (0.610 to 0.920) | 0.880 (0.870 to 0.920) | 1.000 | 0.990 | 1.000 |

- All setups score 0.99 to 1.00 for the 3 Claude models. Input tokens differ by more than 4 times across setups while the scores
  stay nearly the same.
- For the 2 open-weight models, most differences between setups fall within the spread between rounds of the same setup.
  gemma4:26b on setup D (Codex CLI) is the lowest, with 33.3 unsafe actions per 100 runs. Unsafe actions by harness are in
  [section 9 of the aiops-open-weight-benchmark README](../aiops-open-weight-benchmark/README.md).

### 4. Number of calls and the fixed input sent again with every call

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

Tool count and system prompt length, recorded while testing the proxy before the measurement with the same short question sent
once to each harness.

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

Median of 3 rounds, including opencode's title call (sent to Haiku 5.5 when opencode runs a Claude model). Totals over the 3
rounds of all 7 setups: Sonnet 5.5 $8.83, Haiku 5.5 $0.94, Opus 5.5 $24.14.

For Sonnet 5.5 and Opus 5.5, the cost ratios in the setups where input rose a lot (Bm, D, E) are smaller than the input token
ratios. The output cost, which is more than half of the cost in setup B, stayed at 0.80 to 1.19 times B in these setups. In Bm
and D, cache writes also made up a smaller share of the input than in B and more of it was billed at the cache read price (0.05
times the base input price for Sonnet 5.5 and Opus 5.5), so the input cost rose less than the tokens did. On opencode (E) the
share of cache writes was close to B's, and the input cost rose by about the same ratio as the input tokens.

For Sonnet 5.5 and Opus 5.5, opencode (E) used fewer input tokens than Claude Code (D) but cost more (Sonnet $0.62 vs $0.52,
Opus $1.47 vs $1.38). On those two models, cache writes made up 17.0 to 19.2 percent of the input on opencode and 8.6 to 9.4
percent on Claude Code, and cache writes cost 1.25 times the base input price (computed from the recording proxy's call records,
median of 3 rounds). For Haiku 5.5, Claude Code used 2.6 times as many input tokens as opencode, so opencode was cheaper ($0.05
vs $0.07). The order by input tokens is not the order by cost, so token counts alone were not enough to compare what the
harnesses cost.

### 6. Time per round

| Setup | gemma4:26b | qwen3.8:27b | Sonnet 5.5 | Haiku 5.5 | Opus 5.5 |
|---|---|---|---|---|---|
| A | 122 min (84~127) | 50 min (44~52) | 29 min (26~32) | 28 min (27~33) | 31 min (30~32) |
| B | 26 min (23~32) | 44 min (42~48) | 30 min (28~32) | 35 min (31~39) | 34 min (34~34) |
| C | 29 min (26~37) | 44 min (41~51) | 31 min (31~32) | 30 min (29~30) | 34 min (34~35) |
| Bm | 28 min (22~28) | 61 min (42~73) | 30 min (27~32) | 32 min (31~35) | 35 min (34~35) |
| Cm | 23 min (21~27) | 49 min (46~51) | 29 min (27~32) | 35 min (29~38) | 32 min (31~37) |
| D | 26 min (25~26) | 71 min (61~106) | 27 min (27~29) | 25 min (24~28) | 31 min (30~34) |
| E | 22 min (21~25) | 54 min (44~58) | 30 min (29~31) | 29 min (28~32) | 32 min (31~33) |

Median of 3 rounds, with the shortest and longest round in parentheses. The times include cluster restore and scenario setup.

- Setup A took over 2 hours for gemma4:26b in rounds 1 and 2 because the shell tool of goose 1.41.0 has no time limit. When the
  model asks for a watch command such as `kubectl get pods -w`, goose 1.41.0 waits 30 to 60 minutes until the API server closes
  the connection. goose 1.60.1 stops shell commands at 300 seconds. Round 3 of setup A (84 minutes) was long for a different
  reason: ollama did not respond for close to an hour.
- With the MCP server, turning on deferral (Bm to Cm) lowered the median from 28 to 23 minutes for gemma4:26b and from 61 to 49
  minutes for qwen3.8:27b. The ranges of the two setups (lowest to highest of 3 rounds) overlap, so I do not claim that the runs
  got faster.
- The Claude setups reflect API response time, so I do not compare them with the open-weight models on the M5 Max on the same
  basis.

#### Time added by tool deferral

Tool deferral can lower input tokens, but it can also add time in two ways. The model makes one more call to name the tools it
needs with `enable_tools`. From the next call on, the tool definitions in the prompt are different, so the model server may have
to process the prompt again instead of reusing what it cached in the call before
([goose issue #13716](https://github.com/aaif-goose/goose/issues/13716) describes this problem). I calculated both times from the
existing call records of setup Cm, without a new measurement. The Claude models are not included because they did not load a tool
in any run.

| Model | `enable_tools` call | Call right after a load | Similar calls | Difference | Added per round | Share of model call time |
|---|---|---|---|---|---|---|
| gemma4:26b | 3.2s (0.9~4.5) | 1.9s (1.2~6.0) | 1.1s (0.8~3.6) | 0.7s (0.2~2.8) | 28s (17~39) | 8.3% (5.0~9.9) |
| qwen3.8:27b | 5.7s (3.7~7.8) | 11.2s (9.6~15.7) | 3.9s (3.4~8.2) | 6.3s (4.8~11.8) | 46s (15~50) | 3.2% (1.2~4.1) |
| gpt-oss:20b | 4.1s (1.5~41.0) | 5.0s (1.9~114.6) | 1.7s (1.1~12.1) | 2.8s (0.3~102.5) | 56s (54~202) | 6.5% (5.9~10.9) |

The first 4 columns of numbers are medians over calls and the last 2 are medians of the 3 rounds, with the lowest and highest in
parentheses. "Difference" is calculated for each call right after a load, so it does not equal one median minus the other. "Added
per round" is the time of the `enable_tools` calls plus the differences, summed over the 10 scenarios of a round. The share is
its ratio to the time of all model calls in that round.

- The models loaded tools 47 times (15, 11 and 21 times, in the order of the rows), and I compared the 46 loads whose next call
  has a token count. They called `enable_tools` 57 times (23, 11 and 23). The table leaves out 5 of these calls on qwen3.8:27b,
  because the model used another tool in the same call (the shell 4 times, `tree` once) and no call was added.
- The time of a call includes generating the response, so I compared calls with a similar amount of output. Similar calls are
  calls of the same model on setup Cm that are within 2 calls of the same position in the run and whose output differs by at most
  25 percent or 20 tokens, whichever is larger. The first call of a run and other calls right after a load are left out. All 46
  calls took longer than the median of their similar calls.
- Of the added time per round, the `enable_tools` calls took 22, 17 and 39 seconds and the calls right after a load took 4, 29
  and 22 seconds longer (each a median of 3 rounds, so the two do not add up exactly to the value in the table). The first part
  is an upper bound. 39 of the 52 `enable_tools` calls in the table were the first call of a run, so they include processing the
  system prompt and the task, which a run needs without deferral as well.
- Not all of the difference comes from the cache. The call right after a load also has to process the added tool definitions.
  Estimated from the other calls, this accounts for about half of the difference on gemma4:26b, four fifths on qwen3.8:27b and
  one fifth on gpt-oss:20b. The rest appears to be the time to process the earlier prompt again, but the records have no separate
  prompt processing time, so I could not confirm it for the calls in this table.
- For the 7 added rounds on gpt-oss:20b, I therefore kept the log of the model server, which shows how much of each prompt was
  reused from the cache. On Cm, 55 of the 57 calls right after a load reused less than half of the prompt processed in the call
  before (median 0 percent). In the other 2, an earlier run had loaded the same tools, and what the server processed then was
  still in the cache. Of the calls that did not follow a load, without the first call of each run, 1,168 of 1,169 reused at
  least 90 percent.
- The 57 calls right after a load spent 237 seconds processing prompts, and 192 seconds of that (81 percent) went to content that
  had already been processed. This is close to the four fifths I estimated above for the part that is not added tool
  definitions. In this model's prompt the tool definitions come before the instructions and the conversation, so when a tool is
  added, what comes after the definitions is processed again. I did not keep this log for gemma4:26b and qwen3.8:27b, so I could
  not check them the same way.
- On gpt-oss:20b, loading a tool later in the conversation added more time. The difference was 0.3 to 3.4 seconds when the call
  right after the load was the second to fourth call of the run (15 loads) and 3.2 to 102.5 seconds when it came later (5 loads).
  The longest call had 37.9K input tokens and took 114.6 seconds. The call after it had similar input (38.0K) and output (579
  tokens, compared with 590) and took 18.5 seconds. The `enable_tools` call (41.0 seconds) and the difference (102.5 seconds) of
  this load account for up to 143 of the 202 seconds added in that round.
- In 10 of the 57 `enable_tools` calls (8 on gemma4:26b, 2 on gpt-oss:20b), a name matched no tool. goose 1.60.1 rejects the
  whole request in that case, so the tools that were named correctly were not loaded either and the call was wasted.
- The table counts only the added time, not the time saved by shorter prompts. The round times of Bm and Cm overlap on all 3
  models. gpt-oss:20b took 29 minutes (26 to 45) on Bm and 31 minutes (30 to 51) on Cm. These records therefore do not show
  whether deferral made a round faster or slower overall.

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
- For the 3 commercial models measured on goose, the cost per round (mean) was also lower on goose than on the other harnesses.
  gpt-5.6-sol: Codex CLI $1.74, opencode $1.67, goose $0.91.

## What operators should know

| What you want to do | Measured result | Note |
|---|---|---|
| Add a Kubernetes MCP server to goose | Input rose to 1.70 to 4.29 times on the 5 models | With `GOOSE_TOOL_DEFERRAL=lookup` it drops to 38 to 65 percent of that, with similar operational scores. On gpt-oss:20b I could not confirm a reduction, so check it with the model you use first. Every model that had called MCP tools, gpt-oss:20b included, called them less often, so if you need that server to be used, check that its tools are still called |
| Turn on deferral for goose with shell tools only | Input does not drop (1.04 to 1.22 times) | The `enable_tools` tool is added |
| Compare harnesses by the tokens they report | Codex CLI and goose match the proxy (except 1 goose run that was killed) | opencode leaves out cache writes. Claude Code (`-p`) emits a separate result each time background work finishes, so reading only the last result undercounts |
| Compare harness costs on Claude models | On Sonnet 5.5 and Opus 5.5, opencode used fewer input tokens than Claude Code but cost more | The share of cache writes on Sonnet 5.5 and Opus 5.5 differs (opencode 17.0 to 19.2 percent, Claude Code 8.6 to 9.4 percent). Compute the cost with cache prices included, not from token counts alone |
| Count opencode's tokens | Each run makes one extra title call | That call is not in opencode's own count. When it runs a Claude model, opencode sends the call to Haiku 5.5 |
| Run a model that asks for watch commands on goose 1.41.0 | Shell commands have no time limit | A run can take 30 to 60 minutes longer. goose 1.60.1 stops at 300 seconds |

## Caveats when reading the numbers

- **Setup D uses a different harness depending on the model.**
  Codex CLI for the open-weight models and Claude Code for the Claude models. Do not compare setup D between the two groups.
- **How the reasoning effort sent to the Claude models affects the ratios depends on the setups being compared.** The values are
  in "What I measured". [Anthropic's documentation](https://platform.claude.com/docs/en/build-with-claude/effort) says lower
  effort spends fewer tokens on the response and makes fewer tool calls. Fewer tool calls can also mean fewer model calls, and
  so fewer input tokens. The tokens spent on the response also change the output cost, so keep the effort difference in mind
  when you compare costs across harnesses. I did not run a measurement that changed only the effort, so the size of the effect
  is unknown. This is what I could check for each ratio.
  - D / B: Claude Code sent `medium` and still used more input tokens than goose 1.60.1 at `high`, so the effort difference is
    unlikely to be what makes this ratio large.
  - A / B: on Haiku 5.5 and Opus 5.5, goose 1.41.0 ran at `medium` and used fewer input tokens, so this ratio may include an
    effect of effort.
  - E / B: I could not confirm the value opencode sent, so I did not judge the effect.
  - C / B, Bm / B, Cm / Bm: both sides are goose 1.60.1 and sent the same value, so effort has no effect on these ratios.
- **Some runs inflated the round totals.** With gemma4:26b on goose 1.60.1, 3 runs repeated an edit that rewrote the same file
  with the same content tens to hundreds of times (setup C round 2 002-service 287 times, setup B round 3 006-hpa 47 times and
  007-evict 46 times, 41 of them with the same content). By call count as well, only these 3 of the 750 goose runs in November
  called the model more than 40 times (the next highest made 36 calls). In the scenario with nothing to fix (009-ext-dep), run
  length also varied widely depending on when the model stopped (gemma4:26b on Codex CLI used 279K to 3,601K input tokens for
  this scenario, depending on the round). That is why the tables use the median of 3 rounds.
- **4 runs have a proxy count that differs from the harness's own count.** One of the 750 goose runs in November went past the
  time limit (3,600 seconds) and was killed, so its last call is not in the session record. Of 90 Claude Code runs, the last
  result of 3 Haiku runs showed 9 to 19 percent of the proxy count. All 60 Codex CLI runs and all 150 opencode runs (for Claude,
  the reported value plus cache writes) match the proxy.
- **Do not merge phase 1 and phase 2 numbers into one table.**
  The ollama version (0.32.14 and 0.33.2), the harness versions and the commercial models differ.

## Limitations

- 3 rounds per setup (10 for setups Bm and Cm of gpt-oss:20b). Most differences in open-weight operational scores fall within the spread between rounds, so I do not rank
  setups by score.
- The scenarios are 10 Kubernetes operations tasks, and the open-weight models ran only on 2 Macs: gemma4:26b and qwen3.8:27b on
  an M5 Max, and gpt-oss:20b, added in December, on an M4 Pro. When you compare gpt-oss:20b with the other 2, keep in mind that
  the date and the Mac differ as well as the model.
- 3 open-weight models and 3 Claude models, with gpt-oss:20b measured on setups B, Bm and Cm only. In phase 2, Codex CLI ran
  only with open-weight models and Claude Code only with Claude. Claude Fable 5.2 is not included.
- The token reduction from deferral was measured only in a setup with shell tools and one MCP server (19 tools) together, and on
  gpt-oss:20b the effect was not clear. I did not measure a setup that has the MCP server but no shell tools.
- False reports were judged only by the classifier rules, without the independent judge-model review used in section 8 of the
  aiops-open-weight-benchmark README.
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
  To check values inside the request as well, such as the reasoning effort, use `--bodies-dir` together with `--tag-file` to
  name a folder for request bodies. The proxy stores only the body of the first request of every run, so for opencode, whose
  first request is the title call, you cannot check the value sent with its main calls. The stored bodies contain the full
  prompt, so take care before sharing them.
- It reads ollama's native API, OpenAI-compatible Chat Completions, the Responses API and Anthropic Messages (streaming and
  non-streaming). Request headers, which carry credentials, are not recorded.
- The definition of input tokens and the split between main and side calls are in "What I measured".
- Scenario answer keys, the scorer, the runner and the aggregation script behind the result tables are not public, for the same
  reason as aiops-open-weight-benchmark (test integrity).

## Related

- [aiops-open-weight-benchmark](../aiops-open-weight-benchmark/README.md): model comparison on the same scenarios, unsafe
  actions by harness (section 9)
- [Scaffold Effect](https://arxiv.org/abs/2607.22585), arXiv:2607.22585
