// Pilot (card agent-bo-95422999, route 2): Pilot's own windows. AeroSpace never managed its own process ("AX requests
// crash if you send them to yourself"), so in-process the engine skipped Pilot's windows; and AX from Pilot to itself
// could block the main thread, which runs the key tap. The engine moves these windows through AppKit on the main thread
// instead: MacApp's interface, with no AX thread and no AX call.
import AppKit

/// One of Pilot's windows as the engine sees it: an NSWindow in the app, a fake in tests.
@MainActor
protocol OwnWindow: AnyObject {
    var windowNumber: Int { get }
    var frame: NSRect { get }
    var title: String { get }
    var isVisible: Bool { get }
    var isMiniaturized: Bool { get }
    var isKeyWindow: Bool { get }
    var isFullScreen: Bool { get }
    var engineWindowType: AxUiElementWindowType { get }
    func setFrame(_ frame: NSRect, display: Bool)
    func makeKeyAndOrderFront(_ sender: Any?)
    func performClose(_ sender: Any?)
    func miniaturize(_ sender: Any?)
    func deminiaturize(_ sender: Any?)
    func toggleFullScreen(_ sender: Any?)
}

extension NSWindow: OwnWindow {
    var isFullScreen: Bool { styleMask.contains(.fullScreen) }

    /// A titled, resizable window tiles; fixed-size windows float as dialogs. Panels, sheets and
    /// child or raised windows are never laid out, but a panel that asks to be (TilerOwnWindows.tileIdentifier).
    var engineWindowType: AxUiElementWindowType {
        let tile = identifier == TilerOwnWindows.tileIdentifier
        guard tile || (styleMask.contains(.titled) && !(self is NSPanel)), !isSheet, parent == nil, level == .normal else { return .popup }
        if tile { return .window }
        return styleMask.contains(.resizable) ? .window : .dialog
    }
}

extension OwnWindow {
    fileprivate var engineId: UInt32? { windowNumber > 0 ? UInt32(exactly: windowNumber) : nil }

    /// The frame in the engine's coordinates: top-left origin on the main screen, y down.
    fileprivate var engineRect: Rect { frame.monitorFrameNormalized() }

    /// The engine's own write: the move and resize it posts are not news to the engine (OwnApp.isWritingFrame).
    fileprivate func setEngineFrame(_ topLeft: CGPoint?, _ size: CGSize?) {
        let old = engineRect
        let topLeft = topLeft ?? old.topLeftCorner
        let size = size ?? old.size
        OwnApp.isWritingFrame = true
        defer { OwnApp.isWritingFrame = false }
        setFrame(Rect(topLeftX: topLeft.x, topLeftY: topLeft.y, width: size.width, height: size.height).appKitFrame, display: true)
    }
}

final class OwnApp: MacApp {
    /// Pilot's windows; tests swap in fakes.
    @MainActor static var windows: () -> [any OwnWindow] = { NSApp?.windows ?? [] }
    @MainActor private static var observers: [any NSObjectProtocol] = []
    @MainActor fileprivate static var isWritingFrame = false

    private init(_ nsApp: NSRunningApplication) {
        super.init(nsApp, AXUIElementCreateApplication(nsApp.processIdentifier), [], nil)
    }

    @MainActor
    static func register(_ nsApp: NSRunningApplication) -> MacApp {
        // MacApp's AX values are thread-guarded, made and destroyed under one token; with no AX thread none is ever read.
        let app = $axTaskLocalAppThreadToken.withValue(AxAppThreadToken(pid: nsApp.processIdentifier, idForDebug: nsApp.idForDebug)) {
            let app = OwnApp(nsApp)
            app.destroyAxValues()
            return app
        }
        allAppsMap[nsApp.processIdentifier] = app
        observeWindows()
        return app
    }

    @MainActor fileprivate static func window(_ id: UInt32) -> (any OwnWindow)? { windows().first { $0.engineId == id } }

