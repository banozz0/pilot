import Foundation
import PilotCore
import Testing
@testable import Pilot

/// The widgets beside dock icons (spec dock-widgets, review fixes): their readers are held only for the docks the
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
