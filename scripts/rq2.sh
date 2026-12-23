#!/usr/bin/env bash
# RQ2: attack library, search, and trades beyond the band. JOBS, SEEDS, and EVALS can be set.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p results/rq2
JOBS=${JOBS:-$(nproc)}; SEEDS=${SEEDS:-10}; export EVALS=${EVALS:-2000}
FORGE=".tools/forge test --use .tools/solc-0.8.28"
.tools/forge build --use .tools/solc-0.8.28 >/dev/null
one() { LIMIT=$1 SEED=$2 $FORGE --match-test "$3" 2>&1 | grep -E '^\[(PASS|FAIL)' | sed "s/^/limit $1 seed $2 /"; }
export -f one; export FORGE
{ for l in 0 1 2 3 4 5 6 7 8; do echo "$l 0 test_attackLibrary"; done
  echo "5 0 test_beyondBand"
  echo "5 0 test_writeDrainCurves"
  echo "5 0 test_writeGasCurves"
  for s in $(seq "$SEEDS"); do for l in 0 1 2 3 4 5; do echo "$l $s test_search"; done; done
} | xargs -P "$JOBS" -L 1 bash -c 'one "$@"' _
.venv/bin/python analysis/plot_rq2.py
