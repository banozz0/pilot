#!/usr/bin/env python3
"""Countdown: the days from today to the date in its settings, as one hero block.

Pilot hands it one JSON message on stdin ({"type": "widget", "settings": {...}, "size": {...}}) and reads one JSON object
from stdout: {"type": "blocks", "blocks": [...]}. Python 3 standard library only.
"""
import datetime
import json
import sys


def days_line(today, target):
    """(value, unit, place words) for `target` seen from `today`."""
    days = (target - today).days
    if days == 0:
        return "Today", "", "it is today"
    if days > 0:
        return days, "day" if days == 1 else "days", "left"
    return -days, "day" if days == -1 else "days", "ago"


def blocks(settings, today):
    label = str(settings.get("label") or "").strip() or "Countdown"
    text = str(settings.get("date") or "").strip()
    try:
        target = datetime.date.fromisoformat(text)
    except ValueError:
        return [{"type": "hero", "value": "?", "title": label, "place": "Set a date like 2027-01-01 in Edit widget"}]
    value, unit, words = days_line(today, target)
    return [{"type": "hero", "value": value, "unit": unit, "title": label,
             "place": "%s · %s" % (words, target.strftime("%-d %b %Y"))}]


def main():
    try:
        message = json.loads(sys.stdin.readline() or "{}")
    except ValueError:
        message = {}
    settings = message.get("settings") if isinstance(message, dict) else None
    print(json.dumps({"type": "blocks", "blocks": blocks(settings if isinstance(settings, dict) else {}, datetime.date.today())}))


if __name__ == "__main__":
    main()
