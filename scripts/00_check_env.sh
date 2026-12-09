#!/usr/bin/env bash
# Quick look at the machine: GPUs, ROCm, docker, disks. Run this first on a new droplet.
set -uo pipefail
source "$(dirname "$0")/lib.sh"
load_env

section() { printf '\n\033[1;32m== %s ==\033[0m\n' "$*"; }

section "Host"
hostname
grep -E '^(PRETTY_NAME)=' /etc/os-release 2>/dev/null | cut -d= -f2 | tr -d '"'
echo "CPU cores: $(nproc)   RAM: $(free -g 2>/dev/null | awk '/Mem:/{print $2" GB"}')"

section "GPUs"
if command -v amd-smi >/dev/null 2>&1; then
  amd-smi static --asic --vram 2>/dev/null | grep -E 'GPU|MARKET_NAME|SIZE' || amd-smi list
elif command -v rocm-smi >/dev/null 2>&1; then
  rocm-smi --showproductname --showmeminfo vram
else
  warn "amd-smi / rocm-smi not found on the host."
fi

section "ROCm"
cat /opt/rocm/.info/version 2>/dev/null || echo "(no /opt/rocm/.info/version)"

section "Engines on the host"
command -v vllm >/dev/null 2>&1 && echo "vllm: $(vllm --version 2>/dev/null)" || echo "vllm: not installed on host"
python3 -c "import sglang,sys;print('sglang:',sglang.__version__)" 2>/dev/null || echo "sglang: not installed on host"

section "Docker"
if command -v docker >/dev/null 2>&1; then
  docker --version
  echo "Running containers:"
  docker ps --format '  {{.Names}}  ({{.Image}})  net={{.Networks}}'
  if container_running "$EXEC_CONTAINER"; then
    echo "Container '$EXEC_CONTAINER' found -> MODE=auto will use it (exec mode)."
    docker exec "$EXEC_CONTAINER" bash -lc 'command -v vllm && vllm --version' 2>/dev/null | sed 's/^/  /'
  fi
else
  echo "docker: not installed"
fi

section "Disks (put HF_HOME on the biggest one)"
df -h -x tmpfs -x devtmpfs -x overlay 2>/dev/null | sort -k2 -h -r | head -8
echo
echo "Current HF_HOME: ${HF_HOME:-<unset, defaults to ~/.cache/huggingface>}"

section "Config"
echo "MODE=$MODE  HOST=$HOST  PORT=$PORT  API_KEY=$([[ -n "$API_KEY" ]] && echo set || echo empty)  HF_TOKEN=$([[ -n "$HF_TOKEN" ]] && echo set || echo empty)"
[[ -f "$REPO_ROOT/.env" ]] || warn "No .env yet. Run: cp .env.example .env"
