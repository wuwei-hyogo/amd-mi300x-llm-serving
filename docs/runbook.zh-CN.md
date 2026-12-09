# 操作手册（中文）

每次开一台 AMD Developer Cloud 机器，照这个顺序做，尽量不浪费额度。

## 0. 省钱铁律（先看这个）

- **从创建机器那一刻开始计费，一直到删除（Destroy）为止。** 下载模型、装环境、闲着不动，全都在计费。
- **关机（Power off）照样计费。** 不用的时候要**删除**机器，不是关机。
- 想保留环境：先拍快照（Snapshot），再删除机器；下次从快照新建。
- 额度**从激活起 30 天过期**，要在期限内用完。
- 每次开机/删机后，在 [`credit-log.md`](credit-log.md) 记一笔（以后申请追加额度要用）。

## 1. 开机前（在自己电脑上准备好）

1. 准备 SSH 公钥（例如 `~/.ssh/id_ed25519.pub`），在 Dev Cloud 控制台的 SSH Keys 里添加。
2. 想好这次要测什么：用哪个预设（`configs/*.env`）、哪些并发档位、要不要比较 vLLM 和 SGLang。
3. 如果模型需要授权（gated），准备好 Hugging Face token。

## 2. 创建机器

控制台 → **Create GPU Droplet**：

- 购买方式：On-demand（Spot 有就更便宜，但可能被中断）
- GPU：**MI300X x1**（192 GB）。不要选 x8，那是 8 倍价格。
- 镜像：Quick Start 里的 **vLLM**（自带 vLLM，容器名叫 `rocm`）；只想要干净环境就选 ROCm Software。
- SSH Key：选第 1 步加的那把
- 创建后，在 `credit-log.md` 记下创建时间。

## 3. 登录并初始化

```bash
ssh root@<机器IP>
git clone https://github.com/wuwei-hyogo/amd-mi300x-llm-serving.git
cd amd-mi300x-llm-serving
cp .env.example .env
scripts/00_check_env.sh          # 看 GPU、容器、磁盘
nano .env                        # HF_HOME 改到最大的那块盘上；需要的话填 HF_TOKEN
```

## 4. 启动模型并压测

```bash
scripts/10_serve_vllm.sh qwen3.6-27b     # 首次会下载权重，要等一会儿
scripts/20_smoke_test.sh                 # 先问一句，确认能正常回答
scripts/30_bench.sh qwen3.6-27b_vllm     # 压测，默认并发 1/4/16/64

# 换 FP8 版本再测一遍做对比
scripts/12_stop.sh
scripts/10_serve_vllm.sh qwen3.6-27b-fp8
scripts/30_bench.sh qwen3.6-27b-fp8_vllm

# 长上下文
scripts/30_bench.sh qwen3.6-27b-fp8_vllm_8k --input-len 8192 --output-len 512 --concurrency 1,8,32
```

压测结果在 `results/<时间>_<标签>/`，汇总表在 `results/SUMMARY.md`。

## 5. 从自己电脑调用（SSH 隧道）

服务默认只监听 `127.0.0.1`，不对公网开放。在自己电脑上开一个隧道：

```bash
ssh -N -L 8000:127.0.0.1:8000 root@<机器IP>
```

然后客户端（Codex、脚本等）的 Base URL 填 `http://localhost:8000/v1`，模型名填预设里的 `SERVED_NAME`（例如 `qwen3.6-27b`）。

如果一定要对公网开放：`.env` 里设 `HOST=0.0.0.0`，并且**必须**设置 `API_KEY`（脚本会检查，没设就拒绝启动）。

## 6. 把结果拿回来

机器上不放 GitHub 凭证，把结果拷回自己电脑再提交：

```bash
# 在自己电脑上
scp -r root@<机器IP>:~/amd-mi300x-llm-serving/results/* ./results/
python3 bench/summarize.py
git add results && git commit -m "Add benchmark results" && git push
```

## 7. 收工（最重要）

1. `scripts/12_stop.sh` 停掉模型服务
2. 需要保留环境的话：在控制台打开这台机器 → Snapshots → 拍快照（快照按存储量另外计费，不需要就别留）
3. 控制台 → 机器 → **Destroy**（删除）
4. 回到机器列表确认已经没有了
5. 在 `credit-log.md` 记下删除时间和这次做了什么
