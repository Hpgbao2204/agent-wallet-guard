#!/usr/bin/env bash
# RQ1: oracle error, calibration, and exposure. Feeds are read again only if dataset/feeds is incomplete.
set -euo pipefail
cd "$(dirname "$0")/.."
PY=.venv/bin/python
$PY analysis/fetch_feeds.py
$PY analysis/fetch_reference.py ETHUSDC BTCUSDC LINKUSDC
$PY analysis/rq1.py
$PY analysis/plot_rq1.py
