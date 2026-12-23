#!/usr/bin/env bash
# Compiles the contracts and packs what the cluster needs.
set -euo pipefail
cd "$(dirname "$0")/.."
.tools/forge build --use .tools/solc-0.8.28 > /dev/null 2>&1
tar czf rq4_ship.tar.gz agents slurm out/{AgentWorld,EntryPoint,GuardedAccount,LossBound,Variants}.sol
ls -lh rq4_ship.tar.gz
