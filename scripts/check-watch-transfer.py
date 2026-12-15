#!/usr/bin/env python3
"""Check a Debug iPhone / Watch simulator pair with synthetic events and no cloud.
Pass the two UDIDs in phone, watch order after installing the Debug products.
Run only on a dedicated pair named "MagnifiCal QA ...", never personal simulators.
"""
import datetime as dt
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import time
import uuid

PHONE = "dev.magnifical.calendar"
WATCH = PHONE + ".watchkitapp"


def sim(*args, env=None):
    return subprocess.check_output(["xcrun", "simctl", *args], text=True, env=env).strip()


def require(value, message):
    if not value:
        raise RuntimeError(message)


def check(phone, watch):
    devices = json.loads(sim("list", "devices", "booted", "-j"))["devices"]
    for udid, expected in [(phone, ".iOS-"), (watch, ".watchOS-")]:
        require(any(expected in runtime and entry["udid"] == udid
                    and entry["name"].startswith("MagnifiCal QA ")
                    for runtime, entries in devices.items() for entry in entries),
                "Both destinations must be booted, dedicated MagnifiCal QA simulators")
    pairs = json.loads(sim("list", "pairs", "-j"))["pairs"]
    require(any(pair.get("phone", {}).get("udid") == phone and pair.get("watch", {}).get("udid") == watch
                for pair in pairs.values()), "These devices are not paired")
    phone_app = Path(sim("get_app_container", phone, PHONE, "app"))
    require((phone_app / "MagnifiCalBuild.txt").is_file(), "Requires a Debug iPhone product")
    watch_app = Path(sim("get_app_container", watch, WATCH, "app"))
    require((watch_app / "MagnifiCalWatch.debug.dylib").is_file(), "Requires a Debug watchOS product")
    documents = Path(sim("get_app_container", phone, PHONE, "data")) / "Documents"
    cache = Path(sim("get_app_container", watch, WATCH, "data")) / (
        "Library/Application Support/WatchCalendar-Development/Calendar.plist")
    base = Path(tempfile.mkdtemp(prefix="WatchQA-", dir=documents))
    env = {key: val for key, val in os.environ.items() if not key.startswith("SIMCTL_CHILD_")}
    env.update(SIMCTL_CHILD_CC_SIMULATOR_CLOUD="0", SIMCTL_CHILD_CC_DEMO_DATADIR=str(base))
    title = "Pier " + uuid.uuid4().hex[:8]
    current = dt.date.today()
    event = dict(id="opaque-local", year=current.year, month=current.month - 1, day=current.day,
                 startHour=9, endHour=10, color="green", title=title)
    fixture = dict(events=[event], bands=[], deadlines=[],
                   dailyNotes={current.isoformat(): "- [ ] never-on-watch"})
    (base / "data.json").write_text(json.dumps(fixture))
    sim("launch", "--terminate-running-process", watch, WATCH)
    sim("launch", "--terminate-running-process", phone, PHONE, env=env)

    def await_copy(expected, newer_than=0):
        until = time.monotonic() + 50
        while time.monotonic() < until:
            if cache.exists():
                saved = plistlib.loads(cache.read_bytes())
                payload = saved.get("payload")
                if payload:
                    copy = json.loads(payload)
                    if copy["revision"] > newer_than and [item["t"] for item in copy["events"]] == expected:
                        require(len(payload) <= 48 * 1024, "Snapshot exceeds application context budget")
                        require(b"never-on-watch" not in payload and b"opaque-local" not in payload,
                                "Private metadata in watch copy")
                        require(copy["senderID"].startswith("dev-"), "Unexpected delivery channel")
                        require(len(copy["days"]) >= 365, "Missing yearly activity")
                        today = next(day for day in copy["days"] if day["d"] == int(current.strftime("%Y%m%d")))
                        require(today["t"] and bool(today["a"]) == bool(expected), "Wrong occupancy")
                        require("c" not in today, "A simulated local copy cannot verify a cloud fetch")
                        return copy
            time.sleep(0.5)
        raise TimeoutError("No matching Watch copy. Check simulator pairing and installation.")

    previous = await_copy([title])
    print("Initial calendar arrived with a year of marks and no private note or raw ID", flush=True)
    path = base / "calendars/main/data.json"
    require(path.is_file(), "Fixture did not migrate into the isolated calendar")
    for replacement in [title + " revised", None]:
        sim("terminate", phone, PHONE)
        if replacement:
            event["title"] = replacement
        else:
            fixture["events"] = []
        path.write_text(json.dumps(fixture))
        sim("launch", "--terminate-running-process", phone, PHONE, env=env)
        updated = await_copy([replacement] if replacement else [], previous["revision"])
        require(updated["scopeID"] == previous["scopeID"], "Calendar scope changed across relaunch")
        require(updated["senderID"] == previous["senderID"], "Phone identity changed across relaunch")
        previous = updated
        print("Revised event arrived" if replacement else "Deletion cleared the event and activity", flush=True)
    sim("terminate", phone, PHONE)
    sim("launch", "--terminate-running-process", watch, WATCH)
    time.sleep(2)
    final = await_copy([], previous["revision"] - 1)
    require(final["revision"] >= previous["revision"], "An old calendar was restored")
    print("Relaunch retained the latest revision with the phone app closed")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("Usage: check-watch-transfer.py <QA iPhone UDID> <QA Watch UDID>")
    check(*sys.argv[1:])
