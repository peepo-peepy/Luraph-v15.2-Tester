#!/usr/bin/env bash
# gen.sh — scaffold Luraph v15.2 GitHub Action deobfuscator
#
# Usage:
#   chmod +x gen.sh
#   ./gen.sh                 # scaffolds into current dir
#   ./gen.sh /path/to/repo   # scaffolds into a target dir
#
# Idempotent: re-running overwrites the generated files only.

set -euo pipefail

TARGET_DIR="${1:-$PWD}"
TARGET_DIR="$(cd "$TARGET_DIR" && pwd)"

WF_DIR="$TARGET_DIR/.github/workflows"
SCRIPT_DIR="$TARGET_DIR/.github/scripts"

mkdir -p "$WF_DIR" "$SCRIPT_DIR"

echo "==> scaffolding into $TARGET_DIR"

# ---------------------------------------------------------------------------
# 1. workflow
# ---------------------------------------------------------------------------
cat > "$WF_DIR/deobfuscate.yml" <<'EOF'
name: Luraph v15.2 Deobfuscate from URL

on:
  workflow_dispatch:
    inputs:
      script_url:
        description: "Raw URL of the obfuscated .lua/.luau file"
        required: true
        type: string

      output_name:
        description: "Base name for the output file"
        required: false
        default: "deobfuscated"
        type: string

      engine_ref:
        description: "Engine repo ref — pin to a commit SHA for reproducibility"
        required: false
        default: "main"
        type: string

      depth:
        description: "Nested VM layers to follow"
        required: false
        default: "4"
        type: string

      engine_timeout:
        description: "Seconds per sandbox run"
        required: false
        default: "300"
        type: string

      cfg_json:
        description: 'Optional sandbox config JSON, e.g. {"__superz_game_id":123}'
        required: false
        default: ""
        type: string

permissions:
  contents: read

concurrency:
  group: luraph-deob-${{ github.ref }}
  cancel-in-progress: true

jobs:
  deobfuscate:
    name: Fetch raw URL -> deobfuscate
    runs-on: ubuntu-latest
    timeout-minutes: 60

    steps:
      - name: Checkout workflow repo
        uses: actions/checkout@v4

      - name: Checkout Luraph v15.2 engine
        uses: actions/checkout@v4
        with:
          repository: yooohubyooodev-serverscript/Luraph-v15.2-Deobfuscator
          ref: ${{ inputs.engine_ref }}
          path: engine
          fetch-depth: 1

      - name: Setup Node.js
        uses: actions/setup-node@v4
        with:
          node-version: "20"

      - name: Setup Python
        uses: actions/setup-python@v5
        with:
          python-version: "3.11"

      - name: Build portable Luau binaries
        working-directory: engine
        run: |
          python3 build_luau.py --portable
          chmod +x bin/luau bin/luau-ast
          if [ -f bin/luau-portable ]; then chmod +x bin/luau-portable; fi
          ls -la bin

      - name: Fetch and deobfuscate
        env:
          SCRIPT_URL: ${{ inputs.script_url }}
          OUTPUT_NAME: ${{ inputs.output_name }}
          DEPTH: ${{ inputs.depth }}
          ENGINE_TIMEOUT: ${{ inputs.engine_timeout }}
          CFG_JSON: ${{ inputs.cfg_json }}
          PYTHON_BIN: python3
        run: bash .github/scripts/run-deob.sh

      - name: Upload artifacts
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: luraph-deob-${{ github.run_number }}
          path: |
            work/
            output/
            logs/
          if-no-files-found: warn
          retention-days: 14
EOF

echo "  wrote $WF_DIR/deobfuscate.yml"

# ---------------------------------------------------------------------------
# 2. runner script
# ---------------------------------------------------------------------------
cat > "$SCRIPT_DIR/run-deob.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

: "${SCRIPT_URL:?script_url is required}"

OUTPUT_NAME="${OUTPUT_NAME:-deobfuscated}"
DEPTH="${DEPTH:-4}"
ENGINE_TIMEOUT="${ENGINE_TIMEOUT:-300}"
CFG_JSON="${CFG_JSON:-}"

# sanitize the output base name
OUTPUT_NAME="$(printf '%s' "$OUTPUT_NAME" | tr -c 'A-Za-z0-9._-' '_')"
[ -n "$OUTPUT_NAME" ] || OUTPUT_NAME="deobfuscated"

ROOT_DIR="$PWD"
WORK_DIR="$ROOT_DIR/work"
OUT_DIR="$ROOT_DIR/output"
LOG_DIR="$ROOT_DIR/logs"

mkdir -p "$WORK_DIR" "$OUT_DIR" "$LOG_DIR"

echo "==> downloading raw URL"
curl -fL --retry 3 --retry-delay 2 --connect-timeout 30 \
  -o "$WORK_DIR/input.luau" "$SCRIPT_URL" 2>&1 \
  | tee "$LOG_DIR/download.log"

test -s "$WORK_DIR/input.luau"
ls -lh "$WORK_DIR/input.luau"

echo "==> detecting Luraph version"
(
  cd engine
  node deob.js "$WORK_DIR/input.luau" --detect
) 2>&1 | tee "$LOG_DIR/detect.log" || true

echo "==> running full deobfuscation"
ARGS=(
  --debug
  --depth "$DEPTH"
  --timeout "$ENGINE_TIMEOUT"
  -o "$OUT_DIR/${OUTPUT_NAME}.lua"
)

if [ -n "$CFG_JSON" ]; then
  printf '%s' "$CFG_JSON" > "$WORK_DIR/cfg.json"
  ARGS+=(--cfg-json "@$WORK_DIR/cfg.json")
fi

(
  cd engine
  node deob.js "$WORK_DIR/input.luau" "${ARGS[@]}"
) 2>&1 | tee "$LOG_DIR/deob.log"

echo "==> done"
echo "primary output: $OUT_DIR/${OUTPUT_NAME}.lua"
ls -lh "$OUT_DIR" || true
EOF

chmod +x "$SCRIPT_DIR/run-deob.sh"
echo "  wrote $SCRIPT_DIR/run-deob.sh"

# ---------------------------------------------------------------------------
# 3. README
# ---------------------------------------------------------------------------
cat > "$TARGET_DIR/README.md" <<'EOF'
# Luraph v15.2 Deobfuscator (GitHub Action)

Fetches a raw obfuscated script URL, runs the Luraph v15.2 deobfuscation
pipeline inside a sandboxed Luau runtime, and uploads the lifted Luau plus
side artifacts.

## Usage

1. Push this repo to GitHub.
2. **Actions -> Luraph v15.2 Deobfuscate from URL -> Run workflow**.
3. Fill `script_url` with a raw URL, e.g.:


4. The generated workflow accepts:
   - `script_url`: raw URL to the input script.
   - `output_name`: output filename without the extension.
   - `engine_ref`: engine branch, tag, or commit.
   - `depth`: nested layers to process.
   - `engine_timeout`: timeout per sandbox run.
   - `cfg_json`: optional JSON configuration.

5. Download the workflow artifact from the completed Actions run. It contains
   the downloaded input, generated output, and diagnostic logs when available.

## Generated files

- `.github/workflows/deobfuscate.yml` — manual deobfuscation workflow.
- `.github/scripts/run-deob.sh` — fetch and execution wrapper.
- `README.md` — this usage guide.

Run `./gen.sh` again whenever you want to regenerate these scaffold files.
