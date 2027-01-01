import fcntl
import hashlib
import importlib.util
import json
import os
import signal
import subprocess
import time
import unittest
from unittest import mock

from harness import EXTENSIONS, ExtensionTestCase

_spec = importlib.util.spec_from_file_location("ai_usage_main", EXTENSIONS / "ai-usage" / "main.py")
ai_usage = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(ai_usage)

SECRET_SAMPLE = "sk-THIS-MUST-NEVER-BE-PRINTED"
MIN, HOUR, DAY = 60, 3600, 86400
EMAIL, OTHER = "sven@example.com", "work@example.com"

# A stand-in for `codex`, each call logged with its CODEX_HOME. `login` prints a sign-in link, waits for the file
# `release-login` in CODEX_HOME (at most 20 s), then saves a stand-in login there; with `fail-login` there it fails at once; `logout` removes it. `app-server`: JSON-RPC
# lines in, answered by method from $CODEX_HOME/fake-codex.json (test-only); no such file is a codex that fails at once.
# `account/rateLimitResetCredit/consume` logs its params to $CODEX_HOME/consumed.jsonl and answers `consume` (a result or
# {"error": …}, or {"silent": true}: it exits without answering); on "reset" the file's `limits` become its
# `limits_after`. Nothing here ever reaches OpenAI.
FAKE_CODEX = r'''
import json, os, sys, time
home = os.environ.get("CODEX_HOME", "")
with open(sys.argv[1], "a") as log:
    log.write("codex %s CODEX_HOME=%s\n" % (" ".join(sys.argv[2:]), home))
if sys.argv[2:3] == ["login"] and os.path.exists(os.path.join(home, "fail-login")):
    print("\x1b[31mError logging in: Address already in use (os error 48)\x1b[0m", flush=True)
    sys.exit(1)
if sys.argv[2:3] == ["login"]:
    print("If your browser did not open, navigate to this URL to authenticate:\n\nhttps://auth.example.test/sign-in?x=1", flush=True)
    for _ in range(200):
        if os.path.exists(os.path.join(home, "release-login")):
            break
        time.sleep(0.1)
    with open(os.path.join(home, "auth.json"), "w") as f:
        f.write('{"stand_in": "signed in"}')
    sys.exit(0)
if sys.argv[2:3] == ["logout"]:
    os.unlink(os.path.join(home, "auth.json"))
    sys.exit(0)
try:
    with open(os.path.join(home, "fake-codex.json")) as f:
        fake = json.load(f)
except (OSError, ValueError):
    sys.exit(1)
time.sleep(fake.get("sleep", 0))
for line in sys.stdin:
    message = json.loads(line)
    if "id" not in message:
        continue
    method = message["method"]
    if method == "account/rateLimitResetCredit/consume":
        with open(os.path.join(home, "consumed.jsonl"), "a") as f:
            f.write(json.dumps(message["params"]) + "\n")
        answer = fake.get("consume", {"outcome": "noCredit"})
        if answer.get("silent"):
            sys.exit(0)
        if answer.get("outcome") == "reset" and "limits_after" in fake:
            with open(os.path.join(home, "fake-codex.json"), "w") as f:
                json.dump(dict(fake, limits=fake["limits_after"]), f)
        reply = {"error": answer["error"]} if "error" in answer else {"result": answer}
        print(json.dumps(dict(reply, id=message["id"])), flush=True)
        break
    result = {"initialize": {"userAgent": "fake"}, "account/read": {"account": fake["account"], "requiresOpenaiAuth": True},
              "account/rateLimits/read": fake.get("limits")}[method]
    if result is None:
        print(json.dumps({"id": message["id"], "error": {"code": -32600, "message": "not signed in"}}), flush=True)
    else:
        print(json.dumps({"id": message["id"], "result": result}), flush=True)
    if method == "account/rateLimits/read":
        break
'''


# A stand-in for the Grok CLI, as its installer leaves it at ~/.grok/bin/grok: each call logs its arguments and folder,
# and `agent --no-leader stdio` answers JSON-RPC lines, each method logged, from fake-grok.json beside it ({"billing": a
# result} or {"billing_error": …}; no file: an error). It quits when its stdin closes. Nothing here reaches xAI.
FAKE_GROK = r"""
import json, os, sys
log, said = sys.argv[1], sys.argv[2]
with open(log, "a") as f:
    f.write("grok %s @ %s\n" % (" ".join(sys.argv[3:]), os.getcwd()))
if sys.argv[3:] != ["agent", "--no-leader", "stdio"]:
    sys.exit(1)
answers = json.load(open(said)) if os.path.exists(said) else {}
for line in sys.stdin:
    request = json.loads(line)
    with open(log, "a") as f:
        f.write("grok-method %s\n" % request.get("method"))
    if request.get("method") == "initialize":
        reply = {"result": {"protocolVersion": 1, "agentCapabilities": {}}}
    elif request.get("method") == "_x.ai/billing" and "billing" in answers:
        reply = {"result": answers["billing"]}
    else:
        reply = {"error": answers.get("billing_error") or {"code": -32601, "message": "Method not found"}}
    if "id" in request:
        sys.stdout.write(json.dumps(dict(reply, jsonrpc="2.0", id=request["id"])) + "\n")
        sys.stdout.flush()
"""


def iso(t):
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(t)) + ".000Z"


def iso_offset(t):
    """An ISO time as Claude Code caches it: microseconds and an offset."""
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(t)) + ".000000+00:00"


def window(pct, minutes, resets_at=None, resets_in=None):
    w = {"used_percent": pct, "window_minutes": minutes}
    if resets_at is not None:
        w["resets_at"] = int(resets_at)
    if resets_in is not None:
        w["resets_in_seconds"] = int(resets_in)
    return w


def codex_event(t, primary, secondary, limit_id="codex", credits=None):
    """A token_count line as Codex writes it (shape read from a real 2026-10 log)."""
    usage = {"input_tokens": 1000, "cached_input_tokens": 900, "cache_write_input_tokens": 0, "output_tokens": 10,
             "reasoning_output_tokens": 0, "total_tokens": 1010}
    return {"timestamp": iso(t), "ordinal": 1, "type": "event_msg",
            "payload": {"type": "token_count",
                        "info": {"total_token_usage": usage, "last_token_usage": usage, "model_context_window": 258400},
                        "rate_limits": {"limit_id": limit_id, "limit_name": None, "primary": primary,
                                        "secondary": secondary,
                                        "credits": credits or {"has_credits": False, "unlimited": False, "balance": "0"},
                                        "individual_limit": None, "spend_control_reached": None, "plan_type": None,
                                        "rate_limit_reached_type": None}}}


def live_window(pct, minutes, resets_at):
    return {"usedPercent": pct, "windowDurationMins": minutes, "resetsAt": int(resets_at)}


def codex_answer(email, plan, primary, secondary, credits=(), balance="0"):
    """`account/read` and `account/rateLimits/read` as codex-cli 0.162.1 answered them live on 2026-10-10."""
    snapshot = {"limitId": "codex", "limitName": None, "normalModelSlug": None, "primary": primary,
                "secondary": secondary, "credits": {"hasCredits": balance != "0", "unlimited": False, "balance": balance},
                "individualLimit": None, "spendControlReached": False, "planType": plan, "rateLimitReachedType": None}
    resets = [{"id": "RateLimitResetCredit_%d" % i, "resetType": "codexRateLimits", "status": status,
               "grantedAt": int(expires - 30 * DAY), "expiresAt": int(expires), "title": "Full reset (Weekly + 5 hr)",
               "description": "Thanks for using Codex!"} for i, (expires, status) in enumerate(credits)]
    return {"account": {"type": "chatgpt", "email": email, "planType": plan},
            "limits": {"ordinaryUsageAllowed": True, "rateLimits": snapshot, "rateLimitsByLimitId": {"codex": snapshot},
                       "rateLimitResetCredits": {"availableCount": sum(s == "available" for _, s in credits),
                                                 "credits": resets},
                       "accountId": "acc", "rateLimitUpsell": None}}


def statusline(updated, five=None, week=None):
    """A Ghostex status-line file as it stores Claude Code's status-line input (shape read live 2026-10-10)."""
    payload = {"session_id": "s", "transcript_path": "/x.jsonl", "cwd": "/x", "model": {"id": "claude-opus-5-5"},
               "context_window": {"total_input_tokens": 5, "used_percentage": 12}, "fast_mode": False}
    if five or week:
        payload["rate_limits"] = {k: {"used_percentage": v[0], "resets_at": int(v[1])}
                                  for k, v in (("five_hour", five), ("seven_day", week)) if v}
    return {"version": 1, "updatedAt": iso(updated), "payload": payload}


def claude_json(fetched, session=None, week=None, fable=None, account="acc-1", cached_for="acc-1"):
    """~/.claude.json's account and Claude Code's cached usage read (shape read live 2026-10-10), with an MCP server's
    secret beside them that must never show."""
    limits = []
    for kind, value, model in (("session", session, None), ("weekly_all", week, None), ("weekly_scoped", fable, "Fable")):
        if value:
            limits.append({"kind": kind, "group": "weekly", "percent": value[0], "severity": "normal",
                           "resets_at": iso_offset(value[1]), "is_active": False,
                           "scope": {"model": {"id": None, "display_name": model}, "surface": None} if model else None})
    return {"mcpServers": {"x": {"env": {"TOKEN_SAMPLE": SECRET_SAMPLE}}},
            "oauthAccount": {"accountUuid": account, "emailAddress": EMAIL, "organizationType": "claude_max",
                             "organizationRateLimitTier": "default_claude_max_20x", "billingType": "stripe_subscription"},
            "cachedUsageUtilization": {"fetchedAtMs": int(fetched * 1000), "accountUuid": cached_for,
                                       "utilization": {"five_hour": None, "limits": limits}}}


def claude_line(t, msg_id, inp=0, out=0, write=0, read=0):
    """An assistant line as Claude Code writes it (shape read from a real 2026-10 log)."""
    return {"parentUuid": "p", "isSidechain": False,
            "message": {"model": "claude-opus-5-5", "id": msg_id, "type": "message", "role": "assistant",
                        "content": [{"type": "text", "text": "ok"}], "stop_reason": None,
                        "usage": {"input_tokens": inp, "cache_creation_input_tokens": write,
                                  "cache_read_input_tokens": read, "output_tokens": out,
                                  "service_tier": "standard"}},
            "requestId": "req_" + msg_id, "type": "assistant", "uuid": "u-" + msg_id, "timestamp": iso(t),
            "sessionId": "s", "version": "2.1.0"}


def cards(blocks, title):
    return [b for b in blocks if b["type"] == "section" and b["title"] == title]


def card(blocks, title):
    return cards(blocks, title)[0]


def hhmm(t):
    return time.strftime("%H:%M", time.localtime(t))


def ahead(t, now):
    """As main.py's stamp_ahead writes a day ahead: 29 Oct 19:35, with the year when it is not now's."""
    day = time.localtime(t)
    return time.strftime("%-d %b %H:%M" if day.tm_year == time.localtime(now).tm_year else "%-d %b %Y %H:%M", day)


