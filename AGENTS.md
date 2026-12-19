# pilot — agent brief

Written to be public: banozz0/pilot carries this file, so nothing private goes in it. Pilot makes a Mac feel like Omarchy: one native Swift/AppKit menu-bar app (macOS 27+; SwiftPM targets 26, so binaries record the 26 SDK) owning the Hyper key, every bind,
tiling and workspaces (`Sources/PilotTiler`, from AeroSpace, MIT; ADRs 0007, 0011), the Hyper+Space launcher menu, web apps, clipboard, Quick AI
and extensions. Sven's daily driver first, a milestone per app he can uninstall (Karabiner, Hammerspoon, yabai+skhd, Vicinae, ClipBook).
The build contract and build order is SPEC.md and the decisions are numbered ADRs, both kept in Sven's vault (`Projects/Pilot/Pilot spec.md`, `Projects/Pilot/ADRs/`); code comments cite them. `GLOSSARY.md` is the glossary.

Sven's own agents: the rest of this brief (his Mac, his vault, threads and slots) is the vault note `Projects/Pilot/Pilot agent brief.md`. Read it before any work.

## Commands
- `swift build` and `swift test`, at most 4 jobs (`-j 4`). Opt-in tests are env-gated: `PILOT_LIVE=1`, `PILOT_FOCUS=1` (the `.pilotFocus`
  tests take the keyboard or show a window), and renders with `CFFIXED_USER_HOME=<tmp> PILOT_RENDER_DIR=<tmp> swift test --filter <X>Renders`.
