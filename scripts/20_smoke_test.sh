#!/usr/bin/env bash
# Check that the server answers: list models, then one short chat completion.
#   usage: scripts/20_smoke_test.sh ["your prompt"]
set -euo pipefail
source "$(dirname "$0")/lib.sh"
load_env

prompt="${1:-Introduce yourself in two sentences.}"
url="$(base_url)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

log "GET $url/v1/models"
curl -fsS -m 10 -H "$(auth_header)" "$url/v1/models" > "$tmp/models.json" || die "Server not reachable at $url"
model=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["data"][0]["id"])' "$tmp/models.json")
log "Model: $model"

python3 -c '
import json, sys
print(json.dumps({
    "model": sys.argv[1],
    "messages": [{"role": "user", "content": sys.argv[2]}],
    "max_tokens": 512,
    "temperature": 0.7,
}))' "$model" "$prompt" > "$tmp/body.json"

log "POST $url/v1/chat/completions"
start=$(date +%s.%N)
curl -fsS -m 300 -H "$(auth_header)" -H "Content-Type: application/json" \
  -d @"$tmp/body.json" "$url/v1/chat/completions" > "$tmp/resp.json" || die "Chat completion failed"
end=$(date +%s.%N)

python3 - "$tmp/resp.json" "$start" "$end" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
sec = float(sys.argv[3]) - float(sys.argv[2])
msg = r["choices"][0]["message"]
u = r.get("usage") or {}
reasoning = msg.get("reasoning_content") or msg.get("reasoning")
if reasoning:
    print("--- reasoning (first 300 chars) ---")
    print(reasoning[:300])
print("--- answer ---")
print(msg.get("content"))
print("---")
out = u.get("completion_tokens") or 0
line = f"prompt_tokens={u.get('prompt_tokens')} completion_tokens={out} time={sec:.2f}s"
if out and sec > 0:
    line += f" (~{out / sec:.1f} tok/s, single request)"
print(line)
PY
