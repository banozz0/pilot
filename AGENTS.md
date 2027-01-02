# pilot — agent brief

Written to be public: banozz0/pilot carries this file, so nothing private goes in it. Pilot makes a Mac feel like Omarchy: one native Swift/AppKit menu-bar app (macOS 26 or later; SwiftPM targets 26, so binaries record the 26 SDK) owning the Hyper key, every bind,
tiling and workspaces (`Sources/PilotTiler`, from AeroSpace, MIT; ADRs 0007, 0011), the Hyper+Space launcher menu, web apps, clipboard, Quick AI
and extensions. Sven's daily driver first, a milestone per app he can uninstall (Karabiner, Hammerspoon, yabai+skhd, Vicinae, ClipBook).
The build contract and build order is SPEC.md and the decisions are numbered ADRs, both kept in Sven's vault (`Projects/Pilot/Pilot spec.md`, `Projects/Pilot/ADRs/`); code comments cite them. `GLOSSARY.md` is the glossary.

Sven's own agents: the rest of this brief (his Mac, his vault, threads and slots) is the vault note `Projects/Pilot/Pilot agent brief.md`. Read it before any work.

## Rules for one part
Open the file with the Read tool before you change that part; a Bash command alone may not load it.
- The settings window, its spare process, any page's button that acts: `Sources/Pilot/Settings/AGENTS.md`
- Password fields, stepping back in remote desktops, the permission page's name: `Sources/Pilot/Engine/AGENTS.md`
- Zoom box, talk and mark up: `Sources/Pilot/Captures/AGENTS.md`
- Dictation, `Helpers/pilot-dictate` too: `Sources/Pilot/Apps/AGENTS.md`
- Canvas: `Sources/Pilot/Canvas/AGENTS.md`
- Extensions, themes and widgets: `catalogue/AGENTS.md`
A new one also goes on the Pilot target's `exclude` list in `Package.swift`, or SwiftPM warns about it.

## Commands
- `swift build` and `swift test`, at most 4 jobs (`-j 4`). Opt-in tests are env-gated: `PILOT_LIVE=1`, `PILOT_FOCUS=1` (the `.pilotFocus`
  tests take the keyboard or show a window), and renders with `CFFIXED_USER_HOME=<tmp> PILOT_RENDER_DIR=<tmp> swift test --filter <X>Renders`.
