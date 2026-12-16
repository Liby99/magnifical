#!/usr/bin/env python3
"""Check MagnifiCal's synthetic exports with Python email and icalendar.

The Swift fixture creates the input directory. All requests and example
attendee responses stay in memory or on disk. This test never opens a socket.
"""

import argparse
import re
from datetime import date, datetime, timedelta, timezone
from email import policy
from email.message import EmailMessage
from email.parser import BytesParser
from pathlib import Path
from urllib.parse import unquote, urlsplit

from dateutil.rrule import rrulestr
from icalendar import Calendar, Event, vCalAddress

ORGANIZER = "organizer@example.invalid"
GUESTS = ["guest+calendar@example.invalid", "guest.two@example.invalid"]
SUBJECT = ("👩🏽‍💻 設計 · Cafe\u0301 " * 12).strip()
BODY = "Line 1, room 2; notes\\path\nLine 2\nFinal line\n.\n" + "🍏" * 45
LOCATION = "Terminal 5, café; platform \\4"
SUMMARY = "Review, part 2; 東京"
PARSER = BytesParser(policy=policy.default.clone(raise_on_defect=True))


def address(value):
    uri = urlsplit(str(value))
    assert uri.scheme == "mailto" and not (uri.netloc or uri.query or uri.fragment)
    return unquote(uri.path)


def event_from(calendar_bytes, method):
    obj = Calendar.from_ical(calendar_bytes)
    assert str(obj["METHOD"]) == method and str(obj["VERSION"]) == "2.0"
    assert obj["PRODID"]
    events = obj.walk("VEVENT")
    assert len(events) == 1 and not events[0].errors
    return events[0]


def check_reply(original, guest, status):
    """Model the receiving client, without importing or authenticating replies."""
    response = Calendar()
    response.add("version", "2.0")
    response.add("prodid", "-//Offline RSVP Fixture//EN")
    response.add("method", "REPLY")
    reply = Event()
    for field in ("UID", "SEQUENCE", "ORGANIZER"):
        reply[field] = original[field]
    reply.add("dtstamp", original.decoded("DTSTAMP") + timedelta(minutes=1))
    attendee = vCalAddress("mailto:" + guest)
    attendee.params["PARTSTAT"] = status
    reply.add("attendee", attendee)
    response.add_component(reply)

    mail = EmailMessage(policy=policy.SMTP)
    mail["From"] = guest
    mail["To"] = address(original["ORGANIZER"])
    mail["Subject"] = status
    mail.set_content(status)
    mail.add_alternative(
        response.to_ical().decode("utf-8"),
        subtype="calendar",
        charset="utf-8",
        params={"method": "REPLY", "component": "VEVENT"},
        cte="base64",
    )
    received = PARSER.parsebytes(mail.as_bytes())
    part = list(received.iter_parts())[1]
    assert part.get_param("method") == "REPLY"
    event = event_from(part.get_payload(decode=True), "REPLY")
    assert event["UID"] == original["UID"] and event["SEQUENCE"] == original["SEQUENCE"]
    assert address(event["ORGANIZER"]) == received["To"].addresses[0].addr_spec == ORGANIZER
    assert address(event["ATTENDEE"]) == received["From"].addresses[0].addr_spec == guest
    assert event["ATTENDEE"].params["PARTSTAT"] == status


def check_weekly(directory):
    """Parse both alternatives and expand the attachment across the DST boundary."""
    raw = (directory / "weekly.ics").read_bytes()
    event = event_from(raw, "REQUEST")
    assert all(len(line) <= 75 for line in raw.split(b"\r\n"))
    mail = PARSER.parsebytes((directory / "weekly.eml").read_bytes())
    plain, html, part = mail.iter_parts()
    assert plain.get_content_type() == "text/plain" and html.get_content_type() == "text/html"
    assert str(mail["Subject"]).startswith("Updated invitation: Studio review @ Weekly from 3pm to 4pm on Monday")
    assert part.get_filename() == "invite.ics" and part.get_payload(decode=True) == raw
    assert event["ORGANIZER"].params["CN"] == "Jamie Bell" and address(event["ORGANIZER"]) == "host@example.invalid"
    assert [item.params["CN"] for item in event["ATTENDEE"]] == ["Alex Lee", "Sam"]
    assert event.decoded("SEQUENCE") == 2
    assert str(event["LOCATION"]) == "Studio 2, west"
    for body in (plain.get_content(), html.get_content()):
        assert all(s in body for s in ("Studio review", "Jamie Bell", "Zoom link", str(event["LOCATION"]), "Guests"))
        assert "confidential" not in body
    assert "confidential" not in str(event)
    start = event.decoded("DTSTART")
    assert event.decoded("DTEND") - start == timedelta(hours=1)
    excluded = {item.dt for item in event["EXDATE"].dts}
    dates = [t for t in rrulestr(event["RRULE"].to_ical().decode(), dtstart=start) if t not in excluded]
    assert len(dates) == 26 and all(t.weekday() == 0 and t.hour == 15 for t in dates)
    assert dates[0] == datetime(2026, 6, 8, 19, tzinfo=timezone.utc)
    assert dates[-1] == datetime(2026, 12, 7, 20, tzinfo=timezone.utc)
    assert date(2026, 9, 7) not in {t.date() for t in dates}
    # Check the embedded VTIMEZONE on its own, without the reader's IANA database.
    zone, = Calendar.from_ical(raw).walk("VTIMEZONE")
    embedded = zone.to_tz(lookup_tzid=False)
    for t in dates:
        assert t.replace(tzinfo=embedded).utcoffset() == t.utcoffset()
    print("Verified rich text, file bytes and 26 weekly meetings across daylight saving time")


