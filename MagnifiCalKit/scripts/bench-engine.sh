#!/bin/bash
# Compile only the engine and geometry modules. Each invocation uses a new disposable store.
set -euo pipefail
cd "$(dirname "$0")/.."
case "$1" in
  external-display) sources=(bench/ExternalDisplayBench.swift bench/ExternalDisplayZoneSweep.swift);;
  todo-feed) sources=(bench/TodoFeedBench.swift);;
  *) echo "Expected external-display or todo-feed" >&2; exit 2;;
esac
work=$(mktemp -d /tmp/magnifical-bench.XXXXXX)
trap 'rm -rf "$work"' EXIT
scratch="${BENCH_SCRATCH:-$work/build}"
build=(-c release -j 2 --scratch-path "$scratch" -Xswiftc -enable-testing -Xswiftc -num-threads -Xswiftc 2)
swift build "${build[@]}" --target CalendarEngine >&2
bin=$(swift build "${build[@]}" --show-bin-path)
swiftc -O -j 2 -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx15.0" \
  -I "$bin/Modules" "$bin"/CalendarGeometry.build/*.swift.o "$bin"/CalendarEngine.build/*.swift.o \
  "${sources[@]}" -o "$work/bench"
mkdir "$work/home" "$work/store"
CFFIXED_USER_HOME="$work/home" CC_DEMO="bench-$1" CC_DEMO_DATADIR="$work/store" \
  "$work/bench" "${RUNS:-9}"