- While working, `Scripts/tests-for-changes` instead of a hand-picked `--filter`: it runs the suites that name what the branch changed since main (`<rev>` for one commit, `--list` to only name them).
- The full suite is `Scripts/tests-for-changes --all`, never a bare `swift test`: a run whose process ends part way exits 0 there, and this fails it for its missing summary.
- A fixed bug gets one small test, at the cheapest level that catches it (a unit test before a sandbox `pilot` run; a bug only a window shows goes to Sven's QA), red before the fix:
  `fix` writes it through `tdd` (Sven, 2026-11-28, Q21). New features get none unless Sven asks; existing tests stay.
  One more exception: the designer may add env-gated offscreen `<X>Renders` tests (Sven, 2026-10-17, Q67).
  Prove behaviour end to end through the `pilot` command against a sandbox, output quoted. Acting verbs (`run`, keys, system, wallpaper,
  install, `files`, `model`, `permit`, `ai ask`, `theme apply`, `wifi`/`bluetooth` switching, `workspace move|rule`, `overview move`, `dock workspace`) act on the Mac they run on, and `set` asks Allow on screen.
- Once before landing, after the full suite: `Scripts/lean-check.py` (size; `idle` reads Pilot and may only lower a budget (the ratchet), `launch`/`all` relaunch Pilot).
- `Scripts/build-app.sh` (release, signed, checks the size budget; a release needs `SPARKLE_ED_KEY` or `PILOT_DEV=1`, which `run.sh` sets; `CONFIG=debug` for debug; only a release with `SPARKLE_ED_KEY` carries `dev.banozz.pilot`, every other build `dev.banozz.pilot.dev`) once per change, before land, never per edit; `Scripts/run.sh`
  builds, relaunches and streams the log. Rust file helper: `cargo test --manifest-path Helpers/pilot-files/Cargo.toml`.

## Shape and rules
- A HID-level CGEventTap makes the layer key (Caps Lock via F18, one side of Control, Option or Command, or a custom key: `LayerKey.pressable`) Hyper and runs every bind in-process (ADR 0001).
  Binds: `~/Library/Application Support/Pilot/binds.json`, schema version 3 (`BindStore.version`; older files still load). `Helpers/pilot-files` is the file
  index (Cardinal's MIT engine, vendored, licence kept); `pilot-text` reads clipboard image text (Vision) in a child. Register each action in its module: id, label, default key, tier.
- A tap that switches itself off (the selection pill's, `QuickAI/SelectionTools.swift`) re-enables only on `.tapDisabledByTimeout`: its own `tapEnable(false)` delivers `.tapDisabledByUserInput`, and re-disabling there spins the main thread (build 59, 55% CPU).
  After a build that arms a new tap, sample idle CPU with that setting on: `/usr/bin/top -l 4 -s 3 -pid <pid> -stats pid,cpu`.
- The tap owns the binds. Reach another app through its CLI, URL scheme or menu item; never post key events to fire its hotkey (ADR 0001; the one exception is Ghostex's zoom, `AppZoom.key`).
- The app window can run in its own process (ADR 0019, `--role=settings`), while `settings.ownProcess` is on (the default). There it arms nothing and writes nothing in Pilot's folder: a page changes the main app
  through pilot.sock's verbs, and a control only Pilot can run sends its verb (`MainApp.press`, `page-press` where no verb fits). A page shows the main
  app's running state, never the child's.
- Permissions: Accessibility is the one onboarding waits for; its Access screen names every other grant for later and reads none
  (pilot-1.1 T54); Try it's Allow the rest (GrantWalk) asks them one at a time on its press, each read only once its step comes (T58). Screen Recording's state is read only at a capture press (the Zoom box's drag release and the start of each Talk and mark up mark are ones, and the workspace overview's open, whose stills it takes then, and again at full size on that read for a workspace shown in it), while Show exact menu bar items is on, while
  Window pictures is Stills (the default) or Live, at Allow the rest's Screen Recording ask and while that step waits after it, or for `pilot status --part onboarding` (ADR 0012); no capture API
  runs before a press but Stills' and Live's.
- Extras (ADR 0023) are the small tools with a switch, listed once in `Sources/PilotCore/SmallTools.swift`; code calls one a small tool. The ten in `SmallTool.extras` are on Tools › Extras; Dictation's switch is on Voice, Cursor effects are on Desktop › Cursor. A tool is in one place: no line anywhere points to another page for it. `Engine.action` shows an off tool's tip by itself; anything that opens one another way checks `SmallToolSettings.shared.hidden` first and shows `HUD.offTip`. What a hidden tool leaves running stops, and starts again, in `SmallToolEffects` alone, in the main app; no switch touches what a tool made (placed widgets, web apps). Making something with a tool turns it on: every new web app goes through `InstallModule.newWebApp`.
- System Events is the one automation target; run AppleScript in a child `osascript`, never `NSAppleScript` on the main thread (it stalls the tap).
- Tiling is Pilot's tiler alone; `~/.aerospace.toml` is an import, never written. Clipboard: no ClipBook or Vicinae code; Maccy (MIT) is the reference.
- Prove a bind or setting without hands with the `pilot` command first (`pilot help`, `get`, `list`, `actions`; ADR 0013); `pilot://` links
  stay for presses (press, open, alert, …), documented on `application(_:open:)` in `Sources/Pilot/PilotApp.swift`; pages are `AppPage`. Presses,
  command routes and `pilot run` act on the front app: links carry `&token=$(cat ~/Library/Application\ Support/Pilot/link-token)` and always `app=`, `pilot run` always `--app`, or the key lands in the front window. Log: `/usr/bin/log stream --predicate 'subsystem == "dev.banozz.pilot"'`.
- A dev build keeps `memory-log.txt` in Pilot's folder (`MemoryLog`; a release only goes on with one already there, a line at launch, at first uses and each hour): the footprint as each part of the launch is through, at each feature's first use and 10 s on, and when it moved 10 MB; the hourly line counts each feature's uses since the last (`uses=`) and the MB the heap grew by with each (`grew=`, `MemoryLog.Growth`); each line carries the processor seconds so far (`cpu=`), and 5 s over 30 % of a core get a `busy=` line. Names come from `MemoryLog.Mark` alone, never text. A new surface marks its open with `MemoryLog.used`.
- Stay lean inside `Scripts/lean-budgets.json` (story 142); a budget rises only on Sven's yes. Pilot runs with `MallocSpaceEfficient=1` from Info.plist's `LSEnvironment`: only a LaunchServices launch (`open`, login item) gets it.
- `site/` is generated from Sven's vault: never edit it by hand.

## Where things are

The file map is the vault note `Projects/Pilot/pilot file map.md`, every file with its own first line (a public repo's README carries none); Sven's `file-map` tool rewrites it after files are added, moved or renamed.
