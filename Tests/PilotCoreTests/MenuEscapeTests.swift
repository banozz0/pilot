import Foundation
import Testing
@testable import PilotCore

/// Escape goes back one level everywhere in the menu, and closes it only at the root (card agent-bo-95423020): inside
/// every branch, and in a picker opened from a menu row (System › Kill a process, a confirm).
@Suite("Menu Escape")
struct MenuEscapeTests {
    /// Every branch's own row in its parent, as MenuEntries.build places them, plus an Install category.
    static let branches = MenuBranch.allCases + [.category("Editors")]
    static let entries = branches.compactMap { b in b.parent.map { MenuEntry(title: b.title, target: .branch(b), home: $0) } }

    @Test("Escape inside every branch goes up to its parent with the branch just left selected; at the root it closes")
    func everyBranchGoesUp() {
        for branch in Self.branches {
            // Activity is an extra row since Sven 2026-10-21, Bookmarks and History since build 3160: on, so the root lists
            // them to select.
            var nav = MenuNavigator(entries: Self.entries, branch: branch, root: MenuRoot(extras: ["activity", "bookmarks", "history"]))
            #expect(nav.handle(.escape) == .handled, "\(branch.rawValue) closed the menu")
            #expect(nav.branch == branch.parent, "\(branch.rawValue)")
            #expect(nav.selected?.target == .branch(branch), "\(branch.rawValue)")
        }
        var root = MenuNavigator(entries: Self.entries)
        #expect(root.handle(.escape) == .close)
    }

    @Test("Emoji and Stickers open without the root's rows, which Escape lists as it would have with them")
    func rootRowsComeOnTheWayOut() {
        let root = MenuRoot(extras: ["stickers", "emoji"])
        for branch in [MenuBranch.emoji, .stickers] {
            for rooted in [nil, branch] {
                let spot = MenuNavigator.Spot(branch: branch, query: "heart", rooted: rooted)
                var full = MenuNavigator(entries: Self.entries, branch: branch, root: root)
                var bare = MenuNavigator(entries: [], branch: branch, root: root)
                full.go(to: spot)
                bare.go(to: spot)
                #expect(full.handle(.escape) == .handled)
                #expect(bare.handle(.escape) == .handled)
                let late = MenuNavigator(entries: Self.entries, root: root).standing(as: bare, leaving: branch)
                #expect(late.rows == full.rows && !late.rows.isEmpty, "\(branch.rawValue)")
                #expect(late.spot == full.spot && late.selected?.target == .branch(branch), "\(branch.rawValue)")
            }
        }
        // Search inside on the GIFs folder's row: Escape up to the root shows that folder's Files view. Its row has the
        // action only while the folder is there.
        let folder = FileManager.default.temporaryDirectory.path
        func left(_ entries: [MenuEntry]) -> MenuNavigator {
            var nav = MenuNavigator(entries: entries, branch: .stickers, root: root)
            nav.provide(.file, home: .stickers, [MenuEntry(title: "Open the GIFs folder", target: .file(folder), home: .stickers, inSearch: false)])
            _ = nav.handle(.commandK)
            for _ in 0..<12 where nav.actions?.selected != .row(.searchInside) { _ = nav.handle(.down) }
            _ = nav.handle(.return)
            _ = nav.handle(.escape)
            return nav
        }
        var full = left(Self.entries), late = MenuNavigator(entries: Self.entries, root: root).standing(as: left([]), leaving: .stickers)
        #expect(late.spot == full.spot && late.rows == full.rows && late.fileFilters == full.fileFilters)
        for _ in 0..<2 where full.branch != nil {
            _ = full.handle(.escape)
            _ = late.handle(.escape)
        }
        #expect(full.inFiles && full.fileFilters.place == .folder(folder))
        #expect(late.inFiles && late.spot == full.spot && late.fileFilters == full.fileFilters)
    }

    @Test("One Escape inside a branch with a filter typed drops the filter and goes up")
    func filterGoesWithIt() {
        var nav = MenuNavigator(entries: Self.entries, branch: .learn)
        nav.query = "key"
        #expect(nav.handle(.escape) == .handled)
        #expect(nav.branch == nil)
    }

    @Test("A picker opened from a menu row goes back there on Escape, typed filter and all; one a bind opened closes")
    func pickerGoesBack() {
        let rows = [MenuEntry(title: "swift-frontend", target: .action("30061")), MenuEntry(title: "find", target: .action("33146"))]
        let entries = Self.entries + [MenuEntry(title: "Lock", target: .action("system.lock"), home: .system),
                                      MenuEntry(title: "Kill a process", target: .action("system.killProcess"), home: .system)]
        var system = MenuNavigator(entries: entries, branch: .system)
        system.query = "kill"
        let spot = system.spot
        #expect(spot == MenuNavigator.Spot(branch: .system, query: "kill", row: .action("system.killProcess")))

        var picker = MenuNavigator(list: rows, title: "Kill a process", back: spot)
        #expect(picker.back == spot)
        picker.query = "fin"
        #expect(picker.handle(.escape) == .back(spot), "the typed filter does not stop the way back")

        var bound = MenuNavigator(list: rows, title: "Kill a process")
        #expect(bound.back == nil)
        #expect(bound.handle(.escape) == .close)

        // The panel reopens the menu and puts it back where it stood.
        var reopened = MenuNavigator(entries: entries, branch: .system)
        reopened.go(to: spot)
        #expect(reopened.branch == .system)
        #expect(reopened.query == "kill")
        #expect(reopened.selected?.target == .action("system.killProcess"))
    }

    @Test("Back at the root or a branch with nothing typed, the row that opened the picker is selected")
    func backSelectsTheRow() {
        var nav = MenuNavigator(entries: Self.entries, branch: .trigger)
        nav.go(to: MenuNavigator.Spot(branch: .trigger, row: .branch(.reminders)))
        #expect(nav.selected?.target == .branch(.reminders))
        nav.go(to: MenuNavigator.Spot(branch: nil, row: .branch(.update)))
        #expect(nav.branch == nil)
        #expect(nav.selected?.target == .branch(.update))
    }
}
