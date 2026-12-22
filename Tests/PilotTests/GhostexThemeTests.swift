import Foundation
import PilotCore
import Synchronization
import Testing
@testable import Pilot

/// A theme switch's Ghostex half against a fake that saves as Ghostex 14.0.0 does. No process runs.
@MainActor @Suite("Ghostex takes the theme") struct GhostexThemeTests {
    /// Ghostex's settings: what is saved, what a read makes of it, and how the CLI's confirmed write goes.
    final class Fake: Sendable {
        /// How the troubled setting's next write goes, the light tint's unless a test says: saved by the next read, lost once, never saved, replaced by the person's
        /// own colour, or never saved until `lands`, after a newer one.
        enum Trouble: Equatable { case none, late, lost, never, edited(String), held }
        /// When a held write is saved: at the next read, right after the key's next write, or at the first read after that.
        enum Landing { case read, write, readAfterWrite }
        struct State {
            var saved: [String: String], resets = true, running = true, trouble = Trouble.none, landing: [String: String] = [:], writes: [String] = []
            var held: String?, lands: Landing?, paused = false, refused: String?, holdsWayBack = false
            /// The setting `trouble` is about.
            var troubled = GhostexThemeTests.light
        }
        let state: Mutex<State>
        init(_ start: [String: String] = Fake.own) { state = Mutex(State(saved: start)) }
        static let own = ["sidebarTheme": "dark-2", "darkThemePreset": "custom", "lightThemePreset": "custom", "customSidebarTitlebarBackgroundTintColor": "#404e78",
                          "customSidebarTitlebarLightBackgroundTintColor": "#fcf3da", "sessionChatTheme": "dark", "themeSidebarContrast": "0", "themeWorkAreaContrast": "0"]
        /// Two of Ghostex's own colour squares, each over a removed preset's colour that only Custom would reset.
        static let squares = own.merging(["darkThemePreset": "green", "lightThemePreset": "slate", GhostexThemeTests.dark: "#002934", GhostexThemeTests.light: "#d7d8df",
                                          "themeSidebarContrast": "4", "themeWorkAreaContrast": "4"]) { $1 }
        /// Some of what Ghostex 14.0.0 takes for a removed preset's colour (settings-catalog, REMOVED_PRESET_DARK_TINTS, …_LIGHT_TINTS).
        static let removed: Set = ["#002934", "#262626", "#2c323e", "#181924", "#1c1c2c", "#262834"], removedLight: Set = ["#d7d8df", "#eaecf2", "#f8f3e5"]

        /// Each settings read puts a Custom look on a removed preset's colour back to Ghostex's default (migrate_removed_theme_presets).
        private static func read(_ state: State) -> [String: String] {
            var saved = state.saved
            guard state.resets else { return saved }
            for (preset, tint, removed) in [("darkThemePreset", dark, removed), ("lightThemePreset", light, removedLight)] where saved[preset] == "custom" && removed.contains(saved[tint]!.lowercased()) {
                saved.merge([tint: own[tint]!, "themeSidebarContrast": "0", "themeWorkAreaContrast": "0"]) { $1 }
            }
            return saved
        }
        var values: [String: String] { state.withLock { Self.read($0) } }
        var lightWrites: Int { state.withLock { $0.writes.filter { $0 == GhostexThemeTests.light }.count } }
        /// The person's own change in Ghostex's Settings.
        func pick(_ values: [String: String]) { state.withLock { $0.saved.merge(values) { $1 } } }
        func trouble(_ trouble: Trouble) { state.withLock { $0.trouble = trouble } }

