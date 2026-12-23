#!/usr/bin/env bash
# RQ3: gas of the hook. Every call runs as its own transaction, so storage starts cold.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p results/rq3
.tools/forge test --use .tools/solc-0.8.28 --isolate --match-contract GasTest
