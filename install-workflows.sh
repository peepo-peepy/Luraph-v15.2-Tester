#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SRC="$ROOT/.github/workflows-pending"
DST="$ROOT/.github/workflows"

mkdir -p "$DST"

shopt -s nullglob
files=("$SRC"/*.yml "$SRC"/*.yaml)
if [ ${#files[@]} -eq 0 ]; then
  echo "no pending workflows to install in $SRC"
  exit 0
fi

for f in "${files[@]}"; do
  base="$(basename "$f")"
  cp "$f" "$DST/$base"
  echo "installed .github/workflows/$base"
done

echo
echo "next:"
echo "  git add .github/workflows"
echo "  git commit -m 'install workflows'"
echo "  git push"
