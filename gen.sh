#!/usr/bin/env bash
# gen.sh — scaffold Lua/Luau deobfuscator GitHub Action with Prometheus Medium fallback
# Generates:
#   .github/workflows-pending/deobfuscate.yml
#   .github/workflows-pending/README.md
#   .github/scripts/run-deob.sh
#   install-workflows.sh
#   README.md
set -euo pipefail

TARGET_DIR="${1:-$PWD}"
TARGET_DIR="$(cd "$TARGET_DIR" && pwd)"

WF_DIR="$TARGET_DIR/.github/workflows-pending"
SCRIPT_DIR="$TARGET_DIR/.github/scripts"

mkdir -p "$WF_DIR" "$SCRIPT_DIR"
echo "==> scaffolding into $TARGET_DIR"

# ---------------------------------------------------------------------------
# 1. workflow
# ---------------------------------------------------------------------------
cat > "$WF_DIR/deobfuscate.yml" <<'YAML_EOF'
name: Lua/Luau Deobfuscate from URL

on:
  workflow_dispatch:
    inputs:
      script_url:
        description: "Raw URL of the obfuscated .lua/.luau file"
        required: true
        type: string

      obfuscator:
        description: "auto | luraph | prometheus"
        required: false
        default: "auto"
        type: string

      output_name:
        description: "Base name for the output file"
        required: false
        default: "deobfuscated"
        type: string

      engine_ref:
        description: "Luraph engine ref — pin to a commit SHA"
        required: false
        default: "main"
        type: string

      prometheus_ref:
        description: "Prometheus engine ref — pin to a commit SHA"
        required: false
        default: "main"
        type: string

      dumper_ref:
        description: "Prometheus-WeAre-Devs-Dumper ref — pin to a commit SHA"
        required: false
        default: "main"
        type: string

      depth:
        description: "Luraph nested VM layers to follow"
        required: false
        default: "4"
        type: string

      engine_timeout:
        description: "Seconds per run (Prometheus converts to ms internally)"
        required: false
        default: "300"
        type: string

      devirt_root_seq:
        description: "Luraph DEVIRT_ROOT_SEQ — proto seq, e.g. 29 or 33,29,32"
        required: false
        default: "29"
        type: string

      devirt_rounds:
        description: "Luraph devirtualizer rounds"
        required: false
        default: "600"
        type: string

      max_runs:
        description: "Luraph sandbox attempts"
        required: false
        default: "20"
        type: string

      cfg_json:
        description: 'Luraph sandbox config JSON, optional'
        required: false
        default: ""
        type: string

      commit_back:
        description: "Commit build/libs/ output back to the repository"
        required: false
        default: true
        type: boolean

permissions:
  contents: write

concurrency:
  group: lua-deob-${{ github.ref }}
  cancel-in-progress: true

