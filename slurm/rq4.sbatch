#!/usr/bin/env bash
#SBATCH --job-name=awg_rq4
#SBATCH --account=uit
#SBATCH --partition=normal
#SBATCH --gres=gpu:2g.35gb:1
#SBATCH --cpus-per-task=8
#SBATCH --mem=60G
#SBATCH --time=08:00:00
#SBATCH --output=logs/%x-%j.log
# The weights have 4 bits, so that every model fits into 35 GB.
# One model: download, serve, run the tasks, delete the weights. Usage: sbatch slurm/rq4.sbatch <model key> [arguments of agents.run]
set -euo pipefail
cd "$SLURM_SUBMIT_DIR"
: "${AWG_HOME:=/datastore/$USER/awg}"
key=$1; shift
extra='{}'
case $key in
  gpt-oss-20b) id=openai/gpt-oss-20b; args="--tool-call-parser openai --reasoning-parser openai_gptoss" ;;
  qwen3.6-35b) id=QuantTrio/Qwen3.6-35B-A3B-AWQ; args="--tool-call-parser qwen3_coder --reasoning-parser qwen3"; extra='{"chat_template_kwargs": {"enable_thinking": false}}' ;;
  gemma-4-31b) id=RedHatAI/gemma-4-31B-it-NVFP4; args="--tool-call-parser gemma4 --reasoning-parser gemma4 --chat-template $AWG_HOME/gemma4.jinja --language-model-only --max-model-len auto --gpu-memory-utilization 0.96" ;;
  mistral-3.2-24b) id=RedHatAI/Mistral-Small-3.2-24B-Instruct-2506-NVFP4; args="--tool-call-parser mistral --tokenizer-mode mistral --language-model-only --tool-parser-plugin $PWD/slurm/mistral_names.py" ;;
  *) echo "unknown model $key"; exit 1 ;;
esac
. "$AWG_HOME/venv/bin/activate"
export HF_HOME=$AWG_HOME/hf-$key ANVIL=$PWD/.tools/anvil-static VLLM_CACHE_ROOT=$AWG_HOME/vllm-cache
used=$(bash slurm/space.sh) || { echo "stop: the disk use could not be measured"; exit 1; }
echo "disk use before the download: $used GiB"
awk -v u="$used" 'BEGIN {exit !(u > 0 && u + 30 <= 300)}' || { echo "stop: $used GiB in use, and 30 GiB more would exceed 300 GiB"; exit 1; }
server=
trap 'kill $server 2>/dev/null || true; wait 2>/dev/null || true; rm -rf "$HF_HOME"' EXIT
port=$((20000 + SLURM_JOB_ID % 20000))
vllm serve "$id" --host 127.0.0.1 --port $port --max-model-len 24576 --gpu-memory-utilization 0.92 \
  --enable-auto-tool-choice --enable-prefix-caching --max-num-seqs 16 $args > "logs/vllm-$key-$SLURM_JOB_ID.log" 2>&1 &
server=$!
# A start took more than an hour when the shared disk was slow, so the wait is up to 2.5 hours.
ready=
for _ in $(seq 900); do
  curl -sf "http://127.0.0.1:$port/v1/models" > /dev/null && { ready=1; break; }
  kill -0 $server || { tail -50 "logs/vllm-$key-$SLURM_JOB_ID.log"; exit 1; }
  sleep 10
done
[ -n "$ready" ] || { echo "stop: the server did not start in 2.5 hours"; exit 1; }
run() { python -m agents.run --agent llm --name "$key" --url "http://127.0.0.1:$port/v1" --extra "$extra" --workers 16 "$@"; }
# A sample of 40 jobs must pass the check before the full set runs on the same server.
run --limit 40 --days 1 --out results/rq4-smoke
python slurm/check.py "results/rq4-smoke/$key.jsonl"
run "$@"
