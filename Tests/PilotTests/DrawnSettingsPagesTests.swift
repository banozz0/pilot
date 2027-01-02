import AppKit
import PilotCore
import Testing
@testable import Pilot

/// What the drawn settings pages share (DrawnPageView), on the Launcher page.
extension SharedLook {
    @MainActor @Suite("Drawn settings pages") struct DrawnSettingsPagesTests {
        @Test("A pop-up button passes on a pick, never one of what it says already")
        func popUpPicks() {
            var picks: [Int] = []
            let button = DrawnPopUp("If it fails", ["None", "Claude Code", "Codex"], at: 0) { picks.append($0) }
            for index in [0, 2, 2, 0] {
                button.selectItem(at: index)
                _ = button.target?.perform(button.action, with: button)
            }
            #expect(picks == [2, 0])
            // Two models can have one name: each keeps its row, or a pick below them is another model.
            #expect(DrawnPopUp("Answers with", ["Opus", "Opus", "Haiku"], at: 2) { _ in }.itemTitles == ["Opus", "Opus", "Haiku"])
        }

        @Test("A link to a card stays on it as what is above grows, until the page is scrolled or used")
        func landsAndStays() async throws {
            let look = Look.shared, home = LauncherHome.shared, was = (look.launcherLook, home.groups)
            defer { (look.launcherLook, home.groups) = was }
            look.launcherLook = .hub
            home.groups = ["apps": []]
            let view = DrawnLauncherView(engine: try HomeRenders.engine(), model: AppWindowModel(defaults: MenuRootSettingsTests.defaults()),
                                         settings: MenuRootSettings(defaults: MenuRootSettingsTests.defaults()), style: StyleTokens.of(look.style, theme: look.theme))
            view.frame = CGRect(x: 0, y: 0, width: 780, height: 560)
            var top: CGFloat { view.scroll.contentView.bounds.minY }
            func card() throws -> CGFloat { try #require(view.frame(of: .launcherLook)).minY }
            /// Other groups, until the page has heard of them (DrawnReads says it in a Task) and the card has moved.
            func stands(_ groups: [String]) async throws {
                let was = try card()
                let own = Dictionary(uniqueKeysWithValues: groups.map { ($0, [MenuEntry]()) })
                home.groups = own
                for _ in 0..<200 where try card() == was {
                    try await Task.sleep(for: .milliseconds(10))
                    // Another suite's window may have read its own look and groups into the shared ones meanwhile.
                    if look.launcherLook != .hub { look.launcherLook = .hub }
                    if home.groups != own { home.groups = own }
                    view.layoutSubtreeIfNeeded()
                }
                try #require(try card() != was)
            }
            view.landing = BlockLanding(place: .launcherLook) {}
            view.layoutSubtreeIfNeeded()
            let first = try card()
            #expect(top == first)
            try await stands(["Suggestions", "apps", "actions"])
            #expect(try card() > first && top == card())
            view.scroll.contentView.scroll(to: .zero)
            try await stands(["apps"])
            #expect(top == 0)
            view.landing = BlockLanding(place: .launcherLook) {}
            view.layoutSubtreeIfNeeded()
            let again = try card()
            #expect(top == again)
            view.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                             characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 125)))
            try await stands(["Suggestions", "apps", "actions"])
            #expect(top == again)
        }

        @Test("The Launcher page has the keyboard once it shows, so the first arrow moves a row")
        func takesKeys() async throws {
            let view = DrawnLauncherView(engine: try HomeRenders.engine(), model: AppWindowModel(defaults: MenuRootSettingsTests.defaults()),
                                         settings: MenuRootSettings(defaults: MenuRootSettingsTests.defaults()), style: StyleTokens.of(Look.shared.style, theme: Look.shared.theme))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 700), styleMask: .titled, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = view
            for _ in 0..<100 where window.firstResponder !== view { try await Task.sleep(for: .milliseconds(10)) }
            #expect(window.firstResponder === view)
        }

        @Test("A held arrow picks the launcher's first row and moves nothing; the next press moves it")
        func heldArrowMovesNothing() throws {
            let settings = MenuRootSettings(defaults: MenuRootSettingsTests.defaults())
            let view = DrawnLauncherView(engine: try HomeRenders.engine(), model: AppWindowModel(defaults: MenuRootSettingsTests.defaults()), settings: settings,
                                         style: StyleTokens.of(Look.shared.style, theme: Look.shared.theme))
            view.frame = CGRect(x: 0, y: 0, width: 1000, height: 700)
            view.layoutSubtreeIfNeeded()
            func down(held: Bool) throws {
                view.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                                 characters: "", charactersIgnoringModifiers: "", isARepeat: held, keyCode: 125)))
            }
            let was = settings.root.shownRows().map(\.id)
            try down(held: true)
            try down(held: false)
            for _ in 0..<5 { try down(held: true) }
            #expect(settings.root.shownRows().map(\.id) == was)
            try down(held: false)
            #expect(settings.root.shownRows().map(\.id).prefix(2) == [was[1], was[0]])
        }

        func cursorPage(_ size: CGSize) throws -> DrawnCursorView {
            let look = Look(ghostty: LookTests.FakeGhostty(), defaults: MenuRootSettingsTests.defaults())
            let view = DrawnCursorView(engine: try HomeRenders.engine(), model: AppWindowModel(defaults: MenuRootSettingsTests.defaults()), look: look,
                                       cursors: .of(look), effects: .of(look), state: CursorPageState(), style: StyleTokens.of(look.style, theme: look.theme))
            view.frame = CGRect(origin: .zero, size: size)
            view.layoutSubtreeIfNeeded()
            return view
        }

        @Test("The Cursor page's desktop fills a window made taller in one step")
        func cursorDesktopFills() throws {
            let view = try cursorPage(CGSize(width: 1650, height: 1100))
            view.frame.size.height = 1500
            view.layoutSubtreeIfNeeded()
            let area = try #require(view.page.subviews.first { $0 is CursorTryArea })
            #expect(abs(area.frame.maxY - (1500 - 18)) <= 2)
        }

        @Test("A link to one of the cursor's own settings shows its card, one to an effect shows Effects")
        func cursorLinks() async throws {
            let view = try cursorPage(CGSize(width: 780, height: 700))
            var seen: CGRect { view.scroll.contentView.bounds }
            let effects = try #require(view.frame(of: .cursorEffects)).minY
            view.ringed = "look.cursorShape"
            for _ in 0..<100 where seen.minY == 0 { try await Task.sleep(for: .milliseconds(10)) }
            #expect(seen.minY > 0 && seen.maxY <= effects + 1)
            let first = seen.minY
            view.ringed = "look.cursorRing"
            for _ in 0..<100 where seen.minY == first { try await Task.sleep(for: .milliseconds(10)) }
            #expect(seen.maxY > effects + 100)
        }

        @Test("The two Macs stay inside Your setup's card at every width", arguments: [780.0, 960, 1100, 1257, 1650])
        func macsFit(width: Double) throws {
            let view = DrawnPilotView(engine: try HomeRenders.engine(), model: AppWindowModel(defaults: MenuRootSettingsTests.defaults()), state: PilotPageState(),
                                      style: StyleTokens.of(Look.shared.style, theme: Look.shared.theme))
            view.frame = CGRect(x: 0, y: 0, width: width, height: 900)
            view.layoutSubtreeIfNeeded()
            let card = try #require(view.frame(of: .yourSetup)), screen = try #require(view.scroll.documentView?.subviews.first { $0 is DrawnDesk }).frame
            #expect(screen.minX >= card.minX + 18 && screen.maxX <= card.midX)
        }
    }
}