    /// What the AX notifications are for another app's windows: each event as the engine handles that notification.
    /// Panels (the menu, alerts) are never laid out, so their events are not news either.
    @MainActor private static func observeWindows() {
        guard observers.isEmpty else { return }
        let events: [(Notification.Name, @MainActor (UInt32) -> Void)] = [
            (NSWindow.didBecomeKeyNotification, { _ in refreshOnWindowEvent(kAXFocusedWindowChangedNotification) }),
            (NSWindow.willCloseNotification, { _ in refreshOnWindowEvent(kAXUIElementDestroyedNotification, left: myPid) }),
            (NSWindow.didMiniaturizeNotification, { _ in refreshOnWindowEvent(kAXWindowMiniaturizedNotification, left: myPid) }),
            (NSWindow.didDeminiaturizeNotification, { _ in refreshOnWindowEvent(kAXWindowDeminiaturizedNotification) }),
            (NSWindow.didMoveNotification, { if !isWritingFrame { windowMoved($0, kAXMovedNotification) } }),
            (NSWindow.didResizeNotification, { if !isWritingFrame { windowResized($0, kAXResizedNotification) } }),
        ]
        observers = events.map { name, handle in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated {
                    guard let window, window.engineWindowType != .popup, let id = window.engineId else { return }
                    handle(id)
                }
            }
        }
    }

    override func refreshAndGetAliveWindowIds(frontmostAppBundleId: String?) async throws -> [UInt32] {
        await MainActor.run { OwnApp.windows().filter { $0.isVisible || $0.isMiniaturized }.compactMap(\.engineId) }
    }

    @MainActor override func getFocusedWindow(_ cm: CancellationMode) async throws -> Window? {
        guard let id = OwnApp.windows().first(where: \.isKeyWindow)?.engineId else { return nil }
        return try await MacWindow.getOrRegister(windowId: id, macApp: self)
    }

    /// AppKit raises it, and Pilot comes forward as any app does (MacApp.nativeFocus), less the AX way: a plain
    /// `activate()` alone was refused (live bug 2026-10-20, OwnWindowTests).
    @MainActor override func raise(_ windowId: UInt32, who _: String, raises: Bool, glidingAtCall: Bool) async -> (line: String, ways: [AppActivation])? {
        OwnApp.window(windowId)?.makeKeyAndOrderFront(nil)
        return ("raised by AppKit", AppActivation.order.filter { $0 != .axFrontmost })
    }

    /// Ordered front again by AppKit once Pilot is in front: never AX into its own process (T59).
    @MainActor override func raiseInFront(_ windowId: UInt32) async -> String {
        OwnApp.window(windowId)?.makeKeyAndOrderFront(nil)
        return "; ordered front by AppKit"
    }

    override func getAxRect(_ windowId: UInt32, _ cm: CancellationMode) async throws -> Rect? {
        await MainActor.run { OwnApp.window(windowId)?.engineRect }
    }

    override func getAxSize(_ windowId: UInt32, _ cm: CancellationMode) async throws -> CGSize? {
        try await getAxRect(windowId, cm)?.size
    }

    override func getAxRectForTermination(_ windowId: UInt32) -> Rect? {
        Thread.isMainThread ? MainActor.assumeIsolated { OwnApp.window(windowId)?.engineRect } : nil
    }

    /// Pilot's own windows jump: AppKit's own animation would post moves the engine reads as the user's. Inside a layout
    /// pass the write waits for the pass's end (OwnApp.lastInPass), so every other window's write is out first.
    override func setAxFrame(_ windowId: UInt32, _ topLeft: CGPoint?, _ size: CGSize?, glidingFrom: Rect? = nil,
                             duration: Duration = GlideSet.duration, span: ClosedRange<CGFloat>? = nil, screen: GlideScreen? = nil,
                             fromCorner: Bool = false, then: CGPoint? = nil) {
        onMain {
            if OwnApp.passes > 0 { OwnApp.held[windowId] = (topLeft, size) }
            else { OwnApp.window(windowId)?.setEngineFrame(topLeft, size) }
        }
    }

    override func setAxFrameForTermination(_ windowId: UInt32, _ topLeft: CGPoint?, _ size: CGSize?) {
        onMain { OwnApp.window(windowId)?.setEngineFrame(topLeft, size) }
    }

    /// Layout passes under way, and the frames of Pilot's own windows they asked for meanwhile.
    @MainActor private static var passes = 0
    @MainActor private static var held: [UInt32: (CGPoint?, CGSize?)] = [:]

    /// Runs a layout pass with Pilot's own windows written last (perf-round, Sven on combined-5: a swap sometimes lagged).
    /// Their write is AppKit's setFrame on the main thread, which lays the window's SwiftUI page out at its new size before
    /// it returns (tens of ms on a big page); in tree order it came first when Pilot's window is the left tile, and every
    /// other window's glide waited for it.
    @MainActor static func lastInPass<T>(_ body: () async throws -> T) async rethrows -> T {
        passes += 1
        defer {
            passes -= 1
            if passes == 0, !held.isEmpty {
                let frames = held
                held = [:]
                for (id, frame) in frames { window(id)?.setEngineFrame(frame.0, frame.1) }
            }
        }
        return try await body()
    }

    override func closeAndUnregisterAxWindow(_ windowId: UInt32) {
        onMain { OwnApp.window(windowId)?.performClose(nil) }
    }

    /// A window gone by the time it is asked about (a tip the next tip released mid-refresh) is never laid out: taken for
    /// a tiled window, it held half of Pilot's window's tile, empty, until the next refresh (Sven 2026-10-10).
    override func getAxUiElementWindowType(_ windowId: UInt32, _ windowLevel: MacOsWindowLevel?, _ cm: CancellationMode) async throws -> AxUiElementWindowType {
        await MainActor.run { OwnApp.window(windowId)?.engineWindowType } ?? .popup
    }

    override func isWindowHeuristic(_ windowId: UInt32, _ windowLevel: MacOsWindowLevel?, _ cm: CancellationMode) async throws -> Bool {
        await MainActor.run { OwnApp.window(windowId).map { $0.engineWindowType != .popup } } == true
    }

    override func getAxTitle(_ windowId: UInt32, _ cm: CancellationMode) async throws -> String? {
        await MainActor.run { OwnApp.window(windowId)?.title }
    }

    override func isMacosNativeMinimized(_ windowId: UInt32, _ cm: CancellationMode) async throws -> Bool? {
        await MainActor.run { OwnApp.window(windowId)?.isMiniaturized }
    }

    override func isMacosNativeFullscreen(_ windowId: UInt32, _ cm: CancellationMode) async throws -> Bool? {
        await MainActor.run { OwnApp.window(windowId)?.isFullScreen }
    }

    override func setNativeMinimized(_ windowId: UInt32, _ value: Bool) {
        onMain {
            guard let window = OwnApp.window(windowId) else { return }
            value ? window.miniaturize(nil) : window.deminiaturize(nil)
        }
    }

    override func setNativeFullscreen(_ windowId: UInt32, _ value: Bool) {
        onMain {
            guard let window = OwnApp.window(windowId), window.isFullScreen != value else { return }
            window.toggleFullScreen(nil)
        }
    }
}