        var effects: ThemeCoordinator.GhostexEffects {
            .init(installed: { true }, read: { self.state.withLock { state in
                guard state.running else { return nil }
                state.saved.merge(state.landing) { $1 }  // A late save is there by the next read.
                state.landing = [:]
                if state.lands == .read, let held = state.held { state.saved[state.troubled] = held; state.held = nil }
                return Self.read(state)
            } }, write: { key, value in
                self.state.withLock { $0.writes.append(key) }
                while self.state.withLock({ $0.paused && key == light }) { try await Task.sleep(for: .milliseconds(5)) }
                try self.state.withLock { state in
                    guard state.running else { throw ThemeFailure("Ghostex is not running") }
                    state.saved = Self.read(state)  // The app writes over what it read, so a reset is saved with the next write.
                    if state.refused == key, state.holdsWayBack { state.trouble = .held }
                    let trouble = state.refused == key ? .never : key == state.troubled ? state.trouble : .none
                    switch trouble {
                    case .none:
                        state.saved[key] = value
                        if key == state.troubled, let held = state.held {
                            if state.lands == .write { state.saved[key] = held; state.held = nil }
                            if state.lands == .readAfterWrite { state.landing[key] = held; state.held = nil }
                        }
                    case .late: state.landing[key] = value
                    case .edited(let theirs): state.saved[key] = theirs
                    case .held: state.held = value
                    case .lost, .never: break
                    }
                    if ![.none, .never, .held].contains(trouble) { state.trouble = .none }
                    guard Self.read(state)[key] == value else { throw ThemeFailure("the saved settings did not show the new value within 3 seconds") }
                }
            })
        }
    }
    nonisolated static let dark = "customSidebarTitlebarBackgroundTintColor", light = "customSidebarTitlebarLightBackgroundTintColor"

    /// A coordinator over a throwaway folder with Pilot's own packs and the fake.
    private func themes(_ ghostex: Fake, _ body: (ThemeCoordinator) async throws -> Void) async throws {
        try await launches(ghostex) { launch in try await body(launch()) }
    }
    /// The same, `launch` answering a new coordinator over that folder, as a relaunched Pilot has.
    private func launches(_ ghostex: Fake, _ body: (@MainActor () -> ThemeCoordinator) async throws -> Void) async throws {
        let (made, system, store) = try LookThemeTests.themeSystem("ghostex")
        defer { try? FileManager.default.removeItem(at: made) }
        try await body { LookThemeTests.coordinator(system, store, ghostex: ghostex.effects) }
    }
    private func wanted(_ owner: ThemeCoordinator, _ id: String) throws -> [String: String] { try GhostexInterface.values(owner.store.pack(id)) }

    @Test("Gruvbox, Nord, Tokyo Night, Catppuccin and Dracula reach Ghostex, which resets their exact colours",
          arguments: ["gruvbox", "nord", "tokyo-night", "catppuccin", "dracula"])
    func removedPresetColours(id: String) async throws {
        let ghostex = Fake()
        try await themes(ghostex) { owner in
            let result = try await owner.press(id).fields
            #expect(result["status"] == .string("applied") && result["ghostex"] == nil)
            let theme = try wanted(owner, id)
            #expect(ghostex.values == theme)
            let restored = try await owner.press(nil).fields
            #expect(restored["status"] == .string("restored"))
            #expect(ghostex.values == Fake.own)
        }
    }

    @Test("Over one of Ghostex's own squares with a removed preset's colour under it: the theme goes in, a failed one comes back whole, and so does Restore")
    func squares() async throws {
        let ghostex = Fake(Fake.squares)
        try await themes(ghostex) { owner in
            for refused in ["darkThemePreset", "lightThemePreset", Self.light, "sessionChatTheme"] {
                ghostex.state.withLock { $0.refused = refused }
                let result = try await owner.press("porcelain").fields
                #expect(result["ghostexLine"]?.string?.hasPrefix("Ghostex kept its old colours") == true, "\(refused): \(result["ghostex"]?.string ?? "-")")
                #expect(ghostex.values == Fake.squares, "\(refused)")
            }
            ghostex.state.withLock { $0.refused = nil }
            let result = try await owner.press("void").fields, theme = try wanted(owner, "void")
            #expect(result["ghostex"] == nil && ghostex.values == theme)
            let restored = try await owner.press(nil).fields
            #expect(restored["ghostex"] == nil && ghostex.values == Fake.squares)
        }
    }

