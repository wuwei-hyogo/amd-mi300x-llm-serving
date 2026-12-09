#!/usr/bin/env python3
"""Load-test an OpenAI-compatible chat endpoint (vLLM, SGLang, ...).

Sends streaming /v1/chat/completions requests at several concurrency levels and
reports throughput and latency: TTFT (time to first token), TPOT (time per
output token after the first), end-to-end latency, request/s and tokens/s.

Example:
    python3 bench/bench_openai.py --concurrency 1,4,16,64 --input-len 1024 --output-len 256 \
        --label qwen3.6-27b_vllm

Results are written as JSON to results/<timestamp>_<label>/ and a table is printed.
Only dependency: httpx  (pip install -r bench/requirements.txt)
"""
from __future__ import annotations

import argparse
import asyncio
import json
import os
import platform
import random
import statistics
import sys
import time
import uuid
from dataclasses import asdict, dataclass, field
from datetime import datetime
from pathlib import Path

try:
    import httpx
except ImportError:  # pragma: no cover
    sys.exit("httpx is required: pip install -r bench/requirements.txt")

REPO_ROOT = Path(__file__).resolve().parent.parent

# A neutral vocabulary used to synthesize prompts of roughly the requested length.
_VOCAB = (
    "time person year way day thing man world life hand part child eye woman place work week "
    "case point government company number group problem fact system program question night "
    "water room mother area money story month lot right study book job word business issue side "
    "kind head house service friend father power hour game line end member law car city community "
    "name president team minute idea kid body information back parent face others level office door "
    "health art war history party result change morning reason research girl guy moment air teacher "
    "force education river bridge garden market window engine signal network memory energy island "
    "mountain forest ocean letter music picture theory method model design value process quality"
).split()
TOKENS_PER_WORD = 1.3  # rough English average; actual prompt tokens are taken from `usage`


@dataclass
class RequestResult:
    ok: bool
    ttft: float | None = None          # seconds
    e2e: float | None = None           # seconds
    prompt_tokens: int | None = None
    completion_tokens: int | None = None
    chunks: int = 0
    error: str | None = None


@dataclass
class LevelResult:
    concurrency: int
    num_prompts: int
    duration_s: float
    metrics: dict = field(default_factory=dict)
    errors: list = field(default_factory=list)


def make_prompt(rng: random.Random, input_len: int) -> str:
    n_words = max(8, int(input_len / TOKENS_PER_WORD))
    words = " ".join(rng.choice(_VOCAB) for _ in range(n_words))
    # A unique prefix defeats prefix caching so every request does a real prefill.
    return (f"[request {uuid.uuid4().hex}]\nHere is a list of words:\n{words}\n\n"
            "Write a long, detailed story that uses as many of these words as possible.")


def percentile(values: list[float], p: float) -> float | None:
    if not values:
        return None
    s = sorted(values)
    k = (len(s) - 1) * p / 100
    lo, hi = int(k), min(int(k) + 1, len(s) - 1)
    return s[lo] + (s[hi] - s[lo]) * (k - lo)


def summarize(results: list[RequestResult], duration: float) -> dict:
    ok = [r for r in results if r.ok]
    ttft = [r.ttft for r in ok if r.ttft is not None]
    e2e = [r.e2e for r in ok if r.e2e is not None]
    tpot = [
        (r.e2e - r.ttft) / (r.completion_tokens - 1)
        for r in ok
        if r.e2e is not None and r.ttft is not None and (r.completion_tokens or 0) > 1
    ]
    out_tok = sum(r.completion_tokens or 0 for r in ok)
    in_tok = sum(r.prompt_tokens or 0 for r in ok)

    def stats(vals: list[float], scale: float) -> dict:
        if not vals:
            return {"mean": None, "p50": None, "p90": None, "p99": None}
        return {
            "mean": round(statistics.fmean(vals) * scale, 2),
            "p50": round(percentile(vals, 50) * scale, 2),
            "p90": round(percentile(vals, 90) * scale, 2),
            "p99": round(percentile(vals, 99) * scale, 2),
        }

    return {
        "completed": len(ok),
        "failed": len(results) - len(ok),
        "request_throughput_rps": round(len(ok) / duration, 3) if duration > 0 else None,
        "output_throughput_tok_s": round(out_tok / duration, 1) if duration > 0 else None,
        "total_throughput_tok_s": round((in_tok + out_tok) / duration, 1) if duration > 0 else None,
        "mean_prompt_tokens": round(in_tok / len(ok), 1) if ok else None,
        "mean_completion_tokens": round(out_tok / len(ok), 1) if ok else None,
        "ttft_ms": stats(ttft, 1000),
        "tpot_ms": stats(tpot, 1000),
        "e2e_s": stats(e2e, 1),
        "per_stream_decode_tok_s": round(1 / statistics.fmean(tpot), 1) if tpot else None,
    }