- While working, `Scripts/tests-for-changes` instead of a hand-picked `--filter`: it runs the suites that name what the branch changed since main (`<rev>` for one commit, `--list` to only name them).
- A fixed bug gets one small test, at the cheapest level that catches it (a unit test before a sandbox `pilot` run; a bug only a window shows goes to Sven's QA), red before the fix:
  `fix` writes it through `tdd` (Sven, 2026-11-28, Q21). New features get none unless Sven asks; existing tests stay.
  One more exception: the designer may add env-gated offscreen `<X>Renders` tests (Sven, 2026-10-17, Q67).
  Prove behaviour end to end through the `pilot` command against a sandbox, output quoted. Acting verbs (`run`, keys, system, wallpaper,
  install, `files`, `model`, `permit`, `ai ask`, `theme apply`, `wifi`/`bluetooth` switching, `workspace move|rule`, `dock workspace`) act on the Mac they run on, and `set` asks Allow on screen.
- Once before landing, after the full `swift test`: `Scripts/lean-check.py` (size; `idle` reads Pilot and may only lower a budget (the ratchet), `launch`/`all` relaunch Pilot).
- `Scripts/build-app.sh` (release, signed, checks the size budget; a release needs `SPARKLE_ED_KEY` or `PILOT_DEV=1`, which `run.sh` sets; `CONFIG=debug` for debug; only a release with `SPARKLE_ED_KEY` carries `dev.banozz.pilot`, every other build `dev.banozz.pilot.dev`) once per change, before land, never per edit; `Scripts/run.sh`
  builds, relaunches and streams the log. Rust file helper: `cargo test --manifest-path Helpers/pilot-files/Cargo.toml`.

## Shape and rules
- A HID-level CGEventTap makes the layer key (Caps Lock via F18, one side of Control, Option or Command, or a custom key: `LayerKey.pressable`) Hyper and runs every bind in-process (ADR 0001).
  Binds: `~/Library/Application Support/Pilot/binds.json`, schema version 3 (`BindStore.version`; older files still load); Cockpit reads it. `Helpers/pilot-files` is the file
  index (Cardinal's MIT engine, vendored, licence kept); `pilot-text` reads clipboard image text (Vision) in a child. Register each action in its module: id, label, default key, tier.
- A tap that switches itself off (the selection pill's, `QuickAI/SelectionTools.swift`) re-enables only on `.tapDisabledByTimeout`: its own `tapEnable(false)` delivers `.tapDisabledByUserInput`, and re-disabling there spins the main thread (build 59, 55% CPU).
  After a build that arms a new tap, sample idle CPU with that setting on: `/usr/bin/top -l 4 -s 3 -pid <pid> -stats pid,cpu`.
- The tap owns the binds. Reach another app through its CLI, URL scheme or menu item; never post key events to fire its hotkey (ADR 0001; the one exception is Ghostex's zoom, `AppZoom.key`).
- The app window can run in its own process (ADR 0019): the same binary in `--role=settings`, spawned by the main app with posix_spawn while `settings.ownProcess` is on (the default). An idle spare (`--spare`) starts 60 s after launch and after each close, never once Pilot quits; Pilot's quit ends every settings process but the one that asked for it before Pilot exits, and that one ends after it (`endForQuit`, `SettingsRole.ending`), so a reopen never reaches a process about to end. An open adopts it over its stdin while the main app's defaults and store files are unchanged. A window out of use for 15 min (not key, no click or scroll on it, the screen unlocked) is swapped for a freshly spawned process on its page and tab, at its frame and tiler slot, and then closes (`SettingsRole.recycle`, `page-press swap`). It arms nothing, writes nothing in Pilot's folder (`PilotFolder.readOnly`: a listed store's save goes to the main app as `store-write`, any other write there is refused with a log line) and changes the main app's through pilot.sock's verbs, `watch` included; the main app trusts only the child it spawned (pid and signature), for its pages' verbs alone (`ControlPeer.pageRequest`). A control only Pilot can run (Apply, Get, Uninstall, a model's download, Clean's Trash…) sends its verb (`MainApp.press`, `page-press` where no verb fits), and the pages show the main app's running state (tiler, key engine, today's presses), never the child's. Binds › Mouse alone opens in the main app's own window (`SettingsProcess.opensInPilot`); a page's Try and the launcher open there too (`page-press run|menu`). All of AI draws in the child, and its runs stay the main app's: the chat's turns, their agent and the Allow gate (Send, Stop and New chat are `page-press ai-chat`, drawn from the `chat` watch feed, which streams to the spawned child alone; while it shows there, Pilot's own Allow prompt asks), and Setup's Sign in, Connect and its Cancel, Refresh and Test (`ai signin|connect|models --refresh|test`: the child sends them as its own, any other caller as before, Connect and Sign in after Allow, Refresh and Test after it only when a key leaves for an address), key Save and Remove (`set ai.key.<id> --stdin|--unset`, the key in the request's `secret` alone, never its words, a log or a feed) Install (`page-press ai-install`) and the calendar switch, which shows Pilot's flag (`calendar remembered`) and whose Off is `calendar forget`, words any caller sends, and whose On is `page-press calendar-remember`, the child's alone.
- Permissions: Accessibility is the one onboarding waits for; its Access screen names every other grant for later and reads none
  (pilot-1.1 T54); Try it's Allow the rest (GrantWalk) asks them one at a time on its press, each read only once its step comes (T58). Screen Recording's state is read only at a capture press (the Zoom box's drag release is one), while Show exact menu bar items is on, while
  Window pictures is Stills (the default) or Live, at Allow the rest's Screen Recording ask and while that step waits after it, or for `pilot status --part onboarding` (ADR 0012); no capture API
  runs before a press but Stills' and Live's; the Zoom box's stream runs only while a zoom is up, filming its box, up to the whole display once scrolled out (`SCStream.updateConfiguration`, never a second stream); its Whiteboard takes no picture. Password fields hide every typed key from the tap: Pilot runs there through registered hot keys alone (`SecureHotKeys`, ADR 0001: the launcher, the clipboard and the ⌃⌥⌘ chords always, Hyper itself and every bind without Hyper only with `hyper.passwordFields` on), none logged, counted or named (`HyperTap.isUnseen`); never Input Monitoring or raw HID. While a Zoom box zoom is up there, a bare Escape is registered too and zooms out (`SecureHotKeys.zoomEscape`); the tap's other zoom keys (Space freezes it) never reach Pilot in a field. While a text is typed on a frozen zoom, both Escapes are let go (`ZoomBox.onZoomed(nil)`) so Esc ends the typing, and set again when it ends, never once the zoom is gone (`ZoomStill`). macOS hands over no shortcut there with Option (or Option and Shift) alone on a key that types, so never promise one. With it on, no key is mapped before the keys-back process watches (`KeysBack`, `--role=keys-back`: the same binary, only while a field has a key mapped, ahead of AppKit), which puts the keys back if Pilot crashes.
- System Events is the one automation target; run AppleScript in a child `osascript`, never `NSAppleScript` on the main thread (it stalls the tap).
- Tiling is Pilot's tiler alone; `~/.aerospace.toml` is an import, never written. Clipboard: no ClipBook or Vicinae code; Maccy (MIT) is the reference.
- Prove a bind or setting without hands with the `pilot` command first (`pilot help`, `get`, `list`, `actions`; ADR 0013); `pilot://` links
  stay for presses (press, open, alert, …), documented on `application(_:open:)` in `Sources/Pilot/PilotApp.swift`; pages are `AppPage`. Presses,
  command routes and `pilot run` act on the front app: links carry `&token=$(cat ~/Library/Application\ Support/Pilot/link-token)` and always `app=`, `pilot run` always `--app`, or the key lands in the front window. Log: `/usr/bin/log stream --predicate 'subsystem == "dev.banozz.pilot"'`.
- Stay lean inside `Scripts/lean-budgets.json` (story 142); a budget rises only on Sven's yes. Pilot runs with `MallocSpaceEfficient=1` from Info.plist's `LSEnvironment`: only a LaunchServices launch (`open`, login item) gets it.
- `site/` is generated from Sven's vault: never edit it by hand.

## Extensions
ADR 0010 (extensions speak JSON lines, Pilot draws) is the contract, with every amendment; manifest rules are `Sources/PilotCore/Extension.swift`.
A catalogue extension is one self-contained folder. Its programs are Python 3 stdlib only, `#!/usr/bin/env python3`, executable, and run on
macOS's own `/usr/bin/python3` (3.9); they print only protocol lines on stdout and never log item titles, clipboard text or secrets.
Licence: ideas only, never code, from Raycast, Vicinae, ClipBook or Alfred extensions.
The catalogue is `catalogue/`: `extensions/<id>/`, `themes/<id>/` (a theme pack) and `widgets/<id>/` (a widget, its program under the extension rules), one `index.json`.
Each extension's and widget's tests are `catalogue/tests/test_<id>.py` on its harness, shimming `open`, `pbcopy`, `pbpaste` and `gh`. After a change Pilot should offer, bump the
extension's `version` and run `python3 catalogue/scripts/build-index.py`. Once before landing: `python3 catalogue/scripts/check.py && python3 -m unittest discover -s catalogue/tests`,
and again with `PILOT_EXT_PYTHON=/usr/bin/python3`.

## Where things are

The file map is the vault note `Projects/Pilot/pilot file map.md`, every file with its own first line (a public repo's README carries none); Sven's `file-map` tool rewrites it after files are added, moved or renamed.
