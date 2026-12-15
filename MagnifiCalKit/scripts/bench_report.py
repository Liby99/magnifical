#!/usr/bin/env python3
"""Check scripted gesture coverage and compare repeated, matched callback traces."""
import argparse
from collections import defaultdict
import json
import math
from pathlib import Path
from statistics import median
import sys


LEVEL = {"year-scroll": 0, "year-fling": 0, "quarter-scroll": 0, "month-swipe": 1,
         "month-hscroll": 1, "week-swipe": 2, "day-swipe": 3}
PINCH = ("pinch-zoom", "pinch-interrupt")
SKIPPABLE = ("year-scroll", "quarter-scroll", "month-hscroll", "year-fling")


def check(condition, reason):
    if not condition:
        raise ValueError(reason)


def number(x):
    return type(x) in (int, float) and math.isfinite(x)


def tour(prefix, spec, default):
    stops = [int(s) for s in spec.split(",") if s]
    if len(stops) < 2:
        return default
    points = stops + stops[-2::-1]
    return [prefix + ("-next" if a < b else "-previous")
            for a, b in zip(points, points[1:])] * 3


def check_scene(report, scene, phases):
    mobile = report["environment"] in ("simulator", "device", "host-test")
    settings = report.get("setup", {}).get("settings", {})
    names = [p["phase"] for p in phases]
    if scene in LEVEL:
        expected = {
            "year-scroll": ["year-down", "year-up"],
            "year-fling": ["fling-down", "fling-up"],
            "quarter-scroll": ["quarter-one", "quarter-one", "quarter-all", "quarter-all"],
            "month-hscroll": ["month-right", "month-left"],
            "day-swipe": ["day-next", "day-next", "day-previous", "day-previous"] * 2,
            "month-swipe": tour("month", settings.get("CC_BENCH_MONTHS", ""),
                                ["month-next"] * 3 + ["month-previous"] * 2 +
                                ["month-next"] * 2 + ["month-previous"] * 2),
            "week-swipe": tour("week", settings.get("CC_BENCH_WEEKS", ""),
                               ["week-next", "week-previous"] * 3),
        }[scene]
        if scene == "week-swipe" and mobile and report.get("timeline_range_points", 1) > 0:
            expected += ["hours-down", "hours-up"]
        check(names == expected, "incomplete or unexpected gesture sequence")
        for p in phases:
            if mobile or "setup" in report or "zoom_range" in p:
                check(p.get("zoom_range") == [LEVEL[scene]] * 2,
                      f"{p['phase']} recorded at the wrong zoom")
    elif scene in PINCH:
        check([n for n in names if n != "pinch-release"] == ["pinch-in", "pinch-out"] * 3,
              "missing or reordered pinch gestures")
        if scene == "pinch-interrupt":
            check(report["motion"]["interrupted_settles"] == 3, "expected three interrupted releases")
            check(all(names[i + 1:i + 2] == ["pinch-release"]
                      for i, name in enumerate(names) if name == "pinch-in"), "missing release phase")
        for p in phases:
            if p["phase"] == "pinch-release":
                if "setup" in report and scene == "pinch-interrupt":
                    start, end = p["release_zoom"]
                    check(1.67 <= start <= 1.69 and start < end < 2, "pinch release never advanced")
                    x, y = p["reversal_shift_points"]
                    check(abs(x) <= 0.5 and abs(y) <= 0.5,
                          f"pinch reversal shifted the calendar by ({x:.2f}, {y:.2f}) points")
                continue
            if mobile or "setup" in report or "zoom_range" in p:
                lo, hi = p["zoom_range"]
                threshold = 2.5 if scene == "pinch-zoom" else 1.5 if p["phase"] == "pinch-in" else 1
                check(lo < 0.5 and hi >= threshold, f"{p['phase']} skipped a zoom level")
    elif mobile:
        raise ValueError(f"unknown mobile scene {scene}")
    elif scene in ("dash-toggle", "dash-edit"):
        if scene == "dash-edit":
            expected = ["dashboard-edit"]
        elif "CC_BENCH_DASH_PERIOD" in settings or "setup" not in report and names == ["dashboard-repeat"]:
            expected = ["dashboard-repeat"]
        else:
            expected = ["dashboard-open", "dashboard-close"] * 3
        check(names == expected, "incomplete dashboard gesture sequence")
        if "setup" in report:
            level = 2 if settings.get("CC_BENCH_DASH_LEVEL") == "week" else 1
            check(all(p.get("zoom_range") == [level, level] for p in phases), "wrong dashboard level")



def travel_metrics(phase, ticks):
    """Track actual engine movement. Include launch and landing gaps at either edge."""
    points = phase["progress"]
    label = phase["phase"]
    check(len(points) == len(ticks) and all(number(p) for p in points),
          f"{label} has invalid progress samples")
    check(any(0.01 < p < 0.99 for p in points), f"{label} has no intermediate motion")
    for field in ("stop_progress", "settled_progress"):
        check(number(phase[field]) and abs(phase[field] - 1) <= 0.005,
              f"{label} did not land ({field}={phase[field]})")
    times = [0] + ticks + [phase["active_ms"]]
    positions = [0] + points + [phase["stop_progress"]]
    anchor = 0
    freeze = jump = 0
    peak = 0
    for i in range(1, len(times)):
        pos = positions[i]
        check(-0.005 <= pos <= 1.005 and pos >= peak - 0.005, f"{label} reversed or overshot")
        peak = max(pos, peak)
        jump = max(jump, pos - positions[i - 1])
        if abs(pos - positions[anchor]) > 0.0001:
            anchor = i
        elif 0.01 < pos < 0.99:
            freeze = max(freeze, times[i] - times[anchor])
    return {"jump_pct": jump * 100, "stationary_ms": freeze}


