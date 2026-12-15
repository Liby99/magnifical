#!/bin/bash
# Isolated Release benchmark of the internal main-actor display projection.
# Example: RUNS=9 ./scripts/bench-external-display.sh > /tmp/external-display.csv
# BENCH_COMPONENTS=1 isolates common operations in the mixed five-year fixture.
# BENCH_ZONES=1 checks rows around all local clock changes from 1970 to 2040.
exec "$(dirname "$0")/bench-engine.sh" external-display
