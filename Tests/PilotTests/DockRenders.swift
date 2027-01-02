#if DEBUG
import AppKit
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

extension SharedLook {
/// Pilot's dock, look A (design round 2, Sven 2026-11-13, Q207): the pill at the foot of a 3440-wide ultrawide and a
/// 1512-wide laptop screen, with sixteen apps and with forty (shrunk to 32 pt, then scrolling), hovered (magnified), on
/// Glass and on Solid, on Dracula and Porcelain. Native glass draws nothing offscreen (Memory/Mac
/// liquid-glass-no-offscreen-check), so a Glass pill stands on a stand-in: what is under it blurred, in the bar's glass
/// tint; Solid draws the app's own ground. Opt-in, in a moved home; PILOT_DOCK_WALL=<png> puts a wallpaper behind it:
/// `CFFIXED_USER_HOME=/tmp/pilot-render-home PILOT_RENDER_DIR=/tmp/pilot-renders swift test --filter DockRenders`
@MainActor
@Suite("Dock renders")
struct DockRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment
    nonisolated static let ultrawide = CGSize(width: 3440, height: 1440), laptop = CGSize(width: 1512, height: 982)

    static func path(_ name: String) -> String {
        ["/Applications/\(name).app", "/System/Applications/\(name).app", "/System/Applications/Utilities/\(name).app",
         "/System/Library/CoreServices/\(name).app"].first { FileManager.default.fileExists(atPath: $0) } ?? "/System/Library/CoreServices/Finder.app"
    }

    static func app(_ name: String, windows: Int = 0, running: Bool = false, pinned: Bool = true, front: Bool = false) -> DockApp {
        DockApp(bundleID: name.lowercased(), url: URL(filePath: path(name)).resolvingSymlinksInPath(), name: name, pinned: pinned,
                pid: running || windows > 0 ? 1 : nil, windows: windows, front: front)
    }

    static let names = ["Finder", "Mail", "System Settings", "Safari", "Notes", "Calendar", "Music", "Photos", "Maps", "Messages",
                        "Preview", "Terminal", "Reminders", "Books", "News", "Podcasts", "TV", "Weather", "Clock", "Calculator",
                        "Freeform", "Shortcuts", "Contacts", "FaceTime", "Home", "Stocks", "Tips", "Font Book", "Chess", "Stickies",
                        "TextEdit", "Image Capture", "Screenshot", "Passwords", "Journal", "Games", "Phone", "Voice Memos", "Mission Control", "Automator"]

    /// Sixteen apps, Music in front, a few running; forty for the crowded dock.
    static func apps(_ count: Int) -> [DockApp] {
        names.prefix(count).enumerated().map { i, name in
            app(name, windows: i % 3 == 0 ? 1 + i % 2 : 0, running: i == 4, pinned: i < count - 2, front: name == "Music")
        }
    }

    /// The six widgets on by default (round 3), as DockWidgetRenders maps them.
    static var widgets: [(DockWidget, DockWidgetBody)] { DockWidgetRenders.bodies().filter { DockWidget.defaults.contains($0.0) } }

