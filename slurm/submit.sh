#!/usr/bin/env bash
# slurm/submit.sh all   a smoke test (one model on 40 jobs), then all models, one after the other
# The smoke test waits for every dv_* job that is in the queue now. The models run only if slurm/check.py accepts the smoke test.
# One GPU slice and one set of weights are in use at a time.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p logs
[ "${1:-}" = all ] || { echo "usage: $0 all"; exit 1; }
first=$(squeue -u "$USER" -h -o '%F %j' | awk '$2 ~ /^dv_/ {print $1}' | sort -un | paste -sd:)
smoke=$(sbatch --parsable ${first:+--dependency=afterany:$first} slurm/rq4.sbatch gpt-oss-20b --limit 40 --days 1 --out results/rq4-smoke)
echo "smoke $smoke after ${first:-nothing}"
previous=
for m in gpt-oss-20b qwen3.6-35b gemma-4-31b mistral-3.2-24b; do
  previous=$(sbatch --parsable --dependency=afterok:$smoke${previous:+,afterany:$previous} slurm/rq4.sbatch $m)
  echo "$m $previous"
done
