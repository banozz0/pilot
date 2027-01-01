import AppKit
import PilotTiler

/// Opening what was picked, for every place Pilot does it over the desktop (the menu, the docks, binds, widgets, the top
/// bar, a tip's button): an app already in front sends no event as macOS opens it again, so its windows that Show desktop
/// put away come back here first (ShownDesktop.swift). A page of the app window needs none, Pilot being in front there. An
/// open meant to stay in the background uses NSWorkspace's own.
@MainActor
extension NSWorkspace {
    /// A page or a file in the app macOS picks for it.
    @discardableResult
    func openShowing(_ url: URL) -> Bool {
        endShownDesktop(opening: urlForApplication(toOpen: url))
        return open(url)
    }

    func openShowing(_ urls: [URL], with app: URL, done: @escaping @Sendable (NSRunningApplication?, (any Error)?) -> Void = { _, _ in }) {
        endShownDesktop(opening: app)
        open(urls, withApplicationAt: app, configuration: .init(), completionHandler: done)
    }

    func openShowing(app: URL, _ configuration: OpenConfiguration = .init(),
                     done: @escaping @Sendable (NSRunningApplication?, (any Error)?) -> Void = { _, _ in }) {
        endShownDesktop(opening: app)
        openApplication(at: app, configuration: configuration, completionHandler: done)
    }

    /// Files shown in Finder, which may use a window it has.
    func revealShowing(_ urls: [URL]) {
        endShownDesktop(opening: urlForApplication(withBundleIdentifier: "com.apple.finder"))
        activateFileViewerSelecting(urls)
    }
}

extension NSRunningApplication {
    @MainActor @discardableResult
    func activateShowing() -> Bool {
        endShownDesktop(opening: bundleURL)
        return activate()
    }
}
