#!/usr/bin/env python3
"""Pilot's hidden-screen flows (spec setup-overhaul T52): a debug Pilot in its flow launch (FlowLaunch, Sources/Pilot/PilotApp.swift)
on a SpaceO virtual display beside the installed Pilot, which must stay as it was.

    swift build --product Pilot && python3 Tests/Flows/flow.py welcome

The flow wraps .build/debug/Pilot in .build/flows/Pilot Flow.app (bundle id dev.banozz.pilot.flow, its home moved to
.build/flows/home), reads the installed Pilot's states before, during and after (readings.swift: key taps, Caps Lock remap,
cursors, Dock auto-hide, pointer speed, the front app; `pilot status` for its engine and tiler), and fails on any change.
Over 3 minutes it stops and says SKIPPED. Screenshots go to ~/.local/share/ghostex/i/. A release build has no flow launch.
"""
import json
import os
import plistlib
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WORK = ROOT / ".build/flows"
APP, HOME, READER = WORK / "Pilot Flow.app", WORK / "home", WORK / "readings"
BUNDLE_ID = "dev.banozz.pilot.flow"
PILOT_CLI = Path.home() / ".local/bin/pilot"  # the installed Pilot's command, never a binary inside an app bundle
SHOTS = Path.home() / ".local/share/ghostex/i"
LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
LIMIT = 180
KEYS = ["taps", "capsLockRemap", "cursors", "dockAutohide", "dockAutohideDelay", "pointerSpeed", "frontApp", "engine",
        "workspaces", "installedPilot"]
started = time.monotonic()


class OverTime(Exception):
    pass


def say(text):
    print(text, flush=True)


def sh(args, env=None, check=True, timeout=60):
    done = subprocess.run(args, capture_output=True, text=True, env=env, timeout=timeout)
    if check and done.returncode != 0:
        raise RuntimeError(f"{args[0]} {args[1] if len(args) > 1 else ''} exited {done.returncode}: {done.stderr.strip()[:400]}")
    return done


def clock():
    if time.monotonic() - started > LIMIT:
        raise OverTime()


def clean():
    """The flow bundle out of LaunchServices, its settings domain emptied, its bundle and home gone (all inside .build)."""
    sh([LSREGISTER, "-u", str(APP)], check=False)
    sh(["/usr/bin/defaults", "delete", BUNDLE_ID], check=False)
    for old in (APP, HOME):
        shutil.rmtree(old, ignore_errors=True)


def make_bundle():
    binary = ROOT / ".build/debug/Pilot"
    if not binary.exists():
        raise RuntimeError("no .build/debug/Pilot: run swift build --product Pilot first")
    clean()
    (APP / "Contents/MacOS").mkdir(parents=True)
    HOME.mkdir(parents=True)
    shutil.copy2(binary, APP / "Contents/MacOS/Pilot")
    # Sparkle loads from @executable_path/../Frameworks: SwiftPM's own rpath (PackageFrameworks) holds none in a debug build.
    shutil.copytree(binary.parent / "Sparkle.framework", APP / "Contents/Frameworks/Sparkle.framework", symlinks=True)
    # No URL scheme, services or document types: this bundle never answers pilot:// or Finder in place of the installed one.
    info = {"CFBundleIdentifier": BUNDLE_ID, "CFBundleExecutable": "Pilot", "CFBundleName": "Pilot Flow",
            "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "0", "CFBundleVersion": "0",
            "LSUIElement": True, "NSPrincipalClass": "NSApplication", "NSHighResolutionCapable": True,
            "LSEnvironment": {"CFFIXED_USER_HOME": str(HOME)}}
    with open(APP / "Contents/Info.plist", "wb") as f:
        plistlib.dump(info, f)
    sh(["/usr/bin/codesign", "--force", "--deep", "--sign", "-", str(APP)])
    sh(["/usr/bin/codesign", "--verify", "--deep", str(APP)])


def read_state(flow_pid=None):
    raw = json.loads(sh([str(READER)]).stdout)
    taps = raw.pop("taps")
    raw["flowTaps"] = [t for t in taps if t["pid"] == flow_pid]
    raw["taps"] = [t for t in taps if t["pid"] != flow_pid]
    status = json.loads(sh([str(PILOT_CLI), "status", "--part", "engine,workspaces"]).stdout)
    raw["engine"], raw["workspaces"] = status["engine"], status["workspaces"]
    pids = [p for p in sh(["/usr/bin/pgrep", "-x", "Pilot"], check=False).stdout.split() if int(p) != flow_pid]
    rows = sh(["/bin/ps", "-o", "pid=,lstart=", "-p", ",".join(pids)], check=False).stdout if pids else ""
    raw["installedPilot"] = sorted(" ".join(row.split()) for row in rows.splitlines())
    return raw