/// Frame writes come from the main actor (layout, unparking), so they land at once; from anywhere else, they wait for it.
private func onMain(_ body: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread { MainActor.assumeIsolated(body) } else { Task.startUnstructured { @MainActor in body() } }
}

/// Pilot's app window coming on screen: another app's new window reaches the engine as AX's window-created notification,
/// but Pilot's own posts nothing when macOS keeps another app in front (opened from a panel, Pilot never active, so no
/// key or activation event). It floated where AppKit put it until some other event refreshed (Sven 2026-10-10, 22 s
/// behind Ghostex).
public enum TilerOwnWindows {
    @MainActor public static func shown() { refreshOnWindowEvent(kAXWindowCreatedNotification) }
    /// Pilot's window `id` was brought forward on purpose, opened or raised again: put away by Show desktop, it comes back.
    /// In front at the press, raising it again alone leaves it out of sight (Sven on 1.0.2 build 6, Edit widget).
    @MainActor public static func broughtForward(window id: Int) {
        guard let window = UInt32(exactly: id).flatMap(Window.get(byId:)), window.isPutAway else { return }
        showPutAway(window)
        refreshOnWindowEvent(kAXWindowCreatedNotification)
    }
    /// The same for the window of Pilot's process `pid`, the settings window's or a canvas's.
    @MainActor public static func broughtForward(_ pid: pid_t) { showPutAway { $0.pid == pid } }
    /// Pilot gives the front back to app `pid`, said before it does: nothing was picked, so Show desktop stays.
    @MainActor public static func handingBack(to pid: pid_t) { appFront.handed(to: pid, back: true) }
    /// One of Pilot's windows the tiler lays out (tiled or floating), not a panel, sheet, child or raised window.
    @MainActor public static func isLaidOut(_ window: NSWindow) -> Bool { window.engineWindowType != .popup }
    /// A panel of Pilot's laid out as a window wears this identifier: a quick note tiled among the windows (Sven, build 3737).
    public static let tileIdentifier = NSUserInterfaceItemIdentifier("dev.banozz.pilot.tile")
    /// A fresh settings process takes over an idle one's window (Sven, 2026-12-04, Q470): the first window process `pid`
    /// shows binds right after window `windowId`, in its container at its weight, so it holds that window's tile, float
    /// and workspace once the old one closes, whichever workspace is focused. Nil takes a hand-over back (the swap failed).
    @MainActor public static func handOver(_ windowId: UInt32?, to pid: pid_t) { handOvers[pid] = windowId }
}

/// The settings processes taking over a window (TilerOwnWindows.handOver): the new one's pid, the window it replaces.
@MainActor private var handOvers: [pid_t: UInt32] = [:]

/// Where process `pid`'s first window binds when it takes over another (TilerOwnWindows.handOver); nil for none, or when
/// that window is gone or not tiled or floating (minimised, hidden, full screen). One Show desktop put away stays away.
@MainActor func handOverBinding(pid: pid_t, for windowId: UInt32) -> BindingData? {
    guard let old = handOvers.removeValue(forKey: pid), let window = MacWindow.allWindowsMap[old], let parent = window.parent,
          parent is TilingContainer || parent is FloatingWindowsContainer else { return nil }
    if window.isPutAway { window.nodeWorkspace?.putAway?.insert(windowId) }
    let weight = (parent as? TilingContainer).flatMap { try? window.getWeight($0.orientation) } ?? WEIGHT_AUTO
    return BindingData(parent: parent, adaptiveWeight: weight, index: (try? window.ownIndex).map { $0 + 1 } ?? INDEX_BIND_LAST)
}
