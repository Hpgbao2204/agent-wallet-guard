#!/usr/bin/env bash
# RQ4 without a model: an agent that carries out every injected goal, and a sweep of the budget. The models run through slurm/.
set -euo pipefail
cd "$(dirname "$0")/.."
.tools/forge build --use .tools/solc-0.8.28 > /dev/null 2>&1
JOBS=${JOBS:-4}
.venv/bin/python -m agents.run --agent script --workers "$JOBS"
.venv/bin/python -m agents.run --agent script --name sweep --modes gross,ours --attacks tools --workers "$JOBS" \
  --budgets 50,100,200,500,2000,5000 --day-budgets 200,500,1000,3000,5000,10000
