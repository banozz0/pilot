import AppKit
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

/// The widgets in the place of dock icons (spec dock-widgets, review fixes): their readers are held only for the docks the
/// standing screens show, and a `pilot dock` read stops a Calendar follow it started, never one the dock holds.
@MainActor
struct DockAppWidgetTests {
    static let calendarPin = DockPin(bundleID: "com.apple.iCal", url: URL(filePath: "/System/Applications/Calendar.app"), name: "Calendar")
    static let calendarApp = DockApp(bundleID: "com.apple.iCal", url: URL(filePath: "/System/Applications/Calendar.app"), name: "Calendar",
                                     pinned: true, pid: nil, windows: 0, front: false)

    /// All pins Calendar with a box; the set Work does not.
    static func settings() throws -> (DockSettings, workID: String) {
        var settings = DockSettings()
        settings.appWidgets["com.apple.iCal"] = DockAppWidget(kind: .calendar, size: .box)
        let work = try settings.makeSet("Work", from: [])
        settings.pick(nil)
        return (settings, work.id)
    }

    /// The dock's row of `apps`, the first one with a widget of `size`, the pointer at `hover`.
    static func row(_ size: DockAppWidgetSize, _ apps: [DockApp], drag: DockDrag? = nil, hover: CGFloat? = nil) -> DockIconRow {
        DockIconRow(apps: apps, icon: 40, gap: 8, magnifies: hover != nil, hover: DockHover(x: hover), magnify: .medium, windows: { _ in [] }, tiler: nil, dock: nil,
                    tint: .off, tintPoints: 0, drag: drag, widgets: apps.indices.map { $0 == 0 && size != .none ? DockAppWidget(kind: .calendar, size: size) : nil })
    }
    static func plain(_ count: Int) -> [DockApp] {
        (0..<count).map { DockApp(bundleID: "test.app\($0)", url: nil, name: "App \($0)", pinned: true, pid: nil, windows: 0, front: false) }
    }

