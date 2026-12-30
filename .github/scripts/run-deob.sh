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
# prometheus path — biggesttard engine first, Medium fallback to dumper
# ---------------------------------------------------------------------------
run_prometheus() {
  echo "==> running Prometheus deobfuscation (biggesttard engine)"
  find engine-prometheus -maxdepth 2 -type f -newer "$WORK_DIR/input.luau" 2>/dev/null | sort > "$LOG_DIR/before-prom.txt" || true

  PROM_TIMEOUT_MS=$(( ENGINE_TIMEOUT * 1000 ))

  set +e
  node engine-prometheus/bin/pdeobf.js "$WORK_DIR/input.luau" \
    -o "$OUT_DIR/${OUTPUT_NAME}.lua" \
    --timeout "$PROM_TIMEOUT_MS" \
    --json --stats \
    2>&1 | tee "$LOG_DIR/deob.log"
  PROM_EXIT=${PIPESTATUS[0]}
  set -e

  if [ "$PROM_EXIT" -ne 0 ]; then
    # Medium signature: newproxy cells inside a flattened dispatcher.
    if grep -qiE 'newproxy|flattened dispatcher|Medium.*not (yet )?solved|not.*Medium' "$LOG_DIR/deob.log"; then
      echo "::warning::Prometheus Medium detected — biggesttard engine cannot lift it"
      echo "MEDIUM_UNSUPPORTED" > "$LOG_DIR/prom-status.txt"
      rm -f "$OUT_DIR/${OUTPUT_NAME}.lua"

      echo "==> trying Medium fallback: Prometheus-WeAre-Devs-Dumper"
      if [ -d "$ROOT_DIR/dumper-medium" ] && [ -f "$ROOT_DIR/dumper-medium/deobfuscator.py" ]; then
        DUMPER_OUTPUT="$WORK_DIR/input.luau.deobf.lua"
        rm -f "$DUMPER_OUTPUT" "$WORK_DIR/input.luau.report.txt"

        set +e
        (
          cd "$ROOT_DIR/dumper-medium"
          python3 deobfuscator.py "$WORK_DIR/input.luau"
        ) 2>&1 | tee "$LOG_DIR/dumper-medium.log"
        DUMPER_EXIT=${PIPESTATUS[0]}
        set -e

        if [ -s "$DUMPER_OUTPUT" ]; then
          cp "$DUMPER_OUTPUT" "$OUT_DIR/${OUTPUT_NAME}.lua"
          if [ "$DUMPER_EXIT" -ne 0 ]; then
            echo "::warning::Medium dumper returned $DUMPER_EXIT but produced a non-empty reconstruction"
          fi
          echo "==> Medium fallback produced $OUT_DIR/${OUTPUT_NAME}.lua"
          echo "OK_MEDIUM_DUMPER" > "$LOG_DIR/prom-status.txt"
          return 0
        else
          echo "::warning::Medium fallback dumper exited $DUMPER_EXIT and produced no reconstruction"
          echo "MEDIUM_FALLBACK_FAILED" > "$LOG_DIR/prom-status.txt"
          rm -f "$OUT_DIR/${OUTPUT_NAME}.lua"
          return 0   # do not fail the run; the artifact still has the logs
        fi
      else
        echo "::warning::dumper-medium checkout missing — cannot run Medium fallback"
        echo "MEDIUM_NO_DUMPER" > "$LOG_DIR/prom-status.txt"
        return 0
      fi
    else
      echo "::error::Prometheus deobfuscation failed (exit $PROM_EXIT)"
      echo "FAILED" > "$LOG_DIR/prom-status.txt"
      return 1
    fi
  fi

  echo "OK" > "$LOG_DIR/prom-status.txt"
  return 0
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
  find engine engine-prometheus -type f \( -name '*.lua' -o -name '*.luau' \) \
    -newer "$WORK_DIR/input.luau" \
    -exec cp -v {} "$OUT_DIR/" \; 2>&1 | tee -a "$LOG_DIR/deob.log" || true
fi

echo "==> build/libs contents:"
ls -lh "$OUT_DIR" || true

if ! ls "$OUT_DIR"/*.lua >/dev/null 2>&1; then
  echo "::warning::no .lua produced — check logs/deob.log and logs/dumper-medium.log"
  # do not hard fail for Medium fallback attempts; artifact still uploads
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
