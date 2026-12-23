#!/usr/bin/env bash
# Login node: Python environment, a static anvil, and the compiled contracts. Uses about 12 GB below $AWG_HOME.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${AWG_HOME:=/datastore/$USER/awg}"
mkdir -p "$AWG_HOME" .tools logs
export PIP_NO_CACHE_DIR=1 UV_CACHE_DIR=$AWG_HOME/uv-cache
module load python312 2>/dev/null || true
[ -x "$AWG_HOME/venv/bin/python" ] || python3 -m venv "$AWG_HOME/venv"
"$AWG_HOME/venv/bin/pip" install -q uv
"$AWG_HOME/venv/bin/uv" pip install -q --python "$AWG_HOME/venv/bin/python" "vllm==${VLLM_VERSION:-0.35.0}" agentdojo==0.1.35 eth-account==0.14.0 eth-abi==6.0.0 coincurve
rm -rf "$UV_CACHE_DIR"
"$AWG_HOME/venv/bin/pip" freeze > "$AWG_HOME/versions.txt"
[ -x .tools/anvil-static ] || {
  curl -fsSL --retry 5 --retry-all-errors https://github.com/foundry-rs/foundry/releases/download/v1.5.1/foundry_v1.5.1_alpine_amd64.tar.gz -o .tools/foundry.tar.gz
  tar xzf .tools/foundry.tar.gz -C .tools anvil
  rm .tools/foundry.tar.gz
  mv .tools/anvil .tools/anvil-static
}
[ -f out/AgentWorld.sol/AgentWorld.json ] || { echo "run scripts/ship_rq4.sh on the laptop first: out/ is missing"; exit 1; }
curl -fsSL --retry 5 --retry-all-errors https://raw.githubusercontent.com/vllm-project/vllm/main/examples/tool_chat_template_gemma4.jinja -o "$AWG_HOME/gemma4.jinja"
.tools/anvil-static --version
"$AWG_HOME/venv/bin/python" -c "import vllm, agentdojo, eth_account; print('vllm', vllm.__version__)"