    @Test("Restore to a removed preset's colour, claimed before Ghostex removed it, ends on what Ghostex makes of it")
    func removedOriginal() async throws {
        let ghostex = Fake(Fake.own.merging([Self.dark: "#262626", "themeSidebarContrast": "-24"]) { $1 })
        ghostex.state.withLock { $0.resets = false }
        try await themes(ghostex) { owner in
            _ = try await owner.press("void")
            ghostex.state.withLock { $0.resets = true }
            let restored = try await owner.press(nil).fields
            #expect(restored["status"] == .string("restored") && restored["ghostex"] == nil, "\(restored["ghostex"]?.string ?? "-")")
            #expect(ghostex.values == Fake.own)
            let again = try await owner.press("nord").fields, theme = try wanted(owner, "nord")
            #expect(again["ghostex"] == nil && ghostex.values == theme)
        }
    }

    @Test("A save that lands after Ghostex's own wait is taken, a write it lost is sent once more, and Restore puts everything back",
          arguments: [(Fake.Trouble.late, 1), (.lost, 2)])
    func slow(trouble: Fake.Trouble, writes: Int) async throws {
        let ghostex = Fake()
        ghostex.trouble(trouble)
        try await themes(ghostex) { owner in
            let result = try await owner.press("void").fields, theme = try wanted(owner, "void")
            #expect(result["ghostex"] == nil && ghostex.values == theme)
            #expect(ghostex.lightWrites == writes)
            _ = try await owner.press(nil)
            #expect(ghostex.values == Fake.own)
        }
    }

    @Test("One that never saves is tried twice, put back whole and said in plain words; applying again sets it")
    func never() async throws {
        let ghostex = Fake()
        ghostex.trouble(.never)
        try await themes(ghostex) { owner in
            let result = try await owner.press("void")
            #expect(result.fields["status"] == .string("applied") && ghostex.values == Fake.own)
            #expect(ghostex.lightWrites == 2)
            #expect(themeOutcomeText(result).contains("Ghostex kept its old colours: it did not save the new ones. Apply the theme again to retry."))
            ghostex.trouble(.none)
            let again = try await owner.press("void").fields, theme = try wanted(owner, "void")
            #expect(again["ghostex"] == nil && ghostex.values == theme)
        }
    }

    @Test("Ghostex closing part way is said as a mix; the next Apply sets it, after a relaunch too, and Restore still puts the person's own back, one picked over an earlier theme included")
    func closedPartWay() async throws {
        let ghostex = Fake()
        try await launches(ghostex) { launch in
            var owner = launch()
            _ = try await owner.press("void")
            ghostex.pick([Self.light: "#654321"])
            ghostex.state.withLock { $0.paused = true; $0.writes = [] }
            let first = owner, switching = Task { try await first.press("porcelain") }
            while ghostex.lightWrites == 0 { try await Task.sleep(for: .milliseconds(5)) }
            ghostex.state.withLock { $0.running = false; $0.paused = false }
            let result = try await switching.value
            #expect(themeOutcomeText(result).contains("Ghostex may show part of each theme: it did not save all the new colours. Apply the theme again to finish."))
            ghostex.state.withLock { $0.running = true }
            owner = launch()
            let again = try await owner.press("porcelain").fields, theme = try wanted(owner, "porcelain")
            #expect(again["ghostex"] == nil && ghostex.values == theme)
            _ = try await owner.press(nil)
            #expect(ghostex.values == Fake.own.merging([Self.light: "#654321"]) { $1 })
        }
    }