jobs:
  deobfuscate:
    name: Fetch raw URL -> deobfuscate
    runs-on: ubuntu-latest
    timeout-minutes: 60

    steps:
      - name: Checkout workflow repo
        uses: actions/checkout@v4
        with:
          fetch-depth: 0
          persist-credentials: true

      - name: Checkout Luraph v15.2 engine
        uses: actions/checkout@v4
        with:
          repository: yooohubyooodev-serverscript/Luraph-v15.2-Deobfuscator
          ref: ${{ inputs.engine_ref }}
          path: engine
          fetch-depth: 1

      - name: Checkout Prometheus deobfuscator (biggesttard)
        uses: actions/checkout@v4
        with:
          repository: biggesttard/prometheus-deobfuscator
          ref: ${{ inputs.prometheus_ref }}
          path: engine-prometheus
          fetch-depth: 1

      - name: Checkout Prometheus-WeAre-Devs-Dumper (Medium fallback)
        uses: actions/checkout@v4
        with:
          repository: hutaoshusband/Prometheus-WeAre-Devs-Dumper
          ref: ${{ inputs.dumper_ref }}
          path: dumper-medium
          fetch-depth: 1

      - name: Install Lua 5.1 for dumper
        run: |
          sudo apt-get update
          sudo apt-get install -y lua5.1
          lua5.1 -v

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
          OBFUSCATOR: ${{ inputs.obfuscator }}
          OUTPUT_NAME: ${{ inputs.output_name }}
          DEPTH: ${{ inputs.depth }}
          ENGINE_TIMEOUT: ${{ inputs.engine_timeout }}
          DEVIRT_ROOT_SEQ: ${{ inputs.devirt_root_seq }}
          DEVIRT_ROUNDS: ${{ inputs.devirt_rounds }}
          MAX_RUNS: ${{ inputs.max_runs }}
          CFG_JSON: ${{ inputs.cfg_json }}
          PYTHON_BIN: python3
        run: bash .github/scripts/run-deob.sh

      - name: Commit deobfuscated output to repo
        if: ${{ always() && inputs.commit_back == true }}
        run: |
          set -euo pipefail

          if [ ! -d build/libs ]; then
            echo "build/libs/ does not exist — nothing to commit"
            exit 0
          fi

          if ! ls build/libs/*.lua >/dev/null 2>&1; then
            echo "build/libs/ has no .lua files — nothing to commit"
            exit 0
          fi

          git config user.name  "spinach-bot"
          git config user.email "spinach-bot@users.noreply.github.com"

          git add -A -- build/libs/

          if git diff --cached --quiet; then
            echo "no changes in build/libs/ — already up to date"
            exit 0
          fi

          git commit -m "chore: deobfuscated output for ${{ inputs.output_name }} [skip ci]"

          git pull --rebase origin "${{ github.ref_name }}" || true

          git push origin "HEAD:${{ github.ref_name }}"

      - name: Upload artifacts
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: lua-deob-${{ github.run_number }}
          path: |
            work/
            build/
            logs/
          if-no-files-found: warn
          retention-days: 14
YAML_EOF

echo "  wrote $WF_DIR/deobfuscate.yml"

# ---------------------------------------------------------------------------
# 2. runner script
# ---------------------------------------------------------------------------
cat > "$SCRIPT_DIR/run-deob.sh" <<'SH_EOF'
#!/usr/bin/env bash
set -euo pipefail

: "${SCRIPT_URL:?script_url is required}"

OUTPUT_NAME="${OUTPUT_NAME:-deobfuscated}"
DEPTH="${DEPTH:-4}"
ENGINE_TIMEOUT="${ENGINE_TIMEOUT:-300}"
CFG_JSON="${CFG_JSON:-}"
DEVIRT_ROOT_SEQ="${DEVIRT_ROOT_SEQ:-29}"
DEVIRT_ROUNDS="${DEVIRT_ROUNDS:-600}"
MAX_RUNS="${MAX_RUNS:-20}"
OBFUSCATOR="${OBFUSCATOR:-auto}"

OUTPUT_NAME="$(printf '%s' "$OUTPUT_NAME" | tr -c 'A-Za-z0-9._-' '_')"
[ -n "$OUTPUT_NAME" ] || OUTPUT_NAME="deobfuscated"

ROOT_DIR="$PWD"
WORK_DIR="$ROOT_DIR/work"
OUT_DIR="$ROOT_DIR/build/libs"
LOG_DIR="$ROOT_DIR/logs"

mkdir -p "$WORK_DIR" "$OUT_DIR" "$LOG_DIR"
echo "==> output dir: $OUT_DIR"
echo "==> obfuscator: $OBFUSCATOR"

echo "==> downloading raw URL"
curl -fL --retry 3 --retry-delay 2 --connect-timeout 30 \
  -o "$WORK_DIR/input.luau" "$SCRIPT_URL" 2>&1 \
  | tee "$LOG_DIR/download.log"

test -s "$WORK_DIR/input.luau"
ls -lh "$WORK_DIR/input.luau"

# ---------------------------------------------------------------------------
# detection
# ---------------------------------------------------------------------------
DETECTED="unknown"

if [ "$OBFUSCATOR" = "auto" ] || [ "$OBFUSCATOR" = "luraph" ]; then
  echo "==> detecting Luraph"
  if (cd engine && node deob.js "$WORK_DIR/input.luau" --detect) 2>&1 \
     | tee "$LOG_DIR/detect-luraph.log" \
     | grep -qi 'luraph'; then
    DETECTED="luraph"
  fi
fi

if [ "$OBFUSCATOR" = "auto" ] || [ "$OBFUSCATOR" = "prometheus" ]; then
  echo "==> detecting Prometheus"
  PROM_FAMILY="$(node -e '
    const fs = require("fs");
    try {
      const { identify } = require("./engine-prometheus/src");
      const src = fs.readFileSync(process.argv[1], "utf8");
      const info = identify(src);
      console.log(info && info.family ? info.family : "none");
    } catch (e) {
      console.log("none");
    }
  ' "$WORK_DIR/input.luau" 2>/dev/null || echo none)"

  echo "    prometheus family: $PROM_FAMILY" | tee "$LOG_DIR/detect-prometheus.log"

  if [ "$PROM_FAMILY" != "none" ]; then
    if [ "$DETECTED" = "luraph" ]; then
      echo "    both detected — keeping luraph unless OBFUSCATOR says otherwise"
    else
      DETECTED="prometheus"
    fi
  fi
fi

if [ "$OBFUSCATOR" = "auto" ] && [ "$DETECTED" = "unknown" ]; then
  echo "    no family match — trying Prometheus engine self-detection"
  DETECTED="prometheus"
fi

if [ "$OBFUSCATOR" != "auto" ]; then
  DETECTED="$OBFUSCATOR"
  echo "==> forced obfuscator: $DETECTED"
fi

echo "==> detected: $DETECTED"

case "$DETECTED" in
  luraph|prometheus) ;;
  *)
    echo "::error::could not detect obfuscator; set obfuscator=luraph or obfuscator=prometheus"
    exit 1
    ;;
esac

# ---------------------------------------------------------------------------
# luraph path
# ---------------------------------------------------------------------------
run_luraph() {
  echo "==> running Luraph v15.2 deobfuscation"
  find engine -maxdepth 2 -type f -newer "$WORK_DIR/input.luau" 2>/dev/null | sort > "$LOG_DIR/before.txt" || true

  ARGS=(
    --debug
    --depth "$DEPTH"
    --timeout "$ENGINE_TIMEOUT"
    --devirt-rounds "$DEVIRT_ROUNDS"
    --max-runs "$MAX_RUNS"
    -o "$OUT_DIR/${OUTPUT_NAME}.lua"
  )

  if [ -n "$DEVIRT_ROOT_SEQ" ]; then
    export DEVIRT_ROOT_SEQ
    echo "==> DEVIRT_ROOT_SEQ=$DEVIRT_ROOT_SEQ"
  fi

  if [ -n "$CFG_JSON" ]; then
    printf '%s' "$CFG_JSON" > "$WORK_DIR/cfg.json"
    ARGS+=(--cfg-json "@$WORK_DIR/cfg.json")
    echo "==> cfg_json supplied"
  else
    echo "==> no cfg_json supplied, running engine without --cfg-json"
  fi

  (cd engine && node deob.js "$WORK_DIR/input.luau" "${ARGS[@]}") 2>&1 \
    | tee "$LOG_DIR/deob.log" \
    || echo "::warning::Luraph engine exited non-zero, continuing to harvest outputs"
}

# ---------------------------------------------------------------------------
# Lua quote normalizer — single-quoted strings → double-quoted
# respects line comments, block comments, and long strings
# ---------------------------------------------------------------------------
normalize_lua_quotes() {
  local src="$1"
  local dst="$2"
  python3 - "$src" "$dst" <<'PY'
import re, sys

with open(sys.argv[1], "r", encoding="utf-8", errors="surrogateescape") as f:
    src = f.read()

pattern = re.compile(
    r"""(?P<line_comment>--[^\n]*)
       |(?P<block_comment>--\[(?P<bc_eq>=*)\[.*?\](?P=bc_eq)\])
       |(?P<long_string>\[(?P<ls_eq>=*)\[.*?\](?P=ls_eq)\])
       |(?P<single>'[^'\\]*(?:\\.[^'\\]*)*')
       |(?P<double>"[^"\\]*(?:\\.[^"\\]*)*")
    """,
    re.DOTALL | re.VERBOSE
)

count = 0

def replace(m):
    global count
    if m.group("single"):
        inner = m.group("single")[1:-1]
        inner = inner.replace("\\'", "'")
        inner = re.sub(r'(?<!\\)"', r'\\"', inner)
        count += 1
        return f'"{inner}"'
    return m.group(0)

out = pattern.sub(replace, src)

with open(sys.argv[2], "w", encoding="utf-8", errors="surrogateescape") as f:
    f.write(out)

print(f"normalized {count} single-quoted string(s)")
PY
}

# ---------------------------------------------------------------------------
# Prometheus-WeAre-Devs-Dumper entry point detector
# ---------------------------------------------------------------------------
find_dumper_script() {
  for candidate in deobfuscator.py deobf.py main.py dump.py run.py; do
    if [ -f "$ROOT_DIR/dumper-medium/$candidate" ]; then
      echo "$ROOT_DIR/dumper-medium/$candidate"
      return 0
    fi
  done
  return 1
}

# ---------------------------------------------------------------------------
# prometheus path — normalize, try pdeobf with --force, fall back to dumper
# ---------------------------------------------------------------------------
run_prometheus() {
  echo "==> running Prometheus deobfuscation (biggesttard engine)"
  find engine-prometheus -maxdepth 2 -type f -newer "$WORK_DIR/input.luau" 2>/dev/null | sort > "$LOG_DIR/before-prom.txt" || true

  # Step 1: normalize single-quoted strings. Prometheus post-processors
  # (StyLua et al.) sometimes emit single quotes; pdeobf's shape checker
  # rejects them as "not-a-payload".
  echo "==> normalizing string quotes"
  normalize_lua_quotes "$WORK_DIR/input.luau" "$WORK_DIR/input.normalized.luau" \
    | tee "$LOG_DIR/normalize.log"

  PROM_INPUT="$WORK_DIR/input.luau"
  if [ -s "$WORK_DIR/input.normalized.luau" ] && ! cmp -s "$WORK_DIR/input.luau" "$WORK_DIR/input.normalized.luau"; then
    PROM_INPUT="$WORK_DIR/input.normalized.luau"
    echo "    using normalized input: $PROM_INPUT"
  else
    echo "    input unchanged — running on original"
  fi

  PROM_TIMEOUT_MS=$(( ENGINE_TIMEOUT * 1000 ))

  # Step 2: run pdeobf with --force (bypass shape check) and --verify
  # (validate the lift round-trips)
  rm -f "$OUT_DIR/${OUTPUT_NAME}.lua"
  set +e
  node engine-prometheus/bin/pdeobf.js "$PROM_INPUT" \
    -o "$OUT_DIR/${OUTPUT_NAME}.lua" \
    --timeout "$PROM_TIMEOUT_MS" \
    --force --verify \
    --json --stats \
    2>&1 | tee "$LOG_DIR/deob.log"
  PROM_EXIT=${PIPESTATUS[0]}
  set -e

  if [ "$PROM_EXIT" -eq 0 ] && [ -s "$OUT_DIR/${OUTPUT_NAME}.lua" ]; then
    echo "==> pdeobf succeeded"
    echo "OK" > "$LOG_DIR/prom-status.txt"
    return 0
  fi

  echo "==> pdeobf exited $PROM_EXIT or produced no output — trying dumper fallback"
  rm -f "$OUT_DIR/${OUTPUT_NAME}.lua"

  # Step 3: fallback to the WeAre-Devs dumper for any failure
  if [ -d "$ROOT_DIR/dumper-medium" ]; then
    DUMPER_SCRIPT=""
    if DUMPER_SCRIPT="$(find_dumper_script)"; then
      echo "    using dumper: $DUMPER_SCRIPT"
      DUMPER_OUTPUT="${PROM_INPUT}.deobf.lua"
      rm -f "$DUMPER_OUTPUT" "${PROM_INPUT}.report.txt"
      set +e
      (
        cd "$ROOT_DIR/dumper-medium"
        timeout 300 python3 "$DUMPER_SCRIPT" "$PROM_INPUT"
      ) 2>&1 | tee "$LOG_DIR/dumper-medium.log"
      DUMPER_EXIT=${PIPESTATUS[0]}
      set -e

      if [ -s "$DUMPER_OUTPUT" ]; then
        cp "$DUMPER_OUTPUT" "$OUT_DIR/${OUTPUT_NAME}.lua"
        if [ "$DUMPER_EXIT" -ne 0 ]; then
          echo "::warning::dumper returned $DUMPER_EXIT but produced a non-empty reconstruction"
        fi
        echo "==> dumper fallback succeeded"
        echo "OK_DUMPER_FALLBACK" > "$LOG_DIR/prom-status.txt"
        return 0
      fi

      echo "::warning::dumper fallback failed (exit $DUMPER_EXIT)"
      echo "    --- tail of dumper-medium.log ---"
      tail -25 "$LOG_DIR/dumper-medium.log" || true
      echo "    --- end tail ---"
      rm -f "$OUT_DIR/${OUTPUT_NAME}.lua"
    else
      echo "::warning::no dumper entry point found in $ROOT_DIR/dumper-medium/"
      echo "    contents: $(ls -1 "$ROOT_DIR/dumper-medium/" 2>/dev/null | head -20 | tr '\n' ' ')"
    fi
  else
    echo "::warning::dumper-medium checkout missing"
  fi

  # Final classification for the status file
  if grep -qiE 'newproxy|flattened dispatcher|Medium.*not (yet )?solved' "$LOG_DIR/deob.log"; then
    echo "::warning::Prometheus Medium — both engines failed; see logs/dumper-medium.log"
    echo "MEDIUM_UNSUPPORTED" > "$LOG_DIR/prom-status.txt"
    return 0
  fi

  if grep -qiE 'single-quoted string|not-a-payload|unsupported payload' "$LOG_DIR/deob.log"; then
    echo "::warning::shape-check rejection — quote normalization did not help; try --legacy"
    echo "SHAPE_CHECK_FAILED" > "$LOG_DIR/prom-status.txt"
    return 0
  fi

  echo "::error::Prometheus deobfuscation failed (exit $PROM_EXIT)"
  echo "FAILED" > "$LOG_DIR/prom-status.txt"
  return 1
}

case "$DETECTED" in
  luraph)     run_luraph ;;
  prometheus) run_prometheus ;;
esac

# ---------------------------------------------------------------------------
# harvest
# ---------------------------------------------------------------------------
echo "==> harvest: ensure build/libs has at least one .lua"
if ! ls "$OUT_DIR"/*.lua >/dev/null 2>&1; then
  echo "  no .lua in $OUT_DIR after engine run — searching engine dirs for new files"
  find engine engine-prometheus dumper-medium \
    -type f \( -name '*.lua' -o -name '*.luau' \) \
    -newer "$WORK_DIR/input.luau" \
    -exec cp -v {} "$OUT_DIR/" \; 2>&1 | tee -a "$LOG_DIR/deob.log" || true
fi

echo "==> build/libs contents:"
ls -lh "$OUT_DIR" || true

if ! ls "$OUT_DIR"/*.lua >/dev/null 2>&1; then
  echo "::warning::no .lua produced — check logs/deob.log and logs/dumper-medium.log"
fi

# ---------------------------------------------------------------------------
# proto weight table (Luraph only)
# ---------------------------------------------------------------------------
PROTOS_JSON="$OUT_DIR/${OUTPUT_NAME}.lua.protos.json"
if [ -f "$PROTOS_JSON" ]; then
  python3 - "$PROTOS_JSON" > "$LOG_DIR/root_seq.txt" <<'PY' || true
import json, sys
data = json.load(open(sys.argv[1]))
protos = data.get("protos", {})
rows = []
for pid, p in protos.items():
    seq = p.get("__seq")
    w = p.get("W", 0)
    rows.append((w, seq, pid))
rows.sort(reverse=True)
print(f"{'W':>6}  {'seq':>4}  {'proto_id':<10}")
print(f"{'-'*26}")
for w, seq, pid in rows:
    print(f"{w:>6}  {seq:>4}  {pid:<10}")
PY
  echo "==> proto weights (top 10) in $LOG_DIR/root_seq.txt:"
  head -12 "$LOG_DIR/root_seq.txt" || true
fi

echo "==> done"
SH_EOF

chmod +x "$SCRIPT_DIR/run-deob.sh"
echo "  wrote $SCRIPT_DIR/run-deob.sh"

# ---------------------------------------------------------------------------
# 3. install helper
# ---------------------------------------------------------------------------
cat > "$TARGET_DIR/install-workflows.sh" <<'INSTALL_EOF'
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
INSTALL_EOF

chmod +x "$TARGET_DIR/install-workflows.sh"
echo "  wrote $TARGET_DIR/install-workflows.sh"

# ---------------------------------------------------------------------------
# 4. staging README
# ---------------------------------------------------------------------------
cat > "$WF_DIR/README.md" <<'WREADME_EOF'
# Pending workflows

Install once:

```bash
./install-workflows.sh
git add .github/workflows
git commit -m "install workflows"
git push