def check(directory):
    check_weekly(directory)
    seen_ids = set()
    replies = 0
    for kind in ("timed", "day"):
        for revision, scenario in enumerate(("request", "update", "removal", "cancel")):
            base = directory / f"{kind}-{scenario}"
            mail_bytes = base.with_suffix(".eml").read_bytes()
            ics = base.with_suffix(".ics").read_bytes()
            for raw in (mail_bytes, ics):
                assert raw.endswith(b"\r\n") and not re.search(rb"(?<!\r)\n|\r(?!\n)", raw)
            for line in ics.split(b"\r\n"):
                assert len(line) <= 75
                line.decode("utf-8")
            assert max(map(len, mail_bytes.split(b"\r\n"))) <= 78 and mail_bytes.isascii()
            mail = PARSER.parsebytes(mail_bytes)
            assert mail.get_content_type() == "multipart/alternative"
            assert len(mail["From"].addresses) == 1 and mail["From"].addresses[0].addr_spec == ORGANIZER
            expected = GUESTS if revision < 2 else [GUESTS[revision - 2]]
            assert [a.addr_spec for a in mail["To"].addresses] == expected
            assert not mail.get_all("Bcc") and not mail.get_all("Cc")
            assert str(mail["Subject"]) == SUBJECT
            assert mail["Message-ID"] and mail["Message-ID"] not in seen_ids
            seen_ids.add(mail["Message-ID"])
            plain, part = mail.iter_parts()
            assert plain.get_content_type() == "text/plain"
            assert BODY in plain.get_content().replace("\r\n", "\n")
            assert part.get_content_type() == "text/calendar" and part.get_content_charset() == "utf-8"
            assert part.get_content_disposition() == "inline" and part.get_filename() == "invite.ics"
            assert part.get_payload(decode=True) == ics
            method = "REQUEST" if revision < 2 else "CANCEL"
            assert part.get_param("method") == method and part.get_param("component") == "VEVENT"
            event = event_from(ics, method)
            assert str(event["UID"]) == f"synthetic-{kind}@example.invalid"
            assert event.decoded("SEQUENCE") == revision
            assert event.decoded("DTSTAMP") == mail["Date"].datetime
            assert str(event["SUMMARY"]) == SUMMARY
            assert str(event["LOCATION"]) == LOCATION and str(event["DESCRIPTION"]) == BODY
            assert address(event["ORGANIZER"]) == ORGANIZER
            attendees = event["ATTENDEE"]
            if not isinstance(attendees, list):
                attendees = [attendees]
            assert [address(a) for a in attendees] == expected
            expected_status = ("CONFIRMED", "CONFIRMED", None, "CANCELLED")[revision]
            assert event.get("STATUS") == expected_status
            if kind == "day":
                start = date(2026, 11, 1)
                duration = timedelta(days=2)
                assert event["DTSTART"].params["VALUE"] == "DATE"
            else:
                start = datetime(2026, 11, 1, 5, 30, tzinfo=timezone.utc)
                duration = timedelta(hours=2)
                if revision == 0:
                    assert all(offset in plain.get_content() for offset in ("UTC-04:00", "UTC-05:00"))
            start += timedelta(days=int(revision != 0))
            assert event.decoded("DTSTART") == start
            assert event.decoded("DTEND") == start + duration
            if revision == 0:
                copy = Calendar.from_ical((directory / f"{kind}-mail-copy.ics").read_bytes())
                assert "METHOD" not in copy
                (item,) = copy.walk("VEVENT")
                assert not item.errors and "ORGANIZER" not in item and "ATTENDEE" not in item
                for field in ("UID", "DTSTART", "DTEND", "SUMMARY", "DESCRIPTION", "LOCATION"):
                    assert item.decoded(field) == event.decoded(field)
            if method == "REQUEST":
                for attendee in attendees:
                    assert attendee.params["PARTSTAT"] == "NEEDS-ACTION"
                    assert attendee.params["RSVP"] == "TRUE"
                for status in ("ACCEPTED", "TENTATIVE", "DECLINED"):
                    check_reply(event, address(attendees[0]), status)
                    replies += 1
            else:
                assert all("RSVP" not in attendee.params for attendee in attendees)
    print(f"Verified {len(seen_ids)} paired .eml/.ics exports, two Mail attachments and {replies} synthetic replies")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run without Python optimization so assertions are enabled.")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    check(parser.parse_args().directory)
