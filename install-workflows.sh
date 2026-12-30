#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
SRC="$ROOT/.github/workflows-pending"
DST="$ROOT/.github/workflows"
mkdir -p "$DST"
shopt -s nullglob
files=("$SRC"/*.yml "$SRC"/*.yaml)
if [ "${#files[@]}" -eq 0 ]; then
  echo "no pending workflows to install in $SRC"
  exit 0
fi
for f in "${files[@]}"; do
  cp "$f" "$DST/$(basename "$f")"
  echo "installed .github/workflows/$(basename "$f")"
done
