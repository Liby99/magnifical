#!/bin/bash
# Isolated Release benchmark of the internal main-actor display projection.
# Example: RUNS=9 ./scripts/bench-external-display.sh > /tmp/external-display.csv
# BENCH_COMPONENTS=1 isolates common operations in the mixed five-year fixture.
# BENCH_ZONES=1 checks rows around all local clock changes from 1970 to 2040.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d /tmp/magnifical-external.XXXXXX)
trap 'rm -rf "$work"' EXIT
scratch="${BENCH_SCRATCH:-$work/build}"
build=(-c release -j 2 --scratch-path "$scratch" -Xswiftc -enable-testing -Xswiftc -num-threads -Xswiftc 2)
swift build "${build[@]}" --target CalendarEngine >&2
bin=$(swift build "${build[@]}" --show-bin-path)
swiftc -O -j 2 -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx15.0" \
  -I "$bin/Modules" "$bin"/CalendarGeometry.build/*.swift.o "$bin"/CalendarEngine.build/*.swift.o \
  bench/ExternalDisplayBench.swift bench/ExternalDisplayZoneSweep.swift -o "$work/display-bench"
mkdir "$work/home" "$work/store"
CFFIXED_USER_HOME="$work/home" CC_DEMO=bench-external-display CC_DEMO_DATADIR="$work/store" \
  "$work/display-bench" "${RUNS:-9}"
