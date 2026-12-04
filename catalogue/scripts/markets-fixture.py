#!/usr/bin/env python3
"""Prints Markets' popover and page blocks, as its main.py answers them, into <out>/popover.json and <out>/page.json for
Pilot's MarketsRenders (Tests/PilotTests/MarketsRenders.swift), from a seeded quote cache: no network, a curl that fails.

usage: markets-fixture.py <out dir> [watchlist|mixed|one|one-old] [features]
  watchlist  BTC pinned and falling 9.95% (Sven's build 3402 screenshot, 2026-12-03), AAPL rising, ETH falling; US dollars
  mixed      in euros: SPY pinned (a stock: its previous close, converted ≈), BTC's last try failed 8 days on (old), ETH
             read once (no line yet), AAPL rising
  one        BTC alone, falling 1.00%, in US dollars (Sven's build 3425 screenshot, 2026-12-04)
  one-old    the same, its last try failed 8 days on
  features   the run message's pilot.features, e.g. spark,rise-fall,hero-title; none: as an older Pilot asks"""
import importlib.util
import json
import random
import sys
import time
from pathlib import Path

CATALOGUE = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(CATALOGUE / "tests"))
from harness import INLINE_ICONS, ExtensionTestCase, Sandbox  # noqa: E402

spec = importlib.util.spec_from_file_location("markets", CATALOGUE / "extensions" / "markets" / "main.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

NOW = time.time()


def day(start, end, count, wobble, seed):
    """A day's prices from `start` to `end`: a seeded random walk bent to end there."""
    rng, walk, at = random.Random(seed), [], 0.0
    for _ in range(count):
        at += rng.gauss(0, 1)
        walk.append(at)
    scale = wobble / (max(walk) - min(walk) or 1)
    last = count - 1
    return [round(start + (end - start) * i / last + (walk[i] - walk[-1] * i / last - walk[0] * (1 - i / last)) * scale, 2)
            for i in range(count)]


def coin(name, price, change, percent, low, high, ticker, currency):
    return {"name": name, "price": price, "change": change, "percent": percent, "previous": None, "low": low, "high": high,
            "ticker": ticker, "asset": "coin", "currency": currency}


def stock(name, price, change, percent, low, high, ticker, asset):
    return {"name": name, "price": price, "change": change, "percent": percent, "previous": round(price - change, 2),
            "low": low, "high": high, "ticker": ticker, "asset": asset, "currency": "USD"}


AAPL = (stock("Apple Inc.", 344.28, 2.28, 0.67, 342.03, 347.82, "NASDAQ:AAPL", "stocks"), day(342.0, 344.28, 60, 1.4, 11))
SCENARIOS = {
    "watchlist": ({"symbols": "BTC, AAPL, ETH", "currency": "usd"}, {
        "BTC": (coin("Bitcoin / US Dollar", 53006.0, -5854.68, -9.95, 50727.0, 59565.0, "COINBASE:BTCUSD", "USD"),
                day(58860.68, 53006, 96, 900, 3)),
        "AAPL": AAPL,
        "ETH": (coin("Ethereum / US Dollar", 2197.15, -61.2, -2.71, 2159.76, 2290.4, "COINBASE:ETHUSD", "USD"),
                day(2258.35, 2197.15, 96, 30, 7))}, {}),
    "mixed": ({"symbols": "SPY, BTC, ETH, AAPL", "currency": "eur"}, {
        "SPY": (stock("State Street SPDR S&P 500 ETF Trust", 771.79, 2.19, 0.28, 765.0, 773.25, "AMEX:SPY", "etf"),
                day(769.6, 771.79, 60, 3, 5)),
        "BTC": (coin("Bitcoin / Euro", 47290.0, 812.0, 1.75, 46100.0, 47600.0, "KRAKEN:BTCEUR", "EUR"), day(46478, 47290, 96, 500, 9)),
        "ETH": (coin("Ethereum / Euro", 1960.4, -12.3, -0.62, 1951.0, 1990.0, "KRAKEN:ETHEUR", "EUR"), [1960.4]),
        "AAPL": AAPL}, {"BTC": "TradingView: (6) Could not resolve host: scanner.tradingview.com"}),
    "one": ({"symbols": "BTC", "currency": "usd"}, {
        "BTC": (coin("Bitcoin / US Dollar", 52369.0, -527.01, -1.0, 51256.0, 53528.0, "COINBASE:BTCUSD", "USD"),
                day(52896.01, 52369, 96, 700, 4))}, {}),
}
# The same, its last try failed 8 days on: the popover keeps its row, which says why.
SCENARIOS["one-old"] = SCENARIOS["one"][:2] + ({"BTC": "TradingView: (6) Could not resolve host: scanner.tradingview.com"},)


def main():
    out = Path(sys.argv[1])
    prefs, quotes, failed = SCENARIOS[sys.argv[2] if len(sys.argv) > 2 else "watchlist"]
    prefs = dict(prefs, source="tradingview")
    # Every block type and icon the harness knows, as a current Pilot lists them.
    pilot = {"repos": "/tmp/code", "terminal": "com.mitchellh.ghostty", "blocks": ",".join(sorted(ExtensionTestCase.BLOCK_TYPES)),
             "icons": ",".join(sorted(INLINE_ICONS))}
    if len(sys.argv) > 3:
        pilot["features"] = sys.argv[3]
    box = Sandbox()
    box.shim("curl", 'echo "curl: (6) offline in the fixture" >&2; exit 6')
    try:
        want = m.settings({"preferences": prefs, "paths": {"data": str(box.data), "cache": str(box.cache)}})
        kept = {}
        for symbol in want["symbols"]:
            quote, line = quotes[symbol["symbol"]]
            fetched = NOW - (8 * 86400 if symbol["symbol"] in failed else 240)
            samples = [[fetched - (len(line) - 1 - i) * 300, p] for i, p in enumerate(line)]
            made = dict(quote, asOf=fetched, line=m.thin(line))
            kept[m.record_key(symbol, want)] = {"triedAt": NOW, "error": failed.get(symbol["symbol"]), "fetchedAt": fetched,
                                                "quote": made, "samples": samples}
        (box.cache / m.QUOTES).write_text(json.dumps(kept))
        (box.cache / m.FX).write_text(json.dumps({"USD:EUR": {"rate": 0.89222, "fetchedAt": NOW, "triedAt": NOW, "error": None}}))
        out.mkdir(parents=True, exist_ok=True)
        for name, command, surface in (("popover", "bar", "popover"), ("page", "page", "page")):
            result = box.run("markets", command, preferences=prefs, surface=surface, pilot=pilot)
            found = result.of_type("blocks")
            if len(found) != 1:
                sys.exit("%s answered no blocks: %s %s" % (name, result.stdout, result.stderr))
            (out / (name + ".json")).write_text(json.dumps(found[0]["blocks"], indent=1, ensure_ascii=False))
            print("%s: %s" % (name, ", ".join(b["type"] for b in found[0]["blocks"])))
    finally:
        box.close()


if __name__ == "__main__":
    main()
