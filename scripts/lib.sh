#!/usr/bin/env bash
# Shared helpers. Sourced by the other scripts; not meant to be run directly.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOG_DIR="$REPO_ROOT/logs"
mkdir -p "$LOG_DIR"

log()  { printf '\033[1;34m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
warn() { printf '\033[1;33m[warn]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }

# Load .env (if present) without overriding variables already set in the shell.
load_env() {
  local f="$REPO_ROOT/.env" line key
  if [[ -f "$f" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
      [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
      key="${line%%=*}"
      key="${key//[[:space:]]/}"
      [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
      if [[ -z "${!key+x}" ]]; then
        local val="${line#*=}"
        val="${val%\"}"; val="${val#\"}"
        export "$key=$val"
      fi
    done < "$f"
  fi
  : "${HOST:=127.0.0.1}"
  : "${PORT:=8000}"
  : "${MODE:=auto}"
  : "${EXEC_CONTAINER:=rocm}"
  : "${VLLM_IMAGE:=vllm/vllm-openai-rocm:latest}"
  : "${SGLANG_IMAGE:=}"
  : "${API_KEY:=}"
  : "${HF_TOKEN:=}"
  : "${HF_HOME:=}"
  export HOST PORT MODE EXEC_CONTAINER VLLM_IMAGE SGLANG_IMAGE API_KEY HF_TOKEN HF_HOME
}

# Load configs/<preset>.env
load_preset() {
  local preset="${1:-${PRESET:-qwen3.6-27b}}"
  local f="$REPO_ROOT/configs/$preset.env"
  [[ -f "$f" ]] || die "Preset not found: $f  (available: $(cd "$REPO_ROOT/configs" && ls ./*.env | sed 's|^\./||; s|\.env$||' | tr '\n' ' '))"
  # shellcheck disable=SC1090
  source "$f"
  PRESET="$preset"
  : "${MODEL:?MODEL missing in $f}"
  : "${SERVED_NAME:=$preset}"
  : "${MAX_MODEL_LEN:=32768}"
  : "${GPU_MEM_UTIL:=0.90}"
  : "${TP:=1}"
  : "${VLLM_EXTRA_ARGS:=}"
  : "${SGLANG_EXTRA_ARGS:=}"
  export PRESET MODEL SERVED_NAME MAX_MODEL_LEN GPU_MEM_UTIL TP VLLM_EXTRA_ARGS SGLANG_EXTRA_ARGS
}

# Refuse to expose an unauthenticated server to the internet.
check_exposure() {
  if [[ "$HOST" != "127.0.0.1" && "$HOST" != "localhost" && -z "$API_KEY" ]]; then
    die "HOST=$HOST exposes the server publicly but API_KEY is empty. Set API_KEY in .env (openssl rand -hex 24) or use HOST=127.0.0.1 with an SSH tunnel."
  fi
}

container_running() {
  command -v docker >/dev/null 2>&1 || return 1
  docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$1"
}

# resolve_mode <native-check-command...>  -> echoes native|exec|docker
resolve_mode() {
  if [[ "$MODE" != "auto" ]]; then echo "$MODE"; return; fi
  if "$@" >/dev/null 2>&1; then echo native; return; fi
  if container_running "$EXEC_CONTAINER"; then echo exec; return; fi
  if command -v docker >/dev/null 2>&1; then echo docker; return; fi
  die "No way to start the server: engine not installed, container '$EXEC_CONTAINER' not running, and docker not found."
}

auth_header() {
  if [[ -n "$API_KEY" ]]; then printf 'Authorization: Bearer %s' "$API_KEY"; else printf 'X-No-Auth: 1'; fi
}

base_url() { echo "http://127.0.0.1:${PORT}"; }

# Wait until /v1/models answers, up to $1 seconds (default 1800: first run downloads weights).
wait_for_server() {
  local timeout="${1:-1800}" start now
  start=$(date +%s)
  log "Waiting for $(base_url)/v1/models (timeout ${timeout}s; the first start downloads the weights)..."
  while true; do
    if curl -fsS -m 5 -H "$(auth_header)" "$(base_url)/v1/models" >/dev/null 2>&1; then
      now=$(date +%s)
      log "Server is up after $((now - start))s."
      return 0
    fi
    now=$(date +%s)
    if (( now - start > timeout )); then
      warn "Server did not come up within ${timeout}s. Check the logs."
      return 1
    fi
    if (( now - start >= 30 && (now - start) % 30 < 5 )); then log "  still starting... ($((now - start))s)"; fi
    sleep 5
  done
}

warn_exec_network() {
  local netmode
  netmode=$(docker inspect -f '{{.HostConfig.NetworkMode}}' "$EXEC_CONTAINER" 2>/dev/null || echo unknown)
  if [[ "$netmode" != "host" ]]; then
    warn "Container '$EXEC_CONTAINER' network mode is '$netmode', not 'host'. Port $PORT may not be reachable from the host. If the smoke test fails, use MODE=docker."
  fi
}

tunnel_hint() {
  local ip
  ip=$(curl -fsS -m 3 https://ifconfig.me 2>/dev/null || hostname -I 2>/dev/null | awk '{print $1}')
  cat <<EOF

  From your own computer, open an SSH tunnel and use the API at http://localhost:${PORT}/v1 :
      ssh -N -L ${PORT}:127.0.0.1:${PORT} root@${ip:-<droplet-ip>}

EOF
}
