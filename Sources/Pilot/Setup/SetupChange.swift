import AppKit
import OSLog
import PilotCore
import WebApps

private let ylog = Logger(subsystem: "dev.banozz.pilot", category: "your-setup")

/// A setup taken in or put back (spec setup-on-every-mac). Pilot keeps a copy of this Mac's setup, closes, and pilot-setup
/// makes the change at the next start, before any store opens: nothing Pilot holds in memory can write over it. Whatever
/// happens there, the start goes on.
@MainActor
enum SetupChange {
    private nonisolated static let setups = PilotFolder.support.appending(path: "Setups", directoryHint: .isDirectory), waiting = WaitingSetup(in: setups)
    private nonisolated static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    /// What this start's change came to, nil when none waited.
    private static var made: JSONValue?
    /// pilot-setup gave no answer, so its `list` does not know how that ended.
    private static var unsaid = false
    /// pilot-setup's `list`, with the end of a change it could not tell.
    static func list() async throws(ControlError) -> JSONValue {
        var list = try await YourSetup.ask("list").fields
        if unsaid, let made { list["result"] = made }
        list["install"] = await toInstall(list["result"]?.fields["after"]?.fields ?? [:])
        return .object(list)
    }

    static func preview(_ more: [String: JSONValue]) async throws(ControlError) -> JSONValue {
        var look = try await YourSetup.ask("preview", more).fields
        look["install"] = await toInstall(look["after"]?.fields ?? [:])
        return .object(look)
    }

    /// How many of each Pilot would fetch or make, and whether this Mac has web apps: read here, off the main thread, and
    /// never as a page draws.
    @concurrent nonisolated private static func toInstall(_ after: [String: JSONValue]) async -> JSONValue {
        let here = PilotStore.folder == nil && !isTestRun ? WebAppDirectory.list() : [], make = webAppsToMake(after, here: here)
        func count(_ n: Int) -> JSONValue { .number(Double(n)) }
        return .object(["widgets": count(missing("widgets", after).count), "extensions": count(missing("extensions", after).count + make.filter { $0.there == nil }.count),
                        "addOns": count(make.filter { $0.there != nil }.count), "webAppsHere": .bool(!here.isEmpty)])
    }

    /// A sandbox, a probe or a test run changes nothing outside its folder: no Dock, no apps, no window, no restart.
    static var isReal: Bool { PilotStore.folder == nil && !isTestRun && !LaunchProbe.isOn }

    /// The press: waits while closing Pilot would lose something, leaves the change to Pilot's next start, and closes it.
    /// Cancelled anywhere before that, also while the copy is being kept, Pilot stays open and nothing changes: a change
    /// Pilot did not close for is dropped (makeWaiting).
    static func use(_ words: [String], press: ([String]) async throws -> JSONValue = { try await YourSetup.press($0) }, pause: Duration = .seconds(1),
                    say: (String) -> Void, close: () -> Void) async throws {
        say("Keeping this Mac's setup…")
        while let busy = try await press(["busy"]).fields["busy"]?.string {
            say("Waits for \(busy) to end…")
            try await Task.sleep(for: pause)
        }
        try Task.checkCancellation()
        say("Keeping this Mac's setup…")
        _ = try await press(words)
        try Task.checkCancellation()
        close()
    }

    // MARK: At Welcome

    private static let broughtKey = "onboarding.broughtSetup"
    /// Keys is skipped: they came with the setup.
    static var brought: Bool { UserDefaults.pilot().bool(forKey: broughtKey) }
    /// Why the setup picked at Welcome is not in.
    static var failure: String? { made.flatMap { $0.fields["end"]?.string == "done" ? nil : SetupWords.came($0.fields) + "." } }

    /// The setup's Hyper key is one this Mac's keyboards have not: right Control, on Apple's own.
    private static func lacksHyper(_ defaults: UserDefaults) -> Bool {
        (defaults.stringArray(forKey: "layerKeys") ?? []).contains(LayerKey.rightControl.rawValue) && !Onboarding.hyperChoices(keyboards: BluetoothPower.keyboardVendors(), current: []).contains(.rightControl)
    }

    /// Welcome is through: what waited for it.
    static func welcomed() {
        guard isReal, brought else { return }
        UserDefaults.pilot().removeObject(forKey: broughtKey)
        Task {
            await bring((try? await list())?.fields["result"]?.fields["after"]?.fields ?? [:])
            AppWindowController.shared.open(AppPlace(.openSetup))
        }
    }

    // MARK: At the start

