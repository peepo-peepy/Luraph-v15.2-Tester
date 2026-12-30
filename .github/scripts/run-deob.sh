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
OUT_DIR="$ROOT_DIR/build/libs"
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

# cfg_json is fully optional: only passed when non-empty.
# no fallback, no default, no prompt — the engine runs clean without it.
if [ -n "$CFG_JSON" ]; then
  printf '%s' "$CFG_JSON" > "$WORK_DIR/cfg.json"
  ARGS+=(--cfg-json "@$WORK_DIR/cfg.json")
  echo "==> cfg_json supplied, using $WORK_DIR/cfg.json"
else
  echo "==> no cfg_json supplied, running engine without --cfg-json"
fi

(
  cd engine
  node deob.js "$WORK_DIR/input.luau" "${ARGS[@]}"
) 2>&1 | tee "$LOG_DIR/deob.log"

echo "==> done"
echo "primary output: $OUT_DIR/${OUTPUT_NAME}.lua"
ls -lh "$OUT_DIR" || true