class AIUsageTests(ExtensionTestCase):
    EXTENSION = "ai-usage"

    def setUp(self):
        super().setUp()
        self.now = int(time.time())
        self.codex = self.box.home / ".codex" / "sessions" / "2026" / "10" / "10"
        self.projects = self.box.home / ".claude" / "projects"
        self.store = self.box.home / ".local" / "state" / "ghostex" / "agent-hooks" / "claude-statusline"
        for secret in (self.box.home / ".codex" / "auth.json", self.box.home / ".claude" / ".credentials.json",
                       self.box.home / ".gemini" / "oauth_creds.json"):
            secret.parent.mkdir(parents=True, exist_ok=True)
            secret.write_text(json.dumps({"bot": SECRET_SAMPLE}))
        fake = self.box.root / "fake_codex.py"
        fake.write_text(FAKE_CODEX)
        # Always shimmed: the real codex on PATH must never be asked from a test.
        self.box.shim("codex", 'exec python3 "%s" "%s" "$@"' % (fake, self.box.log))
        # And the real ghostex: it answers `accounts --json` from fake-ghostex.json beside the box, none failing at once.
        self.ghostex_file = self.box.root / "fake-ghostex.json"
        self.box.shim("ghostex", 'printf "%%s\\n" "ghostex $*" >> "%s"\n[ -f "%s" ] && exec cat "%s"\nexit 1'
                      % (self.box.log, self.ghostex_file, self.ghostex_file))
        self.status_pages({"claude": {"indicator": "none", "description": "All Systems Operational", "updated": None},
                           "codex": {"indicator": "none", "description": "All Systems Operational", "updated": None}})

    def status_pages(self, found, age=0):
        """The status pages' last read, fresh, so no test reaches the network."""
        self.box.cache.mkdir(parents=True, exist_ok=True)
        (self.box.cache / "status.json").write_text(json.dumps(dict(found, at=self.now - age)))

    def write(self, path, lines, age=0, append=False):
        """JSON lines, or a str written as it is."""
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path, "a" if append else "w") as f:
            f.write(lines if isinstance(lines, str) else
                    "".join(json.dumps(line, separators=(",", ":")) + "\n" for line in lines))
        os.utime(path, (self.now - age, self.now - age))
        return path

    def status(self, name, data, age=0):
        self.write(self.store / ("%s.json" % name), data if isinstance(data, str) else json.dumps(data), age)

    def claude_cache(self, data):
        self.write(self.box.home / ".claude.json", json.dumps(data))

    def codex_log(self, name, events, age=0, home=".codex"):
        meta = {"timestamp": iso(self.now - HOUR), "type": "session_meta", "payload": {"id": name, "cwd": "/x"}}
        folder = self.box.home / home / "sessions" / "2026" / "10" / "10"
        return self.write(folder / ("rollout-%s.jsonl" % name), [meta] + events, age)

    def codex_says(self, answer, home=".codex"):
        self.write(self.box.home / home / "fake-codex.json", json.dumps(answer))

    def codex_calls(self, verb="app-server"):
        return [line.split("CODEX_HOME=")[1] for line in self.box.shim_calls() if line.startswith("codex " + verb)]

    ADD_CLAUDE = {"type": "run", "command": "add-claude-account", "title": "Add Claude account…"}
    ADD_CODEX = {"type": "run", "command": "add-account", "title": "Add Codex account…"}

    def face(self, bar):
        """The bar item's gauges as words: claude 90% openai 89% (Grok by its name: Grok 40%)."""
        return " ".join("%s %s" % (g.get("icon") or g["label"], g["text"]) for g in bar["gauges"]) or bar["text"]

    def live_cache(self, home=".codex"):
        name = "codex-%s.json" % hashlib.sha1(str(self.box.home / home).encode()).hexdigest()[:12]
        return self.box.cache / name

    def claude_fixture(self):
        """A block of exactly 1,200,000 tokens (three messages, one in a subagent's log, one written as three growing
        lines), an older block of 5,000 the week counts too, a message 7.5 days old the week leaves out, and a log
        last changed 9 days ago that is never read."""
        n = self.now
        main = self.projects / "-Users-x-app" / "s1.jsonl"
        tool_noise = {"type": "user", "timestamp": iso(n - 80 * MIN), "message": {"role": "user", "content": [
            {"type": "tool_result", "content": json.dumps(claude_line(n, "msg_fake", read=9999999))}]}}
        self.write(main, [claude_line(n - 7.5 * DAY, "msg_old", read=1000000),
                          claude_line(n - 8 * HOUR, "msg_prev", inp=5, out=95, write=900, read=4000),
                          claude_line(n - 90 * MIN, "msg_a", inp=100, out=10, write=1000, read=200000),
                          tool_noise,
                          claude_line(n - 90 * MIN, "msg_a", inp=100, out=50, write=1000, read=200000),
                          claude_line(n - 90 * MIN, "msg_a", inp=100, out=50, write=1000, read=200000),
                          claude_line(n - 30 * MIN, "msg_b", read=698900)])
        self.write(self.projects / "-Users-x-app" / "s1" / "subagents" / "agent-1.jsonl",
                   [claude_line(n - 60 * MIN, "msg_sub", out=299950)])
        self.write(self.projects / "-Users-x-old" / "s0.jsonl", [claude_line(n - HOUR, "msg_stale", read=7777777)],
                   age=9 * DAY)
        return main


    def sven_like(self):
        """Claude Max 20x: session 10% used a third of the way in, week 90% used five days in (a status line 3 min old),
        Fable's week unused (Claude Code's cache, 20 min old, so the status line wins). Codex Plus, asked live: session 11% half way, week 13%
        three days in, two reset credits left and one spent."""
        n = self.now
        self.status("new", statusline(n - 3 * MIN, (10, n + 200 * MIN), (90, n + 2 * DAY)), age=3 * MIN)
        self.claude_cache(claude_json(n - 20 * MIN, (50, n + 200 * MIN), (50, n + 2 * DAY), (0, n + 2 * DAY)))
        self.codex_says(codex_answer(EMAIL, "plus", live_window(11, 300, n + 150 * MIN), live_window(13, 10080, n + 4 * DAY),
                                     credits=((n + 19 * DAY, "available"), (n + 27 * DAY, "available"),
                                              (n + 9 * DAY, "redeemed"))))
        self.codex_read()

    def ghostex_says(self, *accounts):
        """`ghostex accounts --json` (shape read live 2026-11-17: ok, accounts, helpers), each account (provider, email,
        details, error) with the fields the extension reads; the Claude answer kept from an earlier run is dropped."""
        rows = [{"id": "a%d" % i, "number": i + 1, "provider": provider, "email": email, "state": "ready",
                 "resetCredits": len(details) if details is not None else None, "resetCreditDetails": details,
                 "resetCreditsError": error, "usage": [], "sessions": []}
                for i, (provider, email, details, error) in enumerate(accounts)]
        self.ghostex_file.write_text(json.dumps({"ok": True, "accounts": rows, "helpers": {}}))
        (self.box.cache / "claude-resets.json").unlink(missing_ok=True)

    def ghostex_calls(self):
        return [line for line in self.box.shim_calls() if line.startswith("ghostex ")]

    def free(self, name):
        """Whether no run holds the cache's lock `name`."""
        lock = self.box.cache / name
        if not lock.exists():
            return True
        with open(lock, "a") as handle:
            try:
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                return False
            fcntl.flock(handle, fcntl.LOCK_UN)
            return True

    def codex_settled(self):
        """No detached Codex ask claims a folder or runs."""
        asking = any("asking" in json.loads(f.read_text()) for f in self.box.cache.glob("codex-*.json"))
        return not asking and self.free("codex.lock")

    def codex_read(self, **kwargs):
        """Codex's answers as the popover's one detached ask leaves them: no view waits on Codex, so a test reading its
        numbers starts that ask (a popover, after any ask before it ended) and waits for it to end."""
        self.assertTrue(self.wait_for(self.codex_settled))
        self.popover(home=self.box.home, **kwargs)
        self.assertTrue(self.wait_for(self.codex_settled))

    def ghostex_read(self):
        """Ghostex's answer as its one detached ask leaves it: no run waits on Ghostex, so a test reading its answer
        starts that ask afresh (a popover, its last answer gone) and waits for it to end."""
        free = lambda: self.free("ghostex.lock")
        self.assertTrue(self.wait_for(free))
        (self.box.cache / "claude-resets.json").unlink(missing_ok=True)
        calls = len(self.ghostex_calls())
        self.popover(home=self.box.home)
        self.assertTrue(self.wait_for(lambda: len(self.ghostex_calls()) > calls), "a popover asks Ghostex, detached")
        self.assertTrue(self.wait_for(free))

    def sven_resets(self):
        """Sven's Claude account on 2026-11-17: two Fable grants and one reset that works only at a limit; another
        account's credit beside it that must never show on this account's card."""
        n = self.now
        limit = "Only works once you reach a usage limit."
        self.ghostex_says(("claude", EMAIL.upper(), [
            {"id": "launch-2610-fable", "expiresAt": iso_offset(n + 30 * DAY)},
            {"id": "launch-2610-fable-6mo", "expiresAt": iso_offset(n + 40 * DAY)},
            {"id": "weekly-reset", "expiresAt": iso_offset(n + 10 * DAY), "note": limit}], None),
            ("claude", OTHER, [{"id": "launch-2610-fable", "expiresAt": iso_offset(n + 5 * DAY)}], None),
            ("codex", EMAIL, [{"id": "RateLimitResetCredit_x", "expiresAt": iso_offset(n + DAY)}], None))
        return limit

    REDEEM_CLAUDE = {"type": "buttons", "actions": [{"type": "run", "command": "open-ghostex", "title": "Redeem in Ghostex…"}]}

    def test_claudes_reset_credits_come_from_ghostex_with_redeem_in_ghostex(self):
        self.sven_like()
        limit = self.sven_resets()
        n = self.now
        day = lambda t: ahead(t, n)
        expiry = "%s, %s, %s" % (day(n + 10 * DAY), day(n + 30 * DAY), day(n + 40 * DAY))
        self.ghostex_read()
        asked = self.ghostex_calls()
        blocks = self.popover(home=self.box.home)
        self.check_quiet(json.dumps(blocks))
        self.assertEqual(card(blocks, "Claude")["blocks"][3:], [
            {"type": "markdown", "text": "**Limit reset credits:** 3 available (2 Fable) · expire %s · %s" % (expiry, limit)},
            self.REDEEM_CLAUDE], "the account Claude Code signed in with, its Fable grants named, the limit-only one said")
        self.assertNotIn("open-ghostex", json.dumps(card(blocks, "Codex")), "Codex keeps its own Redeem reset")
        self.assertEqual(self.ghostex_calls(), asked, "its answer is reused")
        calm = card(self.popover(home=self.box.home, pilot=self.CALM), "Claude")
        self.assertEqual(calm["blocks"][3:], [
            {"type": "note", "icon": "reset", "text": "3 reset credits",
             "aside": "next expires " + time.strftime("%-d %b", time.localtime(n + 10 * DAY)),
             "help": "2 Fable · %s · Expire %s" % (limit, expiry)}, self.REDEEM_CLAUDE])
        self.assertEqual(self.ghostex_calls(), asked, "an answer under 30 s old is not asked again")
        bar = self.bar(home=self.box.home)
        self.assertIn(self.REDEEM_CLAUDE, card(bar["blocks"], "Claude")["blocks"], "the bar carries Ghostex's last answer")
        self.assertEqual(self.ghostex_calls(), asked, "an answer under 5 minutes old the bar does not ask for again")
        self.assertIn("3 available (2 Fable)", json.dumps(card(self.page(home=self.box.home), "Claude")))
        self.assertIn("3 available (2 Fable)", self.detail()[0]["markdown"])
        # The bar never waits on Ghostex: an answer over 5 minutes old goes to one detached ask, here a Ghostex taking 3 s.
        answer = self.box.cache / "claude-resets.json"
        aged = lambda: answer.write_text(json.dumps(dict(json.loads(answer.read_text()), at=time.time() - 6 * MIN)))
        self.box.shim("ghostex", 'printf "%%s\\n" "ghostex $*" >> "%s"\nsleep 3\n[ -f "%s" ] && exec cat "%s"\nexit 1'
                      % (self.box.log, self.ghostex_file, self.ghostex_file))
        said = json.loads(self.ghostex_file.read_text())
        said["accounts"][0]["resetCreditDetails"].pop()  # Ghostex's new answer: one credit fewer
        self.ghostex_file.write_text(json.dumps(said))
        credits = lambda: len(json.loads(answer.read_text())["credits"].get(EMAIL.lower(), []))
        aged()
        started = time.monotonic()
        bar = self.bar(home=self.box.home)
        self.assertLess(time.monotonic() - started, 2.5, "the bar answered without waiting on Ghostex")
        self.assertIn(self.REDEEM_CLAUDE, card(bar["blocks"], "Claude")["blocks"], "with Ghostex's last answer")
        self.assertEqual(credits(), 3)
        self.assertTrue(self.wait_for(lambda: credits() == 2), answer.read_text())
        self.assertEqual(len(self.ghostex_calls()), len(asked) + 1)
        # A Ghostex that fails keeps the last answer and holds off the next ask: no ask every 5 minutes.
        self.ghostex_file.unlink()
        aged()
        self.bar(home=self.box.home)
        self.assertTrue(self.wait_for(lambda: "fails" in json.loads(answer.read_text()), 8), answer.read_text())
        self.assertEqual(len(self.ghostex_calls()), len(asked) + 2)
        aged()
        self.assertIn(self.REDEEM_CLAUDE, card(self.bar(home=self.box.home)["blocks"], "Claude")["blocks"])
        self.assertFalse(self.wait_for(lambda: len(self.ghostex_calls()) > len(asked) + 2, 1), "held off for 10 minutes after a failure")

    def test_no_claude_credits_without_ghostex_its_answer_or_the_signed_in_account(self):
        n = self.now
        self.claude_cache(claude_json(n - MIN, (10, n + HOUR), (20, n + DAY)))
        credit = [{"id": "launch-2610-fable", "expiresAt": iso_offset(n + DAY)}]
        for why, setup in (
                ("Ghostex missing or failing", lambda: self.ghostex_file.unlink(missing_ok=True)),
                ("only another account", lambda: self.ghostex_says(("claude", OTHER, credit, None))),
                ("Ghostex couldn't read it", lambda: self.ghostex_says(("claude", EMAIL, credit, "Resets need a current login."))),
                ("no credit left", lambda: self.ghostex_says(("claude", EMAIL, [], None))),
                ("a garbled answer", lambda: self.ghostex_file.write_text('{"ok": true, "accounts": [{"provider": "claude"'))):
            setup()
            (self.box.cache / "claude-resets.json").unlink(missing_ok=True)
            blocks = self.popover(home=self.box.home)
            self.assertEqual([b["type"] for b in card(blocks, "Claude")["blocks"]], ["meter", "meter"], why)
            self.assertNotIn("open-ghostex", json.dumps(card(blocks, "Claude")), why)

    def test_redeem_in_ghostex_opens_ghostex(self):
        self.box.shim("open")
        r = self.run_account("open-ghostex")
        self.assertEqual([h["text"] for h in r.of_type("hud")], ["Redeem it in Ghostex's account usage panel"])
        self.assertIn("open -b com.madda.ghostex.host", self.box.shim_calls())
        self.box.shim("open", "exit 1")
        r = self.run_account("open-ghostex")
        self.assertEqual([h["text"] for h in r.of_type("hud")], ["Ghostex isn't installed on this Mac"])

    REDEEM_IN_CLAUDE = {"type": "buttons", "actions": [{"type": "run", "command": "claude-limit-reset",
                                                        "title": "Redeem in Claude Code…"}]}

    def test_without_ghostex_claude_shows_no_count_and_redeem_in_claude_code(self):
        """Claude Code reports no reset grant headless, so without Ghostex the card counts none and offers Claude Code's
        own /limit-reset. In-process: Ghostex.app on this Mac would be found, and Codex is left out so none is asked."""
        n = self.now
        self.claude_cache(claude_json(n - MIN, (10, n + HOUR), (20, n + DAY)))
        run = {"paths": {"cache": str(self.box.cache)}}
        spawned = []

        def claude(ghostex, cli):
            with mock.patch.dict(os.environ, {"HOME": str(self.box.home)}), \
                    mock.patch.object(ai_usage, "ghostex_program", lambda: ghostex), \
                    mock.patch.object(ai_usage, "claude_program", lambda: cli), \
                    mock.patch.object(ai_usage, "codex_accounts", lambda *a: ([], False)), \
                    mock.patch.object(ai_usage, "spawn", lambda *a: spawned.append(a)):
                return ai_usage.limits(run, n)["claude"]

        alone = claude(None, "/x/claude")
        self.assertEqual(spawned, [], "without Ghostex the bar starts no ask of it")
        self.assertEqual(ai_usage.claude_card(alone, n)["blocks"][2:], [self.REDEEM_IN_CLAUDE])
        self.assertEqual(ai_usage.calm_claude(alone, n)["blocks"][2:], [self.REDEEM_IN_CLAUDE])
        for ghostex, cli, why in (("/x/ghostex", "/x/claude", "Ghostex comes first: without its answer, nothing"),
                                  (None, None, "neither Ghostex nor Claude Code")):
            self.assertEqual(len(ai_usage.claude_card(claude(ghostex, cli), n)["blocks"]), 2, why)

    def test_read_claudes_sign_in_without_ghostex(self):
        """Sven Q410, 2026-11-26: without Ghostex, with the setting on, Pilot reads Claude Code's keychain item and asks
        the usage API itself. All in-process, with security, the API and every detached run stood in for, so no run here
        can reach this Mac's keychain; a fake token, which must show nowhere."""
        import contextlib, http.server, io, threading
        n, token = self.now, "sk-ant-oat01-FAKE-TOKEN-NEVER-SHOWN"
        account = claude_json(n)
        del account["cachedUsageUtilization"]
        self.claude_cache(account)
        self.status("old", statusline(n - HOUR, (30, n + HOUR), (40, n + DAY)), age=HOUR)
        security = self.box.shim("security", 'printf "%%s\\n" "security $*" >> "%s"\nprintf %%s \'%s\''
                                 % (self.box.log, json.dumps({"claudeAiOauth": {"accessToken": token, "expiresAt": int((n + HOUR) * 1000)}})))
        seen, answer = [], {"status": 200, "body": {"five_hour": None, "limits": [
            {"kind": "weekly_all", "group": "weekly", "percent": 47, "resets_at": iso_offset(n + 4 * HOUR)},
            {"kind": "weekly_scoped", "group": "weekly", "percent": 15, "resets_at": iso_offset(n + 4 * HOUR),
             "scope": {"model": {"display_name": "Fable"}}}]}}

        class API(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                seen.append((self.path, self.headers.get("Authorization"), self.headers.get("anthropic-beta")))
                body = json.dumps(answer["body"]).encode()
                self.send_response(answer["status"])
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        server = http.server.HTTPServer(("127.0.0.1", 0), API)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        spawned, out = [], io.StringIO()
        run = {"command": "bar", "surface": "popover", "paths": {"cache": str(self.box.cache)}}

        def popover(on):
            spawned.clear()
            with mock.patch.dict(os.environ, {"HOME": str(self.box.home), "USER": "sven"}), \
                    mock.patch.dict(ai_usage.VIEW, {"claudeSignIn": on}), \
                    mock.patch.object(ai_usage, "ghostex_program", lambda: None), \
                    mock.patch.object(ai_usage, "codex_accounts", lambda *a: ([], False)), \
                    mock.patch.object(ai_usage, "spawn", lambda *a: spawned.append(a)), \
                    contextlib.redirect_stdout(out):
                ai_usage.show_bar(run)
            return card(json.loads(out.getvalue().splitlines()[-1])["blocks"], "Claude")

        def detached():
            self.assertIn(("--claude-api", str(self.box.cache)), spawned)
            with mock.patch.dict(os.environ, {"HOME": str(self.box.home), "USER": "sven"}), \
                    mock.patch.object(ai_usage, "SECURITY", str(security)), \
                    mock.patch.object(ai_usage, "CLAUDE_API", "http://127.0.0.1:%d/api/oauth/usage" % server.server_port), \
                    mock.patch.object(ai_usage.signal, "alarm", lambda s: None):
                ai_usage.background_claude_api(str(self.box.cache))

        off = popover(False)
        self.assertEqual([(m["label"], m["value"]) for m in off["blocks"][:2]], [("Session", "70% left"), ("Weekly", "60% left")])
        self.assertIn(ai_usage.READ_SIGN_IN, off["blocks"], "the card offers the setting")
        self.assertNotIn("--claude-api", json.dumps(spawned), "setting off: nothing asks")
        self.assertEqual([c for c in self.box.shim_calls() if c.startswith("security")], [], "setting off: no security call")

        popover(True)
        detached()
        self.assertEqual(seen, [("/api/oauth/usage", "Bearer " + token, "oauth-2025-04-20")], "asked as Claude Code asks")
        self.assertEqual([c for c in self.box.shim_calls() if c.startswith("security")],
                         ["security find-generic-password -a sven -w -s Claude Code-credentials"])
        good = popover(True)
        self.assertEqual([(m["label"], m["value"]) for m in good["blocks"][:2]], [("Weekly", "53% left"), ("Fable weekly", "85% left")])
        self.assertNotIn(ai_usage.READ_SIGN_IN, good["blocks"])
        self.assertNotIn("--claude-api", json.dumps(spawned), "asked at most every 5 minutes")

        answer["status"] = 401
        cache = self.box.cache / "claude-api.json"
        cache.write_text(json.dumps(dict(json.loads(cache.read_text()), at=n - 6 * MIN)))
        popover(True)
        detached()
        fallen = popover(True)
        self.assertEqual(json.loads(cache.read_text())["state"], "signed_out")
        self.assertIn({"type": "markdown", "text": "Anthropic didn't accept Claude Code's sign-in. Sign in to Claude Code again."},
                      fallen["blocks"])
        self.assertEqual([m["label"] for m in fallen["blocks"] if m["type"] == "meter"], ["Weekly", "Fable weekly"],
                         "the last good read stays, its age on the card")

        stored = "".join(p.read_text(errors="replace") for p in self.box.cache.rglob("*") if p.is_file())
        self.assertNotIn("FAKE-TOKEN", out.getvalue() + stored, "the token is in no protocol line and no cache file")

        spawned.clear()  # a Mac with Ghostex, its first bar run: Ghostex is asked, the keychain never
        with mock.patch.dict(os.environ, {"HOME": str(self.box.home), "USER": "sven"}), \
                mock.patch.dict(ai_usage.VIEW, {"claudeSignIn": True}), \
                mock.patch.object(ai_usage, "ghostex_program", lambda: "/x/ghostex"), \
                mock.patch.object(ai_usage, "codex_accounts", lambda *a: ([], False)), \
                mock.patch.object(ai_usage, "spawn", lambda *a: spawned.append(a)):
            ai_usage.limits({"paths": {"cache": str(self.box.cache / "ghostex-mac")}}, n)
        self.assertEqual([a[0] for a in spawned if a[0] in ("--ghostex", "--claude-api")], ["--ghostex"])

    def test_redeem_in_claude_code_opens_its_limit_reset_in_a_terminal(self):
        """Ghostty as a new window running claude /limit-reset, else Terminal running a script; nothing is spent here:
        Claude Code's picker asks first."""
        cache = self.box.root / "cache-claude"
        for ghostty in ((str(self.box.root),), ()):
            sent, opened = [], []
            with mock.patch.object(ai_usage, "send", sent.append), \
                    mock.patch.object(ai_usage, "claude_program", lambda: "/x/my claude"), \
                    mock.patch.object(ai_usage, "GHOSTTY", ghostty), \
                    mock.patch.object(ai_usage.subprocess, "run",
                                      lambda argv, **kw: opened.append(argv) or subprocess.CompletedProcess(argv, 0)):
                ai_usage.claude_limit_reset({"paths": {"cache": str(cache)}})
            if ghostty:
                self.assertEqual(opened[0][:3], ["open", "-na", str(self.box.root)])
                self.assertEqual(opened[0][-1], "--command='/x/my claude' /limit-reset")
                self.assertEqual(sent, [{"type": "hud", "text": "Pick a reset in Claude Code's /limit-reset in Ghostty"}])
            else:
                script = cache / "claude-limit-reset.command"
                self.assertEqual(opened, [["open", "-a", "Terminal", str(script)]])
                self.assertEqual(script.read_text(), "#!/bin/sh\ncd ~ && exec '/x/my claude' /limit-reset\n")
        sent = []
        with mock.patch.object(ai_usage, "send", sent.append), mock.patch.object(ai_usage, "claude_program", lambda: None):
            ai_usage.claude_limit_reset({})
        self.assertEqual(sent, [{"type": "hud", "text": "Claude Code isn't installed on this Mac"}])

    def redeem(self, name, count, home=".codex"):
        """The Redeem reset button a card with `count` reset credits carries."""
        ask = "Reset Codex's limits for %s now? It spends 1 of your %d reset credit%s." % (name, count, "" if count == 1 else "s")
        return {"type": "buttons", "actions": [{"type": "run", "command": "redeem-reset", "context": {"home": str(self.box.home / home)},
                                                "title": "Redeem reset…", "ask": {"confirm": ask}}]}

    def consumed(self, home=".codex"):
        path = self.box.home / home / "consumed.jsonl"
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def test_redeem_reset_spends_one_credit_through_codex_then_asks_again(self):
        """Redeem reset sends Codex's own consume with a fresh idempotency key and no credit id (the backend picks), then
        asks the account again so its card and the HUD say what is left. Only the stand-in codex answers."""
        self.sven_like()
        n = self.now
        fake = json.loads((self.box.home / ".codex" / "fake-codex.json").read_text())
        after = codex_answer(EMAIL, "plus", live_window(0, 300, n + 300 * MIN), live_window(0, 10080, n + 7 * DAY),
                             credits=((n + 27 * DAY, "available"), (n + 19 * DAY, "redeemed")))["limits"]
        self.codex_says(dict(fake, consume={"outcome": "reset"}, limits_after=after))
        r = self.run_account("redeem-reset", home=self.box.home / ".codex")
        self.assertEqual([h["text"] for h in r.of_type("hud")], ["Codex usage reset · 1 reset credit left"])
        (sent,) = self.consumed()
        self.assertEqual(set(sent), {"idempotencyKey"}, "the backend picks the credit")
        self.assertRegex(sent["idempotencyKey"], r"^[0-9a-f-]{36}$")
        blocks = self.popover(home=self.box.home)
        codex = card(blocks, "Codex")
        self.assertIn({"type": "markdown", "text": "**Limit reset credits:** 1 available · expire "
                       + ahead(n + 27 * DAY, n)}, codex["blocks"],
                      "the card shows the answer read after the reset")
        self.assertEqual(codex["blocks"][0]["percent"], 100)
        self.run_account("redeem-reset", home=self.box.home / ".codex")
        self.assertEqual(len(self.consumed()), 2)
        self.assertNotEqual(self.consumed()[0]["idempotencyKey"], self.consumed()[1]["idempotencyKey"],
                            "each press is its own attempt")

    def test_redeem_reset_says_each_of_codexs_answers_and_never_spends_on_an_unknown_folder(self):
        self.sven_like()
        fake = json.loads((self.box.home / ".codex" / "fake-codex.json").read_text())
        for consume, kind, text in (({"outcome": "nothingToReset"}, "hud", "Your Codex usage doesn't need a reset right now"),
                                    ({"outcome": "noCredit"}, "hud", "That Codex account has no limit reset credits left"),
                                    ({"outcome": "alreadyRedeemed"}, "hud", "That reset credit was already used · 2 reset credits left"),
                                    ({"error": {"code": -32600, "message": "chatgpt authentication required for rate limit reset credits"}},
                                     "alert", "Codex didn't redeem the reset")):
            self.codex_says(dict(fake, consume=consume))
            r = self.run_account("redeem-reset", home=self.box.home / ".codex")
            self.assertEqual([m["text"] for m in r.of_type(kind)], [text], consume)
        self.assertEqual(r.of_type("alert")[0]["note"], "chatgpt authentication required for rate limit reset credits")
        spent = len(self.consumed())
        outside = self.box.home / "elsewhere"
        outside.mkdir()
        (outside / "fake-codex.json").write_text(json.dumps(dict(fake, consume={"outcome": "reset"})))
        r = self.run_account("redeem-reset", home=outside)
        self.assertEqual([h["text"] for h in r.of_type("hud")], ["That Codex account is no longer in AI usage"])
        self.assertEqual((len(self.consumed()), self.consumed("elsewhere")), (spent, []), "a folder AI usage doesn't ask is never spent on")
        self.assertEqual(len(self.run_account("redeem-reset").of_type("hud")), 1, "a press with no account names none")
        self.assertEqual(len(self.consumed()), spent)

    def test_a_redeem_codex_never_answered_is_retried_with_its_own_key(self):
        """Codex quiet, an error, or the run stopped: the key stays in paths.data, so the next press is the same attempt
        and can't spend a second credit; once Codex says the outcome, the press after is a new attempt."""
        self.sven_like()
        fake = json.loads((self.box.home / ".codex" / "fake-codex.json").read_text())
        self.codex_says(dict(fake, consume={"silent": True}))
        r = self.run_account("redeem-reset", home=self.box.home / ".codex")
        self.assertEqual([a["text"] for a in r.of_type("alert")], ["Codex didn't answer about the reset"])
        key = "redeem-%s.json" % hashlib.sha1(str(self.box.home / ".codex").encode()).hexdigest()[:12]
        self.assertTrue((self.box.root / "data" / key).exists(), "the attempt's key is kept in paths.data")
        self.assertFalse((self.box.cache / key).exists(), "never in the cache, which may be purged")
        self.codex_says(dict(fake, consume={"error": {"code": -32603, "message": "rate limit reset consume timed out"}}))
        self.assertEqual(len(self.run_account("redeem-reset", home=self.box.home / ".codex").of_type("alert")), 1)
        self.codex_says(dict(fake, consume={"outcome": "reset"}))
        self.assertEqual(len(self.run_account("redeem-reset", home=self.box.home / ".codex").of_type("hud")), 1)
        self.run_account("redeem-reset", home=self.box.home / ".codex")
        keys = [c["idempotencyKey"] for c in self.consumed()]
        self.assertEqual(len(keys), 4)
        self.assertEqual(keys[0], keys[1], "the retry after no answer reuses the attempt's key")
        self.assertEqual(keys[1], keys[2], "an error says no outcome, so the next press is the same attempt again")
        self.assertNotEqual(keys[2], keys[3], "once Codex said the outcome, the next press is a new attempt")
        self.assertFalse((self.box.root / "data" / key).exists())

    def test_redeem_spends_nothing_when_its_key_cant_be_kept(self):
        """An unwritable data folder (write_json swallows the failure) or no cache folder (no lock): refused before
        Codex is asked, so no credit can go without its key on disk."""
        self.sven_like()
        asked = self.codex_calls()
        fake = json.loads((self.box.home / ".codex" / "fake-codex.json").read_text())
        self.codex_says(dict(fake, consume={"outcome": "reset"}))
        data = self.box.root / "data"
        data.mkdir(parents=True, exist_ok=True)
        data.chmod(0o500)
        self.addCleanup(data.chmod, 0o700)
        r = self.run_account("redeem-reset", home=self.box.home / ".codex")
        self.assertEqual([e["text"] for e in r.of_type("error")],
                         ["could not save the reset's key in its data folder, so nothing was spent"])
        self.assertEqual((self.consumed(), self.codex_calls()), ([], asked), "Codex is never asked")
        data.chmod(0o700)
        # No cache folder: called in-process with Codex's call replaced, so even a broken guard reaches no codex.
        sent, asked = [], []
        run = {"command": "redeem-reset", "context": {"home": str(self.box.home / ".codex")}, "paths": {"data": str(data)}}
        with mock.patch.object(ai_usage, "send", sent.append), mock.patch.object(ai_usage, "codex_rpc", lambda *a: asked.append(a)):
            ai_usage.redeem_reset(run)
        self.assertEqual((sent, asked), ([{"type": "error", "text": "got no cache folder, so nothing was spent"}], []))

    def test_redeem_only_on_an_account_ai_usage_asks_now(self):
        """asked_account takes codex_accounts' own filter: another login only while List other Codex folders is on, a
        Pilot account only once it is signed in and not signing in."""
        self.sven_like()
        fake = dict(json.loads((self.box.home / ".codex" / "fake-codex.json").read_text()), consume={"outcome": "reset"})
        other = self.box.home / ".codex-work"
        self.codex_says(fake, home=".codex-work")
        (other / "auth.json").write_text(json.dumps({"bot": SECRET_SAMPLE}))
        off = {"otherCodex": False}
        r = self.run_account("redeem-reset", home=other, preferences=off)
        self.assertEqual([h["text"] for h in r.of_type("hud")], ["That Codex account is no longer in AI usage"])
        self.assertEqual(self.consumed(".codex-work"), [], "List other Codex folders off: never spent on")
        self.run_account("redeem-reset", home=other)
        self.assertEqual(len(self.consumed(".codex-work")), 1, "on, the same login is asked and redeems")
        account = self.accounts_root() / "1"
        account.mkdir(parents=True)
        (account / "fake-codex.json").write_text(json.dumps(fake))
        r = self.run_account("redeem-reset", home=account)
        self.assertEqual([h["text"] for h in r.of_type("hud")], ["That Codex account is no longer in AI usage"])
        self.assertFalse((account / "consumed.jsonl").exists(), "a Pilot account not signed in is never spent on")

    def test_no_redeem_without_a_credit(self):
        n = self.now
        self.codex_says(codex_answer(EMAIL, "plus", live_window(11, 300, n + HOUR), live_window(13, 10080, n + DAY),
                                     credits=((n + 9 * DAY, "redeemed"),)))
        self.assertNotIn("redeem-reset", json.dumps(self.popover(home=self.box.home)))
        self.assertNotIn("redeem-reset", json.dumps(self.popover(home=self.box.home, pilot=self.CALM)))

    def check_quiet(self, result):
        self.assertNotIn(SECRET_SAMPLE, result)
        return result

    def detail(self):
        r = self.run_ext("usage", home=self.box.home)
        self.check_quiet(r.stdout)
        d = r.detail
        self.assertIsInstance(d["markdown"], str)
        for row in d["metadata"]:
            self.assertIsInstance(row["label"], str)
            self.assertIsInstance(row["text"], str)
        for action in d["actions"]:
            self.assertActionShape(action)
        return d, {row["label"]: row["text"] for row in d["metadata"]}

    def hud(self):
        r = self.run_ext("summary", home=self.box.home)
        self.check_quiet(r.stdout)
        huds = r.of_type("hud")
        self.assertEqual(len(huds), 1, r.stdout)
        return huds[0]["text"]

    def test_popover_like_codexbar_then_the_bar_from_codex_itself(self):
        self.sven_like()
        n = self.now
        blocks = self.popover(home=self.box.home)
        self.check_quiet(json.dumps(blocks))
        claude = card(blocks, "Claude")
        self.assertEqual((claude["subtitle"], claude["aside"], claude["asideNote"]),
                         ("Updated %s" % hhmm(n - 3 * MIN), EMAIL, "Max 20x"))
        self.assertEqual(claude["blocks"], [
            {"type": "meter", "label": "Session", "percent": 90, "value": "90% left", "tone": "fine", "mark": 66.7,
             "markTone": "fine", "resetsAt": n + 200 * MIN, "note": "23% in reserve · Lasts until reset"},
            {"type": "meter", "label": "Weekly", "percent": 10, "value": "10% left", "tone": "alert", "mark": 28.6,
             "markTone": "alert", "resetsAt": n + 2 * DAY, "note": "19% in deficit · Runs out in 13h 21m"},
            {"type": "meter", "label": "Fable weekly", "percent": 100, "value": "100% left", "tone": "fine", "mark": 28.6,
             "markTone": "fine", "resetsAt": n + 2 * DAY, "note": "71% in reserve · Lasts until reset"}],
            "Claude never shows CodexBar's headroom hint")
        codex = card(blocks, "Codex")
        self.assertTrue(codex["subtitle"].startswith("Updated "), codex["subtitle"])
        self.assertEqual((codex["aside"], codex["asideNote"]), (EMAIL, "Plus"))
        self.assertEqual(codex["blocks"][:2], [
            {"type": "meter", "label": "Session", "percent": 89, "value": "89% left", "tone": "fine", "mark": 50.0,
             "markTone": "fine", "resetsAt": n + 150 * MIN, "note": "39% in reserve · Lasts until reset · 1.5× headroom"},
            {"type": "meter", "label": "Weekly", "percent": 87, "value": "87% left", "tone": "fine", "mark": 57.1,
             "markTone": "fine", "resetsAt": n + 4 * DAY, "note": "30% in reserve · Lasts until reset · 1.5× headroom"}])
        day = lambda t: ahead(t, n)
        self.assertEqual(codex["blocks"][2:], [{"type": "markdown", "text": "**Limit reset credits:** 2 available · expire "
                                                "%s, %s" % (day(n + 19 * DAY), day(n + 27 * DAY))},
                                               self.redeem(EMAIL, 2)],
                         "a zero credit balance is left out, as CodexBar does; Redeem reset asks first")
        rows = blocks[-2]["items"]
        self.assertEqual([r["title"] for r in rows], ["Claude status", "Codex status", "Claude usage dashboard",
                                                      "Codex usage dashboard", "Add Claude account…", "Add Codex account…"])
        self.assertEqual([r["actions"] for r in rows[-2:]], [[self.ADD_CLAUDE], [self.ADD_CODEX]])
        self.assertEqual(blocks[-1]["text"], "Codex's numbers come from Codex itself. Pilot reads no sign-in token, unless "
                         "you turn on Read Claude's sign-in: then it uses Claude Code's for one usage read at a time, never "
                         "storing or renewing it.")
        self.assertEqual(self.codex_calls(), [str(self.box.home / ".codex")])
        bar = self.bar(home=self.box.home)
        self.assertEqual((bar["text"], bar["tone"], bar["gauges"]),
                         ("", "alert", [{"icon": "claude", "text": "90%", "tone": "alert"}, {"icon": "openai", "text": "89%"}]),
                         "CodexBar's menu bar: each logo and its session left, in the tone of its most used window")
        self.assertEqual(bar["blocks"], blocks[:-1], "the bar line carries the popover's cards until it answers")
        self.assertEqual(len(self.codex_calls()), 1, "a fresh answer is not asked again")
        self.assertEqual(self.hud(), "Claude: Session 90% left, Weekly 10% left, Fable weekly 100% left · "
                                     "Codex: Session 89% left, Weekly 87% left")

    CALM = {"blocks": "stats, meter, list, markdown, buttons, section, chat, input, hero, strip, note, links"}

    def test_a_pilot_that_draws_notes_and_links_gets_the_calm_popover(self):
        """Pilot Q138, design A: the cards keep their bars; the pace words, the email, when it was read and the credits'
        expiry go on hover; credits are one note; the status pages, dashboards and Add Codex account one links row; no
        footnote. The bar line carries the same blocks."""
        self.sven_like()
        n = self.now
        blocks = self.popover(home=self.box.home, pilot=self.CALM)
        self.check_quiet(json.dumps(blocks))
        claude = card(blocks, "Claude")
        self.assertEqual((claude["icon"], claude["aside"], claude["asideNote"], claude.get("subtitle")),
                         ("claude", "sven", "Max 20x", None), "a fresh read says when only on hover")
        self.assertEqual(claude["help"], "%s · Updated %s" % (EMAIL, hhmm(n - 3 * MIN)))
        self.assertEqual(claude["blocks"][1], {"type": "meter", "label": "Weekly", "percent": 10, "value": "10% left", "tone": "alert",
                                               "mark": 28.6, "markTone": "alert", "resetsAt": n + 2 * DAY,
                                               "help": "19% in deficit · Runs out in 13h 21m"})
        self.assertFalse([m for c in cards(blocks, "Claude") + cards(blocks, "Codex") for m in c["blocks"] if "note" in m])
        codex = card(blocks, "Codex")
        self.assertEqual((codex["icon"], codex["aside"], codex["asideNote"], codex.get("subtitle")), ("openai", "sven", "Plus", None))
        day = lambda t: ahead(t, n)
        self.assertEqual(codex["blocks"][2], {"type": "note", "icon": "reset", "text": "2 reset credits",
                                              "aside": "next expires " + time.strftime("%-d %b", time.localtime(n + 19 * DAY)),
                                              "help": "Expire %s, %s" % (day(n + 19 * DAY), day(n + 27 * DAY))})
        self.assertEqual(codex["blocks"][3], self.redeem(EMAIL, 2), "the popover's card redeems too, asked first")
        row = blocks[-1]
        self.assertEqual([(i.get("title"), i.get("icon"), i.get("tone"), i.get("word"), i["help"]) for i in row["items"]], [
            ("Claude", None, "fine", None, "Claude status: All Systems Operational"),
            ("Codex", None, "fine", None, "Codex status: All Systems Operational"),
            (None, "chart", None, None, "Usage dashboards"), (None, "plus", None, None, "Add Claude account or Add Codex account…")])
        self.assertEqual(row["items"][3]["actions"], [self.ADD_CLAUDE, self.ADD_CODEX], "Claude's through Ghostex, Codex's own")
        self.assertEqual([a["url"] for a in row["items"][2]["actions"]],
                         ["https://claude.ai/settings/usage", "https://chatgpt.com/codex/cloud/settings/analytics#usage"])
        self.assertNotIn(ai_usage.FOOTNOTE, json.dumps(blocks), "the footnote stays on the page")
        self.assertEqual(self.bar(home=self.box.home, pilot=self.CALM)["blocks"], blocks)
        self.assertIn(ai_usage.FOOTNOTE, json.dumps(self.page(home=self.box.home, pilot=self.CALM)), "the page keeps every word")

    def test_calm_status_words_and_quiet_accounts_last(self):
        """A status that is not fine says its word beside its name; an account Codex didn't answer for, or a Gemini whose
        limit is unknown, is one quiet line after the cards, why on hover."""
        n = self.now
        self.status_pages({"codex": {"indicator": "minor", "description": "Partial System Degradation",
                                     "updated": n - DAY}}, age=MIN)
        self.codex_says(codex_answer(EMAIL, "plus", live_window(20, 300, n + HOUR), live_window(30, 10080, n + DAY)))
        self.write(self.box.home / ".codex-pro" / "auth.json", json.dumps({"bot": SECRET_SAMPLE}))
        self.box.shim("gemini")
        blocks = self.popover(home=self.box.home, pilot=self.CALM)
        self.check_quiet(json.dumps(blocks))
        sections = [b for b in blocks if b["type"] == "section"]
        quiet = [b for b in sections if not b["blocks"]]
        self.assertEqual(sections[-len(quiet):], quiet, "the quiet lines come after every card")
        pro = next(b for b in quiet if b.get("aside") == "~/.codex-pro")
        self.assertEqual((pro["icon"], pro["subtitle"], pro["help"]), ("openai", "no logs", ai_usage.CODEX_WORDS["missing"][1]))
        gemini = card(blocks, "Gemini")
        self.assertEqual((gemini["subtitle"], gemini["blocks"]), ("limit unknown", []))
        codex_link = blocks[-1]["items"][1]
        self.assertEqual((codex_link["tone"], codex_link["word"], codex_link["help"]),
                         ("warn", "minor", "Codex status: Partial System Degradation · updated 1 d ago"))
        self.assertNotIn("tone", blocks[-1]["items"][0], "a status not read yet has no dot")

    def test_claude_takes_claude_codes_read_unless_the_status_line_is_10_min_newer(self):
        """CodexBar 2026-10-11 08:47: Claude Code's cached read said week 50% used (CodexBar: 50% left) while the status
        line said 49, and the session reset 09:49:59 UTC where the status line said 09:50."""
        n = self.now
        self.status("s", statusline(n - MIN, (34, n + HOUR), (49, n + DAY)), age=MIN)
        self.claude_cache(claude_json(n - 4 * MIN, (34, n + HOUR - 1), (50, n + DAY - 1), (0, n + DAY)))
        claude = card(self.popover(home=self.box.home), "Claude")
        self.assertEqual([(m["label"], m["value"], m["resetsAt"]) for m in claude["blocks"]],
                         [("Session", "66% left", n + HOUR - 1), ("Weekly", "50% left", n + DAY - 1),
                          ("Fable weekly", "100% left", n + DAY)])
        self.assertEqual(claude["subtitle"], "Updated " + hhmm(n - 4 * MIN))
        self.claude_cache(claude_json(n - 12 * MIN, (34, n + HOUR - 1), (50, n + DAY - 1), (0, n + DAY)))
        claude = card(self.popover(home=self.box.home), "Claude")
        self.assertEqual([(m["label"], m["value"]) for m in claude["blocks"]],
                         [("Session", "66% left"), ("Weekly", "51% left"), ("Fable weekly", "100% left")],
                         "a status line over 10 minutes newer wins the session and the week")
        self.assertEqual([m["resetsAt"] for m in claude["blocks"]], [n + HOUR - 1, n + DAY - 1, n + DAY],
                         "with the cached read's exact reset times, as CodexBar shows them")
        self.claude_cache(claude_json(n - 4 * MIN, (30, n + HOUR), (40, n + DAY), (5, n + DAY), cached_for="someone-else"))
        claude = card(self.popover(home=self.box.home), "Claude")
        self.assertEqual([(m["label"], m["value"]) for m in claude["blocks"]],
                         [("Session", "66% left"), ("Weekly", "51% left")], "another account's cached read is not used")
        self.assertEqual(claude["subtitle"], "Updated " + hhmm(n - MIN))

    def test_the_newest_status_line_with_limits_wins(self):
        n = self.now
        self.status("old", statusline(n - DAY, (90, n + HOUR), (90, n + DAY)), age=DAY)
        self.status("mid", statusline(n - 10 * MIN, (12, n + HOUR), (34, n + DAY)), age=10 * MIN)
        self.status("newer-no-limits", statusline(n - 5 * MIN), age=5 * MIN)
        self.status("newest-half-written", '{"version":1,"payl', age=0)
        self.assertEqual(self.face(self.bar(home=self.box.home)), "claude 88%")

    def test_claude_takes_ghostexs_reading_when_claude_code_keeps_none(self):
        """Sven 2026-11-26: Claude Code 2.1.332 keeps no cached read and the status line was a day old (week 8% used)
        while Ghostex had read 47% minutes before; the plan is Ultra (`planDisplayName`), not Max 20x. Ghostex's rows
        as read live that day: 7d and a model's week, no 5h window."""
        n = self.now
        self.status("old", statusline(n - DAY, None, (8, n + 4 * HOUR)), age=DAY)
        account = claude_json(n)
        del account["cachedUsageUtilization"]
        account["oauthAccount"]["planDisplayName"] = "Ultra"
        self.claude_cache(account)
        row = {"id": "a0", "number": "1", "provider": "claude", "email": EMAIL, "state": "ready", "sessions": [],
               "resetCredits": 0, "resetCreditDetails": [], "resetCreditsError": None,
               "usageUpdatedAt": iso(n - 2 * MIN), "usageStale": False, "usage": [
                   {"id": "sevenDay", "label": "7d", "usedPercent": 47, "resetsAt": iso_offset(n + 4 * HOUR)},
                   {"id": "Fable", "label": "Fable 7d", "usedPercent": 15, "resetsAt": iso_offset(n + 4 * HOUR), "model": "Fable"}]}
        self.ghostex_file.write_text(json.dumps({"ok": True, "accounts": [row], "helpers": {}}))
        self.ghostex_read()
        claude = card(self.popover(home=self.box.home), "Claude")
        self.assertEqual([(m["label"], m["value"]) for m in claude["blocks"]], [("Weekly", "53% left"), ("Fable weekly", "85% left")])
        self.assertEqual((claude["subtitle"], claude["asideNote"]), ("Updated " + hhmm(n - 2 * MIN), "Ultra"))

    def test_a_slow_ghostex_still_brings_every_claude_account(self):
        """Sven 2026-12-13, dev build 3785: Ghostex took 1.8 to 10.5 s to list its accounts at load 40 to 70. The page
        and popover waited 1 s for it and failed every time, and each failure put the bar's own ask off again, so the
        work account's card never showed."""
        n = self.now
        self.claude_cache(claude_json(n - MIN, (10, n + HOUR), (20, n + DAY)))
        self.ghostex_says(("claude", EMAIL, [], None), ("claude", OTHER, [], None))
        self.box.shim("ghostex", 'printf "%%s\\n" "ghostex $*" >> "%s"\nsleep 1.5\nexec cat "%s"'
                      % (self.box.log, self.ghostex_file))
        self.page(home=self.box.home)
        self.bar(home=self.box.home)
        self.assertTrue(self.wait_for(lambda: len(cards(self.page(home=self.box.home), "Claude")) == 2, 8),
                        (self.ghostex_calls(), (self.box.cache / "claude-resets.json").read_text()))

    def test_signed_in_to_the_work_account_still_shows_the_personal_one(self):
        """Sven 2026-12-13, 3.11.0 installed: 'it now replaced my personal claude with work claude, i want them both'.
        Claude Code was signed in with the work account, so its card was Work's; Personal, Ghostex's default, could only
        come from Ghostex, whose every ask failed (the 1 s inline wait), so it never showed."""
        n = self.now
        work = claude_json(n - MIN, (10, n + HOUR), (20, n + DAY))
        work["oauthAccount"]["emailAddress"] = OTHER
        self.claude_cache(work)
        self.ghostex_says(("claude", EMAIL, [], None), ("claude", OTHER, [], None))
        self.box.shim("ghostex", 'printf "%%s\\n" "ghostex $*" >> "%s"\nsleep 1.5\nexec cat "%s"'
                      % (self.box.log, self.ghostex_file))
        both = lambda: [OTHER in json.dumps(c) and EMAIL not in json.dumps(c) or EMAIL in json.dumps(c)
                        for c in cards(self.popover(home=self.box.home), "Claude")]
        self.page(home=self.box.home)
        self.bar(home=self.box.home)
        self.assertTrue(self.wait_for(lambda: len(both()) == 2, 8),
                        (self.ghostex_calls(), (self.box.cache / "claude-resets.json").read_text()))
        shown = cards(self.popover(home=self.box.home), "Claude")
        self.assertEqual([OTHER in json.dumps(shown[0]), EMAIL in json.dumps(shown[1])], [True, True],
                         "Work, the signed-in account, first; Personal from Ghostex beside it")

    def test_failures_left_by_an_older_version_hold_off_no_look_for_an_hour(self):
        """Sven 2026-12-13, 3.12.0 just installed over 3.11.0: still one Claude card. 3.11.0's failed inline asks left
        fails 5 in the cache, and 3.12.0 kept their backoff (5 min doubled per failure, at most an hour), so no run asked
        Ghostex for its accounts. A look asks again once the last ask is 5 minutes old, whatever failed before."""
        n = self.now
        self.claude_cache(claude_json(n - MIN, (10, n + HOUR), (20, n + DAY)))
        self.ghostex_says(("claude", EMAIL, [], None), ("claude", OTHER, [], None))
        (self.box.cache / "claude-resets.json").write_text(json.dumps(
            {"credits": {}, "usage": {}, "accounts": [], "fails": 5, "at": time.time() - 6 * MIN}))
        self.popover(home=self.box.home)
        self.assertTrue(self.wait_for(lambda: len(cards(self.popover(home=self.box.home), "Claude")) == 2, 8),
                        (self.ghostex_calls(), (self.box.cache / "claude-resets.json").read_text()))
        self.popover(home=self.box.home)
        self.assertEqual(len(self.ghostex_calls()), 1, "the answer is kept: no second ask within 30 s")

    def test_every_claude_account_in_ghostex_gets_its_own_card(self):
        """Sven 2026-12-13: Ghostex holds a work account beside the personal one Claude Code is signed in with. Each gets
        a card, the signed-in one first whatever Ghostex's order, the other from Ghostex's reading alone."""
        n = self.now
        self.claude_cache(claude_json(n - MIN, (10, n + HOUR), (20, n + DAY)))
        row = lambda i, email, name, usage, credits: {
            "id": "a%d" % i, "number": str(i + 1), "provider": "claude", "email": email, "name": name, "state": "ready",
            "sessions": [], "resetCredits": len(credits), "resetCreditDetails": credits, "resetCreditsError": None,
            "usageUpdatedAt": iso(n - 4 * MIN), "usageStale": False, "usage": usage}
        work = row(0, OTHER, "Work", [
            {"id": "fiveHour", "label": "5h", "usedPercent": 30, "resetsAt": iso_offset(n + 2 * HOUR)},
            {"id": "sevenDay", "label": "7d", "usedPercent": 40, "resetsAt": iso_offset(n + 3 * DAY)}],
            [{"id": "weekly-reset", "expiresAt": iso_offset(n + 10 * DAY)}])
        personal = row(1, EMAIL, "Personal", [
            {"id": "sevenDay", "label": "7d", "usedPercent": 20, "resetsAt": iso_offset(n + DAY)}], [])
        codex = dict(row(2, "codex@example.com", "codex@example.com", [], []), provider="codex")
        self.ghostex_file.write_text(json.dumps({"ok": True, "accounts": [work, personal, codex], "helpers": {}}))
        self.ghostex_read()
        blocks = self.popover(home=self.box.home)
        self.check_quiet(json.dumps(blocks))
        first, second = cards(blocks, "Claude")
        self.assertEqual(first["aside"], EMAIL, "the account Claude Code signed in with first")
        self.assertEqual((second["aside"], second["asideNote"], second["subtitle"]), (OTHER, "Work", "Updated " + hhmm(n - 4 * MIN)))
        self.assertEqual([(m["label"], m["value"]) for m in second["blocks"] if m["type"] == "meter"],
                         [("Session", "70% left"), ("Weekly", "60% left")])
        self.assertIn("1 available", json.dumps(second))
        self.assertIn(self.REDEEM_CLAUDE, second["blocks"])
        calm = cards(self.popover(home=self.box.home, pilot=self.CALM), "Claude")
        self.assertEqual([(c["aside"], c.get("asideNote")) for c in calm], [("sven", "Max 20x"), ("work", "Work")])
        self.assertEqual(len(cards(self.page(home=self.box.home), "Claude")), 2)
        self.assertEqual(len(cards(self.bar(home=self.box.home)["blocks"], "Claude")), 2)
        self.assertIn("## Claude · Work", self.detail()[0]["markdown"])
        self.assertIn("Claude Work: Session 70% left, Weekly 60% left", self.hud())
        # 3.9.0's answer, kept a moment ago without the account list: asked again, not taken as no other account.
        (self.box.cache / "claude-resets.json").write_text(json.dumps({"at": time.time(), "credits": {}, "usage": {}}))
        self.assertTrue(self.wait_for(lambda: len(cards(self.popover(home=self.box.home), "Claude")) == 2))
        hidden = self.popover(home=self.box.home, preferences={"claudeAccounts": False})
        self.assertEqual([c["aside"] for c in cards(hidden, "Claude")], [EMAIL], "the setting hides the others")
        # Ghostex with no reading of the work account yet: its card says so, not Claude Code's words.
        work["usage"] = []
        self.ghostex_file.write_text(json.dumps({"ok": True, "accounts": [work, personal], "helpers": {}}))
        self.ghostex_read()
        second = cards(self.popover(home=self.box.home), "Claude")[1]
        self.assertEqual(second["blocks"][0], {"type": "markdown", "text": "Ghostex has no usage reading of this account yet."})

    def test_with_two_claude_accounts_the_status_line_is_not_taken(self):
        """Sven 2026-12-13: the newest status line came from a session on the work account (week 17% left), and with
        Ghostex's read over 10 minutes older it showed on the personal card. A status line names no account, so while
        Ghostex holds more than one, only Ghostex's and Claude Code's own reads count."""
        n = self.now
        self.status("work", statusline(n - MIN, (0, n + HOUR), (83, n + DAY)), age=MIN)
        account = claude_json(n)
        del account["cachedUsageUtilization"]
        self.claude_cache(account)
        row = lambda i, email, name, used: {
            "id": "a%d" % i, "number": str(i + 1), "provider": "claude", "email": email, "name": name, "state": "ready",
            "sessions": [], "resetCredits": 0, "resetCreditDetails": [], "resetCreditsError": None,
            "usageUpdatedAt": iso(n - 30 * MIN), "usageStale": False,
            "usage": [{"id": "sevenDay", "label": "7d", "usedPercent": used, "resetsAt": iso_offset(n + DAY)}]}
        self.ghostex_file.write_text(json.dumps({"ok": True, "accounts": [row(0, EMAIL, "Personal", 39),
                                                                          row(1, OTHER, "Work", 83)], "helpers": {}}))
        self.ghostex_read()
        personal, work = cards(self.popover(home=self.box.home), "Claude")
        self.assertEqual([(m["label"], m["value"]) for m in personal["blocks"] if m["type"] == "meter"], [("Weekly", "61% left")])
        self.assertEqual([(m["label"], m["value"]) for m in work["blocks"] if m["type"] == "meter"], [("Weekly", "17% left")])

    def test_claude_unknown_without_ghostex_or_a_reply(self):
        for setup in (lambda: None, lambda: self.status("bare", statusline(self.now))):
            setup()
            claude = card(self.popover(home=self.box.home), "Claude")
            self.assertEqual(claude["blocks"], [{"type": "markdown", "text": "Unknown until your next Claude Code reply."}])
            self.assertEqual(self.face(self.bar(home=self.box.home)), "AI")
        self.assertTrue(self.hud().startswith("Claude unknown"))

    def test_a_window_that_reset_since_shows_all_left_with_what_it_was(self):
        n = self.now
        self.status("s", statusline(n - 6 * HOUR, (88, n - HOUR), (61, n + DAY)), age=6 * HOUR)
        claude = card(self.popover(home=self.box.home), "Claude")
        self.assertEqual(claude["blocks"][0], {"type": "meter", "label": "Session", "percent": 100, "value": "100% left",
                                               "note": "reset since your last Claude Code reply (was 88% used)"})
        self.assertEqual(claude["subtitle"], "Updated %s" % hhmm(n - 6 * HOUR)
                         if time.localtime(n - 6 * HOUR)[:3] == time.localtime(n)[:3]
                         else "Updated yesterday %s" % hhmm(n - 6 * HOUR))
        bar = self.bar(home=self.box.home)
        self.assertEqual((self.face(bar), bar["tone"]), ("claude 100%", "warn"))

    def test_pace_used_up_and_unused(self):
        n = self.now
        self.status("s", statusline(n, (100, n + HOUR), (0, n + DAY)))
        session, week = card(self.popover(home=self.box.home), "Claude")["blocks"]
        self.assertEqual((session["value"], session["tone"], session["percent"]), ("0% left", "alert", 0))
        self.assertNotIn("note", session, "no pace once used up, as CodexBar")
        self.assertEqual((week["mark"], week["note"]), (round(100 - 600 / 7.0, 1), "86% in reserve · Lasts until reset"),
                         "nothing used: all of the expected use is in reserve, as CodexBar says")

    def accounts_root(self):
        return self.box.root / "data" / "codex-accounts"

    def grok(self, billing=None, signed_in=True):
        """The Grok CLI at ~/.grok/bin/grok (off PATH, as its installer leaves it), answering `billing`; signed in, it
        has a stand-in login file the extension must never open."""
        fake = self.box.root / "fake_grok.py"
        fake.write_text(FAKE_GROK)
        program = self.box.home / ".grok" / "bin" / "grok"
        program.parent.mkdir(parents=True, exist_ok=True)
        program.write_text('#!/bin/sh\nexec python3 "%s" "%s" "%s" "$@"\n' % (fake, self.box.log, self.box.root / "fake-grok.json"))
        program.chmod(0o755)
        login = self.box.home / ".grok" / "auth.json"
        if signed_in and not login.exists():
            login.write_text(json.dumps({"key": SECRET_SAMPLE}))
            login.chmod(0o000)  # unreadable: opening it would fail the run
        if billing is not None:
            (self.box.root / "fake-grok.json").write_text(json.dumps(billing))

    def grok_calls(self):
        return [c for c in self.box.shim_calls() if c.startswith("grok")]

    def grok_billing(self, used=58.0, tier="SuperGrok"):
        stamp = lambda t: time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(t)) + ".263+00:00"
        return {"billing": {"config": {"creditUsagePercent": used, "prepaidBalance": {"val": 0},
                                       "currentPeriod": {"type": "USAGE_PERIOD_TYPE_WEEKLY", "start": stamp(self.now - 3 * DAY),
                                                         "end": stamp(self.now + 4 * DAY)},
                                       "isUnifiedBillingUser": True},
                            "subscription_tier": tier}}

    def test_grok_card_from_grok_s_own_agent_never_its_sign_in(self):
        self.assertEqual(cards(self.popover(home=self.box.home), "Grok"), [], "no Grok CLI, no card")
        self.grok(self.grok_billing(), signed_in=False)
        for blocks in (self.popover(home=self.box.home), self.page(home=self.box.home)):
            self.assertEqual(card(blocks, "Grok")["subtitle"], "Sign in to Grok CLI")
        quiet = card(self.popover(home=self.box.home, pilot=self.CALM), "Grok")
        self.assertEqual((quiet["subtitle"], quiet["blocks"]), ("Sign in to Grok CLI", []))
        self.assertEqual(self.grok_calls(), [], "signed out, Grok is not asked")
        self.grok(signed_in=True)
        # The bar never waits on Grok: the first run says it is reading and hands the ask to one detached run.
        first = card(self.bar(home=self.box.home)["blocks"], "Grok")
        self.assertEqual(first["subtitle"], "Reading Grok's usage")
        answer = self.box.cache / "grok.json"
        self.assertTrue(self.wait_for(lambda: json.loads(answer.read_text()).get("state") == "ok"), self.grok_calls())
        folder = self.box.cache / "grok-cwd"
        self.assertEqual(self.grok_calls(), ["grok agent --no-leader stdio @ %s" % folder.resolve(),
                                             "grok-method initialize", "grok-method _x.ai/billing"],
                         "Grok's agent in an empty folder of Pilot's: no session, no prompt, so no model runs")
        self.assertEqual(list(folder.iterdir()), [])
        self.assertNotIn(SECRET_SAMPLE, answer.read_text())
        grok = card(self.popover(home=self.box.home), "Grok")
        self.assertEqual((grok["subtitle"], grok.get("aside"), grok["asideNote"]),
                         ("Updated %s" % hhmm(json.loads(answer.read_text())["read_at"]), None, "SuperGrok"))
        meter = grok["blocks"][0]
        self.assertEqual((len(grok["blocks"]), meter["label"], meter["percent"], meter["value"], meter["resetsAt"]),
                         (1, "Weekly", 42, "42% left", self.now + 4 * DAY))
        self.assertIn("deficit", meter["note"], "its pace: 58% used 3 days into the week")
        calm = card(self.popover(home=self.box.home, pilot=self.CALM), "Grok")
        self.assertEqual((calm.get("icon"), calm["asideNote"], calm["blocks"][0]["value"]), (None, "SuperGrok", "42% left"))
        self.assertEqual(card(self.page(home=self.box.home), "Grok")["blocks"], grok["blocks"])
        detail = self.detail()[0]["markdown"]
        self.assertIn("## Grok\n- **Weekly** ", detail)
        self.assertIn("SuperGrok, updated ", detail)
        self.assertIn("Grok: Weekly 42% left", self.hud())
        self.assertNotIn("Grok", json.dumps(self.bar(home=self.box.home).get("gauges")), "the menu bar figure stays Claude's and Codex's")
        self.assertEqual(len(self.grok_calls()), 3, "an answer under 5 minutes old is not asked again")
        # Refresh now asks once more, detached; a changed answer, then a failed one, says only that usage is unavailable.
        self.grok({"billing": {"config": {"usage": 12}}})
        self.run_ext("refresh", home=self.box.home)
        self.assertTrue(self.wait_for(lambda: json.loads(answer.read_text()).get("state") == "unavailable"), self.grok_calls())
        self.assertFalse(self.wait_for(lambda: len(self.grok_calls()) > 6, 1), "one ask per refresh")
        blocks = self.popover(home=self.box.home)
        self.assertEqual({k: card(blocks, "Grok").get(k) for k in ("subtitle", "blocks", "asideNote")},
                         {"subtitle": "Grok usage unavailable", "blocks": [], "asideNote": None})
        self.assertEqual(card(blocks, "Claude")["type"], "section", "nothing else breaks")
        self.assertIn("**Grok usage unavailable.**", self.detail()[0]["markdown"])
        self.grok({"billing_error": {"code": -32000, "message": "Authentication required"}})
        self.run_ext("refresh", home=self.box.home)
        self.assertTrue(self.wait_for(lambda: json.loads(answer.read_text()).get("fails") == 2), answer.read_text())
        self.assertEqual(card(self.popover(home=self.box.home), "Grok")["subtitle"], "Grok usage unavailable")
        self.assertNotIn("Grok", self.hud())
        answer.write_text(json.dumps({"state": "pending", "at": time.time() - MIN}))
        self.assertEqual(card(self.popover(home=self.box.home), "Grok")["subtitle"], "Grok usage unavailable",
                         "an ask that died before it answered is not read forever")
        hidden = self.popover(home=self.box.home, preferences={"grok": False})
        self.assertEqual(cards(hidden, "Grok"), [], "the setting hides it")

    def test_grok_in_the_menu_bar_by_its_logo_one_checkbox_per_provider(self):
        """Sven 2026-12-13: Grok in the top bar by its logo, like Claude and Codex, each provider its own checkbox."""
        self.sven_like()
        self.grok(self.grok_billing(used=60.0))
        self.bar(home=self.box.home)
        answer = self.box.cache / "grok.json"
        self.assertTrue(self.wait_for(lambda: json.loads(answer.read_text()).get("state") == "ok"), self.grok_calls())
        bar = self.bar(home=self.box.home)
        self.assertEqual(self.face(bar), "claude 90% openai 89% grok 40%", "every provider by default")
        self.assertEqual(bar["gauges"][2], {"icon": "grok", "text": "40%", "tone": "warn"}, "60% used: amber")
        self.assertEqual(self.face(self.bar(home=self.box.home, preferences={"barClaude": False, "barCodex": False,
                                                                            "barWindow": "tightest"})), "grok 40%")

    def test_providers_shown_saved_before_the_checkboxes_still_picks_them(self):
        """3.12's one dropdown, still in Pilot's preferences.json: it sets the checkboxes until one of them is saved."""
        self.sven_like()
        self.grok(self.grok_billing(used=60.0))
        self.bar(home=self.box.home)
        answer = self.box.cache / "grok.json"
        self.assertTrue(self.wait_for(lambda: json.loads(answer.read_text()).get("state") == "ok"), self.grok_calls())
        saved = self.box.data.parent / "preferences.json"
        for old, face in (("both", "claude 90% openai 89%"), ("codex", "openai 89%"), ("grok", "grok 40%")):
            saved.write_text(json.dumps({"barProviders": old, "barWindow": "session"}))
            self.assertEqual(self.face(self.bar(home=self.box.home)), face, old)
        saved.write_text(json.dumps({"barProviders": "codex", "barGrok": False}))
        self.assertEqual(self.face(self.bar(home=self.box.home, preferences={"barGrok": False})), "claude 90% openai 89%",
                         "a checkbox saved: the old value is done")

    def test_add_claude_account_opens_ghostexs_own_accounts_settings(self):
        self.box.shim("ghostex")  # logs and succeeds
        r = self.run_account("add-claude-account")
        self.assertEqual(r.of_type("hud")[0]["text"], "Add the Claude account in Ghostex's Settings › Accounts")
        self.assertIn("ghostex settings open --tab accounts", self.ghostex_calls())
        self.box.shim("ghostex", "exit 1")
        self.assertEqual(self.run_account("add-claude-account").of_type("hud")[0]["text"], "Ghostex didn't open its Settings")

    def run_account(self, command, home=None, **kw):
        context = {"home": str(home)} if home else None
        r = self.run_ext(command, home=self.box.home, context=context, **kw)
        self.check_quiet(r.stdout)
        return r

    def wait_for(self, check, seconds=10):
        deadline = time.monotonic() + seconds
        while not check() and time.monotonic() < deadline:
            time.sleep(0.1)
        return check()

    def test_add_codex_account_runs_codexs_own_sign_in_in_a_folder_of_pilots(self):
        n = self.now
        self.codex_says(codex_answer(EMAIL, "plus", live_window(20, 300, n + HOUR), live_window(30, 10080, n + DAY)))
        r = self.run_account("add-account")
        alert = r.of_type("alert")[0]
        self.assertEqual(alert["text"], "Sign in to Codex in your browser")
        self.assertEqual(alert["actions"], [{"type": "open", "url": "https://auth.example.test/sign-in?x=1",
                                             "title": "Open sign-in page"}], "the alert waits for Codex's link and carries it")
        account = self.accounts_root() / "1"
        self.assertTrue(self.wait_for(lambda: self.codex_calls("login")), self.box.shim_calls())
        self.assertEqual(self.codex_calls("login"), [str(account)], "Codex's own login, in Pilot's folder")
        self.assertTrue(self.wait_for(lambda: "https://" in self.page_codex()[1]["blocks"][1]["actions"][0].get("url", "")))
        waiting = self.page_codex()[1]
        self.assertEqual((waiting["subtitle"], waiting["aside"]), ("Signing in", "Pilot account"))
        self.assertEqual([a["title"] for a in waiting["blocks"][1]["actions"]], ["Open sign-in page", "Remove"])
        self.assertEqual(waiting["blocks"][1]["actions"][0]["url"], "https://auth.example.test/sign-in?x=1")
        self.assertNotIn(str(account), self.codex_calls(), "nothing asks Codex in a folder while it signs in")
        self.assertEqual(self.blocks_message("bar", "popover", home=self.box.home)["refresh"], ai_usage.SIGNING_IN_REFRESH,
                         "the popover asks again while a sign-in waits, so the new card shows")
        for again in (self.run_account("add-account", home=account), self.run_account("add-account")):
            self.assertIn("Already waiting", again.of_type("alert")[0]["text"])
        self.assertEqual(self.codex_calls("login"), [str(account)], "a second click starts no second sign-in")
        self.assertFalse((self.accounts_root() / "2").exists())
        self.codex_says(codex_answer(OTHER, "pro", live_window(26, 300, n + HOUR), live_window(4, 10080, n + DAY)),
                        home=account)
        (account / "release-login").write_text("")
        self.assertTrue(self.wait_for(lambda: (account / "auth.json").exists() and not list(self.box.cache.glob("login-*"))))
        self.codex_read()
        codex = self.page_codex()
        self.assertEqual([(c["aside"], c["asideNote"], c["blocks"][0]["value"]) for c in codex],
                         [(EMAIL, "Plus", "80% left"), (OTHER, "Pro", "74% left")])
        self.assertEqual([a["title"] for a in codex[1]["blocks"][-1]["actions"]], ["Remove"])
        self.assertEqual(sorted(self.codex_calls()), sorted([str(self.box.home / ".codex"), str(account)]))
        self.assertNotIn(SECRET_SAMPLE, (account / "auth.json").read_text())
        self.assertEqual(len(cards(self.popover(home=self.box.home), "Codex")), 2)
        self.assertEqual(self.run_account("add-account").of_type("alert")[0]["text"], "Sign in to Codex in your browser")
        self.assertTrue((self.accounts_root() / "2").is_dir(), "a second add makes a second folder")
        (self.accounts_root() / "2" / "release-login").write_text("")
        self.assertTrue(self.wait_for(lambda: not list(self.box.cache.glob("login-*"))))

    def test_a_sign_in_codex_stops_says_why_and_the_next_try_reuses_its_folder(self):
        account = self.accounts_root() / "1"
        account.mkdir(parents=True)
        (account / "fail-login").write_text("")
        r = self.run_account("add-account")
        alert = r.of_type("alert")[0]
        self.assertEqual((alert["text"], alert["note"]),
                         ("Codex's sign-in stopped", "Error logging in: Address already in use (os error 48)"))
        self.assertEqual(self.codex_calls("login"), [str(account)], "the account never signed in is taken again")
        failed = self.page_codex()[1]
        self.assertEqual((failed["subtitle"], failed["blocks"][0]["text"]),
                         ("Sign-in failed", "Codex's sign-in stopped without signing in: "
                                            "Error logging in: Address already in use (os error 48)"))
        self.assertEqual([a["title"] for a in failed["blocks"][1]["actions"]], ["Sign in…", "Remove"])
        self.ghostex_read()  # no Ghostex answer pending either
        self.assertNotIn("refresh", self.blocks_message("bar", "popover", home=self.box.home))
        (account / "fail-login").unlink()
        self.assertEqual(self.run_account("add-account", home=account).of_type("alert")[0]["text"],
                         "Sign in to Codex in your browser")
        self.assertEqual(self.page_codex()[1]["subtitle"], "Signing in", "a new try clears the failure")
        (account / "release-login").write_text("")
        self.assertTrue(self.wait_for(lambda: not list(self.box.cache.glob("login-*"))), "a sign-in that ends signed in leaves nothing")
        (account / "auth.json").unlink()
        (account / "fail-login").write_text("")
        self.run_account("add-account", home=account)
        self.assertTrue(list(self.box.cache.glob("login-*-failed.json")))
        self.run_account("remove-account", home=account)
        self.assertFalse(list(self.box.cache.glob("login-*")), "Remove clears a failed sign-in's note too")

    def page_codex(self):
        return cards(self.page(home=self.box.home), "Codex")

    def test_remove_signs_out_with_codex_then_deletes_the_folder(self):
        account = self.accounts_root() / "1"
        self.write(account / "auth.json", '{"stand_in": "signed in"}')
        self.codex_says({"account": {"type": "chatgpt", "email": OTHER, "planType": "plus"}, "limits": None},
                        home=account)
        self.codex_read()
        signed = cards(self.popover(home=self.box.home), "Codex")[1]
        self.assertEqual(signed["aside"], OTHER)
        self.assertIn("remove-account", json.dumps(signed["blocks"]), "an account without numbers offers Remove")
        r = self.run_account("remove-account", home=account)
        self.assertEqual(r.of_type("hud")[0]["text"], "Removed the Codex account from Pilot")
        self.assertEqual(self.codex_calls("logout"), [str(account)])
        self.assertFalse(account.exists())
        self.assertEqual(len(cards(self.popover(home=self.box.home), "Codex")), 1)
        outside = self.box.home / ".codex"
        self.assertIn("already gone", self.run_account("remove-account", home=outside).of_type("hud")[0]["text"])
        self.assertTrue(outside.exists(), "only Pilot's own folders are ever removed")

    def test_an_account_signed_out_offers_sign_in_and_one_held_by_another_run_is_not_asked(self):
        account = self.accounts_root() / "1"
        self.codex_says(codex_answer(EMAIL, "plus", live_window(20, 300, self.now + HOUR), None))
        account.mkdir(parents=True)
        quiet = cards(self.popover(home=self.box.home), "Codex")[1]
        self.assertEqual((quiet["subtitle"], quiet["blocks"][0]["text"]),
                         ("Not signed in", "You're not signed in yet. Sign in with the account you want to add."))
        self.assertEqual([a["title"] for a in quiet["blocks"][1]["actions"]], ["Sign in…", "Remove"])
        self.assertEqual(quiet["blocks"][1]["actions"][0]["context"], {"home": str(account)})
        self.write(account / "auth.json", '{"stand_in": "signed in"}')
        self.codex_says(codex_answer(EMAIL, "plus", live_window(20, 300, self.now + HOUR), None), home=account)
        with open(self.box.cache / ai_usage.lock_name(str(account)), "a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.codex_read()
            self.assertEqual(self.codex_calls(), [str(self.box.home / ".codex")],
                             "another run holds that folder: it is not asked")
            self.assertFalse(self.live_cache(account).exists(), "and no failure is saved for it")
        self.codex_read()
        same = cards(self.popover(home=self.box.home), "Codex")
        self.assertEqual(same[1]["aside"], EMAIL)
        self.assertIn(ai_usage.SAME, json.dumps(same[1]["blocks"]))

    def test_status_pages_and_dashboards_under_the_cards(self):
        self.status_pages({"claude": {"indicator": "minor", "description": "Partially Degraded Service",
                                      "updated": self.now - 23 * MIN}}, age=MIN)
        rows = self.popover(home=self.box.home)[-2]["items"]
        self.assertEqual(rows[0], {"title": "Claude status", "subtitle": "Partially Degraded Service · updated 23 min ago",
                                   "badges": [{"text": "minor", "tone": "warn"}],
                                   "actions": [{"type": "open", "url": "https://status.claude.com/", "title": "Open status page"}]})
        self.assertEqual(rows[1]["subtitle"], "unknown")
        self.assertEqual([r["actions"][0]["url"] for r in rows[2:4]],
                         ["https://claude.ai/settings/usage", "https://chatgpt.com/codex/cloud/settings/analytics#usage"])
        self.assertFalse(self.wait_for(lambda: "--status" in " ".join(self.box.shim_calls()), 0.3))

    def test_status_read_from_each_status_page(self):
        pages = self.box.root / "pages"
        for key, body in (("claude", {"page": {"updated_at": "2026-10-11T06:24:21.024Z"},
                                      "status": {"indicator": "minor", "description": "Partially Degraded Service"}}),
                          ("codex", "not json")):
            self.write(pages / key / "api" / "v2" / "status.json", body if isinstance(body, str) else json.dumps(body))
        saved = dict(ai_usage.STATUS_PAGES)
        ai_usage.STATUS_PAGES.update((k, (pages / k).as_uri()) for k in saved)
        try:
            ai_usage.background_status(str(self.box.cache))
        finally:
            ai_usage.STATUS_PAGES.update(saved)
            signal.alarm(0)
        found = json.loads((self.box.cache / "status.json").read_text())
        self.assertEqual(found["claude"], {"indicator": "minor", "description": "Partially Degraded Service",
                                           "updated": 1791699861})
        self.assertNotIn("codex", found, "a page that fails is left out")

    def test_tones_amber_from_60_red_from_85_used(self):
        n = self.now
        self.status("s", statusline(n, (59.5, n + HOUR), (12, n + DAY)))
        self.codex_says(codex_answer(EMAIL, "pro", live_window(60, 300, n + HOUR), live_window(12, 10080, n + DAY)))
        self.codex_read()
        bar = self.bar(home=self.box.home)
        self.assertEqual((self.face(bar), bar["tone"]), ("claude 40% openai 40%", "warn"))
        self.assertEqual([g.get("tone") for g in bar["gauges"]], [None, "warn"])
        tones = [m["tone"] for c in bar["blocks"][:2] for m in c["blocks"] if m["type"] == "meter"]
        self.assertEqual(tones, ["fine", "fine", "warn", "fine"])

    def test_codex_from_its_logs_while_it_does_not_answer(self):
        n = self.now
        self.codex_log("older", [codex_event(n - 2 * DAY, window(90.0, 300, n + HOUR), window(95.0, 10080, n + DAY))],
                       age=2 * DAY)
        self.codex_log("newest", [
            codex_event(n - 20 * MIN, window(40.0, 300, n + HOUR), window(10.0, 10080, n + DAY)),
            codex_event(n - 10 * MIN, window(52.0, 300, resets_in=2 * HOUR + 10 * MIN + 30), window(18.0, 10080, n + DAY),
                        credits={"has_credits": True, "unlimited": True, "balance": None}),
            codex_event(n - 5 * MIN, None, None, limit_id="premium")])
        codex = card(self.popover(home=self.box.home), "Codex")
        self.assertEqual([(m.get("label"), m.get("value")) for m in codex["blocks"]][:2],
                         [("Session", "48% left"), ("Weekly", "82% left")])
        self.assertEqual(codex["blocks"][0]["resetsAt"], int(n - 10 * MIN) + 2 * HOUR + 10 * MIN + 30)
        self.assertEqual(codex["blocks"][2]["items"], [{"label": "Credits", "value": "unlimited"}])
        self.assertEqual((codex["subtitle"], codex["aside"]), ("Last run %s" % hhmm(n - 10 * MIN), "~/.codex"))
        self.assertTrue(self.wait_for(self.codex_settled))
        self.assertEqual(self.codex_calls(), [str(self.box.home / ".codex")], "asked behind it, and it failed")

    def test_a_newer_log_beats_an_older_answer(self):
        n = self.now
        self.write(self.live_cache(), json.dumps({"at": n - HOUR, "account": {"email": EMAIL, "plan": "Plus"},
                                                  "limits": {"primary": live_window(5, 300, n + HOUR)}}))
        self.codex_log("now", [codex_event(n - MIN, window(70.0, 300, n + HOUR), window(10.0, 10080, n + DAY))])
        self.assertEqual(self.face(self.bar(home=self.box.home)), "openai 30%")

    def test_codex_signed_out_absent_or_quiet_for_8_days(self):
        self.codex_says({"account": None, "limits": None})
        self.codex_read()
        codex = card(self.popover(home=self.box.home), "Codex")
        self.assertEqual((codex["subtitle"], codex["aside"], codex["blocks"][0]["text"]),
                         ("Signed out", "~/.codex", "Codex is signed out here. Run `codex login` in a terminal."))
        (self.box.home / ".codex" / "fake-codex.json").unlink()
        self.live_cache().unlink()
        codex = card(self.popover(home=self.box.home), "Codex")
        self.assertEqual(codex["blocks"][0]["text"], "Codex didn't answer and has no logs here. Run Codex once.")
        self.assertEqual(self.face(self.bar(home=self.box.home)), "AI")
        self.codex_log("ancient", [codex_event(self.now - 9 * DAY, window(80.0, 300, self.now), None)], age=9 * DAY)
        codex = card(self.popover(home=self.box.home), "Codex")
        self.assertEqual(codex["subtitle"], "No run in 8 days")

    def test_several_codex_accounts_every_login_asked(self):
        n = self.now
        self.codex_says(codex_answer(EMAIL, "plus", live_window(20, 300, n + HOUR), live_window(30, 10080, n + DAY)))
        self.codex_says(codex_answer(OTHER, "team", live_window(70, 300, n + HOUR), None), home=".codex-work")
        self.write(self.box.home / ".codex-pro" / "auth.json", json.dumps({"bot": SECRET_SAMPLE}))
        self.codex_log("pro", [codex_event(n - HOUR, window(15.0, 300, n + HOUR), None)], home=".codex-pro")
        self.write(self.box.home / ".codex-dead" / "auth.json", json.dumps({"bot": SECRET_SAMPLE}))
        (self.box.home / ".codexbar").mkdir()
        prefs = {"codexHomes": "~/.codex-work, ~/.codex"}
        self.codex_read(preferences=prefs)
        blocks = self.popover(home=self.box.home, preferences=prefs)
        self.check_quiet(json.dumps(blocks))
        self.assertEqual([(c["aside"], c.get("asideNote") or c["subtitle"]) for c in cards(blocks, "Codex")],
                         [(OTHER, "Team"), (EMAIL, "Plus"), ("~/.codex-dead", "No logs"),
                          ("~/.codex-pro", "Last run %s" % hhmm(n - HOUR))])
        self.assertEqual(sorted(self.codex_calls()), [str(self.box.home / h) for h in (".codex", ".codex-dead", ".codex-pro",
                                                                                     ".codex-work")],
                         "every folder signed in to Codex is asked, the setting's first")
        self.assertEqual(self.face(self.bar(home=self.box.home, preferences=prefs)), "openai 30%", "the first listed account")
        self.assertIn("Codex %s: Session 30%% left · Codex %s: Session 80%% left" % (OTHER, EMAIL),
                      self.run_ext("summary", home=self.box.home, preferences=prefs).of_type("hud")[0]["text"])

    def test_a_second_account_in_another_folder_is_its_own_row(self):
        """Sven's Mac (Q588): ~/.codex and ~/.codex-pro each signed in, both asked and shown by email; Pilot › AI's own
        Codex home signed in to the first account again is left out; a ~/.codex-* with logs only is read, never asked;
        List other Codex folders off asks only ~/.codex."""
        n = self.now
        self.codex_says(codex_answer(EMAIL, "plus", live_window(20, 300, n + HOUR), live_window(30, 10080, n + DAY)))
        for home, who in ((".codex", None), (".codex-pro", OTHER), (ai_usage.PILOT_AI_CODEX, EMAIL.upper())):
            self.write(self.box.home / home / "auth.json", json.dumps({"bot": SECRET_SAMPLE}))
            if who:
                self.codex_says(codex_answer(who, "pro", live_window(60, 300, n + HOUR), None), home=home)
        self.codex_log("logs", [codex_event(n - HOUR, window(15.0, 300, n + HOUR), None)], home=".codex-old")
        self.codex_read(preferences={"otherCodex": False})
        off = self.popover(home=self.box.home, preferences={"otherCodex": False})
        self.assertEqual([c["aside"] for c in cards(off, "Codex")], [EMAIL])
        self.assertEqual(self.codex_calls(), [str(self.box.home / ".codex")], "the setting off asks only ~/.codex")
        self.codex_read()
        blocks = self.popover(home=self.box.home)
        self.check_quiet(json.dumps(blocks))
        self.assertEqual([(c["aside"], c.get("asideNote") or c["subtitle"]) for c in cards(blocks, "Codex")],
                         [(EMAIL, "Plus"), (OTHER, "Pro"), ("~/.codex-old", "Last run %s" % hhmm(n - HOUR))])
        self.assertEqual(sorted(self.codex_calls()), sorted(str(self.box.home / h) for h in
                                                            (".codex", ".codex-pro", ai_usage.PILOT_AI_CODEX)),
                         "~/.codex, answered by the run before, is not asked again")
        self.assertEqual(self.face(self.bar(home=self.box.home)), "openai 80%", "the bar keeps the first account")
        self.assertIn("Codex %s: Session 80%% left, Weekly 70%% left · Codex %s: Session 40%% left" % (EMAIL, OTHER), self.hud())

    def test_the_bar_never_waits_for_codex_and_refreshes_behind(self):
        n = self.now
        answer = codex_answer(EMAIL, "plus", live_window(20, 300, n + HOUR), live_window(30, 10080, n + DAY))
        answer["sleep"] = 1.0
        self.codex_says(answer)
        started = time.monotonic()
        bar = self.bar(home=self.box.home)
        self.assertLess(time.monotonic() - started, 1.0, "the bar answered without waiting")
        self.assertEqual(self.face(bar), "AI")
        self.assertTrue(self.wait_for(self.codex_settled))
        self.assertEqual(self.face(self.bar(home=self.box.home)), "openai 80%", "the refresh behind it saved Codex's answer")
        self.assertEqual(len(self.codex_calls()), 1)

    def test_a_slow_codex_still_reaches_the_popover(self):
        """2026-12-13, as Ghostex's: a Codex slower than the popover's 3 s wait failed every inline ask, and each saved
        failure put the bar's background ask off (stale only past 120 s), so its numbers never came while one looked."""
        n = self.now
        answer = codex_answer(EMAIL, "plus", live_window(20, 300, n + HOUR), live_window(30, 10080, n + DAY))
        answer["sleep"] = 4
        self.codex_says(answer)
        self.popover(home=self.box.home)
        self.bar(home=self.box.home)
        self.assertTrue(self.wait_for(lambda: self.face(self.bar(home=self.box.home)) == "openai 80%", 10),
                        (self.codex_calls(), self.live_cache().exists() and self.live_cache().read_text()))
        self.assertEqual(len(self.codex_calls()), 1, "asked once, in the background")

    def test_a_failed_ask_waits_like_an_answer(self):
        self.codex_read()
        self.bar(home=self.box.home)
        self.popover(home=self.box.home)
        self.assertTrue(self.wait_for(self.codex_settled))
        self.assertEqual(len(self.codex_calls()), 1, "the failure was saved, so neither asked again within 30 s")
        self.assertTrue(json.loads(self.live_cache().read_text())["failed"])

    def test_a_slow_codex_leaves_the_popover_on_time(self):
        answer = codex_answer(EMAIL, "plus", live_window(20, 300, self.now + HOUR), None)
        answer["sleep"] = 8
        self.codex_says(answer)
        self.codex_log("log", [codex_event(self.now - MIN, window(25.0, 300, self.now + HOUR), None)])
        codex = card(self.popover(home=self.box.home), "Codex")  # the harness holds it to 5 s
        self.assertEqual(codex["blocks"][0]["value"], "75% left")

    def test_always_left_and_what_the_bar_shows(self):
        self.sven_like()
        used = {"show": "used"}  # 3.1.0's setting, still saved on Sven's Mac: left now, always
        session = card(self.popover(home=self.box.home, preferences=used), "Claude")["blocks"][0]
        self.assertEqual((session["percent"], session["value"], session["mark"]), (90, "90% left", 66.7),
                         "the bar drains as it is used and the mark sits where the share left should be by now")
        self.assertEqual(self.face(self.bar(home=self.box.home, preferences=used)), "claude 90% openai 89%")
        self.assertEqual(self.face(self.bar(home=self.box.home, preferences={"barWindow": "tightest"})),
                         "claude 10% openai 87%")
        bar = self.bar(home=self.box.home, preferences={"barClaude": False})
        self.assertEqual((self.face(bar), bar["tone"]), ("openai 89%", None), "the tone follows only the providers shown")
        self.assertEqual(self.face(self.bar(home=self.box.home, preferences={"barCodex": False})), "claude 90%")

    def test_settings_hide_pace_other_codex_folders_and_gemini(self):
        self.sven_like()
        self.write(self.box.home / ".codex-pro" / "auth.json", json.dumps({"bot": SECRET_SAMPLE}))
        self.box.shim("gemini")
        prefs = {"pace": False, "otherCodex": False, "gemini": False}
        blocks = self.popover(home=self.box.home, preferences=prefs)
        self.assertEqual([b.get("title") for b in blocks], ["Claude", "Codex", None, None])
        meters = [m for c in blocks[:2] for m in c["blocks"] if m["type"] == "meter"]
        self.assertFalse([m for m in meters if "mark" in m or "note" in m], meters)
        self.assertEqual(len(cards(self.popover(home=self.box.home), "Codex")), 2, "on by default")
        d = self.run_ext("usage", home=self.box.home, preferences=prefs).detail["markdown"]
        self.assertNotIn("## Gemini", d)
        self.assertNotIn("in reserve", d)

    def test_gemini_left_out_until_its_cli_is_on_path(self):
        self.assertNotIn("Gemini", [b.get("title") for b in self.popover(home=self.box.home)])
        self.assertNotIn("## Gemini", self.run_ext("usage", home=self.box.home).detail["markdown"])
        self.box.shim("gemini")
        gemini = card(self.popover(home=self.box.home), "Gemini")
        self.assertEqual(gemini["subtitle"], "Limit unknown")
        self.assertNotIn("gemini", " ".join(self.box.shim_calls()), "the gemini CLI is looked for, never run")

    def test_nothing_known_still_shows_an_item_to_click(self):
        bar = self.bar(home=self.box.home)
        self.assertEqual((bar["text"], bar["gauges"], bar["tone"]), ("AI", [], None))
        self.assertEqual([c.get("title") for c in bar["blocks"]], ["Claude", "Codex", None])

    def test_page_cards_then_the_token_footnote(self):
        self.sven_like()
        self.claude_fixture()
        self.box.shim("gemini")
        blocks = self.page(home=self.box.home)
        self.assertEqual([b.get("title") for b in blocks[:3]], ["Claude", "Codex", "Gemini"])
        self.assertEqual(blocks[3]["type"], "list")
        self.assertEqual(blocks[4]["text"], "Claude Code tokens: 1.2M in the last 7 days, 1.2M in this 5-hour block. "
                                            "They come from Claude Code's own logs and aren't your limit. Codex's numbers "
                                            "come from Codex itself. Pilot reads no sign-in token, unless you turn on "
                                            "Read Claude's sign-in: then it uses Claude Code's for one usage read at a "
                                            "time, never storing or renewing it.")
        self.assertEqual(blocks[5]["actions"][0], {"type": "run", "command": "refresh", "title": "Refresh now", "icon": "refresh"})
        self.assertEqual(blocks[5]["actions"][1]["text"], "Claude: Session 90% left, Weekly 10% left, Fable weekly 100% "
                                                          "left · Codex: Session 89% left, Weekly 87% left")
        self.check_quiet(json.dumps(blocks))

    def test_refresh_now_on_the_page_asks_codex_again_however_fresh_its_answer(self):
        self.sven_like()
        self.claude_fixture()
        self.page(home=self.box.home)
        self.page(home=self.box.home)
        self.assertEqual(len(self.codex_calls()), 1, "the page itself keeps an answer under 120 s")
        r = self.run_ext("refresh", home=self.box.home)
        self.check_quiet(r.stdout)
        self.assertEqual(len(self.codex_calls()), 2)
        self.assertEqual(r.of_type("hud")[0]["text"], "AI usage refreshed: Claude: Session 90% left, Weekly 10% left, "
                                                      "Fable weekly 100% left · Codex: Session 89% left, Weekly 87% left")

    def test_detail_names_every_provider(self):
        self.sven_like()
        self.claude_fixture()
        self.popover(home=self.box.home)  # the detail reads Codex's saved answer
        d, facts = self.detail()
        self.assertTrue(facts["Claude session"].startswith("90% left · resets "), facts["Claude session"])
        self.assertIn("· 23% in reserve · Lasts until reset", facts["Claude session"])
        self.assertTrue(facts["Codex weekly"].startswith("87% left · resets "), facts["Codex weekly"])
        self.assertIn("▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓░░` 90% left", d["markdown"])
        self.assertIn("## Codex · %s" % EMAIL, d["markdown"])
        self.assertIn("- **Limit reset credits:** 2 available", d["markdown"])
        self.assertNotIn("## Gemini", d["markdown"], "no gemini CLI, no Gemini")
        self.assertIn("Claude Code tokens: 1.2M in the last 7 days", d["markdown"])
        # Pilot 1.1 draws the page's cards in place of the markdown; no buttons, which a detail would not run.
        self.assertEqual([b["title"] for b in d["blocks"]], ["Claude", "Codex"])
        self.assertNotIn("buttons", [x["type"] for b in d["blocks"] for x in b["blocks"]])

    def test_no_block_running_after_a_quiet_5_hours(self):
        self.write(self.projects / "p" / "s.jsonl", [claude_line(self.now - 6 * HOUR, "msg_1", read=4000)])
        self.assertIn("4k in the last 7 days, none in this 5-hour block", self.page(home=self.box.home)[3]["text"])

    def test_no_claude_logs_no_token_counts(self):
        self.assertIn("No Claude Code logs on this Mac", self.page(home=self.box.home)[3]["text"])

    def age_token_count(self, seconds=6 * MIN):
        """The page's last full token count made older than the 5 minutes it is given again for."""
        path = self.box.cache / "claude-tokens.json"
        saved = json.loads(path.read_text())
        path.write_text(json.dumps(dict(saved, at=saved["at"] - seconds)))

    def test_a_page_every_minute_counts_tokens_and_asks_codex_less_often(self):
        self.sven_like()
        main = self.claude_fixture()
        self.assertIn("1.2M in this 5-hour block", self.page(home=self.box.home)[3]["text"])
        self.write(main, [claude_line(self.now - 5 * MIN, "msg_c", out=300000)], append=True)
        answer = json.loads(self.live_cache().read_text())
        self.live_cache().write_text(json.dumps(dict(answer, at=answer["at"] - MIN)))  # the page's next run, a minute on
        self.assertIn("1.2M in this 5-hour block", self.page(home=self.box.home)[3]["text"],
                      "a count under 5 minutes old is given again without reading a log")
        self.assertEqual(len(self.codex_calls()), 1, "an answer under 120 s old is not asked again by the page")
        self.age_token_count()
        self.assertIn("1.5M in this 5-hour block", self.page(home=self.box.home)[3]["text"])

    def test_a_rerun_reads_only_the_new_bytes(self):
        main = self.claude_fixture()
        self.assertIn("1.2M in this 5-hour block", self.page(home=self.box.home)[3]["text"])
        self.age_token_count()
        cache = json.loads((self.box.cache / "claude-usage.json").read_text())["files"]
        self.assertEqual(cache[str(main)]["offset"], main.stat().st_size)
        self.assertNotIn(str(self.projects / "-Users-x-old" / "s0.jsonl"), cache)
        # Same length, different numbers: a re-read from the start would change the total; reading on does not.
        text = main.read_text()
        main.write_text(text.replace('"cache_read_input_tokens":698900', '"cache_read_input_tokens":111111'))
        self.assertEqual(len(main.read_text()), len(text))
        self.write(main, [claude_line(self.now - 5 * MIN, "msg_c", out=300000)], append=True)
        self.assertIn("1.5M in this 5-hour block", self.page(home=self.box.home)[3]["text"])

    def test_while_another_refresh_runs_it_answers_from_the_cache_at_once(self):
        self.claude_fixture()
        self.page(home=self.box.home)
        self.age_token_count()
        with open(self.box.cache / "refresh.lock", "a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            text = self.page(home=self.box.home)[3]["text"]
            self.assertTrue(text.startswith("Still counting"), text)
            self.assertIn("1.2M in this 5-hour block", text)

    def test_the_background_refresh_fills_the_cache(self):
        self.claude_fixture()
        program = EXTENSIONS / "ai-usage" / "main.py"
        python = os.environ.get("PILOT_EXT_PYTHON") or "python3"
        subprocess.run([python, str(program), "--refresh", str(self.box.cache)], timeout=30, check=True,
                       env={"HOME": str(self.box.home), "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"})
        files = json.loads((self.box.cache / "claude-usage.json").read_text())["files"]
        self.assertEqual(len(files), 2)
        self.assertTrue(all(f["size"] is not None for f in files.values()))

    def test_an_unknown_command_is_an_error(self):
        program = EXTENSIONS / "ai-usage" / "main.py"
        out = subprocess.run([str(program)], input=b'{"type":"run","command":"nope"}\n', capture_output=True,
                             timeout=10, env={"HOME": str(self.box.home), "PATH": "/usr/bin:/bin"}).stdout
        self.assertEqual(json.loads(out), {"type": "error", "text": "has no command nope"})


class PaceTests(unittest.TestCase):
    """CodexBar's pace at fixed times (UsagePace.weekly and UsagePaceText in CodexBar 0.74): the mark sits on the
    draining bar where the share left should be by now, green in reserve and red in deficit, and only when the words
    say reserve or deficit."""
    NOW = 1800000000

    def pace(self, used, minutes, left_minutes, headroom=False):
        w = ai_usage.window("w", used, self.NOW + left_minutes * MIN, self.NOW, minutes)
        return ai_usage.pace(w, self.NOW, headroom)

    def test_codexbars_session_in_deficit(self):
        """CodexBar's 2026-10-11 menu: a session 46% used 50 min in (resets in 4 h 10 min) said "29% in deficit ·
        Projected empty in 1h" with its tick at 83% of a bar 54% full."""
        self.assertEqual(self.pace(46, 300, 250), (83.3, "alert", "29% in deficit · Projected empty in 59m"))

    def test_codexbars_week_of_2026_10_11(self):
        """CodexBar 08:47: Weekly 50% left, resets in 4 d 11 h 13 min: "14% in deficit · Runs out in 2d 12h"."""
        self.assertEqual(self.pace(50, 10080, 4 * 1440 + 11 * 60 + 13), (63.8, "alert", "14% in deficit · Runs out in 2d 12h"))
        self.assertEqual(self.pace(0, 10080, 4 * 1440 + 11 * 60 + 13), (63.8, "fine", "36% in reserve · Lasts until reset"),
                         "Fable weekly: 36% in reserve")

    def test_a_week_in_deficit_runs_out(self):
        self.assertEqual(self.pace(61, 10080, 3.5 * 1440), (50.0, "alert", "11% in deficit · Runs out in 2d 5h"))

    def test_headroom_only_for_codex_past_15_points(self):
        self.assertEqual(self.pace(10, 300, 200), (66.7, "fine", "23% in reserve · Lasts until reset"))
        self.assertEqual(self.pace(10, 300, 200, headroom=True),
                         (66.7, "fine", "23% in reserve · Lasts until reset · 1.5× headroom"))
        self.assertEqual(self.pace(37, 300, 150, headroom=True), (50.0, "fine", "13% in reserve · Lasts until reset"))

    def test_unused_is_all_reserve(self):
        self.assertEqual(self.pace(0, 10080, 3.5 * 1440, headroom=True), (50.0, "fine", "50% in reserve · Lasts until reset"))

    def test_on_pace_within_2_points_has_no_mark(self):
        self.assertEqual(self.pace(17, 300, 250), (None, None, "On pace · Projected empty in 4h 5m"))
        self.assertEqual(self.pace(48, 10080, 3.5 * 1440), (None, None, "On pace · Lasts until reset"))
        self.assertEqual(self.pace(47.9, 10080, 3.5 * 1440)[0], 50.0, "past 2 points the mark shows")

    def test_no_pace_under_3_percent_outside_the_window_or_used_up(self):
        for args in ((10, 300, 295), (10, 300, 400), (10, 300, 0), (100, 300, 150)):
            self.assertEqual(self.pace(*args), (None, None, None), args)

    def test_eta_and_share_words_as_codexbar_writes_them(self):
        self.assertEqual([ai_usage.eta(s) for s in (1, 59 * MIN + 1, 2 * HOUR, 2 * DAY + 5 * MIN, 3 * DAY)],
                         ["1m", "1h", "2h", "2d 5m", "3d"])
        self.assertEqual([ai_usage.percent_text(x) for x in (0, 0.4, 66.5, 67.5, 100)], ["0%", "<1%", "66%", "68%", "100%"])