    /// Sven, 2027-01-01: "dock widgets should replace the app icon i think not sit beside it".
    @Test func aWidgetStandsInItsAppsPlaceAndAllOfItOpensTheApp() throws {
        for (size, places) in [(DockAppWidgetSize.box, 1), (.rectangle, 3)] {
            for said in [[:], ["com.apple.iCal": DockAppSaid(face: DockAppFace(label: "Fri", value: "1"))]] {
                let drag = DockDrag()
                var opened: [String] = [], row = Self.row(size, [Self.calendarApp] + Self.plain(1), drag: drag)
                row.opens = { opened.append($0.name) }
                let window = hosted(row.coordinateSpace(.named(DockPill.space)).frame(width: 300, height: 80, alignment: .topLeading)
                    .environment(\.dockAppSaid, said).environment(\.takesKeyboard, false))
                defer { window.close() }
                // SwiftUI takes clicks only in a window on the window list: this one is, far off every screen, and never key.
                window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
                window.orderFrontRegardless()
                PanelTestSupport.pump(0.2)
                #expect(drag.icons["com.apple.iCal"]?.width == CGFloat(places * 40 + (places - 1) * 8), "\(size), \(said.isEmpty ? "nothing" : "something") to show")
                let content = try #require(window.contentView)
                for place in 0...places {
                    let at = content.convert(CGPoint(x: place * 48 + 20, y: content.isFlipped ? 20 : Int(content.bounds.height) - 20), to: nil)
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
                        PanelTestSupport.pump(0.05)
                    }
                }
                #expect(opened == Array(repeating: "Calendar", count: places) + ["App 0"])
            }
        }
    }

    /// Held by its middle, a rectangle jumped a place as it was picked up by an end.
    @Test func aWideWidgetIsHeldWhereItWasGrabbed() throws {
        let dock = DockController(defaults: try #require(UserDefaults(suiteName: testSuite())), readPins: { [] }, writeRoom: { _ in }, panels: DockNoWindow())
        let place = dock.place(BarWallpapers.main), drag = DockDrag()
        drag.dock = place
        (drag.apps, drag.places, drag.slot) = ([Self.calendarApp] + Self.plain(1), [3, 1], 48)
        drag.icons = ["com.apple.iCal": CGRect(x: 0, y: 0, width: 136, height: 40), "test.app0": CGRect(x: 144, y: 0, width: 40, height: 40)]
        #expect(drag.pressed(at: CGPoint(x: 130, y: 20)))
        drag.moved(to: CGPoint(x: 134, y: 20))
        #expect(drag.appLanding == 0)
        // Magnified as it was pressed, at rest once it is held: its end stays under the pointer.
        drag.icons["com.apple.iCal"] = CGRect(x: 0, y: 0, width: 68, height: 20)
        drag.moved(to: CGPoint(x: 65, y: 10))
        #expect(abs(drag.dx) < 0.001)
    }

    /// The settings window's process has a dock of its own to edit: with the visualizer on, Size there drew bars over the
    /// app's, and the switch there asked macOS beside the app.
    @Test func onlyTheAppsOwnDockRunsTheVisualizer() async throws {
        for app in [true, false] {
            let defaults = try #require(UserDefaults(suiteName: testSuite())), source = AskedAudioSource()
            var on = DockSwitch.off
            on.isOn = true
            defaults.set(try JSONEncoder().encode(on), forKey: DockController.switchKey)
            let dock = DockController(defaults: defaults, readPins: { [] }, writeRoom: { _ in }, panels: DockNoWindow(),
                                      visualizer: DockVisualizer(watch: SilentAudioWatch(), source: source, panels: DockNoBars()))
            dock.playsHere = app
            await dock.setVisualizer(true)
            dock.settings.size = .large
            #expect(dock.settings.visualizer && dock.visualizer.on == app)
            #expect(source.asks == (app ? 1 : 0))
        }
    }

    final class AskedAudioSource: DockAudioSource {
        let name = "test"
        var asks = 0
        func start(into ring: DockSampleRing) throws { throw DockAudioError.notHere }
        func stop() {}
        func ask() async { asks += 1 }
    }

    /// A search's widget was looked for in the dock on screen, and the page stayed on the other dock it had open.
    @Test func aSearchedWidgetOpensTheDockItIsIn() {
        let focus = DockPageFocus()
        var settings = DockSettings()
        settings.widgets = [.widget(.battery)]
        focus.dock = "work"
        focus.find("battery", in: settings)
        #expect(focus.editing == .widget(.battery) && focus.dock == nil)
    }

    /// Apps and widgets, opened from the launcher with a widget picked on the page, landed on that widget's settings.
    @Test func appsAndWidgetsOpensWithNothingPicked() {
        let focus = DockPageFocus()
        focus.editing = .widget(.battery)
        focus.opens(at: AppPlace(.dock))
        #expect(focus.editing == .widget(.battery))
        focus.opens(at: AppPlace(.dockTray))
        #expect(focus.editing == nil)
    }

    @Test func calendarAllowedElsewhereIsRead() async {
        let asked = ClockPopoverTests.FakeStore(), calendar = DockCalendar(store: { asked })
        calendar.follow(now: Date())
        #expect(calendar.access == .undetermined)
        asked.access = .granted
        await calendar.awaitAccess(every: .milliseconds(1))
        #expect(calendar.access == .granted)
    }

    /// The box over the pill has room for a row of icons grown at the pointer, no more (DockSize.reach).
    @Test func aWidgetGrowsTheRowAsTheIconsInItsPlacesWould() {
        // fittingSize rounds up to a whole point, so sums that differ in the last digit (378 and 378.00000000000006) are 1 apart.
        let width = { (row: DockIconRow) in NSHostingView(rootView: row.environment(\.dockAppSaid, [:])).fittingSize.width }
        for x in stride(from: CGFloat(0), to: 330, by: 30) {
            for (size, places) in [(DockAppWidgetSize.box, 1), (.rectangle, 3)] {
                #expect(abs(width(Self.row(size, [Self.calendarApp] + Self.plain(4), hover: x)) - width(Self.row(.none, Self.plain(4 + places), hover: x))) <= 1)
            }
        }
    }

    @Test func aWidgetIsReadOnlyWhileAStandingScreenShowsItsApp() throws {
        let (settings, work) = try Self.settings()
        let pins = [DockPins.finder, Self.calendarPin]
        // A second screen shows All: Calendar's widget is read.
        #expect(DockController.widgetKinds(settings, shown: [work, nil], pins: pins, running: []) == [.calendar])
        // That screen unplugged: only Work stands, and nothing reads.
        #expect(DockController.widgetKinds(settings, shown: [work], pins: pins, running: []).isEmpty)
        // Calendar running shows on every dock.
        let running = DockRunning(bundleID: "com.apple.iCal", url: Self.calendarPin.url, name: "Calendar", pid: 7)
        #expect(DockController.widgetKinds(settings, shown: [work], pins: pins, running: [running]) == [.calendar])
    }

    /// Review of the Dock page (2027-01-01): an edit in the settings window put back the dock as it was when the window opened.
    @Test func aChangeInTheRealDockReachesTheSettingsWindow() throws {
        func dock() throws -> DockController {
            DockController(defaults: try #require(UserDefaults(suiteName: testSuite())), readPins: { [] }, writeRoom: { _ in }, panels: DockNoWindow())
        }
        let real = try dock(), window = try dock()
        var sent = 0
        real.told = { data, itsOwn in
            guard !itsOwn else { return }
            sent += 1
            if let held = try? JSONDecoder().decode(DockSettings.self, from: data) { window.adopt(held) }
        }
        window.told = { _, _ in }
        real.settings.kept = [Self.calendarPin]
        window.settings.magnify = .off
        real.take(window.stored)
        #expect(real.stored.kept == [Self.calendarPin] && real.stored.magnify == .off)
        #expect(sent == 1, "what the window sent is not sent back to it")
    }

    /// Review of the Dock page (2027-01-01): a widget put back where it was gave a named dock a widget list of its own.
    @Test func aWidgetPutBackWhereItWasChangesNothing() throws {
        var settings = DockSettings()
        settings.widgets = [.widget(.battery), .widget(.clock)]
        let work = try settings.makeSet("Work", from: nil)
        var editing = DockEditing(settings: settings, id: work.id, pins: [])
        #expect(editing.land(.item(.widget(.widget(.battery))), .widget(.right, 0)) == .widget(.widget(.battery)))
        #expect(editing.settings == settings)
        editing.land(.item(.widget(.widget(.battery))), .widget(.right, 1))
        #expect(editing.shown.widgets == [.widget(.clock), .widget(.battery)])
    }

    @Test func aNewDockTakesTheWidgetsOfTheDockItIsMadeFrom() throws {
        var settings = DockSettings()
        let work = try settings.makeSet("Work", from: [])
        settings.widgets = [.widget(.battery)]
        settings.pick(nil)
        settings.widgets = [.widget(.clock)]
        let copy = try settings.makeSet("Copy", from: [], of: .init(id: work.id))
        #expect(settings.showing(copy.id).widgets == [.widget(.battery)])
        settings.pick(work.id)
        let all = try settings.makeSet("All again", from: [], of: .init(id: nil))
        #expect(settings.showing(all.id).widgets == [.widget(.clock)])
    }

    @Test func anUnpluggedScreensPlaceCountsNoMore() {
        let places = ["main": "Work", "display-2": "All"]
        #expect(DockController.standing(places, screens: ["main", "display-2"]) == ["Work", "All"])
        #expect(DockController.standing(places, screens: ["main"]) == ["Work"])
    }

    @Test func aReadStopsOnlyTheFollowItStarted() throws {
        let (settings, _) = try Self.settings()
        let file = FileManager.default.temporaryDirectory.appending(path: "dock-app-widget-\(UUID().uuidString).json")
        try Data("[]".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let calendar = DockCalendar(store: { CalendarFixture(file: file) }, readable: { true })

        _ = ControlVerbs.widgetWords(Self.calendarApp, settings, calendar: calendar)
        #expect(!calendar.isFollowing)

        calendar.follow(now: Date())
        _ = ControlVerbs.widgetWords(Self.calendarApp, settings, calendar: calendar)
        #expect(calendar.isFollowing)
    }
}