    @Test("A colour the person picks after a failed Apply is theirs: the next Apply keeps it for Restore")
    func pickedAfterFailure() async throws {
        let ghostex = Fake(Fake.squares), picked = ["darkThemePreset": "custom", Self.dark: "#123456", "themeSidebarContrast": "-24"]
        try await themes(ghostex) { owner in
            ghostex.state.withLock { $0.refused = "lightThemePreset" }
            #expect(try await owner.press("porcelain").fields["ghostexLine"] != nil && ghostex.values == Fake.squares)
            ghostex.state.withLock { $0.refused = nil }
            ghostex.pick(picked)
            _ = try await owner.press("void")
            _ = try await owner.press(nil)
            #expect(ghostex.values == Fake.squares.merging(picked) { $1 })
        }
    }

    @Test("A colour the person picks while Pilot waits stays theirs, and is not called an old one")
    func edited() async throws {
        let ghostex = Fake()
        ghostex.trouble(.edited("#123456"))
        try await themes(ghostex) { owner in
            let result = try await owner.press("void")
            #expect(themeOutcomeText(result).contains("Ghostex's colours changed while the theme went in, so Pilot left them. Apply the theme again to set them."))
            #expect(ghostex.values == Fake.own.merging([Self.light: "#123456"]) { $1 })
        }
    }

    @Test("Fast switches end on the last theme, an older one's late save and all")
    func fast() async throws {
        let ghostex = Fake()
        try await themes(ghostex) { owner in
            for (id, trouble) in [("porcelain", Fake.Trouble.late), ("void", .never), ("gruvbox", .late), ("nord", .lost), ("gruvbox", .none)] {
                ghostex.trouble(trouble)
                _ = try await owner.press(id)
            }
            let theme = try wanted(owner, "gruvbox")
            #expect(ghostex.values == theme)
        }
    }

    @Test("An older switch's save that lands before, during or after the newer one's is Pilot's own: the newer theme stands, and Restore puts the person's back",
          arguments: [(Fake.Landing.read, "gruvbox"), (.read, nil), (.write, "gruvbox"), (.readAfterWrite, "gruvbox")] as [(Fake.Landing, String?)])
    func outOfOrder(landing: Fake.Landing, newer: String?) async throws {
        let ghostex = Fake()
        ghostex.trouble(.held)
        try await themes(ghostex) { owner in
            #expect(try await owner.press("void").fields["ghostexLine"] != nil)
            ghostex.state.withLock { $0.trouble = .none; $0.lands = landing }
            if let newer {
                let result = try await owner.press(newer).fields, theme = try wanted(owner, newer)
                #expect(result["ghostex"] == nil && ghostex.values == theme, "\(result["ghostex"]?.string ?? "-")")
            }
            _ = try await owner.press(nil)
            #expect(ghostex.state.withLock { $0.held == nil } && ghostex.values == Fake.own)
        }
    }

    @Test("So is a save an older Restore, or the way back from an older theme, gave up on", arguments: [true, false], [Fake.Landing.read, .write, .readAfterWrite])
    func outOfOrderBack(restore: Bool, landing: Fake.Landing) async throws {
        let own = Fake.squares.merging([Self.dark: "#203040", Self.light: "#e0e4f0"]) { $1 }, ghostex = Fake(own)
        try await themes(ghostex) { owner in
            if restore {
                _ = try await owner.press("void")
                ghostex.trouble(.held)
                #expect(try await owner.press(nil).fields["ghostexLine"] != nil)
            } else {
                ghostex.state.withLock { $0.refused = "lightThemePreset"; $0.holdsWayBack = true }
                let line = try await owner.press("void").fields["ghostexLine"]?.string
                #expect(line?.hasPrefix("Ghostex may show part of each theme") == true, "\(line ?? "-")")
            }
            ghostex.state.withLock { $0.refused = nil; $0.trouble = .none; $0.lands = landing }
            let result = try await owner.press("gruvbox").fields, theme = try wanted(owner, "gruvbox")
            #expect(result["ghostex"] == nil && ghostex.values == theme, "\(result["ghostex"]?.string ?? "-")")
            _ = try await owner.press(nil)
            #expect(ghostex.state.withLock { $0.held == nil } && ghostex.values == own)
        }
    }

