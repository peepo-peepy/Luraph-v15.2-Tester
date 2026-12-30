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
