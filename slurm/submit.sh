#!/usr/bin/env bash
# slurm/submit.sh [model key ...]   the models (default: all), one after the other, behind every dv_* job that is in the queue now
# One GPU slice and one set of weights are in use at a time. Each job checks a sample of 40 jobs before the full set.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p logs
[ $# -gt 0 ] || set -- gpt-oss-20b qwen3.6-35b gemma-4-31b mistral-3.2-24b
after=$(squeue -u "$USER" -h -o '%F %j' | awk '$2 ~ /^dv_/ {print $1}' | sort -un | paste -sd:)
for m in "$@"; do
  after=$(sbatch --parsable ${after:+--dependency=afterany:$after} slurm/rq4.sbatch "$m")
  echo "$m $after"
done