    /// Makes the change that waits, before the first store opens. A try that hangs or dies is made again, and pilot-setup
    /// puts everything back at the third. Only a disk that will not take it, or a pilot-setup that never answers, lets Pilot
    /// start with a part of it: then the page says so, and the next start goes on. One that Pilot did not close for is dropped.
    static func makeWaiting(_ role: LaunchRole) -> Bool {
        guard role == .app || role == .probeExit, !isTestRun, waiting.isThere else { return false }
        guard waiting.isLetGo || waiting.isBegun else { try? waiting.drop(); return false }
        // A canvas window of the Pilot that closed saves as it ends. Nothing begun yet means nothing to lose by waiting.
        for _ in 0..<50 { guard othersRun() else { break }; usleep(100_000) }
        let blocked = othersRun() && !waiting.isBegun
        var isSaid = false
        // The third try goes back to how it was (SetupApply.resume), so it gets the most time.
        for seconds in blocked ? [] : [30.0, 30, 60] {
            let answer = YourSetup.askNow("run", within: seconds)
            if answer != nil { isSaid = true }
            if let result = answer?.fields["result"], result != .null { made = result }
            // Done, or another Pilot that started at the same moment made it: nothing waits any more.
            if made != nil || !waiting.isThere { break }
        }
        // It ended before it could answer, with everything done: what it came to is written before the last of it is cleared.
        if made == nil, !isSaid, !waiting.isThere {
            made = (try? Data(contentsOf: setups.appending(path: "result.json"))).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        }
        // Nothing was begun: it must not wait for the next start too.
        if made == nil, !waiting.isBegun { try? waiting.drop() }
        guard made != nil || !isSaid || waiting.isBegun else { return false }
        if made == nil {
            ylog.error("setup: the change did not get through")
            unsaid = true
            made = .object(["end": .string(waiting.isBegun ? "partly" : "unchanged"), "why": .string(blocked ? "A canvas of Pilot's was still open." : waiting.isBegun ? "The change did not finish. Pilot goes on with it when it starts again." : "The change did not finish.")])
        }
        let defaults = UserDefaults.pilot()
        defaults.synchronize()
        // Taken in at Welcome: it goes on at Access, and what Pilot brings waits for its end, when Accessibility is there.
        if defaults.bool(forKey: OnboardingWindow.unfinishedKey), made?.fields["end"]?.string == "done", made?.fields["how"]?.string == "open" {
            defaults.set(true, forKey: broughtKey)
            defaults.set((lacksHyper(defaults) ? OnboardingModel.Step.welcome : .permissions).rawValue, forKey: OnboardingWindow.stepKey)
        }
        ylog.notice("setup: \(made?.fields["end"]?.string ?? "", privacy: .public)")
        return true
    }

    /// Another process of this same program still runs: the settings window's or a canvas's.
    private static func othersRun() -> Bool {
        func path(_ pid: pid_t) -> String? {
            var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
        }
        let me = getpid(), mine = path(me)
        var pids = [pid_t](repeating: 0, count: 4096)
        let bytes = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return mine != nil && pids.prefix(max(0, Int(bytes)) / MemoryLayout<pid_t>.size).contains { $0 > 0 && $0 != me && path($0) == mine }
    }

    /// Once Pilot runs again: its own switches, what comes from Pilot's list, the web apps, then the page that says it all.
    static func finish() {
        // At Welcome the app window waits until it is through.
        guard isReal, let made, !UserDefaults.pilot().bool(forKey: OnboardingWindow.unfinishedKey) else { return }
        Task {
            if made.fields["end"]?.string == "done" { await bring(made.fields["after"]?.fields ?? [:]) }
            AppWindowController.shared.open(AppPlace(.openSetup))
        }
    }

    /// What the setup names and this Mac still lacks; what fails stays listed in Open a setup, where it is tried again.
    static func bring(_ after: [String: JSONValue]) async {
        guard isReal else { return }
        for (name, on) in after["switches"]?.fields ?? [:] {
            guard let setting = ["dock.switch": "dock.on", "topBar.switch": "topBar.on"][name] else { continue }
            _ = await ControlSocket.own("set", [setting, on == .bool(true) ? "on" : "off"])
        }
        for (verb, list) in [("ext", "extensions"), ("widget", "widgets")] {
            for id in missing(list, after) { _ = await ControlSocket.own(verb, ["get", id]) }
        }
        // Every app's own file is read for it: not on the main thread, which runs the key tap.
        for (spec, there) in await Task.detached(operation: { webAppsToMake(after) }).value {
            do {
                if let there { _ = try await WebAppEdit.save(there, as: spec) } else { _ = try await InstallModule.newWebApp { try await WebAppStamper.install(spec) } }
            } catch { ylog.error("setup: a web app was not made: \(String(describing: error), privacy: .public)") }
        }
        _ = try? await YourSetup.ask("settle")
    }

