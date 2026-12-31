# Do memory and latency change when an MCP gateway runs for days?

**[한국어로 읽기: README_ko.md](README_ko.md)**

> **This README is the reference for the numbers, the conditions, and how to reproduce them.** The explanation is in the [blog post](https://kuberneteslab.dev/en/blog/mcp-gateway-soak/).

An MCP (Model Context Protocol) gateway runs continuously between agents and MCP servers. A short load test cannot show whether its memory grows or its latency rises after a few days.
I put two projects of the Agentic AI Foundation (AAIF), [agentgateway](https://github.com/agentgateway/agentgateway) and [Agent Router](https://github.com/theagentrouter/agent-router), in front of the same MCP server and sent both the same load for three days (a soak test).
MCP names its specification versions by date, and the load came from a client that speaks 2025-06-18, which uses sessions. An MCP server that handles tool calls behind a gateway is also called a backend below.
Five shorter measurements then covered the latency each gateway adds, why the backend's memory grew, and whether sessions recover after the backend restarts.

## Summary

- **Memory and latency of both gateways barely changed over three days.**
  Over the whole period, memory grew by less than 0.2 MiB per day. The p50 latency changed by at most 0.11 ms and the p99 by at most 0.7 ms. Each gateway received about 1.6 million requests in about 24 hours of load and never restarted. The agentgateway values are for Stateless mode, which is not its default and opens a new backend session for every tool call.
- **With default settings, agentgateway adds about 1 ms and Agent Router about 18 to 20 ms (p50).**
  These are for 20 tool calls per second to the same MCP server. I compared the agentgateway default with direct calls once and Agent Router twice. The Agent Router value depends heavily on how many times it repeats a calculation to make the key that encrypts session IDs (result 2).
- **The component that restarted during the three days was the MCP server behind the gateways.**
  With 3 paths (direct, agentgateway, Agent Router) taking turns of 10 minutes, its memory kept growing and reached the 512 MiB limit about every 5.5 hours. The cause is a known defect in version 2.0.0 of the Python MCP SDK, which keeps closed sessions. agentgateway's Stateless mode opens and closes a new backend session for every tool call, so more sessions were left behind and memory grew faster.
- **agentgateway's Stateless mode is a separate setting from the stateless protocol of the 2026-07-28 specification, which removed sessions.**
  Stateful mode maps the client's session to a backend session, and Stateless mode opens a new backend session for each call. When a 2025-06-18 client calls a tool once in Stateless mode, the backend receives 4 requests. In Stateful mode, the default, it receives 1 request per call from both 2025-06-18 and 2026-07-28 clients.
- **Whether sessions opened before an MCP server restart recovered depended on the gateway and its settings.**
  I used a client that opens a new session when it receives HTTP 404, as the specification requires. The agentgateway v1.8.1 default returned 500 instead of 404 after the pod was replaced, and Agent Router v1.3.0 did so both after the pod was replaced and after an out-of-memory restart. Sessions that got 500 did not recover in the roughly 50 seconds I watched. Sessions opened after the MCP server was ready again worked. agentgateway v1.9.0 (2026-12-30) changed this, and when I measured again, all 8 pod replacements recovered (result 6).

![Gateway and backend memory during three days of load](figures/memory.svg)

![Tool call latency by path](figures/latency.svg)

## What I measured

| Measurement | Time (KST) | What it did |
|---|---|---|
| Three-day load | 2026-12-05 17:09 to 12-08 19:07 | Sent load to 3 paths in turn, 10 minutes each, and recorded memory, latency, errors, and restarts |
| Latency comparison 1 | 12-22 11:07 to 12:37 | Sent 3 paths (direct, agentgateway Stateless, Agent Router) to the same MCP server, 10 minutes each, 3 times |
| Latency comparison 2 | 12-22 22:08 to 12-23 00:25 | 4 paths, adding the agentgateway default (Stateful), 10 minutes each, 3 times. The last 15 minutes opened and closed 9,000 sessions on the Stateful path |
| Recovery after a restart | 12-23 09:24 to 09:43, 12-31 08:50 to 09:09 | Restarted the MCP server 16 times while 4 paths were under load at the same time, and recorded whether sessions recovered. On 12-31 I upgraded only agentgateway, to v1.9.0, and measured again in the same way |
| Backend request count | 12-22 | Ran only the agentgateway binary and an MCP server, without Kubernetes, and counted the requests the backend receives for each tool call |
| SDK session test | 12-22 | Opened and closed 5,000 sessions on an MCP server without a gateway, and checked the remaining sessions and memory |

- **Load**: 4 sessions stayed open and sent 20 `tools/call` requests per second (one addition tool) at a fixed interval. Requests that could not be sent because earlier responses were late were dropped and only counted (unsent requests below).
  Separately, a new session was opened every 2 seconds, called the tool once, and was closed with DELETE. The client speaks 2025-06-18.
- **Slot**: one slot is 10 minutes of load on one path. The 3 paths took turns during the three days, so each gateway was under load for about 24 hours.
- **Cluster**: 3 VirtualBox VMs (2 vCPU and 4 GB each) on one MacBook Pro M4 Pro 48 GB, Kubernetes 1.37.0.
- **Gateways**: agentgateway v1.8.1, Agent Router v1.3.0 (Envoy Gateway v1.10.0), Gateway API v1.6.1. For the second recovery measurement on 12-31, I upgraded only agentgateway, to v1.9.0. Agent Router uses its defaults, including the number of iterations for session ID encryption (result 2).
  The Agent Router route has 2 backends. Tool calls went only to the MCP server of this study, and only that server was restarted.
- **agentgateway mode**: the three-day load and latency comparison 1 used `sessionRouting: Stateless`, which is not the default. I reused a route that I had made for a 2026-07-28 server in an earlier study,
  [mcp-migration](../mcp-migration/README.md). It did not fit this load, whose client speaks 2025-06-18, so I measured the default, Stateful, in latency comparison 2.
- **MCP server**: built with version 2.0.0 of the Python MCP SDK `mcp`
  ([server.py](../mcp-migration/studies/stateless-scaleout/b-server/server.py)), memory limit 512 MiB.
- **Host operating system**: macOS 26.0.1 for the three-day load, macOS 27.3 for the measurements on 12-22, 12-23, and 12-31.

## Results

### 1. Memory and latency over three days

Daily median of container memory (workingSet) in MiB. 12-05 covers 7 hours and 12-08 covers 19 hours.

| Container | 12-05 | 12-06 | 12-07 | 12-08 | Trend (MiB/day) |
|---|---|---|---|---|---|
| agentgateway | 57.3 | 57.7 | 57.6 | 57.6 | +0.08 |
| Agent Router Envoy | 78.3 | 78.7 | 78.8 | 78.8 | +0.18 |
| Agent Router extproc | 49.8 | 50.2 | 50.8 | 50.5 | +0.15 |

Daily median of tool call latency in ms. I left out the slots that had problems because the backend was close to its memory limit or restarted (called affected slots below; the criteria are in result 5).

| Path | Value | 12-05 | 12-06 | 12-07 | 12-08 |
|---|---|---|---|---|---|
| agentgateway (Stateless) | p50 | 7.51 | 7.53 | 7.59 | 7.62 |
| agentgateway (Stateless) | p99 | 18.20 | 18.28 | 18.11 | 18.47 |
| Agent Router | p50 | 21.42 | 21.45 | 21.50 | 21.51 |
| Agent Router | p99 | 27.61 | 27.64 | 27.83 | 28.28 |

- The trend is the slope of a straight line fitted to all samples of the three days, so it differs from the gap between two daily medians.
- extproc is the Agent Router container that handles MCP requests next to Envoy. It grows to about 60 MiB under load and returns to 50 MiB when idle.
  Its daily p95 stayed between 59.5 and 59.8 MiB for the three days.
- Keeping the affected slots in changes the daily medians very little: at most 0.04 ms for p50 and 0.15 ms for p99 (the 5 Agent Router slots without a recorded result have no values, so they are in neither calculation).
- Median CPU use while receiving 20 requests per second was 47m for agentgateway, and 12m for Envoy plus 411m for extproc in Agent Router (1,000m is one core).
- I did not run a multi-day load on Stateful mode, the default. When 9,000 sessions were opened and closed in 15 minutes, agentgateway memory went from 57 MiB to 58 MiB.

### 2. Latency added by the gateways

All paths went to the same MCP server. Each value is the median of 3 runs of 10 minutes, and every run finished 12,000 requests without an error. The differences are relative to the direct path in the same comparison.

| Path | Comparison 1 p50 | Comparison 1 p99 | Comparison 1 p50 difference | Comparison 2 p50 | Comparison 2 p99 | Comparison 2 p50 difference |
|---|---|---|---|---|---|---|
| Direct | 1.85ms | 3.36ms | | 3.46ms | 12.55ms | |
| agentgateway (Stateful, default) | | | | 4.43ms | 14.69ms | +1.0ms |
| agentgateway (Stateless) | 3.73ms | 5.58ms | +1.9ms | 6.05ms | 15.24ms | +2.6ms |
| Agent Router (default) | 21.58ms | 24.64ms | +19.7ms | 21.13ms | 25.07ms | +17.7ms |

- Within each comparison, the p50 difference from the direct path agreed to within 0.1 ms across the 3 runs. Between the two comparisons, even the p50 of the direct path differed by 1.6 ms. The MCP server pod ran on the same node as
  the gateways in comparison 1 and on another node in comparison 2. I did not check whether that is the cause. Because the values moved between the comparisons, the summary gives the latency added by Agent Router as a range.
- Agent Router decrypts the session ID on every request, and it makes the key with PBKDF2 (Password-Based Key Derivation Function 2), which repeats the calculation 100,000 times. In [agent-router-study](../agent-router-study/README.md) (v1.1.0),
  lowering only this number (`controller.mcp.sessionEncryption.iterations`) to 1,000 reduced the p50 from 21.0 ms to 1.55 ms. In this study (v1.3.0) I measured only the default.
  The repetition slows down an attacker who tries likely values of an easily guessed seed (the string the key is made from), so check that the seed has been replaced with a secure random value before you lower the number of iterations.

### 3. Stateless mode and the 2026-07-28 stateless protocol

I ran the agentgateway binary (v1.8.1 and v1.9.0-alpha.1) and an MCP server on one machine and counted the requests the backend received. The counts were the same for both gateway versions and for two MCP SDK versions (2.0.0 and 2.2.0).

| Client specification | agentgateway mode | Backend | Tool calls | Requests received by the backend | Per call |
|---|---|---|---|---|---|
| 2025-06-18 | Stateful (default) | issues session IDs | 1,000 | 1,000 | 1 |
| 2025-06-18 | Stateless | issues session IDs | 1,000 | 4,000 | 4 |
| 2025-06-18 | Stateless | no session IDs | 1,000 | 3,000 | 3 |
| 2026-07-28 | Stateful (default) | issues session IDs | 300 | 300 | 1 |
| 2026-07-28 | Stateless | issues session IDs | 300 | 300 | 1 |

- The 4 requests are `initialize`, `notifications/initialized`, `tools/call`, and `DELETE`. Servers of the earlier specification need a session, and Stateless mode does not keep the client's session, so it opens and closes a backend session for each call.
  This is how the [source code](https://github.com/agentgateway/agentgateway/blob/v1.8.1/crates/agentgateway/src/mcp/streamablehttp.rs) is designed to work.
- 2026-07-28 clients are handled without a session in either mode, and a backend that issues session IDs does not issue one to them. There is no need to switch to Stateless mode to use 2026-07-28.

### 4. Why the backend's memory grew

`mcp` 2.0.0 does not remove a session from its registry after the session is closed with DELETE
([GHSA-84m7-p3x7-pcfv](https://github.com/modelcontextprotocol/python-sdk/security/advisories/GHSA-84m7-p3x7-pcfv), CVE-2026-59951).
It affects Streamable HTTP servers that run with the SDK's default setting, which keeps sessions. Versions 1.8.0 to 1.29.1 and 2.0.0 to 2.1.1 are affected, and 1.30.0 and 2.2.0 contain the fix. To check that closed sessions really stay, I opened and closed 5,000 sessions on the MCP server without a gateway. Memory is the resident set size (RSS) of the server process.

| SDK | Sessions left after all were closed | Server memory (RSS, 500 sessions -> 5,000 sessions) |
|---|---|---|
| `mcp` 2.0.0 | 5,000 | 79.3 -> 96.2MiB |
| `mcp` 2.2.0 | 0 | 74.2 -> 74.5MiB |

Memory grows with the number of sessions left behind, so it grew faster in Stateless mode, which opens one per call. This is how much the MCP server's memory grew in 10 minutes during latency comparison 2.

| Path | Memory growth in 10 minutes |
|---|---|
| Direct, Agent Router | 0 to 2MiB |
| agentgateway (Stateful, default) | 1MiB |
| agentgateway (Stateless) | 42 to 45MiB |

### 5. When the backend reached its memory limit

The MCP server restarted 13 times in three days. I did not record the termination reason. I inferred it from the memory just before each restart, which was 511 to 512 MiB, the same as the limit.
After passing 480 MiB it took 42 to 82 minutes to restart, and in some slots during that time responses became slow or returned 500.
I counted a slot as affected if it had errors, if a new session opened every 2 seconds failed, if at least 1% of the requests were unsent, or if no result was recorded.

| Path | Slots | Affected slots | What happened in them |
|---|---|---|---|
| agentgateway (Stateless) | 147 | 23 | 2,308 responses with 500, and unsent requests. In some slots the p50 rose to about 10 seconds. 1 of the 23 is the network loss at 12-08 19:07 |
| Agent Router | 147 | 20 | The p50 rose to as much as 22 seconds and the number of unsent requests rose. 5 of the 20 did not finish within the 13-minute time limit and have no result |

The next table shows restarts that happened while a slot was sending load through a gateway. Of the 13 restarts, 5 fell in direct slots and 1 in an Agent Router slot without a result, so they are not in the table.

| Path | Restarts inside a slot | After the restart |
|---|---|---|
| agentgateway (Stateless) | 5 | Returned 200 again. It opens a new session for each call, so sessions left from before the restart do not matter |
| Agent Router | 2 (slots with a result) | Requests on the 4 sessions opened at the start of the slot failed until the end. In one slot, sessions opened before the restart got 500 (8,512 requests). In the other, sessions opened while the server was restarting got 403 from the start (12,000 requests). Sessions newly opened in the same slots succeeded (276 and 298) |

The load generator for the three days does not reopen failed sessions, and it did not cover the agentgateway default. I therefore measured separately whether sessions recover after a restart (result 6).

### 6. Recovery after the MCP server restarts

In the 2025-06-18 specification, a server returns 404 for requests on a session that has ended, and a client that receives 404 opens a new session. I implemented this behavior in the load generator, caused an **out-of-memory restart** and a **pod replacement** 8 times each,
and watched for about 50 seconds each time whether sessions recovered. After an out-of-memory restart the pod keeps its address. After the pod is replaced (`kubectl delete pod`) the address changes. I did not measure a rolling update (`kubectl rollout restart`), which prepares the new pod first.
For comparison, I also sent requests from a client that does not reopen sessions on 404 and from a client that opens a new session every second.

The next table is for the client that opens a new session on 404, as the specification requires. The times in parentheses are medians from the restart command to the first success after the last failure.
The paths wait for connections in different ways, so the times do not compare recovery speed.

| Path | Out-of-memory restart | Pod replaced |
|---|---|---|
| Direct | recovered 8 of 8 (5.0 s) | recovered 8 of 8 (7.5 s) |
| agentgateway v1.8.1 (Stateful, default) | recovered 8 of 8 (4.4 s) | **recovered 0 of 8** (500) |
| agentgateway v1.9.0 (Stateful, default), measured on 12-31 | recovered 8 of 8 (3.9 s) | recovered 8 of 8 (4.8 s) |
| agentgateway v1.8.1 (Stateless) | recovered 8 of 8 (3.9 s) | recovered 8 of 8 (4.3 s) |
| Agent Router | **recovered 0 of 8** (500) | **recovered 0 of 8** (500) |

- **In every case without recovery, the gateway returned 500 where the client needed 404.**
  The client in the table reopens a session only on 404, so it kept sending requests on the old one.
- **The agentgateway default ties a session to the address of the pod it first connected to.**
  When that address is gone, v1.8.1 returns 500, and v1.9.0 and later return 404 ([#4710](https://github.com/agentgateway/agentgateway/pull/4710)). On 2026-12-31 I upgraded only agentgateway on the same cluster, to v1.9.0, and all 8 pod replacements recovered.
  Before the upgrade I also replaced the pod twice with v1.8.1. Both times the sessions got 500 and did not recover, the same as on 12-23.
- **Agent Router puts the MCP server's 404 in the body of a 500 response.**
  Sessions opened while the MCP server was down failed their tool calls with 403. Only 1 of the 2 backends was down, so the session opened without that server.
- **A client that does not reopen sessions on 404 recovered only with agentgateway's Stateless mode.**
  That mode opens a new backend session for every call. With the v1.9.0 default, this client kept getting 404 and did not recover either.
- **Sessions opened after the server was ready again succeeded within 11 seconds of the restart on all 4 paths.**

## What operators should know

| What you want to do | What I measured | What to watch |
|---|---|---|
| Run a gateway for days | Memory grew by less than 0.2 MiB per day over three days | The agentgateway value is for Stateless mode. I could not check for memory that grows slowly over more than three days |
| Serve 2026-07-28 clients through agentgateway | With the default, 1 call is 1 backend request | There is no need to set `sessionRouting: Stateless` |
| Serve 2025-06-18 clients in Stateless mode | 1 call becomes 3 to 4 backend requests | The p50 is about 1.6 ms longer than with the default. Watch the number of backend sessions |
| Keep a server built with the Python MCP SDK running | `mcp` 2.0.0 keeps closed sessions | Use 1.30.0 or later for 1.x, and 2.2.0 or later for 2.x |
| Use Agent Router with its defaults | About 18 to 20 ms is added to each call | If you keep an easily guessed seed and lower only the number of iterations, the protection of session IDs gets weaker too (result 2) |
| Replace an MCP server pod behind the agentgateway default | With v1.8.1, requests on sessions opened before the replacement failed with 500 for the roughly 50 seconds I watched. With v1.9.0, the client got 404, opened a new session, and recovered 8 of 8 times | With v1.9.0, a client that does not reopen sessions on 404 still did not recover, so check whether yours does. I only deleted the pod to replace it and did not measure a rolling update |
| Restart an MCP server behind Agent Router | Sessions opened before the restart failed with 500, and sessions opened while the server was down failed with 403 | Sessions opened after the server was ready worked. Check whether your client also reopens sessions on 500. 403 is also used for denied access, so limit how often the client reopens on it |

## Notes on reading the numbers

- **The direct path in the three-day load went to a different MCP server.**
  I set the wrong address, so it reached another MCP server in the same cluster and bypassed the one behind the gateways. Result 1 therefore has no direct values, and I did not calculate the latency added by the gateways from the three-day load.
  I measured that latency again on 12-22, and it is in result 2.
- **Do not subtract values from separate measurements.**
  The p50 of agentgateway Stateless is 7.51 to 7.62 ms in the three-day load, 3.73 ms in latency comparison 1, and 6.05 ms in latency comparison 2. The operating system version also differs between the three-day load and the measurements on 12-22.
- **The latency difference between the two gateways is a difference between their default settings.**
  It changes with the number of Agent Router iterations, so it does not show by itself which gateway is better.

## Limitations

- I had planned 2 weeks, but the network between the host and the VMs was lost at 12-08 19:07, which left three days of data. I did not find the cause.
- The three-day values come from a run in which the backend restarted about every 5.5 hours. The gateway processes did not restart, but their backend connections were made again each time,
  so memory that grows slowly on long-lived connections may not have shown up.
- I measured on a VM cluster on one Mac with 20 requests per second and one addition tool. I did not measure maximum throughput, large responses, or a load that calls tools on several backends together.
- I did not measure sessions that are abandoned without being closed.
- Recovery was observed for about 50 seconds after restarting an MCP server with 1 replica. I did not measure several replicas.
  The client is a load generator that implements the behavior in the specification. Some real MCP clients do not reopen a session on 404. In the Go SDK, for example,
  the [PR](https://github.com/modelcontextprotocol/go-sdk/pull/1300) that makes the client reopen a session on 404 was still open on 12-23.

## Reproduce

The request counts for Stateless mode (result 3) can be checked without Kubernetes. The script downloads the official agentgateway binary and creates a Python environment on its first run.
I ran it on macOS (Apple Silicon).

```bash
cd stateless-repro
./check.sh
AGW_VERSION=v1.9.0-alpha.1 MCP_VERSION=2.0.0 ./check.sh
```

Without `MCP_VERSION` the script uses 2.2.0, which fixes the defect in result 4. The cluster measurements used 2.0.0.

You can also check without Kubernetes or a gateway whether the SDK keeps closed sessions (result 4). The script below is a cleaned-up version of that test that runs in other environments. It starts the same MCP server
(server.py in mcp-migration), so it needs a clone of the whole repository and Python 3.10 or later. With no arguments it compares `mcp` 2.0.0 and 2.2.0.

```bash
cd sdk-session-repro
./check.sh
./check.sh 2.1.1 2.2.0
```

The output below is from another Mac (MacBook Air M2, Python 3.12) on 2026-12-24. The number of sessions still held matches the table in result 4. Memory (RSS) was lower than in the table from the start, but the growth with 2.0.0 was
16.6 MiB, close to the 16.9 MiB calculated from the table. The last line is the first version in the list (2.0.0 here), run with `stateless_http=True`. The server then issues no session ID, so there is no session to close.

```text
mcp      server       opened   closed  still held          RSS, 500 -> 5000   per session
2.0.0    stateful       5000     5000        5000       69.1 -> 85.7 MiB      3.77 KiB
2.2.0    stateful       5000     5000           0       66.1 -> 66.2 MiB      0.03 KiB
2.0.0    stateless      5000        -           0       67.5 -> 67.6 MiB      0.02 KiB
```

The load generator [harness/soak_load.py](harness/soak_load.py) is a single file (Python, httpx).

```bash
python harness/soak_load.py --url http://<gateway>/mcp --tool get-sum --rate 20 --dur 600 --conc 4 \
  --churn-every 2 --label agentgateway --out result.jsonl
```

To check recovery after a restart (result 6), send load with [harness/restart_load.py](harness/restart_load.py) and restart the MCP server while it runs.

```bash
python harness/restart_load.py run --out restart.jsonl --dur 70 --path agentgateway=http://<gateway>/mcp=get-sum &
sleep 15; FAULT=$(date +%s); kubectl --context <context> delete pod <mcp-server-pod> --wait=false; wait
python harness/restart_load.py sum --out restart.jsonl --fault-at $FAULT
```

- For the out-of-memory restart I ran `kubectl exec <pod> -- python -c 'x=b"1"*(700*1024*1024)'` (the limit is 512 MiB).
- Agent Router puts the backend name in front of the tool name (`mcpb__get-sum` in this setup).
- The Stateless route for agentgateway is in [gateway.yaml of mcp-migration](../mcp-migration/studies/stateless-scaleout/k8s/agentgateway/gateway.yaml),
  the Stateful route is in [k8s/mcp-b-stateful.yaml](k8s/mcp-b-stateful.yaml), and the Agent Router setup is in [agent-router-study/k8s](../agent-router-study/k8s/).
- The raw data per slot and the memory samples are not published.

## Related

- [agent-router-study](../agent-router-study/README.md): authorization behavior, passthrough cost, and session ID decryption cost of Agent Router
- [agentgateway-study](../agentgateway-study/README.md): authorization and observability in agentgateway
- [mcp-migration](../mcp-migration/README.md): measurements of the move to the stateless MCP 2026-07-28 protocol