    @Test("The dock on two screens: fitted, crowded, hovered, Glass and Solid", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func render() throws {
        let dir = try ClockRenders.dir("dock")
        DisplayFaces.directory = LookThemeTests.fonts
        DisplayFaces.register()
        let wall = Self.env["PILOT_DOCK_WALL"].flatMap(NSImage.init(contentsOfFile:))
        let look = Look.shared
        let was = (look.style, look.themeID, look.glass, look.transparency)
        defer { (look.style, look.themeID, look.glass, look.transparency) = was }
        (look.style, look.transparency) = (.instrument, 33)

        for theme in ["dracula", "porcelain"] {
            look.themeID = theme
            let tokens = StyleTokens.of(look.style, theme: look.theme)
            let tint = TopBarColour.glassTint(.theme, style: tokens, look: look) ?? .clear
            // Round 4: the dock's own Style, the top bar's three (Sven on build 2467), each over the wallpaper.
            let cases: [(String, CGSize, Int, Int?, TopBarBackground)] = theme == "dracula"
                ? [("ultrawide", Self.ultrawide, 16, nil, .glass), ("ultrawide-hover", Self.ultrawide, 16, 6, .glass), ("ultrawide-solid", Self.ultrawide, 16, nil, .solid),
                   ("ultrawide-clear", Self.ultrawide, 16, nil, .clear), ("laptop", Self.laptop, 16, nil, .glass), ("laptop-solid", Self.laptop, 16, nil, .solid),
                   ("laptop-clear", Self.laptop, 16, nil, .clear), ("laptop-forty", Self.laptop, 40, nil, .glass)]
                : [("ultrawide", Self.ultrawide, 16, nil, .glass), ("ultrawide-solid", Self.ultrawide, 16, nil, .solid), ("ultrawide-clear", Self.ultrawide, 16, nil, .clear)]
            for (name, screen, count, hover, style) in cases {
                let desk = Desk(wall: wall, screen: screen, size: CGSize(width: min(screen.width, 1640), height: 150))
                let strip = DockStrip(size: .medium, apps: Self.apps(count), hasWidgets: true, maxWidth: screen.width - 2 * DockPill.sideMargin, style: style,
                                      backing: { AnyView($0.modifier(GlassStandIn(desk: desk, tint: tint))) }, hoverApp: hover) {
                    ForEach(Array(Self.widgets.enumerated()), id: \.offset) { _, pair in DockWidgetBodyView(widget: pair.0, shown: pair.1) }
                    DockWidgetBodyView(title: "Tailscale", symbol: "puzzlepiece.extension", shown: DockWidgetRenders.tailscale())
                }
                // Item colours on, the bar's default (Q251): the alert gauge in the theme's red, as DockView passes it.
                try writeRender(desk.scene(strip.environment(\.inTopBar, true).environment(\.barItemColours, true), look: look), to: dir.appendingPathComponent("dock-\(theme)-\(name).png"), wait: 1.2)
            }
            // Round 5: widgets on both sides of the apps, on Glass, over the wallpaper and over a light one
            // (PILOT_DOCK_WALL_LIGHT), the Glass edge drawn.
            let light = Self.env["PILOT_DOCK_WALL_LIGHT"].flatMap(NSImage.init(contentsOfFile:))
            for (name, backdrop) in [("sides", wall), ("glass-light", light)] where theme == "dracula" || name == "glass-light" {
                let desk = Desk(wall: backdrop, screen: Self.laptop, size: CGSize(width: Self.laptop.width, height: 150))
                let all = Self.widgets
                let strip = DockStrip(size: .medium, apps: Self.apps(8), hasWidgets: true, maxWidth: Self.laptop.width - 2 * DockPill.sideMargin, style: .glass,
                                      backing: { AnyView($0.modifier(GlassStandIn(desk: desk, tint: tint))) },
                                      leftWidgets: AnyView(ForEach(Array(all.prefix(2).enumerated()), id: \.offset) { _, pair in DockWidgetBodyView(widget: pair.0, shown: pair.1) })) {
                    ForEach(Array(all.dropFirst(4).enumerated()), id: \.offset) { _, pair in DockWidgetBodyView(widget: pair.0, shown: pair.1) }
                }
                try writeRender(desk.scene(strip.environment(\.inTopBar, true).environment(\.barItemColours, true), look: look), to: dir.appendingPathComponent("dock-\(theme)-\(name).png"), wait: 1.2)
            }
        }
    }

    /// The Dock page on made-up docks: one dock and three, a picked widget and a picked app, in a dark and a light theme, as
    /// wide as the window beside the sidebar and on a screen 3348 points wide.
    @Test("The Dock page", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func page() async throws {
        let dir = try ClockRenders.dir("dock")
        // The home is the whole run's, and Home's pictures name its workspaces; here each goes by its number.
        try? FileManager.default.removeItem(at: WorkspacePresetStore.standard.url)
        let (folder, prefs) = try await Self.extensions()
        defer { try? FileManager.default.removeItem(at: folder) }
        let look = Look.shared, was = (look.style, look.themeID, look.glass)
        defer { (look.style, look.themeID, look.glass) = was }
        let still = Self.dusk()
        // Glass off: a page on Look's Glass draws nothing offscreen under its text.
        for theme in ["dracula", "porcelain"] {
            (look.style, look.themeID, look.glass) = (.instrument, theme, false)
            for (name, several, picked, wide) in [("one", false, nil, false), ("one-wide", false, nil, true), ("several", true, nil, false),
                                                  ("stats", false, DockSlot.widget(.system), false), ("clock", false, .widget(.clock), false),
                                                  ("markets", true, .widget(.markets), false)] as [(String, Bool, DockSlot?, Bool)] {
                let engine = try Self.engine(several: several), focus = DockPageFocus()
                focus.editing = picked
                // Small widgets in the place of two icons, which the page's dock draws as the real one does.
                if name == "clock" || name == "one-wide" {
                    engine.dock.settings.appWidgets = ["com.apple.iCal": DockAppWidget(kind: .calendar, size: .rectangle), "com.apple.Music": DockAppWidget(kind: .music, size: .box)]
                }
                let page = DockPage(model: AppWindowModel(), folder: folder, focus: focus, prefs: prefs, backing: { AnyView($0.modifier(PageGlass())) })
                    .environment(engine).environment(\.pageShown, true).environment(\.lookPreviewStill, still)
                let window = hosted(page.background(Theme.background).styled(.window, look: look).pilotTheme(look: look).frame(width: (wide ? 3348 : 1650) - 232, height: 1230))
                defer { window.close() }
                Self.settle(window, 2)
                for panel in Self.all(DrawnPanel.self, in: window.contentView!) { for spot in panel.sheet.spots { #expect(spot.rect.width > 4 && spot.rect.height > 4, "\(spot.label) has no place to press") } }
                try #require(drawn(window, scale: 2)?.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("dock-page-\(theme)-\(name).png"))
                guard name == "several" else { continue }
                // A free workspace, and one another dock has, by the click that lands on its number.
                let under = try #require(Self.all(DrawnPanel.self, in: window.contentView!).first { $0.name == "Under the dock" })
                for number in ["5", "4"] {
                    let place = try #require(under.sheet.spots.first { $0.label.contains(number) }, "no workspace \(number) in \(under.sheet.spots.map(\.label))").rect
                    under.press(try #require(under.spot(at: CGPoint(x: place.midX, y: place.midY))))
                    Self.settle(window, 0.4)
                    let settings = engine.dock.settings, on = settings.workspaces(of: settings.shown?.id)
                    #expect(on.contains(number))
                }
            }
        }
    }

    /// The Dock page without a hand: a drag in the dock, one up from the tray, one out, then arrows and Delete, and what
    /// VoiceOver is told of each piece. Real mouse events into a window that is never shown.
    @Test("The Dock page's drags, keys and names", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func pageTries() async throws {
        let (folder, prefs) = try await Self.extensions()
        defer { try? FileManager.default.removeItem(at: folder) }
        Look.shared.style = .instrument
        let engine = try Self.engine(several: false), focus = DockPageFocus()
        let window = hosted(DockPage(model: AppWindowModel(), folder: folder, focus: focus, prefs: prefs).environment(engine).environment(\.pageShown, true)
            .environment(\.lookPreviewStill, Self.dusk()).styled(.window).pilotTheme().frame(width: 1418, height: 1230))
        defer { window.close() }
        await Self.settled(window, 1.5)
        let was = engine.dock.settings
        let page = try #require(Self.find(DockPageView.self, in: window.contentView))
        func panel(_ name: String) throws -> DrawnPanel { try #require(Self.all(DrawnPanel.self, in: page).first { $0.name == name }) }
        func middle(_ name: String, in panel: DrawnPanel) throws -> CGPoint {
            let spot = try #require(panel.sheet.spots.first { $0.label == name }, "no spot \(name) in \(panel.sheet.spots.map(\.label))")
            return panel.convert(CGPoint(x: spot.rect.midX, y: spot.rect.midY), to: nil)
        }
        func event(_ type: NSEvent.EventType, _ at: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func drag(_ from: CGPoint, to: CGPoint, shot: String? = nil) async throws {
            let content = try #require(window.contentView), hit = try #require(content.hitTest(content.superview?.convert(from, from: nil) ?? from))
            hit.mouseDown(with: event(.leftMouseDown, from))
            for step in 1...8 {
                let share = CGFloat(step) / 8
                hit.mouseDragged(with: event(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * share, y: from.y + (to.y - from.y) * share)))
                PanelTestSupport.pump(0.03)
            }
            if let shot, let dir = Self.env["PILOT_RENDER_DIR"] {
                await Self.settled(window, 0.6)
                try drawn(window, scale: 2)?.representation(using: .png, properties: [:])?.write(to: URL(filePath: dir).appending(path: "dock/dock-page-\(shot).png"))
            }
            hit.mouseUp(with: event(.leftMouseUp, to))
            await Self.settled(window, 0.6)
        }
        func key(_ code: UInt16) async {
            page.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!)
            await Self.settled(window, 0.5)
        }
        func apps() -> [String] { engine.dock.pinList(nil).map(\.name) }
        func divider() -> Int? { engine.dock.pinList(nil).firstIndex { $0.divider } }
        let dock = try panel("Your dock"), tray = try panel("Tray"), before = apps()
        #expect(before.count > 3)

        // In the dock: the second app past the third.
        let second = before[1], third = before[2]
        try await drag(middle(second, in: dock), to: CGPoint(x: middle(third, in: dock).x + 24, y: middle(third, in: dock).y))
        #expect(apps()[1] == third && apps()[2] == second)
        // Up from the tray: a widget.
        #expect(!engine.dock.settings.widgets.contains(.widget(.battery)))
        try await drag(middle("Add Battery", in: tray), to: middle(third, in: dock), shot: "dragging-in")
        #expect(engine.dock.settings.widgets.contains(.widget(.battery)))
        #expect(!tray.sheet.spots.contains { $0.label == "Add Battery" })
        // Out of the dock: it waits in the tray, and a press puts it back.
        let out = try middle(third, in: dock)
        try await drag(out, to: CGPoint(x: out.x, y: out.y + 120), shot: "dragging-out")
        #expect(!apps().contains(third))
        let back = try #require(tray.sheet.spots.firstIndex { $0.label == "Add \(third)" })
        tray.press(back)
        await Self.settled(window, 0.6)
        #expect(apps().contains(third))
        // A divider, by a press; then the keys on it.
        tray.press(try #require(tray.sheet.spots.firstIndex { $0.label == "Add Divider" }))
        await Self.settled(window, 0.6)
        let line = try #require(divider())
        await key(123)
        #expect(divider() == line - 1)
        await key(124)
        #expect(divider() == line)
        await key(51)
        #expect(divider() == nil)
        // The app put back, a second time out and in: once in the tray, never twice.
        for _ in 1...2 {
            page.state.takeOut(.app(try #require(page.state.editing.apps.first { $0.name == third }).key))
            await Self.settled(window, 0.4)
            #expect(tray.sheet.spots.filter { $0.label == "Add \(third)" }.count == 1)
            tray.press(try #require(tray.sheet.spots.firstIndex { $0.label == "Add \(third)" }))
            await Self.settled(window, 0.4)
        }
        // The widget in the place of an app's icon, chosen on the picked app.
        page.state.picked = .app(try #require(page.state.editing.apps.first { $0.name == "Calendar" }).key)
        await Self.settled(window, 0.4)
        let under = try panel("Under the dock"), narrow = try #require(dock.sheet.spots.first { $0.label == "Calendar" }).rect.width
        under.press(try #require(under.sheet.spots.firstIndex { $0.label == "Rectangle" }))
        await Self.settled(window, 0.6)
        #expect(engine.dock.settings.appWidgets == ["com.apple.iCal": DockAppWidget(kind: .calendar, size: .rectangle)])
        let broad = try #require(dock.sheet.spots.first { $0.label == "Calendar" }).rect.width
        #expect(broad > narrow * 2)
        under.press(try #require(under.sheet.spots.firstIndex { $0.label == "None" }))
        await Self.settled(window, 0.4)
        #expect(engine.dock.settings.appWidgets.isEmpty)
        // What was not touched stays as it was: the look, the widgets' own choices, the other docks.
        let now = engine.dock.settings
        #expect(now.options == was.options)
        #expect(now.sets == was.sets && now.byWorkspace == was.byWorkspace && now.active == was.active)
        #expect([now.style.rawValue, now.size.rawValue, now.placement.rawValue, now.tint.rawValue] == [was.style.rawValue, was.size.rawValue, was.placement.rawValue, was.tint.rawValue])
        #expect(now.magnify == was.magnify && now.visualizer == was.visualizer)

        // Every piece has a name, and none is a divider's stored one.
        for panel in Self.all(DrawnPanel.self, in: page) {
            let said = (panel.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
            let names = said.map { ($0.accessibilityLabel() ?? "") + ((($0.accessibilityValue() as? String)) ?? "") }
            #expect(!names.contains(""), "a nameless element in \(panel.name ?? "?")")
            #expect(!names.contains { $0.contains("divider:") })
            print("VoiceOver, \(panel.name ?? "?"): \(names.count) elements")
        }
    }

    /// The same, giving way in between: a panel writes itself again in a main-actor task, which waits while a test holds the actor.
    private static func settled(_ window: NSWindow, _ seconds: Double) async {
        for _ in 0..<max(1, Int(seconds / 0.1)) {
            try? await Task.sleep(for: .milliseconds(20))
            settle(window, 0.1)
        }
    }

    /// `seconds` of the run loop with the window laid out as it goes: one never shown lays nothing out by itself.
    private static func settle(_ window: NSWindow, _ seconds: Double) {
        for _ in 0..<max(1, Int(seconds / 0.1)) {
            PanelTestSupport.pump(0.1)
            window.contentView?.layoutSubtreeIfNeeded()
        }
    }

    /// Two extensions with a bar item, in a throwaway folder, and their preferences read.
    private static func extensions() async throws -> (URL, ExtensionsSettings) {
        DisplayFaces.directory = LookThemeTests.fonts
        DisplayFaces.register()
        let folder = FileManager.default.temporaryDirectory.appending(path: "dock-page-\(UUID().uuidString)")
        let catalogue = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "catalogue/extensions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for id in ["markets", "network", "git"] where FileManager.default.fileExists(atPath: catalogue.appending(path: id).path) {
            try FileManager.default.copyItem(at: catalogue.appending(path: id), to: folder.appending(path: id))
        }
        let prefs = ExtensionsSettings(folder: folder)
        await prefs.load()
        return (folder, prefs)
    }

    /// An engine with made-up docks: Apple's own apps, one of them taken out, and, for `several`, Work on 2 and Music on 4.
    private static func engine(several: Bool) throws -> Engine {
        let engine = Engine()
        // A made-up macOS Dock, never this Mac's own, nor what the engine before kept.
        let pins = [("Safari", "com.apple.Safari"), ("Mail", "com.apple.mail"), ("Calendar", "com.apple.iCal"), ("Notes", "com.apple.Notes"), ("Music", "com.apple.Music"),
                    ("Photos", "com.apple.Photos"), ("Calculator", "com.apple.calculator"), ("Maps", "com.apple.Maps"), ("TextEdit", "com.apple.TextEdit")]
            .compactMap { name, bundle in AppsModule.url(forBundle: bundle).map { DockPin(bundleID: bundle, url: $0, name: name) } }
        engine.dock.readPins = { [DockPins.finder] + pins }
        engine.dock.settings = DockSettings()
        for key in ["com.apple.Maps", "com.apple.TextEdit"] { engine.dock.settings.unpin(key, dock: engine.dock.currentPins) }
        engine.dock.settings.widgets = [.widget(.clock), .widget(.system), .widget(.nextEvent)]
        guard several else { return engine }
        for (name, workspaces) in [("Work", ["2", "3"]), ("Music", ["4"])] {
            let set = try engine.dock.settings.makeSet(name, from: engine.dock.pinList(nil))
            try engine.dock.settings.tie(set.id, to: workspaces)
        }
        try engine.dock.settings.show(DockSet.all)
        engine.dock.settings.on(try engine.dock.settings.dock(named: "Work")?.id) { $0.widgets = [.widget(.clock), .widget(.markets)] }
        engine.dock.land(on: "2")
        return engine
    }

    /// A made-up wallpaper.
    private static func dusk() -> NSImage {
        NSImage(size: NSSize(width: 1600, height: 1000), flipped: false) { rect in
            NSGradient(colors: [NSColor(red: 0.86, green: 0.50, blue: 0.32, alpha: 1), NSColor(red: 0.20, green: 0.16, blue: 0.34, alpha: 1)])?.draw(in: rect, angle: 90)
            return true
        }
    }
    private static func all<V: NSView>(_ kind: V.Type, in view: NSView) -> [V] { view.subviews.flatMap { ($0 as? V).map { [$0] } ?? all(kind, in: $0) } }
    private static func find<V: NSView>(_ kind: V.Type, in view: NSView?) -> V? { view.flatMap { ($0 as? V) ?? all(kind, in: $0).first } }

    /// Glass's stand-in on the page, where the desk is not at hand: a light wash in the pill.
    private struct PageGlass: ViewModifier {
        func body(content: Content) -> some View {
            content.background(.white.opacity(0.22), in: .rect(cornerRadius: DockPill.radius, style: .continuous))
        }
    }

    /// The foot of a screen with its wallpaper (or a dusk gradient) filled as macOS fills it, the dock centred above it.
    struct Desk {
        let wall: NSImage?
        let screen: CGSize
        let size: CGSize

        var backdrop: some View {
            Group {
                if let wall {
                    Image(nsImage: wall).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                } else {
                    LinearGradient(colors: [Color(red: 0.20, green: 0.16, blue: 0.30), Color(red: 0.78, green: 0.46, blue: 0.30)], startPoint: .top, endPoint: .bottom)
                }
            }
            .frame(width: screen.width, height: screen.height)
            .frame(width: size.width, height: size.height, alignment: .bottom).clipped()
        }

        @MainActor func scene(_ dock: some View, look: Look) -> some View {
            ZStack(alignment: .bottom) {
                backdrop
                dock.styled(.topBar, look: look).pilotTheme(look: look).padding(.bottom, DockSize.margin)
            }
            .frame(width: size.width, height: size.height)
            .coordinateSpace(.named("desk"))
        }
    }

    /// Glass's stand-in: the desk under the pill, blurred, in the bar's glass tint.
    struct GlassStandIn: ViewModifier {
        let desk: Desk
        let tint: Color

        func body(content: Content) -> some View {
            content.background {
                GeometryReader { g in
                    let f = g.frame(in: .named("desk"))
                    desk.backdrop.blur(radius: 22, opaque: true).offset(x: -f.minX, y: -f.minY)
                        .frame(width: f.width, height: f.height, alignment: .topLeading)
                        .overlay(tint)
                        .clipShape(RoundedRectangle(cornerRadius: DockPill.radius, style: .continuous))
                }
            }
        }
    }
}
}
#endif
