#!/usr/bin/env bash
# Unit, property, and end-to-end tests. The attack campaign has its own script.
set -euo pipefail
cd "$(dirname "$0")/.."
.tools/forge test --use .tools/solc-0.8.28 --no-match-contract 'CampaignTest|GasTest'
.venv/bin/python analysis/check_meter.py
