// D2 try (pilot-memory-map, throwaway branch, never landed): the main app's memory through a scripted day, step by step.
// Modelled on the 2026-11-27 MemCycleProbe (vault Projects/Pilot/proof/memory-cycles). Env-gated: PILOT_MEMPROBE_DAY=1,
// with PILOT_STORE=<folder> so every store is that folder's, PILOT_MEMPROBE_OUT=<folder> for the readings, and
// PILOT_MEMPROBE_SNAP=1 for vmmap, heap and a memgraph per stage. Draws nothing on screen: the window is borderless at
// x -20000, alpha 0, never key; the launcher is its search model only (`pilot menu search`'s path), never its panel.
import AppKit
import Darwin
import PilotCore
import SwiftUI
import Testing
@testable import Clipboard
@testable import Pilot

@MainActor
@Suite struct MemDayProbe {
    nonisolated static let env = ProcessInfo.processInfo.environment
    nonisolated static let out = env["PILOT_MEMPROBE_OUT"] ?? NSTemporaryDirectory()

    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    static func mallocMB() -> Double {
        var s = malloc_statistics_t()
        malloc_zone_statistics(nil, &s)
        return Double(s.size_in_use) / 1_048_576
    }

    static func line(_ label: String) {
        let text = String(format: "[DEBUG-md] %-34@ footprint %7.1f MB  malloc in use %7.1f MB", label as NSString, footprintMB(), mallocMB())
        print(text)
        FileHandle.standardError.write((text + "\n").data(using: .utf8)!)
    }