def analyze(report, simulator=False, expected_scene=None):
    scene = report["scene"].removeprefix("bench-")
    check(report["scene"] == "bench-" + scene and (not expected_scene or scene == expected_scene),
          "unexpected launch")
    check(not simulator or report["environment"] == "simulator", "expected a simulator report")
    if "skipped" in report:
        check(scene in SKIPPABLE and report["skipped"] == "content_fits" and
              report.get("range_points") == 0 and "motion" not in report, "invalid skip")
        return {}
    motion = report["motion"]
    check(motion["source"] == "timeline_callback_uptime" and motion["intervals"] > 0,
          "no active callback intervals")
    budget = motion["budget_ms"]
    check(number(budget) and budget > 0 and budget == report["budget_ms"], "invalid refresh budget")
    phases = motion["phases"]
    check(phases, "no gesture phases")
    check_scene(report, scene, phases)
    metrics = defaultdict(dict)
    previous_end = 0
    for index, phase in enumerate(phases, 1):
        name = phase["phase"]
        start, duration = phase["start_ms"], phase["active_ms"]
        ticks = phase["tick_offsets_ms"]
        check(phase["index"] == index and number(start) and start >= previous_end - 0.02 and
              number(duration) and duration > 0, f"{name} has invalid timing")
        previous_end = start + duration
        check(ticks and all(number(t) and 0 <= t <= duration for t in ticks) and
              all(a < b for a, b in zip(ticks, ticks[1:])), f"{name} missing or invalid callbacks")
        boundaries = [0] + ticks + [duration]
        gaps = [b - a for a, b in zip(boundaries, boundaries[1:])]
        values = {"first_ms": ticks[0], "gap_ms": max(gaps),
                  "misses_per_s": 1000 * phase["estimated_missed_refreshes"] / duration,
                  "late_run": phase["longest_late_burst"]}
        # Very short releases can have only one tick and no full interval.
        values["p95_ms"] = phase.get("p95_ms", max(gaps))
        measured = scene in LEVEL or scene in PINCH or name in ("dashboard-open", "dashboard-close")
        if "progress" in phase or ("setup" in report and measured and name != "pinch-release"):
            values.update(travel_metrics(phase, ticks))
        for key, value in values.items():
            check(number(value) and value >= 0, f"{name} invalid {key}")
            metrics[name][key] = max(metrics[name].get(key, 0), value)
    return dict(metrics)


def signature(report):
    check("setup" in report, "comparison needs fresh reports with matching capture settings")
    check(report["setup"].get("payload") in ("display", "dense", "empty", "bands", "todos"),
          "comparison needs an identifiable synthetic payload")
    return (report["scene"], report["environment"], report["size_points"], report["budget_ms"],
            report.get("visible_at_end"), report["setup"],
            [p["phase"] for p in report["motion"]["phases"]])


def regressions(before, after, budget, tolerance):
    """Take the median across repeats of the worst leg per gesture direction."""
    floors = {"first_ms": budget, "gap_ms": budget, "p95_ms": budget * 0.25,
              "misses_per_s": 3, "late_run": 2, "jump_pct": 5, "stationary_ms": budget}
    for name, metrics in before[0].items():
        for key in metrics:
            old = median(run[name][key] for run in before)
            new = median(run[name][key] for run in after)
            if new - old > max(floors[key], old * tolerance):
                yield f"{name} {key} {old:.2f} -> {new:.2f}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reports", type=Path, nargs="+")
    parser.add_argument("--baseline", type=Path, action="append", default=[], help="repeat for matched captures")
    parser.add_argument("--tolerance", type=float, default=20, help="allowed relative increase, percent")
    parser.add_argument("--simulator", action="store_true", help="require simulator reports")
    parser.add_argument("--scene", help="expected scene without bench- prefix")
    parser.add_argument("--details", action="store_true", help="show worst leg per direction")
    args = parser.parse_args()
    if not number(args.tolerance) or args.tolerance < 0:
        parser.error("tolerance must be a nonnegative percentage")
    runs, failures = [], []
    setup = None
    for path in args.baseline + args.reports:
        try:
            report = json.loads(path.read_text())
            metrics = analyze(report, args.simulator, args.scene)
            if not metrics:
                print(f"SKIP {path} content fits the viewport")
                check(not args.baseline, "a skipped gesture cannot be compared")
                continue
            if args.baseline:
                run = signature(report)
                check(setup is None or run == setup, "mismatched scene, settings, geometry or environment")
                setup = run
            runs.append(metrics)
            m = report["motion"]
            status = "OK" if "setup" in report else "LEGACY"
            print(f"{status} {path} {report['scene']} {report['environment']} {report['size_points']} "
                  f"{len(m['phases'])} phases, callback p95 {m['p95_ms']} ms, max {m['max_ms']} ms, "
                  f"{m['estimated_missed_refreshes']} estimated missed refreshes")
            if args.details:
                for name, values in metrics.items():
                    print(" ", name, " ".join(f"{key}={value:.2f}" for key, value in values.items()))
        except (OSError, KeyError, ValueError, TypeError, AttributeError) as exc:
            failures.append(f"{path}: {exc}")
    if args.baseline and not failures:
        n = len(args.baseline)
        failures.extend(regressions(runs[:n], runs[n:], setup[3], args.tolerance / 100))
        if not failures:
            print(f"No callback or travel regression across {n} baseline and {len(runs)-n} candidate runs")
    for error in failures:
        print(f"FAIL {error}", file=sys.stderr)
    return int(bool(failures))


if __name__ == "__main__":
    sys.exit(main())
