#!/usr/bin/env bash
# gen.sh — scaffold the Luraph v15.2 URL deobfuscation workflow.
# Usage: ./gen.sh [target-directory]
set -euo pipefail

TARGET_DIR="${1:-$PWD}"
TARGET_DIR="$(cd "$TARGET_DIR" && pwd)"
WF_STAGING_DIR="$TARGET_DIR/.github/workflows-pending"
SCRIPT_DIR="$TARGET_DIR/.github/scripts"

mkdir -p "$WF_STAGING_DIR" "$SCRIPT_DIR"
echo "==> scaffolding into $TARGET_DIR"

# Keep the generated copies aligned with the active repository components.
if [ ! -f "$TARGET_DIR/.github/workflows/deobfuscate.yml" ]; then
  echo "::error::active .github/workflows/deobfuscate.yml is missing"
  exit 1
fi
if [ ! -f "$SCRIPT_DIR/run-deob.sh" ]; then
  echo "::error::runner .github/scripts/run-deob.sh is missing"
  exit 1
fi

cp "$TARGET_DIR/.github/workflows/deobfuscate.yml" "$WF_STAGING_DIR/deobfuscate.yml"
echo "  staged $WF_STAGING_DIR/deobfuscate.yml"

cat > "$TARGET_DIR/install-workflows.sh" <<'INSTALL_EOF'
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
INSTALL_EOF
chmod +x "$TARGET_DIR/install-workflows.sh"

cat > "$WF_STAGING_DIR/README.md" <<'README_EOF'
# Pending workflows

The workflow copy here is staged for review. The active workflow is in
.github/workflows/deobfuscate.yml.

To install staged workflow files locally, run:

    ./install-workflows.sh
    git add .github/workflows
    git commit -m "install workflows"
    git push
README_EOF

cat > "$TARGET_DIR/README.md" <<'README_EOF'
# Luraph v15.2 Deobfuscator

Runs the Luraph v15.2 engine against a raw Lua/Luau URL using GitHub Actions.

## Run

Open Actions, choose "Luraph v15.2 Deobfuscate from URL", and select
"Run workflow".

The workflow writes primary output to build/libs/ and uploads work/,
build/, and logs/ as an Actions artifact.

## Inputs

- script_url: raw URL of the input Lua/Luau file (required)
- output_name: output basename (default: deobfuscated)
- engine_ref: engine repository ref (default: main)
- depth: nested VM layers (default: 4)
- engine_timeout: per-run timeout in seconds (default: 300)
- devirt_root_seq: prototype sequence to lift (default: 29)
- devirt_rounds: devirtualizer rounds (default: 600)
- max_runs: sandbox run attempts (default: 20)
- cfg_json: optional sandbox configuration JSON
- commit_back: commit build/libs/ output to this branch (default: true)

The workflow requires Actions to have repository contents write permission
for commit-back. The output commit stages only build/libs/.
README_EOF

cat <<DONE

==> scaffolding complete

generated:
  $WF_STAGING_DIR/deobfuscate.yml
  $WF_STAGING_DIR/README.md
  $SCRIPT_DIR/run-deob.sh (existing active runner)
  $TARGET_DIR/install-workflows.sh
  $TARGET_DIR/README.md

DONE
