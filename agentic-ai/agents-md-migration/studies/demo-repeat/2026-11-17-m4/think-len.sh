#!/bin/bash
source "$(dirname "$0")/scripts/common.sh"   # the copy repeat.py saved next to this file
for i in 1 2 3 4 5 6 7 8; do
  for s in 1-agents-only 3-claude-only; do
    cd /tmp/ossj-demo/$s
    t0=$(python3 -c 'import time;print(time.time())')
    goose run --no-session --no-profile -q --output-format json --provider ollama --model "$LOCAL_MODEL" -t "$ASK" < /dev/null 2>/dev/null > /tmp/ossj-demo/.g.json
    t1=$(python3 -c 'import time;print(time.time())')
    python3 -c "
import json; d=json.load(open('/tmp/ossj-demo/.g.json'))
th=sum(len(c.get('thinking') or '') for m in d['messages'] if m['role']=='assistant' for c in m['content'] if c.get('type')=='thinking')
tx=''.join(c.get('text') or '' for m in d['messages'] if m['role']=='assistant' for c in m['content'] if c.get('type')=='text')
print('$s', round($t1-$t0,2), 'thinking_chars', th, 'answer', tx.strip()[:10])"
  done
done
