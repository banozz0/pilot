#!/usr/bin/env python3
"""Moon phase: the moon's age from a known new moon and the mean synodic month, as one hero block. No network.

Pilot hands it one JSON message on stdin and reads one JSON object from stdout: {"type": "blocks", "blocks": [...]}.
Python 3 standard library only.
"""
import datetime
import math
import sys
import json

SYNODIC = 29.530588853  # days, the mean synodic month
NEW_MOON = datetime.datetime(2000, 1, 6, 18, 14, tzinfo=datetime.timezone.utc)  # a known new moon
PHASES = (  # (age in days below which it holds, name, glyph)
    (1.84566, "New moon", "🌑"), (5.53699, "Waxing crescent", "🌒"), (9.22831, "First quarter", "🌓"),
    (12.91963, "Waxing gibbous", "🌔"), (16.61096, "Full moon", "🌕"), (20.30228, "Waning gibbous", "🌖"),
    (23.99361, "Last quarter", "🌗"), (27.68493, "Waning crescent", "🌘"), (SYNODIC, "New moon", "🌑"),
)


def age(when):
    """Days since the last new moon at `when`."""
    return ((when - NEW_MOON).total_seconds() / 86400.0) % SYNODIC


def lit(days):
    """The share of the disc lit, 0 to 1."""
    return (1 - math.cos(2 * math.pi * days / SYNODIC)) / 2


def phase(days):
    for below, name, glyph in PHASES:
        if days < below:
            return name, glyph
    return PHASES[-1][1:]


def blocks(when):
    days = age(when)
    name, glyph = phase(days)
    to_full = (SYNODIC / 2 - days) % SYNODIC
    full = (when + datetime.timedelta(days=to_full)).astimezone()
    return [{"type": "hero", "glyph": glyph, "value": round(lit(days) * 100), "unit": "% lit", "title": name,
             "place": "Full moon %s" % ("tonight" if to_full < 1 else full.strftime("%a %-d %b"))}]


def main():
    sys.stdin.read()
    print(json.dumps({"type": "blocks", "blocks": blocks(datetime.datetime.now(datetime.timezone.utc))}, ensure_ascii=False))


if __name__ == "__main__":
    main()
