# amd-mi300x-llm-serving

Deploying and benchmarking open-weight LLMs with **vLLM** and **SGLang** on a single
**AMD Instinct MI300X (192 GB)** from the [AMD Developer Cloud](https://devcloud.amd.com),
served through an OpenAI-compatible API.

> 中文操作手册：[docs/runbook.zh-CN.md](docs/runbook.zh-CN.md)

## Goals

1. Bring up OpenAI-compatible endpoints for Qwen3.6-class models on ROCm with vLLM and SGLang.
2. Measure throughput and latency (TTFT, TPOT, tokens/s) across concurrency levels and context lengths.
3. Compare BF16 vs FP8, dense vs MoE, and vLLM vs SGLang on the same GPU.
4. Use the endpoint as the backend for a coding assistant and other application prototypes,
   and compare it with a local GPU setup.

## Hardware

| | |
|---|---|
| Provider | AMD Developer Cloud (GPU Droplet) |
| GPU | 1x AMD Instinct MI300X, 192 GB HBM3 |
| Host | 20 vCPU, 240 GB RAM, 720 GB boot NVMe + 5 TB scratch NVMe |
| Software | ROCm, vLLM / SGLang Quick Start images or official ROCm containers |

## Repository layout

```
configs/            model presets (one .env file per model/precision)
scripts/
  00_check_env.sh   GPUs, ROCm, containers, disks
  10_serve_vllm.sh  start vLLM (native / inside the image's container / fresh docker)
  11_serve_sglang.sh start SGLang
  12_stop.sh        stop the model server
  20_smoke_test.sh  one chat completion end to end
  30_bench.sh       load test + system info + summary table
  90_sysinfo.sh     versions, saved with each result
bench/
  bench_openai.py   async load generator for any OpenAI-compatible endpoint
  summarize.py      merges all runs into results/SUMMARY.md
results/            one folder per run (summary.json + sysinfo.txt)
docs/
  runbook.zh-CN.md  step-by-step session checklist (Chinese)
  credit-log.md     GPU-hours used per session
```

## Quick start (on the droplet)

```bash
git clone https://github.com/wuwei-hyogo/amd-mi300x-llm-serving.git
cd amd-mi300x-llm-serving
cp .env.example .env            # set HF_HOME to the scratch disk, HF_TOKEN if needed
scripts/00_check_env.sh

scripts/10_serve_vllm.sh qwen3.6-27b
scripts/20_smoke_test.sh
scripts/30_bench.sh qwen3.6-27b_vllm --concurrency 1,4,16,64 --input-len 1024 --output-len 256
```

The server listens on `127.0.0.1` by default. Reach it from your own machine with an SSH tunnel:

```bash
ssh -N -L 8000:127.0.0.1:8000 root@<droplet-ip>
# then use http://localhost:8000/v1 as the OpenAI base URL
```

Setting `HOST=0.0.0.0` requires an `API_KEY`; the scripts refuse to start an open server without one.

## Benchmark method

`bench/bench_openai.py` sends streaming `/v1/chat/completions` requests with a fixed number of
concurrent clients. Prompts are synthetic, with a unique prefix per request so prefix caching does
not skew the numbers, and `ignore_eos` forces every request to generate exactly `--output-len`
tokens. Token counts come from the server's `usage` field.

Reported per concurrency level: request/s, output tokens/s, total tokens/s, TTFT and TPOT
(mean / p50 / p90 / p99), end-to-end latency, and per-stream decode speed.

## Results

See [results/SUMMARY.md](results/SUMMARY.md) once runs are added. Each run folder keeps the raw
`summary.json` and the exact software versions in `sysinfo.txt`.

## Credit usage

GPU-hours per session are logged in [docs/credit-log.md](docs/credit-log.md).
