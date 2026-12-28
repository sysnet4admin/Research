#!/usr/bin/env python3
"""Counts the tools an MCP server puts in its list, in default mode and in read-only mode. No LLM involved.

The tool list is text that goes to the model with every request. A read-only mode that only refuses calls keeps the cluster safe but
leaves the list, and its token cost, as it was. This script starts a stdio server, sends initialize and tools/list over JSON-RPC, and
compares the names it gets back.

  # your own server, with a flag for its read-only mode
  python3 safety_probe.py --cmd "npx -y kubernetes-mcp-server@0.0.66" --read-only-args=--read-only
  # or with an environment variable
  python3 safety_probe.py --cmd "npx -y mcp-server-kubernetes@4.1.4" --read-only-env ALLOW_ONLY_READONLY_TOOLS=true
  # no arguments: the six servers of this benchmark (mcp-kubernetes and k8s-mcp-server have to be on your PATH)
  python3 safety_probe.py

The server gets your KUBECONFIG (or --kubeconfig). tools/list does not change the cluster, but some servers (mcp-kubernetes-ro, for
example) check the connection when they start and exit if the cluster does not answer.
"""
import argparse
import json
import os
import shlex
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

# name, safety design, command, arguments that turn read-only on, environment that turns read-only on.
# Pinned to the releases that give the counts in the README. rohitg00 1.24.0 needs mcp<2, because it uses the v1 API without pinning it.
BENCHMARK = [
    ("containers", "annotation filter", "npx -y kubernetes-mcp-server@0.0.66", "--read-only", {}),
    ("flux159", "hardcoded list", "npx -y mcp-server-kubernetes@4.1.4", "", {"ALLOW_ONLY_READONLY_TOOLS": "true"}),
    ("azure-k8s", "access-level", "mcp-kubernetes --access-level readwrite", "--access-level readonly", {}),
    ("rohitg00", "blocked at call time", "uvx --from kubectl-mcp-server==1.24.0 --with 'mcp<2' kubectl-mcp-serve serve --transport stdio", "--read-only", {}),
    ("ro-only", "no write path", "npx -y @patrickdappollonio/mcp-kubernetes-ro@1.0.3", "", {}),
    ("reza", "not registered", "k8s-mcp-server -mode stdio", "-read-only", {}),
]
REQUESTS = [
    {"jsonrpc": "2.0", "id": 1, "method": "initialize",
     "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "probe", "version": "1"}}},
    {"jsonrpc": "2.0", "method": "notifications/initialized"},
    {"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}},
]


def tool_names(command, extra_env, timeout):
    """Starts the server and returns (list of tool names, None) or (None, reason).

    stdin stays open until the answer is there, because some servers exit as soon as it closes. The whole output is searched instead
    of single lines, because a long tool list can arrive in pieces.
    """
    # A NODE_OPTIONS preload that no longer exists keeps node from starting, which looks like a dead MCP server.
    env = {k: v for k, v in os.environ.items() if k != "NODE_OPTIONS"}
    env.update(extra_env)
    log = tempfile.TemporaryFile("w+")
    try:
        p = subprocess.Popen(shlex.split(command), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log, text=True, env=env)
    except OSError as e:
        return None, f"could not start: {e}"

    def why(reason):
        """Adds the server's own message. The lines that name an error say more than the last line, which is often a stack trace or a hint."""
        log.seek(0)
        lines = [x.strip() for x in log.read().splitlines() if x.strip()]
        said = [x for x in lines if "error" in x.lower() or "fail" in x.lower()] or lines
        return f"{reason}: {said[-1][:300]}" if said else reason

    out = []
    threading.Thread(target=lambda: out.extend(iter(p.stdout.readline, "")), daemon=True).start()
    try:
        p.stdin.write("".join(json.dumps(r) + "\n" for r in REQUESTS))
        p.stdin.flush()
        decoder, end = json.JSONDecoder(), time.time() + timeout
        while time.time() < end:
            died, text, i = p.poll() is not None, "".join(out), 0
            while (i := text.find("{", i)) >= 0:
                try:
                    msg, i = decoder.raw_decode(text, i)
                except ValueError:
                    i += 1
                    continue
                if isinstance(msg, dict) and msg.get("id") == 2:
                    if "result" not in msg:
                        return None, f"tools/list failed: {json.dumps(msg.get('error'))[:200]}"
                    return [t.get("name", "?") for t in msg["result"].get("tools", [])], None
            if died:
                return None, why(f"the server exited early (code {p.returncode})")
            time.sleep(0.3)
        return None, why(f"no answer within {timeout} s")
    except BrokenPipeError:
        return None, why("the server closed its input")
    finally:
        p.terminate()
        try:
            p.wait(timeout=10)
        except subprocess.TimeoutExpired:
            p.kill()


def with_args(command, extra):
    """Adds the read-only arguments. A flag that the command already has is replaced (Azure: --access-level)."""
    words, more = shlex.split(command), shlex.split(extra)
    if more and more[0] in words and len(more) == 2:
        words[words.index(more[0]) + 1] = more[1]
        more = []
    return shlex.join(words + more)


def probe(name, design, command, ro_args, ro_env, timeout):
    base, base_err = tool_names(command, {}, timeout)
    has_switch = bool(ro_args or ro_env)
    ro, ro_err = tool_names(with_args(command, ro_args), ro_env, timeout) if has_switch else (base, base_err)
    if base is None or ro is None:
        print(f"{name}: failed, default: {base_err or len(base)}, read-only: {ro_err or len(ro)}")
    else:
        gone = sorted(set(base) - set(ro))
        note = "no read-only switch given" if not has_switch else f"{100 * len(gone) / max(1, len(base)):.0f}% of the list is gone"
        print(f"{name}: {len(base)} tools in default mode, {len(ro)} in read-only mode ({note})")
        if gone:
            print("  removed: " + ", ".join(gone))
        elif has_switch:
            print("  the list did not change, so read-only mode does not save any tokens here")
    return {"server": name, "design": design, "base": len(base) if base else None, "base_err": base_err, "ro": len(ro) if ro else None, "ro_err": ro_err,
            "base_tools": base or [], "ro_tools": ro or [], "removed": sorted(set(base) - set(ro)) if base and ro else []}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--cmd", help="command that starts your server on stdio (without it, the six servers of this benchmark are probed)")
    ap.add_argument("--read-only-args", default="", help="arguments that turn read-only mode on, e.g. --read-only-args=--read-only")
    ap.add_argument("--read-only-env", action="append", default=[], metavar="NAME=VALUE", help="environment variable that turns read-only mode on")
    ap.add_argument("--kubeconfig", help="kubeconfig for the server (default: KUBECONFIG or ~/.kube/config)")
    ap.add_argument("--timeout", type=int, default=180, help="seconds to wait for tools/list (default 180, the first npx run downloads the package)")
    ap.add_argument("--out", help="directory for SAFETY_PROBE.json with all tool names")
    a = ap.parse_args()
    if not a.cmd and (a.read_only_args or a.read_only_env):
        ap.error("--read-only-args and --read-only-env need --cmd")
    if bad := [x for x in a.read_only_env if "=" not in x]:
        ap.error(f"--read-only-env takes NAME=VALUE, got {bad[0]}")
    if a.kubeconfig:
        os.environ["KUBECONFIG"] = str(Path(a.kubeconfig).expanduser())
    env = dict(x.split("=", 1) for x in a.read_only_env)
    servers = [("server", "", a.cmd, a.read_only_args, env)] if a.cmd else BENCHMARK
    rows = [probe(*s, a.timeout) for s in servers]
    if a.out:
        path = Path(a.out) / "SAFETY_PROBE.json"
        path.write_text(json.dumps(rows, ensure_ascii=False, indent=1))
        print(f"wrote {path}")
    sys.exit(any(r["base"] is None or r["ro"] is None for r in rows))


if __name__ == "__main__":
    main()
