#!/usr/bin/env python3
"""goose 트레이스 셀 판독. 셀별 클라이언트 요약(JSON)과 수집기 로그에서 trace-id 와 부모 관계를 읽는다.

사용: analyze.py <OUT_DIR>
  <OUT_DIR>/cells/<셀>-<n>.json   acp_client.py 의 요약
  <OUT_DIR>/collector-*.log         otel-collector-gt 의 debug 로그(셀마다 받은 것)
결과: 표를 stdout 에 Markdown 으로 쓴다.

셀:
  C0  goose -> reflect 직접(게이트웨이 없음). goose 가 무엇을 보내는지의 기준.
  G0  goose -> agentgateway -> reflect, 게이트웨이 트레이싱 정책 없음.
  G1  같은 경로, 게이트웨이 트레이싱 정책 켬, goose 의 OTLP 내보내기 없음.
  G2  같은 경로, 게이트웨이 트레이싱 정책 켬, goose 의 OTLP 내보내기 켬.
"""
import glob
import json
import os
import re
import sys


def tp_parts(tp):
    m = re.match(r"^00-([0-9a-f]{32})-([0-9a-f]{16})-[0-9a-f]{2}$", tp or "")
    return (m.group(1), m.group(2)) if m else (None, None)


def parse_spans(text):
    """debug exporter 로그에서 (service.name, trace, span, parent, name, kind) 를 뽑는다."""
    spans, service = [], None
    cur = None
    for line in text.splitlines():
        s = line.strip()
        m = re.search(r"service\.name: Str\((.*)\)", s)
        if m:
            service = m.group(1)
            continue
        if re.match(r"^Span #\d+", s):
            if cur:
                spans.append(cur)
            cur = {"service": service}
            continue
        if cur is None:
            continue
        for key, field in (("Trace ID", "trace"), ("Parent ID", "parent"), ("ID", "sid"),
                           ("Name", "name"), ("Kind", "kind")):
            m = re.match(rf"^{re.escape(key)}\s*:\s*(\S*)\s*$", s)
            if m and field not in cur:
                cur[field] = m.group(1)
    if cur:
        spans.append(cur)
    return spans


def main():
    out = sys.argv[1]
    logs = ""
    for f in sorted(glob.glob(os.path.join(out, "collector-*.log"))):
        logs += open(f, errors="ignore").read() + "\n"
    spans = parse_spans(logs)
    by_trace = {}
    for sp in spans:
        by_trace.setdefault(sp.get("trace"), []).append(sp)

    rows = []
    for f in sorted(glob.glob(os.path.join(out, "cells", "*.json"))):
        cell = os.path.basename(f).split("-")[0]
        try:
            s = json.load(open(f))
        except ValueError:
            rows.append((cell, os.path.basename(f), "요약 JSON 깨짐"))
            continue
        t, c = tp_parts(s.get("traceparent_sent"))
        seen = (s.get("reflect_seen") or [None])[0]
        if s.get("error") or not seen:
            rows.append((cell, os.path.basename(f), f"실패: {s.get('error') or '도구 결과 없음'} (도구 호출 {s.get('tool_calls')})"))
            continue
        meta_t, meta_p = tp_parts((seen.get("params_meta") or {}).get("traceparent"))
        hdr_t, hdr_p = tp_parts((seen.get("headers") or {}).get("traceparent"))
        tstate = (seen.get("params_meta") or {}).get("tracestate")
        group = by_trace.get(t, [])
        svc = sorted({str(x.get("service")) for x in group})
        meta_v = ("없음" if not meta_t else
                  ("같은 trace, 부모=클라이언트" if meta_t == t and meta_p == c else
                   ("같은 trace, 부모 바뀜" if meta_t == t else "다른 trace")))
        hdr_v = ("없음" if not hdr_t else ("같은 trace" if hdr_t == t else "다른 trace"))
        gw_spans = [x for x in group if "agentgateway" in str(x.get("service"))]
        goose_spans = [x for x in group if "goose" in str(x.get("service"))]
        link = "-"
        # 서버가 받은 trace 가 클라이언트 것과 다르면 그 trace 에서 게이트웨이 스팬과 부모를 본다.
        other = meta_t if (meta_t and meta_t != t) else (hdr_t if (hdr_t and hdr_t != t) else None)
        if other:
            og = by_trace.get(other, [])
            ogw = [x for x in og if "agentgateway" in str(x.get("service"))]
            srv = next((x for x in ogw if x.get("kind", "").endswith("Server")), None)
            root = srv is not None and (srv.get("parent") in ("", None, "-"))
            link = (f"서버가 받은 trace 의 게이트웨이 스팬 {len(ogw)}개, "
                    + ("들어온 스팬이 루트(새 트레이스)" if root else
                       (f"들어온 스팬의 부모={srv.get('parent')}" if srv else "들어온 스팬 없음")))
        if gw_spans:
            srv = next((x for x in gw_spans if x.get("kind", "").endswith("Server")), None)
            if srv:
                parent = srv.get("parent")
                if parent == c:
                    link = "게이트웨이 스팬의 부모=클라이언트"
                elif any(g.get("sid") == parent for g in goose_spans):
                    link = "게이트웨이 스팬의 부모=goose 스팬"
                elif meta_p and parent == meta_p:
                    link = "게이트웨이 스팬의 부모=_meta 의 부모"
                else:
                    link = f"게이트웨이 스팬의 부모={parent}"
        rows.append((cell, os.path.basename(f),
                     f"_meta: {meta_v} | 헤더: {hdr_v} | tracestate: {tstate or '-'} | "
                     f"수집기에 같은 trace 의 스팬 {len(group)}개(서비스 {', '.join(svc) or '-'}) | {link}"))

    print("| 셀 | 실행 | 관찰 |")
    print("|---|---|---|")
    for r in rows:
        print(f"| {r[0]} | {r[1]} | {r[2]} |")
    print()
    print(f"수집기 스팬 {len(spans)}개, 트레이스 {len(by_trace)}개.")


if __name__ == "__main__":
    main()