    @Test("A value Ghostex saves long after the switch is still Pilot's, so the person's own comes back; one it never saved is the person's once they pick it",
          arguments: [true, false], ["gruvbox", nil] as [String?])
    func savedLongAfter(saved: Bool, newer: String?) async throws {
        let ghostex = Fake()
        ghostex.state.withLock { $0.troubled = "sidebarTheme"; $0.trouble = .held }
        try await themes(ghostex) { owner in
            #expect(try await owner.press("porcelain").fields["ghostexLine"] != nil && owner.settling != nil && ghostex.values == Fake.own)
            ghostex.state.withLock { $0.trouble = .none; $0.lands = .read; if !saved { $0.held = nil } }
            owner.ghostexSettles = .zero
            _ = try owner.recoverAtLaunch()  // Starts the time again, as a relaunch does.
            await owner.settling?.value
            #expect(ghostex.state.withLock { $0.held == nil } && ghostex.values["sidebarTheme"] == (saved ? "plain-light" : "dark-2"))
            if !saved { ghostex.pick(["sidebarTheme": "plain-light"]) }
            if let newer {
                let result = try await owner.press(newer).fields, theme = try wanted(owner, newer)
                #expect(result["ghostex"] == nil && ghostex.values == theme)
            }
            _ = try await owner.press(nil)
            #expect(ghostex.values == (saved ? Fake.own : Fake.own.merging(["sidebarTheme": "plain-light"]) { $1 }))
        }
    }

    @Test("The theme in use pressed again during a switch is the one that switch puts in, not the one before")
    func appliedAgain() async throws {
        let ghostex = Fake()
        try await themes(ghostex) { owner in
            _ = try await owner.press("porcelain")
            ghostex.state.withLock { $0.paused = true; $0.writes = [] }
            let first = Task { try await owner.press("void").fields }
            while ghostex.lightWrites == 0 { try await Task.sleep(for: .milliseconds(5)) }
            let again = Task { try await owner.pressApplied().fields }
            await Task.yield()
            ghostex.state.withLock { $0.paused = false }
            _ = try await first.value
            _ = try await again.value
            let theme = try wanted(owner, "void")
            #expect(try owner.appliedTheme().id == "void" && ghostex.values == theme)
        }
    }

    @Test("Picks made while a switch waits on Ghostex: it sends nothing again and says nothing of it, the newest pick goes next, one between never does")
    func newerPick() async throws {
        let ghostex = Fake()
        ghostex.state.withLock { $0.paused = true; $0.trouble = .lost }
        try await themes(ghostex) { owner in
            let first = Task { try await owner.press("void").fields }
            while ghostex.lightWrites == 0 { try await Task.sleep(for: .milliseconds(5)) }
            var picks = 0  // Each press runs to its wait in the turn that counts it.
            let between = Task { picks += 1; return try await owner.press("nord").fields }
            while picks < 1 { await Task.yield() }
            let last = Task { picks += 1; return try await owner.press("gruvbox").fields }
            while picks < 2 { await Task.yield() }
            ghostex.state.withLock { $0.paused = false }
            let older = try await first.value, newest = try await last.value
            #expect(older["status"] == .string("applied") && older["ghostexLine"] == nil && older["ghostex"] != nil)
            await #expect(throws: ThemeCoordinator.passedOver) { try await between.value }
            let theme = try wanted(owner, "gruvbox")
            #expect(newest["status"] == .string("applied") && newest["ghostex"] == nil && ghostex.values == theme)
            #expect(ghostex.lightWrites == 2)
            #expect(try owner.appliedTheme().id == "gruvbox")
        }
    }
}