async def one_request(client: httpx.AsyncClient, args, model: str, prompt: str) -> RequestResult:
    body = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": args.output_len,
        "temperature": args.temperature,
        "stream": True,
        "stream_options": {"include_usage": True},
    }
    if args.ignore_eos:
        body["ignore_eos"] = True  # vLLM / SGLang extension: always generate output_len tokens
    if args.disable_thinking:
        body["chat_template_kwargs"] = {"enable_thinking": False}

    res = RequestResult(ok=False)
    start = time.perf_counter()
    try:
        async with client.stream("POST", "/chat/completions", json=body) as resp:
            if resp.status_code != 200:
                text = (await resp.aread()).decode(errors="replace")[:300]
                res.error = f"HTTP {resp.status_code}: {text}"
                return res
            async for line in resp.aiter_lines():
                if not line.startswith("data:"):
                    continue
                data = line[5:].strip()
                if data == "[DONE]":
                    break
                try:
                    chunk = json.loads(data)
                except json.JSONDecodeError:
                    continue
                usage = chunk.get("usage")
                if usage:
                    res.prompt_tokens = usage.get("prompt_tokens")
                    res.completion_tokens = usage.get("completion_tokens")
                for choice in chunk.get("choices") or []:
                    delta = choice.get("delta") or {}
                    if delta.get("content") or delta.get("reasoning_content") or delta.get("reasoning"):
                        if res.ttft is None:
                            res.ttft = time.perf_counter() - start
                        res.chunks += 1
        res.e2e = time.perf_counter() - start
        if res.completion_tokens is None:  # server sent no usage: fall back to chunk count
            res.completion_tokens = res.chunks
        res.ok = res.ttft is not None
        if not res.ok:
            res.error = "no tokens received"
    except Exception as exc:  # noqa: BLE001 — record any failure, keep the run going
        res.error = f"{type(exc).__name__}: {exc}"[:300]
    return res


async def run_level(client, args, model: str, concurrency: int, rng: random.Random) -> LevelResult:
    n = args.num_prompts or max(concurrency * 4, 16)
    prompts = [make_prompt(rng, args.input_len) for _ in range(n)]
    queue: asyncio.Queue[str] = asyncio.Queue()
    for p in prompts:
        queue.put_nowait(p)
    results: list[RequestResult] = []

    async def worker():
        while True:
            try:
                p = queue.get_nowait()
            except asyncio.QueueEmpty:
                return
            results.append(await one_request(client, args, model, p))

    t0 = time.perf_counter()
    await asyncio.gather(*(worker() for _ in range(concurrency)))
    duration = time.perf_counter() - t0
    errors = sorted({r.error for r in results if r.error})[:5]
    return LevelResult(concurrency, n, round(duration, 2), summarize(results, duration), errors)


async def detect_model(client: httpx.AsyncClient) -> str:
    r = await client.get("/models")
    r.raise_for_status()
    return r.json()["data"][0]["id"]


def print_table(levels: list[LevelResult]) -> None:
    hdr = f"{'conc':>5} {'ok/fail':>9} {'req/s':>7} {'out tok/s':>10} {'TTFT p50':>9} {'TTFT p99':>9} {'TPOT p50':>9} {'tok/s/stream':>13}"
    print(hdr)
    print("-" * len(hdr))
    for lv in levels:
        m = lv.metrics
        print(f"{lv.concurrency:>5} {m['completed']:>4}/{m['failed']:<4} "
              f"{m['request_throughput_rps'] or 0:>7.2f} {m['output_throughput_tok_s'] or 0:>10.1f} "
              f"{(m['ttft_ms']['p50'] or 0):>7.0f}ms {(m['ttft_ms']['p99'] or 0):>7.0f}ms "
              f"{(m['tpot_ms']['p50'] or 0):>7.1f}ms {m['per_stream_decode_tok_s'] or 0:>13.1f}")


