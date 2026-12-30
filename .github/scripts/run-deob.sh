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

OUTPUT_NAME="$(printf '%s' "$OUTPUT_NAME" | tr -c 'A-Za-z0-9._-' '_')"
[ -n "$OUTPUT_NAME" ] || OUTPUT_NAME="deobfuscated"

ROOT_DIR="$PWD"
WORK_DIR="$ROOT_DIR/work"
OUT_DIR="$ROOT_DIR/build/libs"
LOG_DIR="$ROOT_DIR/logs"

mkdir -p "$WORK_DIR" "$OUT_DIR" "$LOG_DIR"
echo "==> output dir: $OUT_DIR"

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

echo "==> snapshot engine/ before run"
find engine -maxdepth 2 -type f -newer "$WORK_DIR/input.luau" 2>/dev/null | sort > "$LOG_DIR/before.txt" || true

echo "==> running full deobfuscation"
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

(
  cd engine
  node deob.js "$WORK_DIR/input.luau" "${ARGS[@]}"
) 2>&1 | tee "$LOG_DIR/deob.log" || echo "::warning::engine exited non-zero, continuing to harvest outputs"

echo "==> harvest: ensure build/libs has at least one .lua"
if ! ls "$OUT_DIR"/*.lua >/dev/null 2>&1; then
  echo "  no .lua in $OUT_DIR after engine run — searching engine/ for new files"
  find engine -type f \( -name '*.lua' -o -name '*.luau' \) -newer "$WORK_DIR/input.luau" \
    -exec cp -v {} "$OUT_DIR/" \; 2>&1 | tee -a "$LOG_DIR/deob.log" || true
fi

echo "==> build/libs contents:"
ls -lh "$OUT_DIR" || true

if ! ls "$OUT_DIR"/*.lua >/dev/null 2>&1; then
  echo "::error::no .lua produced — check logs/deob.log"
  exit 1
fi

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