def compare(label, before, now):
    changed = [k for k in KEYS if before[k] != now[k]] + (["flowTaps"] if now["flowTaps"] else [])
    for k in KEYS:
        say(f"  {label} {k}: {'CHANGED ' + json.dumps(now[k])[:300] if k in changed else 'same'}")
    say(f"  {label} flow Pilot's taps: {len(now['flowTaps'])}")
    return [f"{label}: {k} changed" for k in changed]


class Session:
    """A SpaceO session of this run's own; its lease stays in this process, never printed."""

    def __init__(self, name):
        out = sh(["spaceo", "session", "create", "--session", name, "--controller-ttl", "600", "--export"]).stdout
        self.env = dict(os.environ)
        for line in out.splitlines():
            k, _, v = line.removeprefix("export ").strip().partition("=")
            if v:
                self.env[k] = v.strip("'\"")
        if "SPACEO_LEASE" not in self.env:
            raise RuntimeError("spaceo session create gave no lease")

    def run(self, *args, check=True, timeout=60):
        return sh(["spaceo", *args], env=self.env, check=check, timeout=timeout)

    def json(self, *args, timeout=60):
        return json.loads(self.run(*args, "--json", timeout=timeout).stdout)


def stop(pid):
    """The flow Pilot by its recorded pid, never by name: SpaceO's teardown quits it first, then SIGTERM, then SIGKILL."""
    for sig, wait in ((None, 10), (signal.SIGTERM, 5), (signal.SIGKILL, 5)):
        if sig:
            try:
                os.kill(pid, sig)
            except ProcessLookupError:
                return "gone"
        for _ in range(wait * 10):
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return "quit" if sig is None else f"ended by {sig.name}"
            time.sleep(0.1)
    return "still running"


def welcome(session, flow_pid):
    """First launch: Welcome to Pilot opens on the hidden display, alone, without taking the front from the app in use."""
    session.run("wait", "window_title_contains", "Welcome to Pilot", "--timeout", "30")
    clock()
    titles = [w.get("title", "") for w in session.json("windows", "--pid", str(flow_pid)).get("windows", [])]
    say(f"  windows: {titles}")
    SHOTS.mkdir(parents=True, exist_ok=True)
    shot = SHOTS / f"t52-welcome-{time.strftime('%Y%m%d-%H%M%S')}.png"
    session.run("screenshot", "-o", str(shot), "--scale", "2")
    say(f"  screenshot: {shot}")
    return [] if titles == ["Welcome to Pilot"] else [f"Welcome not the only window: {titles}"]


FLOWS = {"welcome": welcome}


def main():
    name = sys.argv[1] if len(sys.argv) > 1 else ""
    if name not in FLOWS:
        sys.exit(f"usage: flow.py {'|'.join(FLOWS)}")
    WORK.mkdir(parents=True, exist_ok=True)
    source = ROOT / "Tests/Flows/readings.swift"
    if not READER.exists() or READER.stat().st_mtime < source.stat().st_mtime:
        sh(["/usr/bin/swiftc", str(source), "-o", str(READER)], timeout=120)
    make_bundle()
    before = read_state()
    say(f"before: {json.dumps({k: before[k] for k in KEYS if k not in ('taps', 'workspaces')})}")
    say(f"before: {len(before['taps'])} taps")
    problems, session, flow_pid, skipped = [], None, None, False
    try:
        clock()
        session = Session(f"pilot-flow-{name}-{os.getpid()}")
        launched = session.json("run", str(APP), "--new-instance", "--timeout", "60", timeout=90)
        flow_pid = launched.get("pid") or launched.get("app", {}).get("pid")
        if not flow_pid:
            raise RuntimeError(f"spaceo run gave no pid: {json.dumps(launched)[:300]}")
        if any(row.split()[0] == str(flow_pid) for row in before["installedPilot"]):
            raise RuntimeError(f"spaceo run reused the installed Pilot ({flow_pid}): stopping, nothing driven")
        say(f"flow Pilot: pid {flow_pid}")
        clock()
        problems += FLOWS[name](session, flow_pid)
        verdict = session.run("verify", "--json", check=False)
        say(f"  spaceo verify: exit {verdict.returncode} {verdict.stdout.strip()[:300]}")
        if verdict.returncode == 5:
            problems.append("spaceo verify: isolation breached")
        clock()
        problems += compare("during", before, read_state(flow_pid))
    except OverTime:
        skipped = True
    except Exception as e:  # reported, then torn down
        problems.append(str(e))
    finally:
        if session:
            session.run("session", "destroy", check=False)
        if flow_pid:
            say(f"flow Pilot {flow_pid}: {stop(flow_pid)}")
        problems += compare("after", before, read_state())
        clean()
    # A changed state fails even a run cut off by the limit.
    result = "FAIL" if problems else "SKIPPED: over 3 minutes" if skipped else "PASS"
    for p in problems:
        say(f"  problem: {p}")
    say(f"{name}: {result} in {time.monotonic() - started:.0f} s")
    sys.exit(1 if problems else 3 if skipped else 0)


if __name__ == "__main__":
    main()