async def main_async(args) -> int:
    headers = {"Authorization": f"Bearer {args.api_key}"} if args.api_key else {}
    max_c = max(args.concurrency)
    limits = httpx.Limits(max_connections=max_c + 4, max_keepalive_connections=max_c + 4)
    timeout = httpx.Timeout(args.timeout, connect=30)
    async with httpx.AsyncClient(base_url=args.base_url.rstrip("/"), headers=headers,
                                 limits=limits, timeout=timeout) as client:
        try:
            model = args.model or await detect_model(client)
        except (httpx.HTTPError, KeyError, IndexError, ValueError) as exc:
            print(f"Could not list models at {args.base_url}/models: {exc}\n"
                  "Is the server running? Is API_KEY correct?", file=sys.stderr)
            return 2
        rng = random.Random(args.seed)
        print(f"Model: {model}   input~{args.input_len} tok   output={args.output_len} tok   "
              f"levels={args.concurrency}", flush=True)

        if args.warmup:
            print(f"Warm-up: {args.warmup} request(s)...", flush=True)
            await asyncio.gather(*(one_request(client, args, model, make_prompt(rng, args.input_len))
                                   for _ in range(args.warmup)))

        levels: list[LevelResult] = []
        for c in args.concurrency:
            print(f"Concurrency {c}...", flush=True)
            lv = await run_level(client, args, model, c, rng)
            levels.append(lv)
            if lv.errors:
                print(f"  errors: {lv.errors}", flush=True)

    print()
    print_table(levels)

    label = args.label or model.split("/")[-1]
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    out_dir = Path(args.out_dir) if args.out_dir else REPO_ROOT / "results" / f"{stamp}_{label}"
    out_dir.mkdir(parents=True, exist_ok=True)
    summary = {
        "meta": {
            "label": label,
            "model": model,
            "base_url": args.base_url,
            "timestamp": datetime.now().isoformat(timespec="seconds"),
            "input_len_target": args.input_len,
            "output_len": args.output_len,
            "ignore_eos": args.ignore_eos,
            "thinking_disabled": args.disable_thinking,
            "temperature": args.temperature,
            "seed": args.seed,
            "client_host": platform.node(),
            "notes": args.notes,
        },
        "levels": [asdict(lv) for lv in levels],
    }
    (out_dir / "summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False))
    print(f"\nSaved: {out_dir / 'summary.json'}")
    return 0 if all(lv.metrics["completed"] for lv in levels) else 1


def parse_args(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--base-url", default=os.environ.get("BASE_URL", f"http://127.0.0.1:{os.environ.get('PORT', '8000')}/v1"))
    ap.add_argument("--api-key", default=os.environ.get("API_KEY", ""))
    ap.add_argument("--model", default="", help="model name (default: first entry of /v1/models)")
    ap.add_argument("--concurrency", default="1,4,16,64",
                    type=lambda s: [int(x) for x in s.split(",") if x.strip()],
                    help="comma-separated concurrency levels (default 1,4,16,64)")
    ap.add_argument("--num-prompts", type=int, default=0,
                    help="requests per level (default: max(4 x concurrency, 16))")
    ap.add_argument("--input-len", type=int, default=1024, help="approximate prompt length in tokens")
    ap.add_argument("--output-len", type=int, default=256, help="max_tokens per request")
    ap.add_argument("--no-ignore-eos", dest="ignore_eos", action="store_false",
                    help="let the model stop early (default: force output-len tokens)")
    ap.add_argument("--disable-thinking", action="store_true",
                    help="send chat_template_kwargs.enable_thinking=false (Qwen3-style models)")
    ap.add_argument("--temperature", type=float, default=0.0)
    ap.add_argument("--warmup", type=int, default=2)
    ap.add_argument("--timeout", type=float, default=900, help="per-request timeout in seconds")
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--label", default="", help="name used for the results folder")
    ap.add_argument("--out-dir", default="", help="override the output folder")
    ap.add_argument("--notes", default="", help="free text saved in the results metadata")
    return ap.parse_args(argv)


def main(argv=None) -> int:
    return asyncio.run(main_async(parse_args(argv)))


if __name__ == "__main__":
    sys.exit(main())
