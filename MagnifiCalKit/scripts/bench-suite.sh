#!/bin/bash
# Repeat the same synthetic workload on each checkout. Keep per-run reports for comparison.
#   REPS=3 PAYLOAD=dense ./scripts/bench-suite.sh
set -euo pipefail
cd "$(dirname "$0")/.."
export CONFIG=release PROF=1 PAYLOAD="${PAYLOAD:-dense}"
REPS="${REPS:-3}"
REPORT_DIR="${REPORT_DIR:-$(mktemp -d /tmp/cc-bench-suite.XXXXXX)}"
mkdir -p "$REPORT_DIR"
echo "=== $PAYLOAD suite ($(git rev-parse --abbrev-ref HEAD), $REPS repetitions), reports in $REPORT_DIR ==="
for i in $(seq 1 "$REPS"); do
  SCENE=bench-month-swipe MONTHS=5,6,7 SWIPE_STEPS=10 SWIPE_GAP=0.02 \
    JSON_OUT="$REPORT_DIR/month-$i.json" ./scripts/bench-year.sh
  SCENE=bench-year-fling HOVER=1 JSON_OUT="$REPORT_DIR/year-$i.json" ./scripts/bench-year.sh
  SCENE=bench-pinch-zoom JSON_OUT="$REPORT_DIR/pinch-$i.json" ./scripts/bench-year.sh
  SCENE=bench-pinch-interrupt JSON_OUT="$REPORT_DIR/interrupt-$i.json" ./scripts/bench-year.sh
done
