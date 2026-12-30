#!/usr/bin/env bash
# install-workflows.sh
#
# Moves .github/workflows-pending/*.yml into .github/workflows/.
# Run this from your local clone, then push from a machine whose git
# credential has `workflow` scope (or use the GitHub web UI to copy).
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
echo
echo "if your push is rejected with 'without workflow scope', either:"
echo "  - push from a machine with a workflow-scoped PAT, or"
echo "  - open GitHub web UI -> Add file -> Create new file -> paste contents"
