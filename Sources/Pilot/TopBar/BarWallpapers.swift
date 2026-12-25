import AppKit
import PilotCore
import SwiftUI

/// The wallpaper under each screen's bar (WallpaperStrip.Grid), which a Glass or Clear bar inks and tones itself for
/// (BarTone; Sven, Q254). Read off the main thread from the picture's file, again only when a screen's picture,
/// size or strip changed: on the bars being shown, a screen change, a Space change (each Space can have its own
/// picture) and Pilot's own wallpaper step. macOS posts nothing when System Settings changes the picture, so that one
/// shows at the next of these.
@MainActor @Observable
final class BarWallpapers {
    static let shared = BarWallpapers()

    /// Each screen's strip, by its name; none while its picture cannot be read.
    private(set) var strips: [String: WallpaperStrip.Grid] = [:]
    /// The strip along the foot of each screen the dock stands on, as high as the dock's room, which its glass tones
    /// (DockBacking): the main one's under `main`, another's under its display UUID; none while no Glass or Clear dock
    /// follows it or its picture cannot be read.
    private(set) var docks: [String: WallpaperStrip.Grid] = [:]
    static let main = "main"
    @ObservationIgnored private var dockRead: [String: Source] = [:]
    @ObservationIgnored private var dockHeight: [String: Double] = [:]
    /// What each screen's strip was read from, so an event that changed nothing reads nothing.
    @ObservationIgnored private var read: [String: Source] = [:]
    @ObservationIgnored private var screens: [TopBarGeometry.Screen] = []
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    struct Source: Equatable, Sendable {
        let url: URL
        let size: CGSize
        let strip: Double
        var y = 0.0
        let placement: WallpaperStrip.Placement
    }

    /// Reads the strips under `screens`' bars and follows them from then on.
    func follow(_ screens: [TopBarGeometry.Screen]) {
        self.screens = screens
        observe()
        refresh()
    }

    /// Reads the strip `height` points high along the foot of the dock's screen `key` and follows it; nil stops.
    func followDock(_ height: Double?, on key: String) {
        dockHeight[key] = height
        observe()
        refreshDock(key)
    }

    private func observe() {
        if observers.isEmpty {
            let workspace = NSWorkspace.shared.notificationCenter, app = NotificationCenter.default
            observers = [(workspace, NSWorkspace.activeSpaceDidChangeNotification), (app, NSApplication.didChangeScreenParametersNotification),
                         (app, WallpaperSwitch.changed)].map { center, name in
                (center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                })
            }
        }
    }

    /// Reads each screen whose picture, size or strip changed; forgets screens gone.
    func refresh() {
        let names = Set(screens.map(\.name))
        for gone in read.keys where !names.contains(gone) { read[gone] = nil; strips[gone] = nil }
        for screen in screens {
            guard let ns = NSScreen.screens.first(where: { $0.localizedName == screen.name }),
                  let url = WallpaperSwitch.current(on: ns) else { continue }
            let source = Source(url: url, size: ns.frame.size, strip: screen.strip, placement: Self.placement(ns))
            guard read[screen.name] != source else { continue }
            read[screen.name] = source
            let name = screen.name
            load(source, current: { [unowned self] in read[name] == source }) { [unowned self] grid in
                if strips[name] != grid { strips[name] = grid }
            }
        }
        dockHeight.keys.forEach(refreshDock)
    }

    /// A dock's strip, read again when its screen's picture or size or the dock's room changed (DockWindow's screen).
    private func refreshDock(_ key: String) {
        guard let height = dockHeight[key], let ns = NSScreen.dock(key),
              let url = WallpaperSwitch.current(on: ns) else {
            (dockRead[key], docks[key]) = (nil, nil)
            return
        }
        let source = Source(url: url, size: ns.frame.size, strip: height, y: ns.frame.height - height, placement: Self.placement(ns))
        guard dockRead[key] != source else { return }
        dockRead[key] = source
        load(source, current: { [unowned self] in dockRead[key] == source }) { [unowned self] grid in
            if docks[key] != grid { docks[key] = grid }
        }
    }

    /// The pictures being read now: the bars and docks standing on one share its read. Each read holds the whole picture,
    /// about 40 MB at 4K: two bars and two docks took 163 MB for a moment, and take 42 sharing one (memory-log).
    @ObservationIgnored private var reading: [URL: Task<WallpaperStrip.Picture?, Never>] = [:]

    /// Reads `source`'s strip off the main thread and hands it to `apply`, unless a newer read has started (`current`).
    private func load(_ source: Source, current: @escaping () -> Bool, apply: @escaping (WallpaperStrip.Grid?) -> Void) {
        let url = source.url
        let picture = reading[url] ?? Task.detached { WallpaperStrip.picture(url) }
        reading[url] = picture
        Task {
            let grid = await Task.detached {
                await picture.value.map { WallpaperStrip.grid($0, screen: source.size, strip: source.strip, y: source.y, placement: source.placement) }
            }.value
            // Read: a later strip reads the file as it is then.
            if reading[url] == picture { reading[url] = nil }
            if current() { apply(grid) }
        }
    }

    /// How macOS places the picture on `screen` (Fill Screen when it says nothing).
    static func placement(_ screen: NSScreen) -> WallpaperStrip.Placement {
        let options = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
        let fill = (options[.fillColor] as? NSColor).map { Contrast.rgb(Color(nsColor: $0).rgb) } ?? [0, 0, 0]
        return WallpaperStrip.Placement(scaling: (options[.imageScaling] as? NSNumber)?.intValue ?? 3,
                                        clips: (options[.allowClipping] as? NSNumber)?.boolValue ?? true, fill: fill)
    }
}
