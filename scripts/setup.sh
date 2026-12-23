#!/usr/bin/env bash
# Downloads pinned tools and the source code of the deployed baselines. Everything stays inside the repository.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .tools lib vendor out-legacy results
GH=https://github.com
get() { [ -x ".tools/$1" ] || { curl -fsSL "$2" -o ".tools/$1"; chmod +x ".tools/$1"; }; }
if [ ! -x .tools/forge ]; then curl -fsSL "$GH/foundry-rs/foundry/releases/download/v1.5.1/foundry_v1.5.1_linux_amd64.tar.gz" | tar xz -C .tools; fi
get solc-0.8.28 "$GH/ethereum/solidity/releases/download/v0.8.28/solc-static-linux"
get solc-0.6.12 "$GH/ethereum/solidity/releases/download/v0.6.12/solc-static-linux"
get solc-0.7.6 "$GH/ethereum/solidity/releases/download/v0.7.6/solc-static-linux"
npm install --silent --no-audit --no-fund

checkout() { # directory url commit
  if [ ! -d "$1/.git" ]; then
    git init -q "$1"; git -C "$1" remote add origin "$2"
    git -C "$1" fetch -q --depth 1 origin "$3"; git -C "$1" checkout -q FETCH_HEAD
  fi
}
checkout lib/forge-std $GH/foundry-rs/forge-std 429be6ed31a005436cf769b5919680a53d3cefac
checkout vendor/enzyme $GH/enzymefinance/protocol ba3060214226e42892a541db77ef7d4cc9ab54e4
checkout vendor/dhedge $GH/dhedge/V2-Public ec35e7e8749b551c49855af40c81daa766a15852

P=vendor/enzyme/contracts/release/extensions/policy-manager/policies/asset-managers
.tools/solc-0.6.12 --optimize --optimize-runs 200 --bin --overwrite -o out-legacy --allow-paths . \
  openzeppelin-solc-0.6/=node_modules/oz-0.6/ "$P/CumulativeSlippageTolerancePolicy.sol"
.tools/solc-0.7.6 --optimize --optimize-runs 200 --bin --overwrite -o out-legacy --allow-paths . \
  @openzeppelin/v3/contracts/=node_modules/oz-0.7/ vendor/dhedge/contracts/utils/SlippageAccumulator.sol
ls out-legacy | grep -E '^(CumulativeSlippage|SlippageAccumulator)'
python3 -m venv .venv 2>/dev/null || true
.venv/bin/pip install -q -r requirements.txt
echo "setup done"
