#!/usr/bin/env bash
# Start a vLLM OpenAI-compatible server in the background and wait until it is ready.
#   usage: scripts/10_serve_vllm.sh [preset]      (preset = file name in configs/, default qwen3.6-27b)
set -euo pipefail
source "$(dirname "$0")/lib.sh"
load_env
load_preset "${1:-}"
check_exposure

mode=$(resolve_mode command -v vllm)
ts=$(date +%Y%m%d-%H%M%S)
name="llm-vllm"

read -r -a extra <<< "$VLLM_EXTRA_ARGS"
args=(serve "$MODEL"
  --host "$HOST" --port "$PORT"
  --served-model-name "$SERVED_NAME"
  --max-model-len "$MAX_MODEL_LEN"
  --gpu-memory-utilization "$GPU_MEM_UTIL"
  --tensor-parallel-size "$TP")
[[ -n "$API_KEY" ]] && args+=(--api-key "$API_KEY")
args+=("${extra[@]}")

log "Engine=vLLM  preset=$PRESET  model=$MODEL  mode=$mode  listen=$HOST:$PORT"

case "$mode" in
  native)
    logfile="$LOG_DIR/vllm-$PRESET-$ts.log"
    [[ -n "$HF_HOME" ]] && export HF_HOME
    nohup vllm "${args[@]}" >"$logfile" 2>&1 &
    echo $! > "$LOG_DIR/vllm.pid"
    log "PID $(cat "$LOG_DIR/vllm.pid"). Logs: tail -f $logfile"
    ;;
  exec)
    warn_exec_network
    env_args=()
    [[ -n "$HF_TOKEN" ]] && env_args+=(-e "HF_TOKEN=$HF_TOKEN")
    [[ -n "$HF_HOME" ]] && env_args+=(-e "HF_HOME=$HF_HOME")
    cmd="$(printf '%q ' vllm "${args[@]}")"
    docker exec -d "${env_args[@]}" "$EXEC_CONTAINER" bash -lc "$cmd > /tmp/vllm-serve.log 2>&1"
    log "Started inside container '$EXEC_CONTAINER'. Logs: docker exec $EXEC_CONTAINER tail -f /tmp/vllm-serve.log"
    ;;
  docker)
    hf_host="${HF_HOME:-$HOME/.cache/huggingface}"
    mkdir -p "$hf_host"
    docker rm -f "$name" >/dev/null 2>&1 || true
    log "Pulling/starting $VLLM_IMAGE (the first pull takes a few minutes)..."
    docker run -d --name "$name" \
      --network host --ipc host --shm-size 16g \
      --device /dev/kfd --device /dev/dri --group-add video \
      --cap-add SYS_PTRACE --security-opt seccomp=unconfined \
      -e HF_TOKEN="$HF_TOKEN" -e HF_HOME=/hf -v "$hf_host":/hf \
      --entrypoint vllm \
      "$VLLM_IMAGE" "${args[@]}" >/dev/null
    log "Container '$name' started. Logs: docker logs -f $name"
    ;;
  *) die "Unknown MODE: $mode" ;;
esac

if wait_for_server "${WAIT_TIMEOUT:-1800}"; then
  log "Ready. Model name for API calls: $SERVED_NAME"
  tunnel_hint
  log "Next: scripts/20_smoke_test.sh   then   scripts/30_bench.sh"
else
  exit 1
fi
