import AppKit
import ApplicationServices
import Observation
import PilotCore
import PilotTiler
import PilotTilerPrivateApi

/// A Pilot window the focused-window border marks while it has the keys, as any app's window (P32).
protocol BorderedWindow: NSWindow {}

extension BorderedWindow {
    /// Brought to the front with no change of key window (a click on it, or a second open while it has the keys): the
    /// border is stacked over it again (Sven on build 76).
    func raised() { NotificationCenter.default.post(name: borderedWindowRaised, object: self) }
}

let borderedWindowRaised = Notification.Name("dev.banozz.pilot.borderedWindowRaised")

struct WindowInfo: Identifiable, Sendable {
    let id: CGWindowID
    let pid: pid_t
    let title: String
    let frame: CGRect
}

/// The engine's published state: focused app, focused window frame, window list per app, desktop per display.
/// Other modules (and the game, later) read it; keep it public and cheap.
@Observable @MainActor
final class EngineObservers {
    private(set) var focusedApp: NSRunningApplication?
    /// Screen coordinates with a top-left origin, as the Accessibility API reports them.
    private(set) var focusedWindowFrame: CGRect?
    private(set) var focusedWindowTitle: String?
    private(set) var focusedWindowSubrole: String?
    /// Display identifier (as com.apple.spaces names it) to the 1-based index of its current desktop, plus the count.
    private(set) var desktopPerDisplay: [String: (index: Int, count: Int)] = [:]
    /// Pilot's tiler: the focused workspace and the one each monitor shows.
    let tiler: TilerService

    /// One AX observer per app once it has been in front, kept until it quits: adding the notifications is a call into
    /// the app, and redoing it on every switch held the main thread, and the key tap with it (sampled 2026-10-09).
    @ObservationIgnored private var axObservers: [pid_t: AXObserver] = [:]
    /// The focused app's pid, read once per refresh so an AX callback asks the app nothing.
    @ObservationIgnored private var focusedPid: pid_t = 0
    /// The workspace's and the app's notification observers, each taken off its own centre by stop().
    @ObservationIgnored private var tokens: [Watch] = []
    /// Started, and how many apps hold an AXObserver (the starts report, off-until-onboarding T4).
    var isObserving: Bool { !tokens.isEmpty }
    /// A sandbox host's observers (PILOT_SANDBOX_OBSERVERS): they start and stop as Engine.wantsObservers says with no
    /// engine, and never call into another app: no AXObserver, no Accessibility read.
    @ObservationIgnored private(set) var isStandIn = false
    /// Each read of the focused window: focus, move, resize, the tiler's writes (the window border follows it, card agent-bo-95422950).
    var onFocusedWindow: (WindowBorder.Window?) -> Void = { _ in }
    /// The focused window's title, frame and AX element as app `pid` reports them, handed to `done` on the main thread:
    /// read off it for another app (readOffMain); tests pass a fake that answers in place (inPlace). The failure is
    /// AXBusy: the app did not answer in time.
    typealias Reader = @MainActor (_ pid: pid_t, _ done: @escaping @MainActor (Result<FocusedWindowRead?, any Error>) -> Void) -> Void
    @ObservationIgnored var readFocusedWindow: Reader = EngineObservers.readOffMain()
    /// Each read asked for, numbered, and the number of the one shown: a read that lands after a newer one was shown is
    /// dropped. One read per app is in flight, so an app that does not answer holds up no other app's; one asked for
    /// meanwhile starts as it lands.
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var shownAsk = 0
    @ObservationIgnored private var reading: Set<pid_t> = []
    @ObservationIgnored private var readAgain: Set<pid_t> = []
    /// Apps whose AX observer is being added off the main thread (watchFocusedApp).
    @ObservationIgnored private var watching: Set<pid_t> = []
    /// The last read's window server number: the tiler's writes to other windows are not re-read.
    @ObservationIgnored private(set) var focusedWindowID: CGWindowID?
    /// The last read's window and its AX element: a move or resize of that element reads its frame alone.
    @ObservationIgnored private var focusedWindow: WindowBorder.Window?
    @ObservationIgnored private var focusedElement: AXUIElement?
    /// The app the last read's window belongs to: a busy app keeps its border only while it is this one.
    @ObservationIgnored private var focusedWindowPid: pid_t?
    /// Moves and resizes, read at most once per display frame, off the main thread.
    @ObservationIgnored let follower: FrameFollower
    /// The focused window while the mouse holds it: its window server bounds every display frame.
    @ObservationIgnored let drag: DragFollower
    /// The drag follower holds one of Pilot's own windows: its release reads no AppKit frame (ownWindowNote).
    @ObservationIgnored private var ownDrag = false

