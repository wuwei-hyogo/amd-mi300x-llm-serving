#!/usr/bin/env bash
# Run the load test against the running server, save system info next to the results,
# and refresh results/SUMMARY.md.
#   usage: scripts/30_bench.sh <label> [extra bench_openai.py args]
#   e.g.   scripts/30_bench.sh qwen3.6-27b_vllm
#          scripts/30_bench.sh qwen3.6-27b_vllm_long --input-len 8192 --output-len 512 --concurrency 1,8,32
set -euo pipefail
source "$(dirname "$0")/lib.sh"
load_env

label="${1:?usage: scripts/30_bench.sh <label> [extra args]}"
shift || true
stamp=$(date +%Y%m%d-%H%M%S)
out="$REPO_ROOT/results/${stamp}_${label}"
mkdir -p "$out"

python3 -c "import httpx" 2>/dev/null || pip install -q -r "$REPO_ROOT/bench/requirements.txt"

log "Collecting system info -> $out/sysinfo.txt"
"$REPO_ROOT/scripts/90_sysinfo.sh" > "$out/sysinfo.txt" 2>&1 || true

log "Running benchmark ($label)"
API_KEY="$API_KEY" PORT="$PORT" python3 "$REPO_ROOT/bench/bench_openai.py" \
  --label "$label" --out-dir "$out" "$@"

python3 "$REPO_ROOT/bench/summarize.py" >/dev/null
log "Results: $out/summary.json   (table: results/SUMMARY.md)"
log "Remember to note this session in docs/credit-log.md"
