# agentgateway-study: what the gateway actually enforces and observes for MCP

[한국어](README_ko.md)

This study measures the distance between what the agentgateway documentation
says and what the gateway actually enforces and observes when it fronts MCP
(Model Context Protocol) servers. Instead of reading feature tables, I
verified behavior: what CEL authorization policies block, what they silently
block by mistake, how far trace context travels, what putting the gateway
in the path costs, and what argument-level control actually takes when the
policy path cannot do it. It applies the "declared versus enforced" frame from
[gateway-PoC](../../cloud-native/gateway-poc) to an MCP gateway.

agentgateway is an Agentic AI Foundation (AAIF) project at the Linux
Foundation. The target is agentgateway v1.5.0 in Kubernetes mode on
Kubernetes v1.37.0, with the new-spec (2026-07-28) MCP server built in
[mcp-migration](../mcp-migration) as the backend. This is a re-measurement
(2026-09-02) of the original v1.4.1 round (2026-08-18, preserved on the
`agentgateway-study/v1.4.1` branch): every deterministic finding reproduced
unchanged, and the latency tables were replaced with the new stack's numbers.

## What agentgateway is, and why measure it

agentgateway is an open-source proxy for the traffic that agentic AI systems
generate: agents calling tools over MCP, agents calling agents over A2A,
applications calling LLM providers, and plain HTTP and gRPC. Solo.io created
it (repository opened 2025-03-18, first release v0.0.2 on 2025-03-27, Rust,
Apache 2.0), contributed it to the Linux Foundation on 2025-08-25, and it
became a hosted project of the Agentic AI Foundation on 2026-06-04. The
stated reason for its existence is that infrastructure built for web traffic
lacks the governance, observability, routing and security controls that
agent traffic needs, so one gateway should provide them for all of those
protocols without changing the servers behind it. Version 1.0.0 shipped on
2026-03-16; the versions measured here are v1.4.1 (2026-07-29) and v1.5.0
(2026-08-27). The policy results were checked again on v1.6.0 (2026-10-02).

It runs in two modes. As a standalone binary it is configured by file. On
Kubernetes, which is the mode measured here, a built-in control plane
watches Gateway API resources plus its own CRDs (`AgentgatewayBackend` for
the target servers, `AgentgatewayPolicy` for what to enforce on them) and
programs the Rust data plane. For MCP the data plane understands the
protocol: it parses JSON-RPC, can merge several servers into one endpoint,
optionally renames tools with a prefix, and evaluates CEL authorization
rules per tool; guardrails let an external gRPC server inspect each call.
For A2A it rewrites agent cards and parses JSON-RPC for logging.

That is a long list of declared capabilities, and this study measures the
distance between the list and what actually happens on the wire: what a
policy blocks, what it silently blocks by mistake, how far trace context
travels, what the hop costs, and what argument-level control actually
takes. Adopters are choosing between this and doing the same work inside
each server; the numbers below are what that choice rests on.

![What the gateway adds when it sits in the path, and what it costs](figures/value-en.svg)

## What adopting it buys, and what it costs

- **There is no performance gain.** Putting the gateway in front of an MCP
  server does not make calls faster and does not steady the tail. The
  v1.4.1 round had suggested a tail benefit; the v1.5.0 re-measurement
  across backend processing times from 0 to 200 ms and a 30-minute
  sustained window found none.
- **The cost is one hop.** 0.2 to 0.8 ms at p50 on `tools/call` (1 to 3 ms
  on `tools/list`) depending on how clients connect, plus a few milliseconds at p99 only when clients reuse
  connections against a backend that does almost nothing. Once a tool does
  real work (tens of milliseconds or more) the hop disappears in the noise.
  Argument checks through a guardrail add under 1 ms per call on top.
- **What you get is control and observation without touching the servers:**
  per-client tool exposure (allowlist with list filtering), argument-level
  control (through a guardrail server you write yourself or, since v1.6.0, a
  route-level authorization policy), trace context
  carried into the server, and, on the A2A side, agent-card rewriting and
  A2A-aware logs ([the A2A surface](a2a/README.md)).
- **One caveat before relying on it.** Some policies are accepted without
  being enforced as written: an argument-conditioned policy locks the whole
  backend while reporting healthy. Turn a policy on, then verify it with
  real calls.

In one sentence: this is not something to adopt for performance; when you
need the control, the price is small, and a policy is not done until a real
call has confirmed it.

## Findings

