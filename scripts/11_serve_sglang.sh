#!/usr/bin/env bash
# Start an SGLang OpenAI-compatible server in the background and wait until it is ready.
#   usage: scripts/11_serve_sglang.sh [preset]
# Stop vLLM first (scripts/12_stop.sh) — both use the same GPU and port.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
load_env
load_preset "${1:-}"
check_exposure

mode=$(resolve_mode python3 -c "import sglang")
ts=$(date +%Y%m%d-%H%M%S)
name="llm-sglang"

read -r -a extra <<< "$SGLANG_EXTRA_ARGS"
args=(-m sglang.launch_server
  --model-path "$MODEL"
  --host "$HOST" --port "$PORT"
  --served-model-name "$SERVED_NAME"
  --context-length "$MAX_MODEL_LEN"
  --mem-fraction-static "$GPU_MEM_UTIL"
  --tp-size "$TP")
[[ -n "$API_KEY" ]] && args+=(--api-key "$API_KEY")
args+=("${extra[@]}")

log "Engine=SGLang  preset=$PRESET  model=$MODEL  mode=$mode  listen=$HOST:$PORT"

case "$mode" in
  native)
    logfile="$LOG_DIR/sglang-$PRESET-$ts.log"
    [[ -n "$HF_HOME" ]] && export HF_HOME
    nohup python3 "${args[@]}" >"$logfile" 2>&1 &
    echo $! > "$LOG_DIR/sglang.pid"
    log "PID $(cat "$LOG_DIR/sglang.pid"). Logs: tail -f $logfile"
    ;;
  exec)
    warn_exec_network
    docker exec "$EXEC_CONTAINER" python3 -c "import sglang" 2>/dev/null \
      || die "SGLang is not installed in container '$EXEC_CONTAINER'. Use MODE=docker with SGLANG_IMAGE set, or the SGLang 1-Click image."
    env_args=()
    [[ -n "$HF_TOKEN" ]] && env_args+=(-e "HF_TOKEN=$HF_TOKEN")
    [[ -n "$HF_HOME" ]] && env_args+=(-e "HF_HOME=$HF_HOME")
    cmd="$(printf '%q ' python3 "${args[@]}")"
    docker exec -d "${env_args[@]}" "$EXEC_CONTAINER" bash -lc "$cmd > /tmp/sglang-serve.log 2>&1"
    log "Started inside container '$EXEC_CONTAINER'. Logs: docker exec $EXEC_CONTAINER tail -f /tmp/sglang-serve.log"
    ;;
  docker)
    [[ -n "$SGLANG_IMAGE" ]] || die "Set SGLANG_IMAGE in .env to a ROCm tag from https://hub.docker.com/r/lmsysorg/sglang/tags (filter: rocm)."
    hf_host="${HF_HOME:-$HOME/.cache/huggingface}"
    mkdir -p "$hf_host"
    docker rm -f "$name" >/dev/null 2>&1 || true
    log "Pulling/starting $SGLANG_IMAGE (the first pull takes a few minutes)..."
    docker run -d --name "$name" \
      --network host --ipc host --shm-size 16g \
      --device /dev/kfd --device /dev/dri --group-add video \
      --cap-add SYS_PTRACE --security-opt seccomp=unconfined \
      -e HF_TOKEN="$HF_TOKEN" -e HF_HOME=/hf -v "$hf_host":/hf \
      --entrypoint python3 \
      "$SGLANG_IMAGE" "${args[@]}" >/dev/null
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