    /// Synchronous, as MemCycleProbe's (11-27 README): yielding to the runner's own loop let it exit 0 mid-run.
    static func pump(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { autoreleasepool { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.004)) } }
    }

    static func deck(in view: NSView?) -> PageDeck? {
        guard let view else { return nil }
        if let d = view as? PageDeck { return d }
        for sub in view.subviews { if let d = deck(in: sub) { return d } }
        return nil
    }

    /// vmmap --summary, heap -s and a memgraph of this process, into `out` (posix_spawn: Process stopped the runner's loop).
    static func snapshot(_ tag: String) {
        guard env["PILOT_MEMPROBE_SNAP"] == "1" else { return }
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        let runs: [(String, [String], String)] = [("/usr/bin/vmmap", ["--summary", pid], "vmmap"), ("/usr/bin/heap", ["-s", pid], "heap"),
                                                 ("/usr/bin/footprint", ["-v", "-p", pid], "footprint"),
                                                 ("/usr/bin/leaks", ["--outputGraph=\(out)/\(tag).memgraph", pid], "leaks")]
        for (tool, args, name) in runs {
            let file = out + "/\(tag)-\(name).txt"
            var actions: posix_spawn_file_actions_t?
            posix_spawn_file_actions_init(&actions)
            posix_spawn_file_actions_addopen(&actions, 1, file, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
            posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
            let argv: [UnsafeMutablePointer<CChar>?] = ([tool] + args).map { strdup($0) } + [nil]
            var child: pid_t = 0
            if posix_spawn(&child, tool, &actions, nil, argv, environ) == 0 {
                var status: Int32 = 0
                waitpid(child, &status, 0)
            }
            argv.forEach { free($0) }
            posix_spawn_file_actions_destroy(&actions)
        }
    }

    static func stage(_ tag: String) {
        line(tag)
        snapshot(tag)
    }

    @MainActor final class Open {
        let window: PilotWindow
        let model: AppWindowModel
        init(model: AppWindowModel, engine: Engine) {
            self.model = model
            window = AppWindowController.makeWindow(content: NSHostingView(rootView: AppWindowView(model: model).environment(engine)),
                                                   styleMask: [.borderless])
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.setFrame(NSRect(x: -20000, y: -20000, width: 1296, height: 838), display: false)
            window.orderFront(nil)
            model.onScreen = true
            model.isKey = true
        }
        var deck: PageDeck? { MemDayProbe.deck(in: window.contentView) }
        func close() {
            model.isKey = false
            model.onScreen = false
            window.orderOut(nil)
            window.contentView = nil
        }
    }

    @Test(.enabled(if: env["PILOT_MEMPROBE_DAY"] == "1"))
    func day() throws {
        ProcessInfo.processInfo.disableAutomaticTermination("memory probe")
        ProcessInfo.processInfo.disableSuddenTermination()
        let keep = Timer(timeInterval: 3600, repeats: true) { _ in }
        RunLoop.main.add(keep, forMode: .common)
        defer { keep.invalidate() }

        Self.stage("0-start")
        let engine = Engine()
        Self.pump(5)
        Self.stage("1-engine")

        // Launcher: 40 searches through the menu's model, as `pilot menu search` builds it (no panel, no icons drawn).
        let words = ["saf", "term", "ghost", "notes", "calc", "set", "wifi", "clip", "pilot", "mail", "mus", "fin", "code", "slack",
                     "disc", "zed", "obs", "photo", "pre", "sys", "act", "bat", "dark", "lock", "scr", "emoji", "snip", "tile", "work", "dock"]
        for round in 0..<2 {
            for word in words.prefix(round == 0 ? 30 : 10) {
                autoreleasepool {
                    let entries = PilotMenu.entries(engine, scripts: ScriptCommand.find(), extensions: Extension.find().extensions)
                    var nav = MenuNavigator(entries: entries, branch: nil, frecency: PilotMenu.shared.frecency ?? Frecency(),
                                            favourites: FavouriteBook.shared.rows, aliases: AliasBook.shared.aliases,
                                            root: MenuRootSettings.shared.root)
                    nav.query = word
                    nav.provideSettings(word)
                    _ = nav.rows.count
                }
                Self.pump(0.2)
            }
        }
        Self.pump(3)
        Self.stage("2-launcher-searched")

        // Clipboard: 300 text copies into this run's own store (PILOT_STORE), its history read back as the panel lists it.
        let store = try ClipboardStore(path: PilotFolder.support.appending(path: "clipboard.sqlite"))
        for i in 0..<300 {
            try store.add(.plainText("probe copy \(i): " + String(repeating: "lorem ipsum dolor sit amet ", count: 1 + i % 20),
                                     sourceApp: "dev.banozz.pilot.probe"), at: Date().addingTimeInterval(Double(i - 300)))
        }
        ClipboardHistory.shared.useStore(store)
        _ = try store.recent().count
        Self.pump(3)
        Self.stage("3-clipboard")

        // The AI window with its 8 pages built ahead, then pages picked there, as Sven's 12-03 log shows. The AI page's
        // sign-in read goes through the renders' seam (AIRenders), so no real claude or codex runs.
        AISettings.shared.checkCLI = { _ in .signedIn(path: "/usr/bin/false") }
        let model = AppWindowModel()
        model.go(AppPlace(.ai))
        let open = autoreleasepool { Open(model: model, engine: engine) }
        let start = Date()
        var last = -1, stable = Date()
        while Date().timeIntervalSince(start) < 60 {
            Self.pump(0.25)
            let n = open.deck?.order.count ?? 0
            if n != last { last = n; stable = Date() }
            if n >= PageDeck.warm + 1, Date().timeIntervalSince(stable) > 2 { break }
        }
        Self.pump(3)
        Self.stage("4-ai-window-warm(\(open.deck?.order.count ?? 0))")
        for page in [AppPage.home, .clipboard, .ai, .binds, .look, .menu, .general] {
            autoreleasepool { model.go(AppPlace(page)) }
            Self.pump(2)
        }
        Self.pump(3)
        Self.stage("5-pages-picked(\(open.deck?.order.count ?? 0))")

        autoreleasepool { open.close() }
        Self.pump(13)
        Self.stage("6-window-closed-13s")
        Self.pump(60)
        Self.stage("7-window-closed-73s")
        _ = engine
    }
}
