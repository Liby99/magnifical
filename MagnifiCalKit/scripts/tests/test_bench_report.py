"""Offline checks. These tests need no simulator, application, or calendar data."""
import copy
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

scripts = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(scripts))
from bench_report import analyze, regressions


def capture():
    phases = []
    for i, label in enumerate(("year-down", "year-up")):
        phases.append(dict(phase=label, index=i + 1, active_ms=100, start_ms=i * 120,
                           tick_offsets_ms=list(range(10, 101, 10)), zoom_range=[0, 0],
                           progress=[i / 10 for i in range(1, 11)], stop_progress=1, settled_progress=1,
                           estimated_missed_refreshes=0, p95_ms=10, longest_late_burst=0))
    return dict(scene="bench-year-scroll", size_points=[402, 874], environment="simulator", budget_ms=10,
                setup=dict(version=2, settings={}, week_days=3, payload="dense", device="synthetic"),
                motion=dict(source="timeline_callback_uptime", intervals=18, budget_ms=10,
                            estimated_missed_refreshes=0, p95_ms=10, max_ms=10, phases=phases))


class BenchReportTests(unittest.TestCase):
    def test_legacy_summary(self):
        report = capture()
        del report["setup"]
        for p in report["motion"]["phases"]:
            del p["progress"]
        self.assertEqual(analyze(report)["year-up"]["gap_ms"], 10)

    def test_no_travel_is_explicitly_skipped_only_if_content_fits(self):
        report = capture()
        del report["motion"]
        report.update(scene="bench-quarter-scroll", skipped="content_fits", range_points=0)
        self.assertEqual(analyze(report), {})
        report["range_points"] = 1
        with self.assertRaisesRegex(ValueError, "invalid skip"):
            analyze(report)

    def test_bad_coverage(self):
        for key, value in (("tick_offsets_ms", []), ("tick_offsets_ms", [10, 10]),
                           ("tick_offsets_ms", [10, 110]), ("progress", [0] * 10),
                           ("progress", [0] * 5 + [1] * 5), ("progress", [0, 0.8, 0.2] + [1] * 7),
                           ("progress", [0.2, float("nan")] * 5), ("settled_progress", 0.8),
                           ("stop_progress", 0), ("zoom_range", [1, 1]), ("phase", "year-up")):
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                report = capture()
                report["motion"]["phases"][0][key] = value
                analyze(report)

    def test_pinch_requires_intermediate_release_and_three_reversals(self):
        report = capture()
        report["scene"] = "bench-pinch-interrupt"
        phases = report["motion"]["phases"]
        base = phases[0]
        phases.clear()
        for i, name in enumerate(["pinch-in", "pinch-release", "pinch-out"] * 3):
            phase = dict(base, phase=name, index=i + 1, start_ms=i * 120, zoom_range=[0, 1.68])
            if name == "pinch-release":
                del phase["progress"]
                phase.update(release_zoom=[1.68, 1.687], reversal_shift_points=[0, 0])
            phases.append(phase)
        report["motion"]["interrupted_settles"] = 3
        analyze(report)
        report["motion"]["interrupted_settles"] = 2
        with self.assertRaisesRegex(ValueError, "interrupted"):
            analyze(report)
        report["motion"]["interrupted_settles"] = 3
        phases[4]["release_zoom"] = [1.68, 1.68]
        with self.assertRaisesRegex(ValueError, "never advanced"):
            analyze(report)
        phases[4].update(release_zoom=[1.68, 1.687], reversal_shift_points=[-75.06, 0])
        with self.assertRaisesRegex(ValueError, "shifted"):
            analyze(report)
        phases.pop(4)
        with self.assertRaisesRegex(ValueError, "missing release"):
            analyze(report)

    def test_dashboard_requires_complete_panel_travel_and_expected_level(self):
        report = capture()
        report.update(environment="mac-window", scene="bench-dash-toggle")
        phases = report["motion"]["phases"]
        phases[:] = [dict(phases[0], phase=name, index=i + 1, start_ms=i * 120, zoom_range=[1, 1])
                     for i, name in enumerate(["dashboard-open", "dashboard-close"] * 3)]
        analyze(report)
        phases[0]["settled_progress"] = 0.5
        with self.assertRaisesRegex(ValueError, "did not land"):
            analyze(report)
        phases[0].update(settled_progress=1, zoom_range=[2, 2])
        with self.assertRaisesRegex(ValueError, "dashboard level"):
            analyze(report)
        phases.pop()
        with self.assertRaisesRegex(ValueError, "gesture sequence"):
            analyze(report)

    def test_active_callbacks_can_hide_stalled_positions(self):
        report = capture()
        report["motion"]["phases"][1]["progress"] = [0.1, 0.2] + [0.3] * 6 + [0.9, 1]
        baseline, candidate = analyze(capture()), analyze(report)
        self.assertEqual(candidate["year-up"]["stationary_ms"], 50)
        issues = list(regressions([baseline], [candidate], 10, 0.2))
        self.assertEqual({i.split()[1] for i in issues}, {"jump_pct", "stationary_ms"})
        self.assertFalse(list(regressions([baseline], [baseline, candidate, baseline], 10, 0.2)))

    def test_cli_rejects_different_settings_and_detects_trailing_gap(self):
        with tempfile.TemporaryDirectory() as work:
            old, new = [Path(work) / name for name in ["old.json", "new.json"]]
            baseline = capture()
            old.write_text(json.dumps(baseline))

            def compare(report):
                new.write_text(json.dumps(report))
                return subprocess.run([sys.executable, str(scripts / "bench_report.py"), str(new),
                                       "--baseline", str(old)], capture_output=True, text=True)

            self.assertEqual(compare(baseline).returncode, 0)
            for key, value in (("payload", "empty"), ("week_days", 7), ("device", "other")):
                changed = copy.deepcopy(baseline)
                changed["setup"][key] = value
                result = compare(changed)
                self.assertEqual(result.returncode, 1)
                self.assertIn("mismatched", result.stderr)
            changed = copy.deepcopy(baseline)
            changed["motion"]["phases"][-1].update(
                active_ms=200, estimated_missed_refreshes=9, longest_late_burst=3)
            result = compare(changed)
            self.assertEqual(result.returncode, 1)
            for key in ("gap_ms", "misses_per_s", "late_run"):
                self.assertIn(f"year-up {key}", result.stderr)


if __name__ == "__main__":
    unittest.main()
