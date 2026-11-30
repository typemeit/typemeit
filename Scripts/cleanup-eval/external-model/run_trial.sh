#!/bin/sh
# Scores one external clean-up model on cases.json in three setups, one eval run each:
#   gate       the model only where the shipped gate calls it, the app's guards
#   all-ours   the model on every dictation, the app's guards
#   all-card   the model on every dictation, the model card's guards only
# Holds /tmp/typemeit-trial.lock throughout. Usage: run_trial.sh lvw|fleet <build dir> <out dir> [device]
set -e
MODEL="$1"; BUILD="$2"; OUT="$3"; DEVICE="$4"
HERE="$(cd "$(dirname "$0")" && pwd)"
EVAL="$HERE/.."
PORT=8765
mkdir /tmp/typemeit-trial.lock
SIDECAR_PID=""; MONITOR_PID=""
cleanup() {
  [ -n "$MONITOR_PID" ] && kill "$MONITOR_PID" 2>/dev/null || true
  [ -n "$SIDECAR_PID" ] && kill "$SIDECAR_PID" 2>/dev/null || true
  [ -f "$OUT/model.pid" ] && kill "$(cat "$OUT/model.pid")" 2>/dev/null || true
  git -C "$EVAL" checkout -- evals.html 2>/dev/null || true
  rmdir /tmp/typemeit-trial.lock
}
trap cleanup EXIT
if pgrep -fil "type me it dev.app/Contents/MacOS" >/dev/null; then echo "dev app running"; exit 3; fi
mkdir -p "$OUT"
python3 "$HERE/make_trial_postprocessor.py" "$EVAL/../../TypeMeIt/PostProcessor.swift" "$OUT/PostProcessor.trial.swift"
if [ "$MODEL" = lvw ]; then
  python3 -I "$HERE/sidecar_lvw.py" "$BUILD/lvw/dictate_gguf.py" "$BUILD/lvw/LvW-Dictate-Cleanup-0.9B-Q4_K_M.gguf" $PORT "$OUT/model.pid" >"$OUT/sidecar.log" 2>&1 &
else
  "$BUILD/fleet-venv/bin/python" -I "$HERE/sidecar_fleet.py" "$BUILD/fleet/fleet_clean.py" $PORT "$OUT/model.pid" $DEVICE >"$OUT/sidecar.log" 2>&1 &
fi
SIDECAR_PID=$!
n=0; until curl -sf http://127.0.0.1:$PORT/ >/dev/null; do n=$((n+1)); [ $n -gt 300 ] && { echo "sidecar did not start"; exit 4; }; /bin/sleep 1; done
curl -s -X POST http://127.0.0.1:$PORT/clean -d '{"text":"so um I think we should uh go"}' >/dev/null
MODEL_PID="$(cat "$OUT/model.pid")"
( while :; do
    echo "$(date +%s),$(ps -o rss=,%cpu= -p "$MODEL_PID" | tr -s ' ' ','),$(ioreg -r -c IOAccelerator | grep -o '"Device Utilization %"=[0-9]*' | head -1 | cut -d= -f2),$(footprint -p "$MODEL_PID" 2>/dev/null | grep -i 'phys_footprint' | head -1 | tr -s ' ')"
    /bin/sleep 1
  done ) >"$OUT/samples.csv" &
MONITOR_PID=$!
(cd "$EVAL" && swiftc -parse-as-library -O -enable-bare-slash-regex eval.swift "$OUT/PostProcessor.trial.swift" ../../TypeMeIt/Log.swift ../../TypeMeIt/ModelText.swift ../../TypeMeIt/ScreenContext.swift ../../TypeMeIt/EnglishWord.swift ../../TypeMeIt/CustomWordMatcher.swift ../../TypeMeIt/LocalCleanup.swift ../../TypeMeIt/OpeningCan.swift ../../TypeMeIt/WritingStyle.swift ../../TypeMeIt/Digits.swift ../../TypeMeIt/ClockTime.swift -o eval)
for setup in gate all-ours all-card; do
  case $setup in gate) G=gate; U=ours;; all-ours) G=all; U=ours;; all-card) G=all; U=card;; esac
  : >"$OUT/$setup.times"
  (cd "$EVAL" && TRIAL_URL=http://127.0.0.1:$PORT/clean TRIAL_GATE=$G TRIAL_GUARDS=$U TRIAL_TIMES="$OUT/$setup.times" ./eval >"$OUT/$setup.txt" 2>"$OUT/$setup.err" || true)
  cp "$EVAL/result.json" "$OUT/$setup.result.json"
  tail -3 "$OUT/$setup.txt"
done
