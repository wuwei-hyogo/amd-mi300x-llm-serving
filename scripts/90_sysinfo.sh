#!/usr/bin/env bash
# Print hardware/software versions (saved next to each benchmark result).
set -uo pipefail
source "$(dirname "$0")/lib.sh"
load_env

echo "date: $(date -Is)"
echo "host: $(hostname)"
grep -E '^PRETTY_NAME=' /etc/os-release 2>/dev/null | cut -d= -f2 | tr -d '"'
echo "kernel: $(uname -r)"
echo "cpu: $(nproc) cores  ram: $(free -g 2>/dev/null | awk '/Mem:/{print $2" GB"}')"
echo "rocm (host): $(cat /opt/rocm/.info/version 2>/dev/null || echo n/a)"
echo
echo "## GPU"
if command -v amd-smi >/dev/null 2>&1; then
  amd-smi static --asic --vram 2>/dev/null | grep -E 'GPU|MARKET_NAME|SIZE' || amd-smi list 2>/dev/null
elif command -v rocm-smi >/dev/null 2>&1; then
  rocm-smi --showproductname --showmeminfo vram 2>/dev/null
fi
echo
echo "## Engines"
command -v vllm >/dev/null 2>&1 && echo "vllm (host): $(vllm --version 2>/dev/null)"
python3 -c "import sglang;print('sglang (host):',sglang.__version__)" 2>/dev/null
if command -v docker >/dev/null 2>&1; then
  for c in llm-vllm llm-sglang "$EXEC_CONTAINER"; do
    if container_running "$c"; then
      echo "container $c: $(docker inspect -f '{{.Config.Image}}' "$c")"
      docker exec "$c" bash -lc 'command -v vllm >/dev/null && echo "  vllm: $(vllm --version 2>/dev/null)"; python3 -c "import sglang;print(\"  sglang:\",sglang.__version__)" 2>/dev/null; python3 -c "import torch;print(\"  torch:\",torch.__version__)" 2>/dev/null' 2>/dev/null
    fi
  done
fi
echo
echo "## Server"
curl -fsS -m 5 -H "$(auth_header)" "$(base_url)/v1/models" 2>/dev/null || echo "(server not reachable)"
echo
