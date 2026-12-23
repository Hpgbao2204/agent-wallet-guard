#!/usr/bin/env bash
# Prints the GiB on disk below a directory (default /datastore/$USER). Counts hidden files, and hard links once.
set -euo pipefail
cd "${1:-/datastore/$USER}"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
export t
# The first find lists everything down to depth 3; directories at depth 3 are scanned in parallel.
find . -maxdepth 3 -ignore_readdir_race \( -type d -path './*/*/*' -fprint0 "$t/dirs" -o -printf '%i %b\n' \) > "$t/top" 2>/dev/null || true
xargs -0 -a "$t/dirs" -P 12 -n 2 bash -c 'find "$@" -ignore_readdir_race -printf "%i %b\n" > "$t/n$$" 2>/dev/null || true' _
cat "$t/top" "$t"/n* | awk '!s[$1]++ {b += $2} END {if (!NR) exit 1; printf "%.1f\n", b * 512 / 2^30}'
