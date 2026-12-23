#!/usr/bin/env bash
# RQ3: replay of swaps, and gas of the hook. For gas, every call runs as its own transaction, so storage starts cold.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p results/rq3
.tools/forge test --use .tools/solc-0.8.28 --isolate --match-contract GasTest
PY=.venv/bin/python
$PY analysis/fetch_swaps.py 2026-11-01 28
$PY analysis/rq3.py
$PY analysis/plot_rq3.py
