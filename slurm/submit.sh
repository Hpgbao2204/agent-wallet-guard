#!/usr/bin/env bash
# slurm/submit.sh smoke   one model on 40 jobs, a few minutes
# slurm/submit.sh main    all models, one after the other, so that one GPU slice and one set of weights are in use at a time
# Jobs wait on hold until `scontrol release <id>`: the cluster gives every job the same priority, so --nice has no effect.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p logs
case ${1:-} in
  smoke) sbatch --hold slurm/rq4.sbatch gpt-oss-20b --limit 40 --days 1 --out results/rq4-smoke ;;
  main)
    previous=
    for m in gpt-oss-20b qwen3.6-35b gemma-4-31b mistral-3.2-24b; do
      previous=$(sbatch --parsable --hold ${previous:+--dependency=afterany:$previous} slurm/rq4.sbatch $m)
      echo "$m $previous"
    done ;;
  *) echo "usage: $0 smoke|main"; exit 1 ;;
esac