    /// What the focused app's AX observer re-reads the focused window on. Minimise fires no focus change while the app
    /// keeps focus, so it is listened for itself (card agent-bo-95422995).
    nonisolated static let axNotifications = [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXWindowMovedNotification,
                                  kAXWindowResizedNotification, kAXWindowCreatedNotification, kAXUIElementDestroyedNotification,
                                  kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification]
    /// An app hidden, shown again or quit may leave the frontmost app unchanged, so no activation follows.
    static let workspaceRefreshNotifications = [NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
                                                NSWorkspace.didTerminateApplicationNotification]
    /// Pilot's own windows: AX does not report them to Pilot's own observer; only read while Pilot is the focused app.
    static let ownWindowRefreshNotifications = [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                                                NSWindow.willCloseNotification]
    /// A window the border marks (BorderedWindow) takes the keys while another app stays in front: read whatever is active.
    static let borderedWindowNotifications = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.willMoveNotification,
                                              NSWindow.didMoveNotification, NSWindow.didResizeNotification, borderedWindowRaised]

    typealias FocusedWindowRead = (title: String?, window: WindowBorder.Window, element: AXUIElement?)

    init(tiler: TilerService = TilerService(), follower: FrameFollower = FrameFollower(), drag: DragFollower = DragFollower()) {
        self.tiler = tiler
        self.follower = follower
        self.drag = drag
        follower.landed = { [weak self] in self?.frameLanded($0, $1) }
        follower.full = { [weak self] in self?.refreshFocusedWindow() }
        follower.settled = { [weak self] id, frame in self?.settled(id, frame) }
        drag.landed = { [weak self] id, frame in
            guard let self, focusedWindowID == id else { return }
            followed(frame)
        }
        drag.ended = { [weak self] in self?.settle() }
    }

    /// Starts following focus once; again only after stop().
    func start() {
        guard !isObserving else { return }
        let nc = NSWorkspace.shared.notificationCenter
        tokens.append(Watch.observing(NSWorkspace.didActivateApplicationNotification, on: nc) { [weak self] _ in
            Task { @MainActor in self?.refreshFocusedApp() }
        })
        for name in Self.workspaceRefreshNotifications {
            tokens.append(Watch.observing(name, on: nc) { [weak self] note in
                let quit = name == NSWorkspace.didTerminateApplicationNotification
                    ? (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier : nil
                Task { @MainActor in
                    if let quit { self?.forgetObserver(quit) }
                    self?.refreshFocusedApp()
                }
            })
        }
        for name in Self.ownWindowRefreshNotifications {
            tokens.append(Watch.observing(name) { [weak self] _ in
                Task { @MainActor in if NSApp.isActive { self?.refreshFocusedWindow() } }
            })
        }
        // Every Pilot window posts these, the border's own panel each drag frame: only a marked one gets a Task, or
        // Pilot's key window (or the window its sheet or child sits on), or one resigning key, while Pilot is in front,
        // as Pilot never observes itself through Accessibility (T59).
        for name in Self.borderedWindowNotifications {
            tokens.append(Watch.observing(name) { [weak self] note in
                let window = note.object as? NSWindow
                let resigned = note.name == NSWindow.didResignKeyNotification
                MainActor.assumeIsolated {
                    guard window is BorderedWindow || (NSApp.isActive && window != nil
                        && (resigned || window === NSApp.keyWindow || window === NSApp.keyWindow?.sheetParent || window === NSApp.keyWindow?.parent))
                    else { return }
                    self?.ownWindowNote(name, window)
                }
            })
        }
        // A Space switch that keeps the front app sends no activation: its focused window is read again, so the border
        // leaves a window that stayed on the other Space (tester bug 9).
        tokens.append(Watch.observing(NSWorkspace.activeSpaceDidChangeNotification, on: nc) { [weak self] _ in
            Task { @MainActor in
                self?.refreshDesktops()
                self?.refreshFocusedWindow()
            }
        })
        TilerFrames.landed = { [weak self] in self?.tilerLanded($0) }
        refreshFocusedApp()
        refreshDesktops()
    }

    /// The last reader went (Engine.wantsObservers): every observer and each app's AXObserver goes, and what they read is
    /// forgotten, so the border and Defocus hide and nothing names a front app that is no longer known.
    func stop() {
        guard isObserving else { return }
        tokens.forEach { $0.cancel() }
        tokens = []
        for pid in Array(axObservers.keys) { forgetObserver(pid) }
        TilerFrames.landed = { _ in }
        follower.cancelSettle()
        focusedApp = nil
        focusedPid = 0
        desktopPerDisplay = [:]
        forgetFocusedWindow()
    }

    #if DEBUG
    /// The sandbox host's stand-in (isStandIn): no Accessibility read of the front app's window.
    func standIn() {
        isStandIn = true
        readFocusedWindow = { _, done in done(.success(nil)) }
    }
    #endif

    /// On-screen windows of one app (layer 0, the ones a user would call windows).
    func windows(of app: NSRunningApplication) -> [WindowInfo] { windows().filter { $0.pid == app.processIdentifier } }

    /// On-screen windows by the tiler's id: its window ids are CGWindowIDs.
    func windowsByID() -> [Int: WindowInfo] {
        Dictionary(windows().map { (Int($0.id), $0) }, uniquingKeysWith: { first, _ in first })
    }

    func framesByID() -> [Int: CGRect] { windowsByID().mapValues(\.frame) }

    func windows() -> [WindowInfo] { Self.normal(Self.onScreen(), skipping: Self.clickThrough()) }

    nonisolated static func normal(_ list: [(info: WindowInfo, layer: Int, alpha: Double)], skipping: Set<CGWindowID>) -> [WindowInfo] {
        list.filter { $0.layer == 0 && !skipping.contains($0.info.id) }.map(\.info)
    }

    /// Pilot's own click-through overlays: never a window to focus, swap or drag. Defocus's panels sit at the normal level
    /// (card agent-bo-95423220), the rest above it. A deferred panel not shown yet has no window number (≤ 0) and is on
    /// no list to skip (card agent-bo-95423302).
    static func clickThrough(_ windows: [NSWindow] = NSApp.windows) -> Set<CGWindowID> {
        Set(windows.compactMap { $0.ignoresMouseEvents ? CGWindowID(exactly: $0.windowNumber) : nil })
    }

    /// Another app with no Dock icon (an agent's cursor, a screen overlay): its whole-screen window takes no pointer in
    /// practice. Never Pilot's own, which clickThrough tells.
    static func isOverlayApp(_ pid: pid_t) -> Bool {
        pid != getpid() && NSRunningApplication(processIdentifier: pid).map { $0.activationPolicy != .regular } ?? false
    }

    /// Every on-screen window, front to back, with its layer and alpha; windows() keeps the normal ones, the Alt+drag tap
    /// needs the rest to know a menu or panel is on top.
    nonisolated static func onScreen() -> [(info: WindowInfo, layer: Int, alpha: Double)] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { w in
            guard let layer = w[kCGWindowLayer as String] as? Int,
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = w[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
            let frame = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
            return (WindowInfo(id: id, pid: pid, title: w[kCGWindowName as String] as? String ?? "", frame: frame), layer,
                    w[kCGWindowAlpha as String] as? Double ?? 1)
        }
    }

    /// A readable dump for the menu bar's "Print observers" and the debug log.
    func snapshot() -> String {
        var lines: [String] = []
        let app = focusedApp.map { "\($0.localizedName ?? "?") (\($0.bundleIdentifier ?? "?"), pid \($0.processIdentifier))" } ?? "none"
        lines.append("focused app: \(app)")
        let frame = focusedWindowFrame.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "none"
        lines.append("focused window: \(focusedWindowTitle ?? "") \(frame) \(focusedWindowSubrole ?? "no subrole")")
        if let focusedApp {
            let ws = windows(of: focusedApp)
            lines.append("windows of focused app: \(ws.count)")
            for w in ws { lines.append("  #\(w.id) \(Int(w.frame.minX)),\(Int(w.frame.minY)) \(Int(w.frame.width))x\(Int(w.frame.height)) \(w.title)") }
        }
        for (display, d) in desktopPerDisplay.sorted(by: { $0.key < $1.key }) {
            lines.append("display \(display): desktop \(d.index) of \(d.count)")
        }
        lines += tiler.lines
        return lines.joined(separator: "\n")
    }

    // MARK: focused app and window

    #if DEBUG
    /// The renders' focused app, without starting the observers.
    func seed(focusedApp: NSRunningApplication, windowTitle: String? = nil) {
        (self.focusedApp, focusedWindowTitle) = (focusedApp, windowTitle)
        focusedPid = focusedApp.processIdentifier
    }
    #endif

    func refreshFocusedApp() {
        focusedApp = NSWorkspace.shared.frontmostApplication
        focusedPid = focusedApp?.processIdentifier ?? 0
        watchFocusedApp()
        refreshFocusedWindow()
    }

    /// Reads the focused window again: Pilot's marked key window from AppKit at once, the focused app's through
    /// readFocusedWindow, off the main thread (speed T25: an app that did not answer held the main thread AXBusy.timeout
    /// a focus change, 105 times in 15.5 h of Sven's log).
    func refreshFocusedWindow() {
        asked &+= 1
        let pid = focusedApp?.processIdentifier
        if let own = Self.ownKeyWindow() { return show(own, pid: pid, ask: asked) }
        guard let pid else { return show(nil, pid: nil, ask: asked) }
        guard reading.insert(pid).inserted else { readAgain.insert(pid); return }
        let ask = asked
        readFocusedWindow(pid) { [weak self] in self?.landed($0, pid: pid, ask: ask) }
    }

    /// Read `ask` of app `pid`: shown while that app keeps focus and no newer read was shown; then the read of it asked
    /// for meanwhile starts.
    private func landed(_ result: Result<FocusedWindowRead?, any Error>, pid: pid_t, ask: Int) {
        reading.remove(pid)
        let again = readAgain.remove(pid) != nil
        guard pid == focusedApp?.processIdentifier else { return }
        if ask > shownAsk {
            switch result {
            case .success(let read): show(read, pid: pid, ask: ask)
            case .failure: shownAsk = ask; busy(pid)
            }
        }
        if again { refreshFocusedWindow() }
    }

    private func show(_ found: FocusedWindowRead?, pid: pid_t?, ask: Int) {
        shownAsk = ask
        guard let read = found else { return forgetFocusedWindow() }
        focusedWindowPid = pid
        // Set only when they change: the top bar reads the title.
        if read.window.subrole != focusedWindowSubrole { focusedWindowSubrole = read.window.subrole }
        if read.window.frame != focusedWindowFrame { focusedWindowFrame = read.window.frame }
        focusedWindowID = read.window.windowID
        if read.title != focusedWindowTitle { focusedWindowTitle = read.title }
        (focusedWindow, focusedElement) = (read.window, read.element)
        onFocusedWindow(read.window)
        // Another app's window: the window server's frame again once the app has surely committed it (FrameFollower)
        if read.element != nil, let id = read.window.windowID { follower.settle(id) }
    }

    private func forgetFocusedWindow() {
        focusedWindowFrame = nil; focusedWindowTitle = nil; focusedWindowID = nil; focusedWindow = nil; focusedElement = nil; focusedWindowPid = nil
        onFocusedWindow(nil)
    }

    /// The focused app did not answer within AXBusy.timeout: nothing more is asked of it until its next focus, move
    /// or glide event, which reads again. Its window keeps the border, settled where the window server draws it (no
    /// call into the app); another app's window loses it, and its number, so the busy app's next glide re-reads.
    private func busy(_ pid: pid_t) {
        let id = pid == focusedWindowPid ? focusedWindowID : nil
        wlog.notice("focused window: app \(pid, privacy: .public) did not answer in \(AXBusy.timeout, privacy: .public) s; border \(id != nil ? "kept" : "hidden", privacy: .public) until its next event")
        guard let id else { return forgetFocusedWindow() }
        follower.settle(id)
    }

    /// One of borderedWindowNotifications from Pilot's window `window`, one the border may mark. The mouse dragging the
    /// focused one, the window server moves it and AppKit hears of it a few times a drag (Pilot's log: 1 to 8 moves in
    /// drags of 0.3 to 1 s, against 37 to 116 display frames), so the border followed those few and trailed the window
    /// (Sven, 2026-11-20): the drag follower reads the window server every frame instead, as for another app's window.
    /// A live resize is AppKit's own, its frame current, and keeps the AppKit read.
    private func ownWindowNote(_ name: Notification.Name, _ window: NSWindow?) {
        if name == NSWindow.willMoveNotification || name == NSWindow.didMoveNotification, let window, !window.inLiveResize,
           let id = CGWindowID(exactly: window.windowNumber), id == focusedWindowID, drag.moved(id) {
            ownDrag = true
            return follower.cancelSettle()
        }
        Task { @MainActor in self.refreshFocusedWindow() }
    }

    /// A window of the focused app moved or resized: the focused one's frame is read alone, any other re-reads the
    /// focused window whole, as the last read may be stale; a frame later at most (FrameFollower).
    /// While the mouse holds it, the drag follower reads it every display frame instead (DragFollower).
    func windowMoved(_ element: AXUIElement) {
        if drag.moved(focusedWindowID) {
            ownDrag = false
            return follower.cancelSettle()
        }
        follower.moved(focusedElement.map { CFEqual($0, element) } == true ? .frame(element) : .full)
        if let focusedWindowID { follower.settle(focusedWindowID) }
    }

    /// The release: one AX read puts the border on the window where the app says it landed, the settle reads where
    /// the window server draws it.
    /// Pilot's own window keeps the follower's last frame: AppKit may not have heard the last move yet, and its own
    /// didMove reads it once it has.
    private func settle() {
        if ownDrag { ownDrag = false } else { follower.moved(focusedElement.map { .frame($0) } ?? .full) }
        if let focusedWindowID { follower.settle(focusedWindowID) }
    }

    /// The moved window's frame, read off the main thread; dropped when focus went to another window meanwhile, and
    /// when the read failed: a closed window re-reads on its destroyed notification, and a hung app must not be asked
    /// eight more times.
    private func frameLanded(_ element: AXUIElement, _ frame: CGRect?) {
        guard let focusedElement, CFEqual(focusedElement, element) else { return }
        followed(frame)
    }

    /// Where the window server draws the focused window once its reads stopped (FrameFollower.settle): the border
    /// goes there, comes back for a window drawn at last (just opened), and goes for one drawn nowhere (another Space).
    private func settled(_ id: CGWindowID, _ frame: CGRect?) {
        guard focusedWindowID == id, var window = focusedWindow else { return }
        let drawn = (frame: frame ?? window.frame, on: frame != nil)
        guard drawn.frame != window.frame || drawn.on != window.drawn else { return }
        (window.frame, window.drawn) = drawn
        focusedWindow = window
        focusedWindowFrame = window.frame
        onFocusedWindow(window)
    }

    /// The focused window's new frame from a move: the border follows it.
    private func followed(_ frame: CGRect?) {
        guard var window = focusedWindow, let frame, frame != window.frame else { return }
        window.frame = frame
        focusedWindow = window
        focusedWindowFrame = frame
        onFocusedWindow(window)
    }

    /// The tiler finished writing these windows' frames (TilerFrames): the focused one is re-read, as AX skipped its
    /// glide and its last move can race the gliding mark. With no window server number to match, any write re-reads.
    /// The read's settle reads catch an app that settles its own frame after the write (one that cannot take its tile,
    /// or draws it late) while the gliding mark still dropped its AX moves (live bug 2026-11-16).
    func tilerLanded(_ ids: Set<UInt32>) {
        guard focusedApp != nil, focusedWindowID.map(ids.contains) ?? true else { return }
        refreshFocusedWindow()
    }


    /// Pilot's key window when the border marks it (BorderedWindow): a non-activating panel such as the capture editor
    /// takes the keys while another app stays in front, so AX would name that app's window (P32). `marked: false` takes
    /// any key window, for when Pilot itself is in front, read as AX would: a sheet's or child's window is its parent, and the
    /// subrole and full screen are the window's own, so a dialog, alert or the launcher is never ringed or blurred.
    static func ownKeyWindow(marked: Bool = true) -> FocusedWindowRead? {
        guard let key = NSApp?.keyWindow, !marked || key is BorderedWindow else { return nil }
        return ownWindow(marked ? key : key.sheetParent ?? key.parent ?? key, marked: marked)
    }

    /// One of Pilot's windows read from AppKit, as `ownKeyWindow` reads the key one.
    static func ownWindow(_ w: NSWindow, marked: Bool) -> FocusedWindowRead? {
        guard w.isVisible, let id = CGWindowID(exactly: w.windowNumber) else { return nil }
        return (w.title, WindowBorder.Window(frame: WindowGeometry.flip(w.frame, primaryHeight: Screens.primaryHeight),
                                             subrole: marked ? "AXStandardWindow" : w.accessibilitySubrole()?.rawValue,
                                             fullScreen: !marked && w.styleMask.contains(.fullScreen), minimised: w.isMiniaturized, windowID: id), nil)
    }

    /// The focused window of app `pid` through Accessibility, at the frame the window server draws it (live bug
    /// 2026-11-16: AX had Photo Booth at its tile while it was drawn off it, and the border ringed empty space): its own
    /// number's frame, or the app's frontmost drawn window when that number draws nothing (WindowBorder.asDrawn); not
    /// drawn when the app draws none (just opened, or on another Space). Pilot's own window keeps AppKit's frame:
    /// the window server takes a moved window's frame a run loop turn later, when AppKit commits it, and the read a
    /// move sets off came first, so the border stayed where the window had been (tester bug 9, 2026-11-19).
    nonisolated static func drawnFocusedWindow(_ pid: pid_t, read focused: (pid_t) throws -> FocusedWindowRead? = { try axFocusedWindow($0) }) rethrows -> FocusedWindowRead? {
        guard var read = try focused(pid) else { return nil }
        guard pid != getpid(), let id = read.window.windowID, !read.window.minimised, !read.window.fullScreen else { return read }
        let drawn = DragFollower.drawnBounds(of: id)
        let front = drawn != nil ? nil : normal(onScreen(), skipping: []).first { $0.pid == pid }.map { (id: $0.id, frame: $0.frame) }
        read.window = WindowBorder.asDrawn(read.window, drawn: drawn, front: front)
        return read
    }

    /// The focused window of app `pid` through Accessibility; nil when it has none, and for Pilot's own pid, which
    /// readOffMain reads from AppKit: no Accessibility ask, here or in FrameFollower's reads, reaches Pilot's own process,
    /// where AppKit answers on the asking thread and deadlocks against SwiftUI (T59).
    /// Runs off the main thread (readOffMain): two messages into the app (its focused window, then the window's six
    /// attributes in one) plus the window server number, each waiting AXBusy.timeout at most; the first unanswered one
    /// throws AXBusy and nothing more is asked. `ask` is the message; tests pass a busy app.
    nonisolated static func axFocusedWindow(_ pid: pid_t, ask: (AXUIElement, [String]) -> (AXError, [AnyObject]) = askApp) throws -> FocusedWindowRead? {
        guard pid != getpid() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AXBusy.timeout)
        let focused = try answer(ask(app, [kAXFocusedWindowAttribute]), pid)
        guard let win = focused?.first, CFGetTypeID(win) == AXUIElementGetTypeID() else { return nil }
        let w = win as! AXUIElement
        AXUIElementSetMessagingTimeout(w, AXBusy.timeout) // per element: a copied element has the global timeout
        let names = [kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXTitleAttribute, "AXFullScreen", kAXMinimizedAttribute]
        guard let v = try answer(ask(w, names), pid), v.count == names.count else { return nil }
        // An attribute the window lacks is an AXError value in its place, read as missing: no subrole, no title, false
        var p = CGPoint.zero, s = CGSize.zero, id = CGWindowID()
        if CFGetTypeID(v[1]) == AXValueGetTypeID() { AXValueGetValue(v[1] as! AXValue, .cgPoint, &p) }
        if CFGetTypeID(v[2]) == AXValueGetTypeID() { AXValueGetValue(v[2] as! AXValue, .cgSize, &s) }
        // The window server's number, as AXWindow.windowID reads it
        let windowID = _AXUIElementGetWindow(w, &id) == .success && id != kCGNullWindowID ? id : nil
        return (v[3] as? String, WindowBorder.Window(frame: CGRect(origin: p, size: s), subrole: v[0] as? String, fullScreen: v[4] as? Bool ?? false,
                                                     minimised: v[5] as? Bool ?? false, windowID: windowID), w)
    }

    /// The focused window read off the main thread and handed back on it; Pilot's own pid in place from AppKit (T59).
    /// `read` is the Accessibility read; tests pass an app that does not answer.
    static func readOffMain(_ read: @escaping @Sendable (pid_t) throws -> FocusedWindowRead? = { try drawnFocusedWindow($0) }) -> Reader {
        { pid, done in
            guard pid != getpid() else { return done(.success(ownKeyWindow(marked: false))) }
            DispatchQueue.global(qos: .userInteractive).async {
                nonisolated(unsafe) let result = Result { try read(pid) }
                DispatchQueue.main.async { MainActor.assumeIsolated { done(result) } }
            }
        }
    }

    #if DEBUG
    /// A test's read, answered in place.
    static func inPlace(_ read: @escaping @MainActor (pid_t) throws -> FocusedWindowRead?) -> Reader {
        { pid, done in done(Result { try read(pid) }) }
    }
    #endif

    /// One message: the attributes' values, in order, or the error.
    nonisolated static func askApp(_ element: AXUIElement, _ names: [String]) -> (AXError, [AnyObject]) {
        var values: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values)
        return (error, (values as? [AnyObject]) ?? [])
    }

    /// A message's values; nil for an app that refused (no window, no Accessibility), AXBusy for one that did not answer.
    nonisolated private static func answer(_ reply: (AXError, [AnyObject]), _ pid: pid_t) throws -> [AnyObject]? {
        switch reply.0 {
        case .success: reply.1
        case .cannotComplete: throw AXBusy(pid: pid)
        default: nil
        }
    }

    /// The focused app's AX observer, added off the main thread: each notification added is a call into the app, which
    /// an app that does not answer holds for the messaging timeout (MacApp.registering), eight of them a focus change
    /// (speed T25).
    private func watchFocusedApp() {
        let pid = focusedPid
        // Never Pilot's own process (T59): its windows report through AppKit (borderedWindowNotifications).
        guard pid != 0, pid != getpid(), axObservers[pid] == nil, !watching.contains(pid), !isStandIn else { return }
        watching.insert(pid)
        nonisolated(unsafe) let me = Unmanaged.passUnretained(self).toOpaque()
        DispatchQueue.global(qos: .userInitiated).async {
            nonisolated(unsafe) let observer = Self.observer(of: pid, refcon: me)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.watched(pid, observer) } }
        }
    }

    /// An AX observer of app `pid` with axNotifications added; nil when the app refused the first, asking it nothing
    /// more: one still launching, or hung, is kept only once it answered, so its next activation tries again.
    nonisolated private static func observer(of pid: pid_t, refcon: UnsafeMutableRawPointer) -> AXObserver? {
        var observer: AXObserver?
        guard AXObserverCreate(pid, axCallback, &observer) == .success, let observer else { return nil }
        let appEl = AXUIElementCreateApplication(pid)
        func add(_ name: String) -> AXError { AXObserverAddNotification(observer, appEl, name as CFString, refcon) }
        guard [.success, .notificationAlreadyRegistered].contains(add(axNotifications[0])) else { return nil }
        axNotifications.dropFirst().forEach { _ = add($0) }
        return observer
    }

    /// App `pid`'s observer goes on the main run loop, unless the app quit or the observers stopped meanwhile; its
    /// focused window is read again for what it changed before the observer listened.
    private func watched(_ pid: pid_t, _ observer: AXObserver?) {
        watching.remove(pid)
        guard let observer, isObserving, NSRunningApplication(processIdentifier: pid)?.isTerminated == false else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        axObservers[pid] = observer
        if pid == focusedPid { refreshFocusedWindow() }
    }

    /// A quit app's observer leaves the run loop.
    private func forgetObserver(_ pid: pid_t) {
        guard let observer = axObservers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    /// Only the focused app's observer re-reads the focused window.
    fileprivate func isFocused(_ observer: ObjectIdentifier) -> Bool { axObservers[focusedPid].map(ObjectIdentifier.init) == observer }

    // MARK: desktops

    /// Reads the Spaces layout the Dock persists in com.apple.spaces. Pilot numbers desktops per monitor.
    func refreshDesktops() {
        CFPreferencesAppSynchronize("com.apple.spaces" as CFString)
        guard let config = CFPreferencesCopyAppValue("SpacesDisplayConfiguration" as CFString, "com.apple.spaces" as CFString) as? [String: Any],
              let management = config["Management Data"] as? [String: Any],
              let monitors = management["Monitors"] as? [[String: Any]] else { desktopPerDisplay = [:]; return }
        var result: [String: (index: Int, count: Int)] = [:]
        for m in monitors {
            guard let display = m["Display Identifier"] as? String,
                  let spaces = m["Spaces"] as? [[String: Any]],
                  let current = m["Current Space"] as? [String: Any] else { continue }
            let desktops = spaces.filter { ($0["type"] as? Int) == 0 }   // type 0: a user desktop, not a fullscreen app
            let ids = desktops.compactMap { $0["ManagedSpaceID"] as? Int }
            let index = (current["ManagedSpaceID"] as? Int).flatMap { ids.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            result[display] = (index, ids.count)
        }
        desktopPerDisplay = result
    }
}

private let axCallback: AXObserverCallback = { observer, element, notification, refcon in
    guard let refcon else { return }
    let observers = Unmanaged<EngineObservers>.fromOpaque(refcon).takeUnretainedValue()
    let fired = ObjectIdentifier(observer)
    // Only the focused app's events count; asked first, since every app once in front keeps its observer
    guard MainActor.assumeIsolated({ observers.isFocused(fired) }) else { return }
    guard [kAXWindowMovedNotification, kAXWindowResizedNotification].contains(notification as String) else {
        return MainActor.assumeIsolated { observers.refreshFocusedWindow() }
    }
    // A window gliding to its tile moves every frame: the border follows when it lands (card agent-bo-95423033)
    if tilerIsGliding(element) { return }
    // A drag moves it a hundred times a second: never an AX read here, on the main thread. The callback runs on the
    // main run loop, so the element never leaves it.
    nonisolated(unsafe) let element = element
    MainActor.assumeIsolated { observers.windowMoved(element) }
}
