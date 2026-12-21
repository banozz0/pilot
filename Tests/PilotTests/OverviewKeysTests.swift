#if DEBUG
import AppKit
import Foundation
import Testing
@testable import Pilot
@testable import PilotCore

/// The workspace overview from the keyboard (Sven, 2026-12-21): the arrows' selection, Return, ⌘ and a number, and the
/// filter with them. Desks seeded, no panel: the tiler stand-in's log says what was asked of the tiler.
@MainActor
@Suite("Overview keys")
struct OverviewKeysTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "overview-keys-\(UUID().uuidString)")
    let model: OverviewController

    static func window(_ id: Int, _ app: String, _ title: String, x: Double, width: Double) -> OverviewWindow {
        OverviewWindow(id: id, appName: app, bundleId: "b.\(app)", title: title, tile: CGRect(x: x, y: 0, width: width, height: 1))
    }

    static let desks = [
        OverviewDesk(workspace: "1", name: "Code", windows: [window(11, "Zed", "main", x: 0, width: 1)]),
        OverviewDesk(workspace: "2", name: "Web", windows: [
            window(21, "Safari", "Docs", x: 0, width: 0.25), window(22, "Ghostty", "zsh", x: 0.25, width: 0.25),
            window(23, "Safari", "Mail", x: 0.5, width: 0.5)]),
        OverviewDesk(workspace: "3", name: "Read", windows: [window(31, "Books", "Dune", x: 0, width: 0.5), window(32, "Notes", "Week", x: 0.5, width: 0.5)]),
        OverviewDesk(workspace: "5", name: "Workspace 5", windows: []),
    ]

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: folder.appending(path: "windows.json"))
        let tiler = TilerService(engine: TilerFixture(folder: folder), tip: { _ in })
        model = OverviewController(tiler: tiler, names: { _ in nil }, layout: { _ in .unset })
        model.seed(Self.desks, focused: "2", size: CGSize(width: 1600, height: 1000), entry: 22)
    }

    /// Whether the overview took the key, as its panel hands it over.
    @discardableResult
    func press(_ code: Int64, _ flags: NSEvent.ModifierFlags = [], held: Bool = false) -> Bool {
        let arrow = (KeyCode.leftArrow...KeyCode.upArrow).contains(code)
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: arrow ? flags.union([.numericPad, .function]) : flags, timestamp: 0,
                                     windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: held, keyCode: UInt16(code))!
        return model.press(event)
    }

    static let two: Int64 = 19, three: Int64 = 20, four: Int64 = 21, five: Int64 = 23

    /// What the tiler was asked, once `count` lines are in its log (or soon after none came).
    func asked(_ count: Int) async -> [String] {
        var lines: [String] = []
        for _ in 0..<100 {
            lines = ((try? String(contentsOf: folder.appending(path: "commands.log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            if lines.count >= max(count, 1) { break }
            try? await Task.sleep(for: .milliseconds(count == 0 ? 2 : 20))
        }
        return lines
    }

    @Test("the focused window is selected on the open, the arrows move it and stay at the edge, Return opens it and closes")
    func arrows() async {
        #expect(model.selected == 22)
        #expect(press(KeyCode.rightArrow) && model.selected == 23)
        #expect(press(KeyCode.rightArrow) && model.selected == 23)
        press(KeyCode.leftArrow); press(KeyCode.leftArrow)
        #expect(model.selected == 21)
        #expect(press(KeyCode.returnKey, held: true) && !model.desks.isEmpty)
        #expect(press(KeyCode.returnKey) && model.desks.isEmpty)
        #expect(await asked(1) == ["focus --window-id 21"])
    }

    @Test("with no focused window on the workspace the first is selected")
    func first() {
        model.seed(Self.desks, focused: "2", size: model.size, entry: 99)
        #expect(model.selected == 21)
    }

    @Test("⌘ and a number shows that workspace and asks the tiler nothing; the same again goes there; held down it only shows")
    func numbers() async {
        #expect(press(Self.three, .command) && model.shown == "3" && model.focused == "2" && model.selected == 31)
        #expect(Set(model.spread().keys) == [31, 32])
        #expect(press(Self.three, .command, held: true) && model.shown == "3")
        // No desk 4: taken, nothing changes. Back on 2, the window that had the focus is selected again.
        #expect(press(Self.four, .command) && model.shown == "3")
        #expect(press(Self.two, .command) && model.shown == "2" && model.selected == 22)
        #expect(await asked(0) == [])
        press(Self.three, .command); press(Self.three, .command)
        #expect(model.desks.isEmpty)
        #expect(await asked(1).first == "workspace 3")
    }

    @Test("Esc after looking at another workspace asks the tiler nothing")
    func escape() async {
        press(Self.three, .command)
        model.escape()
        #expect(model.desks.isEmpty)
        #expect(await asked(0) == [])
    }

    @Test("Return on an empty workspace goes there")
    func empty() async {
        #expect(press(Self.five, .command) && model.shown == "5" && model.selected == nil)
        press(KeyCode.keypadEnter)
        #expect(await asked(1).first == "workspace 5")
    }

    @Test("typing selects the first match and the arrows go between matches; a match elsewhere shows its workspace, and clearing comes back")
    func filter() {
        model.filter = "saf"
        #expect(model.selected == 21)
        press(KeyCode.rightArrow)
        #expect(model.selected == 23)
        model.filter = "dune"
        #expect(model.shown == "3" && model.selected == 31)
        press(KeyCode.rightArrow)
        #expect(model.selected == 31)
        model.filter = "nothing"
        #expect(model.shown == "2" && model.selected == nil && press(KeyCode.returnKey) && !model.desks.isEmpty)
        model.filter = ""
        #expect(model.shown == "2" && model.selected == 22)
        // A number with a filter on: that workspace, its first match.
        model.filter = "e"
        press(Self.three, .command)
        #expect(model.shown == "3" && model.selected == 31)
    }

    @Test("letters, Backspace and the field's own chords stay the field's")
    func field() {
        #expect(!press(KeyCode.k) && !press(KeyCode.delete) && !press(KeyCode.c, .command) && !press(KeyCode.space))
        #expect(!press(KeyCode.leftArrow, .option) && !press(KeyCode.leftArrow, .shift) && !press(Self.two))
    }

    @Test("while a window is held the keys wait; what was typed applies on the release")
    func held() {
        model.dragged(22, to: CGPoint(x: 800, y: 900))
        #expect(press(KeyCode.rightArrow) && press(Self.three, .command) && press(KeyCode.returnKey))
        model.filter = "dune"
        #expect(model.shown == "2" && model.selected == 22)
        model.dropped()
        #expect(model.shown == "3" && model.selected == 31)
    }

    @Test("Escape lets go of a held window and the workspace stays until the button is up; then what was typed applies and a drag works again")
    func cancelled() {
        model.dragged(22, to: CGPoint(x: 800, y: 900))
        model.filter = "dune"
        model.escape()
        press(Self.five, .command)
        #expect(model.drag == nil && model.shown == "2" && !model.desks.isEmpty)
        model.dropped()
        #expect(model.shown == "3" && model.selected == 31)
        model.dragged(31, to: CGPoint(x: 800, y: 900))
        #expect(model.drag?.id == 31)
    }

    @Test("the selected window dropped on another desk: with a filter on, its match is selected there; else the selection starts again")
    func moved() {
        let moving = { (id: Int) in
            let window = Self.desks.flatMap(\.windows).first { $0.id == id }!
            return Self.desks.map { desk in
                OverviewDesk(workspace: desk.workspace, name: desk.name, windows: desk.windows.filter { $0.id != id } + (desk.workspace == "5" ? [window] : []))
            }
        }
        model.filter = "ghos"
        model.reread(moving(22))
        #expect(model.shown == "5" && model.selected == 22)
        model.seed(Self.desks, focused: "2", size: model.size, entry: 22)
        model.reread(moving(22))
        #expect(model.shown == "2" && model.selected == 21)
        // Grabbed again before the move was read back: let go of, so the keys work.
        model.dragged(22, to: CGPoint(x: 800, y: 900))
        model.reread(moving(22))
        #expect(model.drag == nil)
        // Another window moved: the selection stays.
        model.step(.right)
        model.reread(moving(11))
        #expect(model.selected == 23)
    }

    @Test("VoiceOver hears the window selected, and the workspace shown before it")
    func spoken() {
        var said: [String] = []
        model.say = { said.append($0) }
        press(KeyCode.rightArrow)
        press(KeyCode.rightArrow)
        press(Self.three, .command)
        press(Self.five, .command)
        #expect(said == ["Safari, Mail", "Read, 2 windows. Books, Dune", "Workspace 5, no windows"])
        press(Self.two, .command)
        said = []
        model.filter = "nothing"
        #expect(said == ["No matches"])
    }
}
#endif
