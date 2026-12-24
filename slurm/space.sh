#!/usr/bin/env bash
# Prints the GiB on disk below a directory (default /datastore/$USER). Counts hidden files, and hard links once.
# Without an argument, a count of the last 24 hours in $AWG_HOME/space.txt (epoch, GiB) replaces the scan, which can take an hour.
# A new scan: rm $AWG_HOME/space.txt
set -euo pipefail
start=$(date +%s)
cache=
if [ $# -eq 0 ]; then
  cache=${AWG_HOME:-/datastore/$USER/awg}/space.txt
  if [ -f "$cache" ]; then
    awk -v n="$start" 'NR == 1 && NF == 2 && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+\.[0-9]+$/ && n >= $1 && n - $1 < 86400 {print $2; ok = 1} END {exit !ok}' "$cache" && exit 0
  fi
fi
cd "${1:-/datastore/$USER}"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
export t
# The first find lists everything down to depth 3; directories at depth 3 are scanned in parallel.
find . -maxdepth 3 -ignore_readdir_race \( -type d -path './*/*/*' -fprint0 "$t/dirs" -o -printf '%i %b\n' \) > "$t/top" 2>/dev/null || true
xargs -0 -a "$t/dirs" -P 12 -n 2 bash -c 'find "$@" -ignore_readdir_race -printf "%i %b\n" > "$t/n$$" 2>/dev/null || true' _
used=$(cat "$t/top" "$t"/n* | awk '!s[$1]++ {b += $2} END {if (!NR) exit 1; printf "%.1f\n", b * 512 / 2^30}')
if [ -n "$cache" ]; then echo "$start $used" > "$cache.$$" && mv "$cache.$$" "$cache"; fi
echo "$used"