    /// The ids of `list` that are not on this Mac.
    nonisolated static func missing(_ list: String, _ after: [String: JSONValue]) -> [String] {
        let folder = PilotFolder.support.appending(path: list == "widgets" ? "Widgets" : "Extensions")
        return (after[list]?.items ?? []).compactMap { $0.fields["id"]?.string }.filter { Extension.isName($0) && !exists(folder.appending(path: $0)) }
    }

    /// The web apps this Mac lacks, and those here that lack the code just turned on. What one here has of its own stays. A
    /// name that is another app's in Applications is left alone.
    nonisolated static func webAppsToMake(_ after: [String: JSONValue], here: [InstalledWebApp] = WebAppDirectory.list(), taken: (String) -> Bool = {
        exists(WebAppStamper.applicationsFolder.appending(path: $0))
    }) -> [(spec: WebAppSpec, there: InstalledWebApp?)] {
        // Two with one file name: the second would take the first one's place.
        var names: Set<String> = []
        return (after["webApps"]?.items ?? []).compactMap { app in
            guard let name = app.fields["name"]?.string, let url = app.fields["url"]?.string, var spec = try? WebAppSpec(name: name, url: url) else { return nil }
            spec.externalBrowser = app.fields["externalBrowser"]?.string
            spec.account = app.fields["account"]?.string
            spec.sameSiteHosts = app.fields["sameSiteHosts"]?.items.compactMap(\.string) ?? []
            if let settings = app.fields["settings"], let data = try? JSONEncoder().encode(settings), let read = try? JSONDecoder().decode(WebAppSettings.self, from: data),
               WebAppEdit.check(read) == nil { spec.settings = read }
            guard let there = here.first(where: { $0.bundleID == spec.bundleID }) else { return !taken(spec.appFileName) && names.insert(spec.appFileName.lowercased()).inserted ? (spec, nil) : nil }
            var full = there.spec
            if full.sameSiteHosts.isEmpty { full.sameSiteHosts = spec.sameSiteHosts }
            if full.settings.js.isEmpty { full.settings.js = spec.settings.js }
            if full.settings.css.isEmpty { full.settings.css = spec.settings.css }
            if full.settings.extensions.isEmpty { full.settings.extensions = spec.settings.extensions }
            return full == there.spec ? nil : (full, there)
        }
    }

    // MARK: The press

    /// What closing Pilot now would lose, in words; nil when nothing would.
    static func busy() -> String? {
        if Recorder.shared.isActive || Recorder.shared.closing != nil { return "the recording" }
        if PilotCapture.shared.scrolling != nil { return "the scrolling capture" }
        if PilotDictation.shared.state != .idle || PilotDictation.shared.asking != nil { return "dictation" }
        return TerminalDrop.shared.surface?.busy == nil ? nil : "a program in the quick terminal"
    }

    /// Closes Pilot for the change that waits, and opens it again: without this the next start drops it. In the settings
    /// process the main app does it, asked once the window has sent what changed.
    static func close() {
        if SettingsRole.isOn { return SettingsRole.quit(["close-for-setup"]) }
        do { try waiting.letGo() } catch {
            unsaid = true
            made = .object(["end": .string("unchanged"), "why": .string(error.localizedDescription)])
            return AppWindowController.shared.open(AppPlace(.openSetup))
        }
        if isReal { PermissionDragPanel.relaunch(for: "your setup") }
    }
    private static var forgets: Task<Void, Never>?

    /// The kept copy written and read back and the change left waiting; then Pilot may close. A Pilot that is still here a
    /// minute later did not close, so nothing waits any more.
    static func prepare(_ verb: String, _ more: [String: JSONValue]) async throws(ControlError) -> JSONValue {
        if let busy = busy() { throw ControlError(.taken, "Waits for \(busy) to end") }
        forgets?.cancel()
        defer {
            forgets = Task {
                guard (try? await Task.sleep(for: .seconds(60))) != nil else { return }
                _ = try? await YourSetup.ask("forget")
            }
        }
        let answer = try await YourSetup.ask(verb, more)
        if let busy = busy() {
            _ = try? await YourSetup.ask("forget")
            throw ControlError(.taken, "Waits for \(busy) to end")
        }
        return answer
    }
}