1. **A tool-name allowlist blocks calls and filters the list.** With a policy
   allowing only `echo`, calls to other tools are rejected with 400 and the
   tools disappear from `tools/list`. The rejection is not an authorization
   error but `"Unknown tool"` (-32602). The code comes from the JSON-RPC
   standard that MCP inherits, and -32602's standard meaning is "invalid
   params", so a permission denial is reported with an argument-error code.
   It is a deliberate design that makes blocked
   tools look nonexistent (anti-enumeration, discussed in upstream #758). The
   cost is that a client cannot tell "no permission" from "no such tool".
   Filtering itself is free at the gateway and saves nothing in latency:
   with 8, 100 and 500 tools on the server, `tools/list` through a policy
   that leaves one tool costs the same as through no policy (within
   0.7 ms at p50), because the gateway fetches the full list from the
   server before filtering; only the bytes sent to the client shrink
   (181 KB to 467 B at 500 tools). The list's own cost grows with the tool
   count on both paths (table below).
2. **A policy that conditions on tool arguments is accepted, then locks the
   whole backend.** This is the core finding. A rule like
   `mcp.tool.arguments.a == 1` passes validation (`Accepted`) and reports
   healthy status. But the authorization-time CEL context has no tool
   arguments, so the condition can never evaluate, and since
   `matchExpressions` is an allowlist, every call is rejected, including calls
   that satisfy the written condition. Under this rule `tools/list` returns an empty
   list, and the natural `has(...)` guard lifts the lockout but
   short-circuits for every call, so the rule evaluates on the name only and
   the argument condition never applies (`a=2`, which the rule meant to
   block, passes; measured). The empty `tools/list` and the two `has(...)`
   variants were measured on v1.4.1; the v1.5.0 round repeated the three
   call probes, and the source path is unchanged. So within this policy
   path there is no workaround for argument-level control: the operator
   believes it is in place, and what they actually have is every call
   blocked, or a vanished condition. Upstream status (as of 2026-12-30): the
   identity-only authorization context is itself a design choice (the policy
   applies to both tools/list and tools/call, and no arguments can exist at
   list time; the maintainer filed #2069 with an improvement proposal,
   pending decision). This study reported as #3092 that the field table in the
   schema docs does not say which fields are available at authorization time,
   and the maintainer answered that documentation is the only possible outcome.
   A community PR (#3127) that would have added a warning was closed without
   being merged on 2026-09-10, and the field table is unchanged. The
   [MCP authorization page](https://agentgateway.dev/docs/standalone/latest/documentation/configuration/security/authorization/mcp-authz/#tool-arguments-are-not-available-during-authorization)
   of the official docs says that these rules cannot use tool arguments and lists
   other ways to control calls by argument. First measured on v1.4.1 and
   reproduced unchanged on the v1.5.0 and v1.6.0 releases.
3. **Policies evaluate the original tool name, and renaming is not a
   bypass.** Across all three prefixMode settings, no renamed (prefixed) name such as
   `mcp-b-80_echo` slipped past a block. Two traps instead: writing the policy against the renamed
   name that clients actually see in `tools/list` produces the same total
   lockout as finding 2, and a name the policy allows reaches the server even
   if the tool does not exist there, failing as 200 + isError rather than the
   gateway's 400.
4. **Rule count does not affect latency at this scale.** With 0, 1, and 21
   rules, median p50 stayed within 6.2 to 8.1 ms and every run held the
   offered rate.
5. **traceparent crosses the gateway and lands in `_meta` too.** The
   downstream server receives a traceparent header with the client's trace-id
   preserved and the gateway's own span-id, and the same value injected into
   `params._meta.traceparent`, the spot the MCP spec reserves (5 out of 5
   probes). I did not find this behavior in the documentation. The
   tracing-enabled path was measured on v1.5.0 as well: with an OTel
   collector receiving 100% of spans, three traces through the MCP route and
   three through a plain HTTP route all showed the gateway's outgoing span
   nested under the incoming one. The span-parenting issue reported upstream
   as #2904 does not reproduce on either route, which matches the fix in
   #3059. Exporting spans cost under 0.2 ms at p50 at 100 rps, within
   measurement noise.
   A client that sends trace context only in `_meta`, with no header
   (goose 1.60.1), does not keep its trace once gateway tracing is enabled
   (v1.7.0, 2026-11-19; see "Trace context only in `_meta`, no header" under
   the numbers).

6. **The gateway costs 0.2 to 0.8 ms at p50 depending on how clients
   connect, and it does not lower the tail.** With a new connection per
   call, p50 rose by 0.2 to 0.3 ms and median p99 was equal (200 rps) or
   0.8 ms higher (100 rps). With connection reuse, the cost was 0.7 to 0.8 ms and
   p99 rose by 3 to 7 ms (tables below). Both paths held the offered rate
   with zero errors in every cell. The v1.4.1 round had shown a lower p99
   through the gateway in close mode, which I read as the gateway absorbing
   connection churn; that did not reproduce on this stack, so I no longer
   make that claim. A follow-up sweep of backend processing time (0, 10,
   50 and 200 ms of server-side delay) and a 30-minute sustained window at
   50 ms confirmed the shape: the p50 cost stays within +0.1 to 0.9 ms at
   every delay, close-mode p99 is unchanged (within 0.4 ms), and the
   reuse-mode p99 penalty shrinks from +5.6 ms at 0 ms to +0.2 ms at
   200 ms. Against a backend that does real work, the gateway's tail effect
   vanishes in either direction, and over 30 minutes (180,000 requests per
   cell, zero errors) the increments did not drift (tables below).
7. **Argument-level control works through mcpGuardrails (an external gRPC
   policy server).** A minimal server enforcing "get-sum only when a == 1"
   passed a=1, denied a=2, and passed unrelated tools; the gateway ships the
   tool arguments to the gRPC server verbatim. Unlike the authorization
   path, the denial comes back as HTTP 200 with a JSON-RPC error carrying
   the server's own reason string (v1.5.0; on v1.6.0 the same reason comes
   back as an `isError` tool result), and when the policy server is down the
   FailClosed default blocks every tools/call while FailOpen lets calls
   through, both as documented. The guardrail hop costs under 1 ms at p50
   per call, 0.1 to 0.7 ms across the measured loads and both connection
   modes (zero gateway errors in every cell; table below), and the `Full`
   phase setting routes both the request and the response body
   through the gRPC server.
8. **Argument-level control also works through extAuth and extProc.** The
   same rule ("get-sum only when a == 1") was enforced by an external
   authorization server (extAuth in HTTP mode) and by an Envoy ext_proc gRPC
   server. Both denied a=2 with 403 and passed a=1, unrelated tools and
   `tools/list`. The denial shape differs: extAuth returns the check
   server's own body verbatim, extProc prefixes `denied by ext_proc:`. So
   does the failure mode: with the check server down, extAuth returns 403
   under FailClosed and passes under FailOpen, while extProc returns 500
   under FailClosed. The hop costs +0.4 to 0.5 ms at p50, the same order as
   mcpGuardrails (table below). On v1.5.0, three argument-control paths work and
   only the authorization policy path does not. Since v1.6.0, a route-level
   authorization policy works as well ([v1.6.0 release](#v160-release-measured-2026-10-06)).
9. **On the A2A surface the gateway rewrites, observes and costs a hop, but
   enforces nothing.** Card rewriting is opt-in per Service; a card that
   carries both v0.3 and v1.0 endpoint fields (the official Python SDK's
   default) gets only the v1.0 field rewritten, so a v0.3 client is handed
   the backend's direct address; there is no A2A authorization policy;
   trace context and JSON-RPC error codes reach the access log. Details,
   tables and figures: [the A2A surface](a2a/README.md).

## What an operator writing policies should know

| Intent | Works? | Caveat |
|---|---|---|
| Tool-name allowlist | Yes | List filtering comes with it. Rejection is 400 + "Unknown tool" (-32602), not an authorization error |
| Argument-based control ("block delete, but only for prod") | Not via `mcpAuthorization`; yes via three check-server paths. Since v1.6.0 a route-level authorization policy (`traffic.authorization`) works too | In `mcpAuthorization` the policy is accepted while the backend locks up, and a `has(...)` guard drops the condition. The route-level policy needs no server, but it rejects with HTTP 403 and the official MCP Python SDK (2.2.0) does not pass the reason on to the caller; on v1.5.0 it is accepted and has no effect. mcpGuardrails, extAuth and extProc all mean building the server yourself and add under 1 ms at p50 per call. Their denial shapes and their behavior when the check server is down all differ (table below) |
| Policies under renaming (prefixMode) | Yes | Always write the original name. Using the prefixed name clients see locks everything out |
| Adding rules and worrying about latency | No need | No difference up to 21 rules |
| Hiding a large tool set behind an allowlist | Yes | The client gets a short list, but `tools/list` still costs what the server's full list costs; the gateway filters after fetching all of it |
| Distributed tracing | Yes | Propagated in both the header and `_meta`. With gateway tracing enabled, span parenting is correct as well, and exporting 100% of spans costs within noise |
| One trace from the agent through the gateway | Yes for clients that send a header. No for clients that send only `_meta` (goose) on v1.7.0 and v1.8.1 | With gateway tracing on, a new trace starts and splits from the client trace. PR #4959, which changes this, is under review (2026-12-15) |

![Three rejection shapes](figures/rejection-shapes-en.svg)

The error codes in the figure follow the JSON-RPC standard. -32602 (invalid
params) and -32603 (internal error) are standard codes; -32001 sits in the
band the standard leaves to implementations (-32000 to -32099), a value
agentgateway chose, so generic JSON-RPC knowledge alone does not decode it.
Shape 2 changed in the v1.6.0 release: the same reason string now comes back
as a tool result with `isError: true` instead of a JSON-RPC error
([v1.6.0 release](#v160-release-measured-2026-10-06)).

Most of the time these responses are read by an agent loop, not a person:
the LLM consumes the denial text as a tool result and decides its next
move. An agent that receives shape 1, which is indistinguishable from a
missing tool, may conclude the tool does not exist and route around it,
while shape 2's reason string gives it grounds to fix the arguments and
retry. A guardrail's denial reason therefore works as input the LLM reads,
in effect a prompt. Agent behavior itself was not measured in this study;
this paragraph is the interpretation I act on.

- The v1.5.0 release note's "guardrails for tool calls" is the LLM prompt
  guard (`spec.backend.ai.promptGuard` with `scope: [ToolInput, ToolOutput]`),
  which inspects tool_calls inside LLM traffic. It is not a rename of
  `mcpGuardrails`. Attached to an MCP backend it is accepted and has no
  effect on tools/call (a=2 still passes, checked 2026-09-09).

## Numbers

Environment: 3-node VirtualBox Kubernetes v1.37.0 (MacBook Pro M4 Pro),
agentgateway v1.5.0, backend at 1 replica, echo tool, 30-second runs,
measured 2026-09-02 to 09-03 behind a preflight gate with no other workload
on the host: the rule-count, close-mode A/B and guardrail cells in one
window spanning 2026-09-02 to 09-03, the reuse A/B in a
second window on 2026-09-03;
connection mode and cooldowns are stated per table (60 s between rule-count
repetitions, 180 s between A/B and guardrail cells).
Absolute numbers are
from a virtual environment; read them comparatively.

Latency by rule count (median of 5 runs each):

| Rules | 100 rps p50 | 200 rps p50 |
|---|---|---|
| 0 | 8.1 ms | 6.3 ms |
| 1 | 8.0 ms | 6.3 ms |
| 21 | 8.1 ms | 6.2 ms |

Gateway versus direct (median of 5 runs each). The gateway control plane and
proxy stayed installed while both arms ran, so resource conditions were
identical and the only difference between arms was the load generator's
target address. The two arms alternated within each repetition:

| Path | Offered rps | Achieved | p50 | p99 | Errors |
|---|---|---|---|---|---|
| direct | 100 | 100.0 | 7.7 ms | 13.7 ms | 0 |
| gateway | 100 | 100.0 | 8.0 ms | 14.5 ms | 0 |
| direct | 200 | 200.0 | 6.1 ms | 9.2 ms | 0 |
| gateway | 200 | 200.0 | 6.3 ms | 9.2 ms | 0 |

One gateway cell at 100 rps had a p99 of 139 ms with 11 requests shed; the
medians are unaffected and the cause was not investigated.

The same comparison with connection reuse instead of close mode (second
window, 2026-09-03). Increments quoted in the text are differences of the
medians in these tables (close +0.2 to 0.3 ms, reuse +0.7 to 0.8 ms); the
medians of the per-repetition pair differences are +0.3 ms for both close
rates and +0.7 and +0.8 ms for reuse.

| Path | Offered rps | Achieved | p50 | p99 | Errors |
|---|---|---|---|---|---|
| direct | 100 | 100.0 | 4.3 ms | 9.3 ms | 0 |
| gateway | 100 | 100.0 | 5.1 ms | 15.9 ms | 0 |
| direct | 200 | 200.0 | 3.5 ms | 10.5 ms | 0 |
| gateway | 200 | 200.0 | 4.2 ms | 13.6 ms | 0 |

In close mode the gateway's p99 was equal or slightly higher than direct;
in reuse mode it was 3 to 7 ms higher. The v1.4.1 round had measured a lower
p99 through the gateway in close mode (21.6 to 17.9 ms at 100 rps) and a
larger p50 cost under reuse (1.2 to 1.6 ms). Neither reproduced here, and
since the gateway version and the cluster (Kubernetes 1.36.2 to 1.37.0, new
nodes) changed together, I do not attribute the shift to either.

Guardrail overhead. The gateway and the guardrail pod stayed installed in
both arms and only the policy routing tools/call through the gRPC server
changed. To keep time drift out of the increment, each repetition measured
off and on back to back (odd repetitions off first, even repetitions on
first). Five pairs each:

| Connection | Offered rps | Achieved | off p50 | on p50 | off p99 | on p99 | Mean pair increment |
|---|---|---|---|---|---|---|---|
| new per call | 100 | 100.0 | 8.2 ms | 8.4 ms | 13.9 ms | 14.1 ms | +0.32 ms (sd 0.16) |
| new per call | 200 | 200.0 | 6.3 ms | 6.4 ms | 9.4 ms | 9.5 ms | +0.10 ms (sd 0.06) |
| new per call | 400 | 239 to 315 | 4.0 ms | 4.7 ms | 18.9 ms | 19.4 ms | +0.72 ms (sd 0.04) |
| reuse | 100 | 100.0 | 5.1 ms | 5.6 ms | 17.6 ms | 15.4 ms | +0.44 ms (sd 0.14) |
| reuse | 200 | 200.0 | 4.2 ms | 4.4 ms | 11.3 ms | 10.5 ms | +0.16 ms (sd 0.05) |

A caveat on the 400 rps row: the load generator saturated there, shedding
about 16% of requests and achieving 239 to 315 rps (the runs also overran
the 30-second window, up to 42 s, which is why the achieved rate falls below
the shed-adjusted rate), so that row measures a
higher-throughput saturated condition rather than a clean 400 rps. Its pair
increment is the largest of the five rows. Another open observation: p50
drops as the rate rises across several tables (for example 8.2 to 6.3 to
4.0 ms here); batching under higher concurrency is a plausible cause, and
this was not investigated.

Two readings. First, the latency cost of argument checking is **under 1 ms
per call, 0.1 to 0.7 ms across the measured loads and both connection
modes**. The v1.4.1 round had measured 0.4 to 0.7 ms and read the increment
as roughly constant; on this stack it varies more (0.1 ms at 200 rps,
0.7 ms in the saturated row), so I keep only the bound and drop the
constancy claim. Second, the attribution measured on v1.4.1 still describes
the mechanism: during 3,000 close-mode calls the number of new TCP
connections to the check server was one, the same as an idle baseline, and
the source routes checks over a shared client pool, so the cost is one
round trip over a maintained gRPC channel rather than per-call channel
setup.

One methods note from the v1.4.1 round. Before interleaving, sequential-arm runs (all off cells,
then all on cells) painted a different picture: about +1 ms in close mode
and nothing distinguishable from zero under reuse. That contrast did not
reproduce under interleaving. Time drift between arms had inflated one
increment and masked the other, and the interleaved numbers above are the
canonical ones. The lesson: comparisons whose difference sits below 1 ms
need paired interleaving, not sequential arms.

![What each addition costs in latency: before and after per controlled pair](figures/path-cost-en.svg)

Tool count and list filtering (2026-09-05). `tools/list` measured against
the server with 8, 100 and 500 tools (responses of 3.0 KB, 36 KB and
181 KB), on three arms: direct, through the gateway with no policy, and
through the gateway with an allowlist that leaves one tool. 20 rps with
8 in flight (at 100 rps the 500-tool list saturated the server's 0.5 CPU
and the generator), 5 alternated repetitions of 30 s. Medians of 5 runs;
the two increment columns are medians of per-repetition pair differences:

| Tools | Connection | direct p50 / p99 | gateway, no policy | gateway, allowlist (1 tool) | hop | filtering |
|---|---|---|---|---|---|---|
| 8 | new per call | 10.8 / 20.5 ms | 13.0 / 22.5 ms | 13.1 / 21.8 ms | +2.0 ms | +0.1 ms |
| 8 | reuse | 6.3 / 11.9 ms | 9.2 / 17.4 ms | 8.7 / 21.3 ms | +3.0 ms | -0.5 ms |
| 100 | new per call | 12.7 / 39.4 ms | 13.6 / 32.2 ms | 13.9 / 38.2 ms | +1.1 ms | +0.3 ms |
| 100 | reuse | 9.5 / 33.4 ms | 11.4 / 32.4 ms | 11.1 / 32.3 ms | +1.8 ms | -0.2 ms |
| 500 | new per call | 15.4 / 36.9 ms | 16.4 / 34.9 ms | 16.4 / 36.1 ms | +1.0 ms | +0.0 ms |
| 500 | reuse | 12.2 / 34.2 ms | 13.7 / 33.6 ms | 13.2 / 32.6 ms | +1.2 ms | -0.7 ms |

All 90 cells held 20 rps with zero errors. Three readings. Filtering costs
nothing at the gateway. It also saves nothing: the allowlisted list is
467 bytes at 500 tools, but its latency equals the unfiltered one because
the gateway receives the server's whole list first, so a slow `tools/list`
on a large server stays slow behind the gateway. And the gateway hop on
`tools/list` is 1 to 3 ms, larger than on `tools/call`, without growing
with the list size (the 8-tool rows are the largest; at 20 rps the
repetition spread is wide, so read the hop column as an order of
magnitude).

Backend processing time and sustained load (follow-up, 2026-09-03 to
09-04). The echo tool was given a server-side delay (`k8s/b-server-delay/`,
`B_DELAY_MS`), gateway installed throughout with no policy, 100 rps, direct
and gateway alternated within each of 5 repetitions, concurrency scaled
with the delay (8, 8, 16, 40). Medians of 5 runs and medians of the
per-repetition pair differences:

| Delay | Connection | direct p50 | gateway p50 | pair p50 diff | direct p99 | gateway p99 | pair p99 diff |
|---|---|---|---|---|---|---|---|
| 0 ms | new per call | 7.0 ms | 7.7 ms | +0.6 ms | 13.9 ms | 14.0 ms | +0.2 ms |
| 0 ms | reuse | 4.4 ms | 5.0 ms | +0.6 ms | 8.9 ms | 16.3 ms | +5.6 ms |
| 10 ms | new per call | 17.7 ms | 18.2 ms | +0.4 ms | 25.2 ms | 25.2 ms | +0.1 ms |
| 10 ms | reuse | 15.0 ms | 15.9 ms | +0.9 ms | 21.7 ms | 24.2 ms | +3.0 ms |
| 50 ms | new per call | 57.7 ms | 58.2 ms | +0.4 ms | 65.9 ms | 65.8 ms | -0.1 ms |
| 50 ms | reuse | 55.2 ms | 55.3 ms | +0.1 ms | 61.5 ms | 62.0 ms | +1.2 ms |
| 200 ms | new per call | 207.9 ms | 208.3 ms | +0.4 ms | 217.2 ms | 216.3 ms | -0.4 ms |
| 200 ms | reuse | 205.3 ms | 205.5 ms | +0.1 ms | 212.5 ms | 212.6 ms | +0.2 ms |

All 40 cells: zero errors, nothing shed; achieved rate 100.0 at 0 and 10 ms,
99.8 at 50 ms and 99.3 at 200 ms on both paths (initial ramp under long
delays). Then a 30-minute continuous window at 50 ms, order reversed
between the two repetitions, 180,000 requests per cell:

| Connection | Path | run 1 p50 / p99 | run 2 p50 / p99 |
|---|---|---|---|
| new per call | direct | 57.7 / 66.2 ms | 57.7 / 66.4 ms |
| new per call | gateway | 58.2 / 66.5 ms | 58.2 / 66.3 ms |
| reuse | direct | 55.1 / 60.7 ms | 55.2 / 61.3 ms |
| reuse | gateway | 55.3 / 61.5 ms | 55.3 / 61.6 ms |

Zero errors in all 8 cells, and the two repetitions agree within 0.1 ms, so
nothing drifted over 30 minutes. The reading: the hop's p50 cost does not
depend on backend time, the gateway never lowers p99, and its reuse-mode
p99 penalty is a fixed few milliseconds that becomes invisible once the
backend itself takes tens of milliseconds.

![What happens to the tail through the gateway, by backend processing time](figures/tail-effect-en.svg)

The same 30-minute window at 0 ms (where the reuse-mode penalty is largest)
and with the guardrail policy on gave the 30-second numbers again: 0 ms
direct 7.2 / 13.6 ms versus gateway 7.7 / 14.2 ms per call in close mode,
4.4 / 9.5 versus 5.0 / 16.3 ms under reuse (run 1 quoted; the two
repetitions agree within 0.1 ms at p50 and 0.7 ms at p99, zero errors);
guardrail on adds +0.5 ms at p50 over 30 minutes in both connection modes
with p99 no worse (1.0 to 1.1 ms lower, within noise).

Mixed backends (2026-09-04 to 09-05). A second backend with 200 ms of
server-side delay was placed behind the same gateway (its own Deployment,
Service and route), and the fast backend was measured at 100 rps while the
slow one received 100 rps at the same time, on both paths (direct and
through the gateway), close and reuse, 5 alternated repetitions of 30 s.
Fast-backend medians:

| Connection | Cell | p50 | p99 | Mixed minus alone (pair median) p50 / p99 |
|---|---|---|---|---|
| new per call | direct, alone | 7.2 ms | 14.0 ms | |
| new per call | direct, mixed | 5.3 ms | 8.5 ms | -1.9 / -5.5 ms |
| new per call | gateway, alone | 7.7 ms | 14.1 ms | |
| new per call | gateway, mixed | 5.9 ms | 9.4 ms | -1.8 / -4.7 ms |
| reuse | direct, alone | 4.2 ms | 9.7 ms | |
| reuse | direct, mixed | 3.3 ms | 7.8 ms | -0.9 / -1.9 ms |
| reuse | gateway, alone | 4.9 ms | 15.5 ms | |
| reuse | gateway, mixed | 3.7 ms | 8.2 ms | -1.2 / -6.5 ms |

All 40 cells held their rate with zero errors. Load on the slow backend did
not degrade the fast one through the gateway; the fast backend was in fact
0.9 to 1.9 ms faster at p50 (1.9 to 6.5 ms at p99) with the slow one busy, on
both paths alike, which reads
as the host warming up under concurrent load rather than anything the
gateway does. The gateway hop itself stayed at +0.6 ms (close) and +0.4 ms
(reuse) in the mixed cells. At this load there is no head-of-line effect.

The 30-minute version of the same mix behaved differently in one cell. With
connection reuse, the 30-minute mixed window matched the 30-second cells
(fast backend 4.1 / 9.1 ms, 180,000 requests, nothing shed). With a new
connection per call, both load generators shed requests over the 30
minutes (fast arm 21.8%, slow arm 15.3%), the slow arm's p99 reached 3.2 s,
and the gateway reported zero errors while the requests that completed
stayed fast (fast arm p95 7.9 ms). The 30-second mixed cells and the
30-minute single-backend close window (100 new connections per second)
showed none of this, so the variable is 200 new connections per second
sustained for 30 minutes. The control run settled where it comes from: the
same 30-minute mix on the direct path, with no gateway in either arm, shed
the same amounts (fast arm 21.8%, slow arm 15.2%, slow-arm p99 3.2 s), and
a repeat through the gateway matched it again (one HTTP 500 in 140,577
completed requests). The limit is the lab's sustained connection-setup rate, on the
host generator or the nodes, not the gateway; between the two paths the
fast arm differed by +0.7 ms at p50, the usual hop. So within this load
range the gateway did not give out under sustained mixed load; the lab
did first.

### The tracing-enabled path (2026-09-09)

An OTel Collector (0.160.0) in the same cluster received spans over OTLP gRPC
4317 at 100% sampling, configured through the `tracing` field of an
`AgentgatewayPolicy`. 100 rps, 30-second cells, tracing on and off alternating
five times, zero errors.

| Mode | Off p50 | On p50 | On - off | Off p99 | On p99 |
|---|---|---|---|---|---|
| New connection per call | 7.5 | 7.5 | +0.0 | 14.2 | 14.2 |
| Connection reuse | 4.7 | 4.5 | -0.2 | 13.0 | 12.5 |

Values are medians of five cells in ms; per-round differences range from
-0.4 to +0.1 ms and change sign. A remote collector may behave differently.

Span parenting was checked separately with three traces through the MCP route
and three through a plain HTTP route. In all six the outgoing span was nested
under the incoming one.

### Trace context only in `_meta`, no header (2026-11-19, goose 1.60.1, v1.7.0)

Since 1.55 (#12697), goose passes the traceparent and tracestate sent by its ACP client into `_meta` of MCP `tools/call`
and does not put them in HTTP headers, which is the place SEP-414 (Final) of the MCP spec defines. I checked whether such
a client keeps its trace through the gateway.

I ran goose 1.60.1 over ACP and sent a prompt carrying a random traceparent per run (with the cell name in tracestate) to
an MCP server (reflect) that returns the HTTP headers and `params._meta` it received. The cells are direct (C0), gateway
with tracing off (G0), tracing on (G1), and tracing on with goose's own OTLP export (G2), 5 runs each. Host M4, cluster
aaif-benchmark (Kubernetes 1.37.0), agentgateway v1.7.0, model gemini-3.8-flash (Vertex AI), OTel Collector 0.160.0. All
20 runs gave the same verdict.

| Cell | `_meta.traceparent` the server received | Header traceparent the server received | `_meta.tracestate` the server received | Spans in the collector |
|---|---|---|---|---|
| C0 direct | Client trace, parent is the client | None | Client value | n/a |
| G0 tracing off | Client trace, parent is the client | None | Client value | n/a |
| G1 tracing on | New trace started by the gateway | Same new trace | Client value unchanged | 4 gateway spans, incoming span is the root |
| G2 tracing and goose OTLP | New trace started by the gateway | Same new trace | Client value unchanged | 6 goose spans in the client trace, 4 gateway spans in the new trace |

- With tracing off, the gateway leaves `_meta` alone and the server receives the client's trace as sent.
- With tracing on, the gateway reads the incoming traceparent only from HTTP headers. With no header, it starts a new
  trace and writes that value into the outgoing header and `_meta.traceparent`. So when you observe the agent and the
  gateway together, the trace splits in two at the gateway. `_meta.tracestate` kept the value the client sent and no tracestate
  header reached the server, so `_meta` carried the gateway's new traceparent next to the client's tracestate.
- In the v1.7.0 code, `TraceParent::from_request` in `telemetry/trc.rs` reads only headers, and `stamp_trace_context` in
  `mcp/upstream/mod.rs` writes the outgoing `_meta`, so SEP-414 is implemented only on the outgoing side. Preferring the
  header is a standard choice for an HTTP proxy, and the gateway span starts before the MCP body is parsed.
- PR #4959, opened on 2026-12-15 and awaiting review, uses an incoming `_meta.traceparent` as the parent of the MCP
  request span and attaches the header trace as a link. Its description says main still reads only headers on the
  incoming side, so v1.8.1 (2026-12-01) behaves the same. I will update this section once it is merged and released.
- To reproduce: `goose-trace/` (`run_goose_trace.sh`, `acp_client.py`, `analyze.py`, `k8s/goose-trace.yaml`).

### The three argument-control paths (2026-09-09, v1.5.0)

The same rule ("get-sum only when a == 1") enforced three ways. Cost is 100 rps,
30-second cells, policy on and off alternating five times per path, zero errors.

| Path | Denial shape | Check server down | New connection | Reuse |
|---|---|---|---|---|
| mcpGuardrails | 200 + JSON-RPC error with reason (from v1.6.0, a tool result with `isError`) | FailClosed blocks all calls | +0.1 to 0.7 | +0.1 to 0.7 |
| extAuth (HTTP) | 403 + check server's body verbatim | 403 under FailClosed, passes under FailOpen | +0.5 | +0.4 |
| extProc (gRPC) | 403 + `denied by ext_proc:` | 500 under FailClosed | +0.4 | +0.5 |

Units are ms, as the difference in median p50 between cells with the policy on
and off. Because extAuth returns the check server's body to the client, keep
internal details out of the reason string.

## v1.4.1 round versus v1.5.0 round

The study was first measured on agentgateway v1.4.1 (Kubernetes v1.36.2,
2026-08-18) and re-measured on v1.5.0 (Kubernetes v1.37.0, a fresh cluster,
2026-09-02 to 09-04). Every deterministic probe gave the same result:

| Probe | v1.4.1 | v1.5.0 |
|---|---|---|
| Allowlist: blocked call, list filtering | 400 "Unknown tool", list shows only `echo` | same |
| Argument-conditioned policy (#3092) | Accepted, then a=1, a=2 and `echo` all blocked | same |
| prefixMode x policy name (3 modes, plus actual `mcp-b-80_` prefix) | original name evaluated, renamed-name policy locks out, no bypass | same |
| traceparent | trace-id kept, gateway span-id, also in `_meta` (5/5) | same |
| Guardrail: a=1 pass, a=2 deny, FailClosed, FailOpen | as documented, deny as 200 + -32001 reason | same |
| A2A card, bypass, trace, error log ([the A2A surface](a2a/README.md)) | mixed-format card leaks, no A2A authz | same |

The latency numbers moved, but the gateway version and the cluster changed
together, so the differences below are not attributed to either. The v1.5.0
column is the canonical one; the v1.4.1 column is kept for the record.

| Quantity (p50 unless noted) | v1.4.1 round | v1.5.0 round |
|---|---|---|
| Gateway hop, new connection per call | +0.5 to 0.8 ms | +0.2 to 0.3 ms |
| Gateway hop, connection reuse | +1.2 to 1.6 ms | +0.7 to 0.8 ms |
| Gateway p99 versus direct, new connection per call | lower through the gateway (21.6 to 17.9 ms at 100 rps) | equal or 0.8 ms higher |
| Gateway p99 versus direct, connection reuse | higher (9.7 to 17.4 ms at 100 rps) | higher (9.3 to 15.9 ms at 100 rps) |
| Guardrail increment | +0.4 to 0.7 ms, read as roughly constant | +0.1 to 0.7 ms, largest in the saturated 400 rps row |
| Rule count 0 to 21 | no effect (5.8 to 7.2 ms) | no effect (6.2 to 8.1 ms) |
| Backend delay sweep, 30-minute window | not measured | measured (tables above) |

Two readings changed as a result. The v1.4.1 round's "the gateway absorbs
connection churn and lowers the tail" is withdrawn, and "the guardrail
increment is constant and does not fit queueing" is reduced to "under 1 ms
per call". The v1.4.1 round is preserved on the `agentgateway-study/v1.4.1`
branch.

### After v1.5.0: PR #3301 (measured 2026-09-07 on a dev build)

Upstream merged PR #3301 ("Parse MCP context for CEL early") on 2026-09-03,
after v1.5.0, and releases carry it since v1.6.0 (2026-10-02). It parses the MCP request body
before route-level (`traffic`) policies run, so `mcp.tool.name` and
`mcp.tool.arguments` become available to a route `authorization` policy. I
checked it on this cluster with the proxy image swapped to the dev build
`v0.0.0-alpha.748b38b2` (9 commits past the merge, controller kept at
v1.5.0) and restored v1.5.0 afterwards:

| Policy form | v1.5.0 | dev build with #3301 |
|---|---|---|
| Route `traffic.authorization`, Deny `mcp.tool.name == "get-sum" && mcp.tool.arguments.a != 1` | Accepted, no effect (a=2 passes) | a=2 403 "authorization failed", a=1 200, `echo` 200, list 8 tools |
| Route `traffic.authorization`, Allow `!has(mcp.tool) \|\| mcp.tool.name != "get-sum" \|\| mcp.tool.arguments.a == 1` | Accepted, no effect | same as the row above |
| Backend `mcpAuthorization` `mcp.tool.name == "get-sum" && mcp.tool.arguments.a == 1` (#3092) | deny-all, empty list | deny-all, empty list (unchanged) |

So once a release carries #3301, argument-level control has a second home
besides the guardrail server (finding 7), with a different rejection shape:
the route policy answers a plain HTTP 403 body, not a JSON-RPC error. The gap
reported in #3092 is unchanged: the `mcpAuthorization` context stays
identity-only by design (when I measured, `architecture/cel.md` on main said
payload fields are absent during RBAC evaluation), the argument-conditioned rule
is still accepted, and the admission warning PR #3127 was closed without being
merged on 2026-09-10. On v1.5.0
the route form is accepted and does nothing, which is the same kind of silent
no-op. Script `harness/rv_3301.sh`, record `runs/pr3301-0907/`.

### On a real Kubernetes MCP server and a real client (measured 2026-09-28 and 29)

The cells above use a toy rule (`get-sum`, `a == 1`) and were probed with curl. I repeated
the argument cells with a real Kubernetes MCP server and an official MCP client.

**Setup.** Backend: containers/kubernetes-mcp-server v0.0.63 (the version measured in
mcp-server-benchmark), 19 tools. Its ServiceAccount can only get, list and delete pods in two
test namespaces, `dev` and `prod`, so it cannot touch the gateways or the other backends. The
rule is "`pods_list_in_namespace` is allowed; `pods_delete` only when `namespace == "dev"`".
Each round creates a fresh dummy pod in each namespace and checks with kubectl whether it was
actually deleted. Every cell ran 5 rounds and gave the same verdict in all of them.

| Policy path | Rule form | Accepted | List (of 19) | Delete in dev | Delete in prod | Tool not in the rule |
|---|---|---|---|---|---|---|
| `mcpAuthorization` | argument rule as written | yes | 1 (`pods_delete` gone) | 400 `Unknown tool` | 400 `Unknown tool` | 400 `Unknown tool` |
| `mcpAuthorization` | with `!has(mcp.tool.arguments) \|\|` guard | yes | 2 | deleted | **deleted** | 400 `Unknown tool` |
| route `traffic.authorization`, v1.5.0 | Deny or Allow form | yes | 19 | deleted | **deleted** (no effect) | passes |
| route `traffic.authorization`, v1.6.0-alpha.2 | Deny or Allow form | yes | 19 | deleted | 403 `authorization failed` | passes |

The guard form is the one to note. It is accepted, it makes the rule look like it works for
dev, and it lets a prod pod be deleted. `mcpAuthorization` behaved the same way on the
v1.6.0-alpha.2 prerelease tag.

**What a real client does with the denial.** I sent the denied call with the official MCP
Python SDK (`mcp` 2.2.0) and recorded every HTTP request it made. In all three denial shapes it
raised on the first response, did not retry, did not attempt re-authentication (no OAuth or
well-known requests, no `WWW-Authenticate` in the responses), and the session stayed usable.

| Denial | What the gateway returned | What the SDK raised |
|---|---|---|
| `mcpAuthorization` | 400, JSON-RPC `Unknown tool: pods_delete` | `MCPError: Unknown tool: pods_delete` |
| route authorization (v1.6.0-alpha.2) | 403, plain text `authorization failed` | `MCPError: Server returned an error response` |

The plain-text reason of the 403 does not reach the caller: the SDK drops a non-JSON-RPC 4xx
body and substitutes a generic message. So neither shape tells an agent "you are not allowed":
one says the tool does not exist, the other looks like a server error.

**PR #3301 on a tag build.** The dev-build cells of the previous section were re-measured on
the v1.6.0-alpha.2 prerelease tag (CRD and control-plane charts both at alpha.2; the dev-build
run had swapped only the proxy image). Results matched: with either route form, `a=2` got 403,
`a=1` and `echo` got 200, and the list kept 8 tools, in 5 of 5 rounds.

Scripts `harness/cfp_0928.sh`, `harness/kmcp_probe.py` and `harness/sdk_reject_probe.py`;
manifests `k8s/kmcp/`. Per-run records are kept privately; the tables above carry every
verdict. The cluster was restored to v1.5.0 from a VM snapshot afterwards.

### v1.6.0 release (measured 2026-10-06)

agentgateway v1.6.0 was released on 2026-10-02. The cells of the two sections above and the
deterministic probes of the v1.5.0 round were re-measured on the same cluster with the release
tag charts (CRD and control plane both at v1.6.0). The runners of the earlier rounds were reused
with only the install version changed.

**The 9/28 cells are unchanged.** The real Kubernetes MCP server cells (both `mcpAuthorization`
forms, route authorization Deny and Allow) and the #3301 cells gave the same verdicts as alpha.2
in 5 of 5 rounds, and the official SDK's reaction to 403 in 3 of 3. The `!has(mcp.tool.arguments)` guard
form still deleted the prod pod on the release.

**One deterministic probe changed behavior, and one changed only its error text.** The whitelist, argument-condition policy (#3092),
prefixMode, traceparent, guardrail FailClosed and FailOpen, and extAuth and extProc enforcement
match v1.4.1 and v1.5.0. What changed is the response a client receives when the guardrail
server denies (rule "get-sum only when a == 1", call with a=2):

```text
v1.5.0  HTTP 200  {"jsonrpc":"2.0","id":1,"error":{"code":-32001,
                   "message":"get-sum is allowed only with a == 1"}}
v1.6.0  HTTP 200  {"jsonrpc":"2.0","id":1,"result":{"resultType":"complete",
                   "content":[{"type":"text","text":"get-sum is allowed only with a == 1"}],
                   "isError":true}}
```

The HTTP code and the reason string are the same; the reason moved from a JSON-RPC error into a
tool result. In the MCP spec an `isError` result reports a tool execution error. This holds for a
`tools/call` denial sent with protocol header 2026-07-28. The shape a client on another protocol
version receives, and how clients and agents handle this response, were not measured on v1.6.0. The change comes from #3526 in the release notes ("iterate on mcp errors from gateway on
tool call response"): it turns a guardrail denial of a tool call into an `isError` result and
replaces the existing test's `-32001` check with an `isError` check (confirmed in the diff). With the
extProc check server down, the 500 response changed only its error text (from `no more response
messages` to `failed to send request`).

Policy rule count (0, 1, 21) still made no latency difference. Host use was not controlled
during this round, so its latency numbers are not compared with earlier rounds. The A2A surface,
the LLM token and cost accounting changes, and RBAC on `mcp.methodName` were not measured in
this round. Scripts `harness/cfp_1006.sh` and `harness/chain_q10.sh`; the cluster was restored
to v1.5.0 from a VM snapshot afterwards.

## What was measured

![Measurement setup: what sits where](figures/setup-en.svg)

- **Policy enforcement (P0 to P4)**: no-policy baseline, allowlist
  enforcement and list filtering, three probes against the argument-condition
  policy (condition true, condition false, unrelated tool), the full matrix
  of three prefixMode settings x two policy name forms x four call names, and
  rule count x offered rate x 5 repetitions. Follow-up probes covered
  `tools/list` under the argument rule and two `has(...)` guard variants.
- **Observability (T1/T2)**: a tap proxy behind the gateway recorded the
  exact traceparent header and `params._meta` the downstream server receives
  (5 probes).
- **Gateway versus direct (A/B)**: 20 cells against the same backend with
  only the target address changed, then the same 20 cells with connection
  reuse instead of close mode.
- **Alternative path for argument control (axis 3)**: a minimal ExtMcp gRPC
  policy server (`k8s/guardrail/`) verified argument-level enforcement, the
  denial shape, FailClosed and FailOpen behavior, the request-and-response
  routing of the `Full` phase setting, and the latency overhead of the
  guardrail hop.
- **Replay**: the full policy-and-observability harness was re-run once end
  to end; findings 1 through 5 reproduced with no contradictions.
- **Re-measurement (2026-09-02)**: the whole matrix was re-run on
  agentgateway v1.5.0 and Kubernetes v1.37.0 on a fresh cluster, in
  measurement windows behind a preflight gate. The deterministic probes behind
  findings 1, 2, 3, 5 and 7 (including the actual-prefix follow-up,
  FailClosed and FailOpen) reproduced identically, and every latency table
  above comes from this round.
- **Backend delay sweep and sustained window (2026-09-03 to 09-04)**: the
  gateway-versus-direct comparison repeated at four server-side delays
  (40 cells) and in 30-minute continuous runs (8 cells), all behind the
  same gate.
- **Tool count and list filtering (2026-09-05)**: `tools/list` at 8, 100
  and 500 tools on three arms (direct, gateway, gateway with allowlist),
  90 cells at 20 rps.
- **Mixed backends and more sustained windows (2026-09-04 to 09-05)**: a
  200 ms backend beside the 0 ms one behind the same gateway, fast backend
  measured with and without load on the slow one (40 cells plus four
  30-minute cells), then 30-minute windows at 0 ms (8 cells) and with the
  guardrail on and off (4 cells), and a two-cell control repeat of the
  30-minute close mix on the direct path and through the gateway
  (2026-09-05).
- **The tracing-enabled path (2026-09-09)**: span parenting checked on two
  routes (six traces) with an in-cluster OTel collector at 100% sampling, then
  cost measured with tracing on and off alternating five times (20 cells).
- **extAuth and extProc (2026-09-09)**: the same argument rule enforced by two
  check servers I wrote, recording the denial shape and the behavior with the
  check server down, then cost measured on and off alternating (40 cells).
- Two integrity notes from the v1.4.1 round. A mid-run process kill during the rule-count cells
  was resumed for the remaining 6 cells with the gateway and policy
  configuration kept identical. And the first verdict on trace propagation
  was a false negative caused by a probe-tool defect; after fixing the
  probe, the valid re-measurement reversed the verdict to "propagated".
  Both are recorded internally together with the raw data. The v1.5.0
  round's one incident was a preflight failure at the window's start (a
  presentation app was open on the host); the gate retried ten minutes
  later and passed, and no cell was affected.

## Limits

- Only the MCP surface was measured. The same gateway also fronts A2A, LLM
  inference, REST, and gRPC; none of those paths were tested.
- One backend implementation (a trivial echo server, run in a 0 ms and a
  200 ms variant), and tool sets up to 500 dummy tools for the `tools/list`
  measurement, at 20 rps only (the 500-tool list saturates this cluster's
  server, which runs with a 0.5 CPU limit, and the load generator at
  100 rps).
- All three argument-control paths (mcpGuardrails, extAuth, extProc) were
  measured with minimal check servers I wrote. A real policy engine would
  cost differently.
- Within the MCP surface, authentication (MCP Auth) is also out of scope.
- Absolute latency numbers are VirtualBox values.
- Tracing was measured with the collector in the same cluster and 100%
  sampling only. A remote collector, lower sampling rates and higher loads
  were not tested.
- Backends of mixed speed were measured at one load (100 rps each). The
  30-minute close-mode mixed window shed requests on both arms on both
  paths, so it measures the lab's sustained connection-setup limit (about
  200 new connections per second), not the gateway's.

## Reproduction

Run `harness/run_axes.sh` (policy and observability),
`harness/t1p3_addendum.sh` (follow-up), `harness/run_ab.sh` (gateway versus
direct), and `harness/gr_matrix.sh` (guardrail overhead, interleaved) in
that order. The `harness/rv_*.sh` files are the copies used for the v1.5.0
round (cluster context switched, gateway left installed between chained
stages, `rv_p3sup.sh` and `rv_g3.sh` for the follow-up probes, `rv_tail.sh`
with `k8s/b-server-delay/` for the delay sweep and sustained window), the
`harness/chain_rv*.sh` files are the run orchestrators with the
preflight gate, and `harness/rv_read.py` prints the tables. The guardrail
policy server lives in `k8s/guardrail/`. Raw run outputs (`runs/`) are not
included in this repository; the tables above document every published
number, and `harness/chart.py` regenerates the figures from raw runs if you
produce your own. Prerequisites for the v1.5.0 round are the cluster in
`test-cluster/` (Kubernetes v1.37.0, VirtualBox) with the new-spec server
deployed by `harness/deploy_backends.sh`; the gateway is installed and
removed by `harness/install_agw.sh` and `harness/uninstall_agw.sh`. The
v1.4.1 round used the [mcp-migration](../mcp-migration) cluster and its
scripts under `studies/stateless-scaleout/k8s/agentgateway/`.

## Related

- Vendor performance benchmark: the agentgateway blog's agentgateway versus
  LiteLLM comparison (2026-08-13) covers proxy throughput and resources, a
  different axis from this study. This study is not a competitive benchmark;
  it measures whether policy and observability behave as documented.
- Upstream issues: #758 (rejection-shape discussion), #2713 (name mismatch in
  the authorization context), #2904 (span-parenting defect in the
  tracing-enabled path, fix merged). Finding 2 was reported by this study as
  [#3092](https://github.com/agentgateway/agentgateway/issues/3092).
  PR #3301 (merged 2026-09-03, in releases since v1.6.0) makes `mcp.*`
  available to route-level policies; see "After v1.5.0" above.
