#!/usr/bin/env bash
# Stop any server started by 10_serve_vllm.sh / 11_serve_sglang.sh (all modes).
# NOTE: this only stops the model server. To stop paying, DESTROY the droplet
# in the AMD Developer Cloud console (see docs/runbook.zh-CN.md).
set -uo pipefail
source "$(dirname "$0")/lib.sh"
load_env

for engine in vllm sglang; do
  pidfile="$LOG_DIR/$engine.pid"
  if [[ -f "$pidfile" ]]; then
    pid=$(cat "$pidfile")
    if kill "$pid" 2>/dev/null; then log "Stopped native $engine (PID $pid)"; fi
    rm -f "$pidfile"
  fi
  if command -v docker >/dev/null 2>&1; then
    if docker rm -f "llm-$engine" >/dev/null 2>&1; then log "Removed container llm-$engine"; fi
  fi
done

if container_running "$EXEC_CONTAINER"; then
  docker exec "$EXEC_CONTAINER" pkill -f "vllm serve" 2>/dev/null && log "Stopped vLLM inside '$EXEC_CONTAINER'"
  docker exec "$EXEC_CONTAINER" pkill -f "sglang.launch_server" 2>/dev/null && log "Stopped SGLang inside '$EXEC_CONTAINER'"
fi
log "Done."
