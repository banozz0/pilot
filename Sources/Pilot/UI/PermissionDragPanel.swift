import AppKit
import Observation
import PilotCore
import SwiftUI

/// The helper beside System Settings while a privacy list is open (Sven, Build 71, 2026-10-19): Pilot's icon to drag into
/// the list, and one line. A re-signed Pilot is a new app to macOS, yet TCC keeps the old signature's row under the same
/// bundle id ("Failed to match existing code requirement"), and while that row is there neither macOS's prompt nor + adds
/// another: the old row goes with −, then the drag adds this Pilot. Screen Recording takes effect only in a new process,
/// so once its grant shows the panel offers Quit & Reopen Pilot. macOS 27.3's lists refuse a drag: there the panel gives
/// the steps instead.
@MainActor
enum PermissionDragPanel {
    enum List: Sendable {
        case accessibility, fullDiskAccess, screenRecording

        var name: String {
            switch self {
            case .accessibility: AccessPage.current.name
            case .fullDiskAccess: "Full Disk Access"
            case .screenRecording: "Screen Recording"
            }
        }

        var title: String { (AccessPage.current.takesDrag ? "Drag Pilot into " : "Add Pilot to ") + name }

        /// What to do in the list, a line each, where macOS takes no drag; empty where it does.
        var steps: [String] {
            guard !AccessPage.current.takesDrag else { return [] }
            return switch self {
            case .accessibility: AccessPage.current.steps
            case .fullDiskAccess: ["In Privacy & Security, click Full Disk Access.",
                                   Self.switchOn,
                                   "If macOS warns you, choose to bypass system protections, click OK beside each warning, then Turn On Full Disk Access."]
            case .screenRecording: [Self.switchOn,
                                    "Confirm what macOS asks."]
            }
        }

        static let line = "Turn Pilot on. If an old Pilot is listed, remove it with − first."
        private static let switchOn = "Switch Pilot on. If it isn't listed, click + and pick it in Applications."
        static let oldPilotLine = "If an old Pilot is listed, remove it with − first."
        /// macOS 27.3 allowed Pilot for some apps only (AccessTrust).
        static let someApps = "Pilot is allowed for some apps only"
        static let someAppsLine = "It needs all of them. Select Pilot in the list, click −, then follow the steps again. If this message stays, quit and reopen Pilot."
    }

    @Observable @MainActor
    final class Model {
        let list: List
        /// Screen Recording seen granted: the panel's ask turns into Quit & Reopen Pilot.
        var granted = false
        /// Accessibility allowed for some apps only.
        var someApps = false
        init(list: List, granted: Bool = false) { self.list = list; self.granted = granted }
    }

    private static var panel: NSPanel?
    private static var model: Model?
    private static var watch: Timer?
    /// System Settings was seen running since the panel showed, so its quitting closes the panel.
    private static var settingsSeen = false
    /// The list the shown panel is for, so another list's close leaves it.
    static var shown: List? { model?.list }

    static func show(_ list: List) {
        close(reason: "another list's helper opened")
        let m = Model(list: list)
        let p = HUD.makePanel(PermissionDragView(model: m, close: { close(reason: "Close pressed") }, relaunch: { relaunch(for: list.name) })
            .allowsWindowActivationEvents(true).fixedSize())
        panel = p
        model = m
        settingsSeen = false
        log.notice("drag panel: shown for \(String(describing: list), privacy: .public)")
        corner(p)
        if let settings = settingsApp() { place(p, settings: settings.processIdentifier) }
        p.orderFrontRegardless()
        // Twice a second while shown (Sven's first run, 2026-10-28: it stayed in the middle of the screen until closed): the
        // panel follows Settings' window, which opens a moment after the press and may be moved or tiled; it closes once its
        // grant shows or Settings quits, and Screen Recording's grant turns it into Quit & Reopen. No check prompts; Screen
        // Recording's preflight runs only after a press opened its pane (ADR 0012).
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in MainActor.assumeIsolated { tick() } }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        watch = timer
    }

    private static func tick() {
        guard let panel, let model else { return }
        if isGranted(model.list) {
            guard model.list == .screenRecording else { return close(reason: "granted") }
            // The ask stays until Later or Quit & Reopen, Settings or not.
            model.granted = true
            watch?.invalidate(); watch = nil
            return
        }
        if model.list == .accessibility, model.someApps != (AccessTrust.read() == .someApps) { model.someApps.toggle() }
        guard let settings = settingsApp() else { if settingsSeen { close(reason: "System Settings quit") }; return }
        settingsSeen = true
        place(panel, settings: settings.processIdentifier)
    }

    /// Read without a prompt. Full Disk Access may show only after Pilot reopens; Settings quitting, Close and onboarding
    /// moving on close the panel then.
    private static func isGranted(_ list: List) -> Bool {
        switch list {
        case .accessibility: AccessTrust.isGiven
        case .fullDiskAccess: FileIndex.hasFullDiskAccess()
        case .screenRecording: CGPreflightScreenCaptureAccess()
        }
    }

    /// Screen Recording's pane with the panel beside it: every Allow and Open for Screen Recording, each at a press.
    static func openScreenRecording() {
        NSWorkspace.shared.open(MenuItemPictures.privacyPane)
        show(.screenRecording)
    }

    /// `reason` goes to the log with the list, so a panel that went is traced to what closed it.
    static func close(_ list: List? = nil, reason: String) {
        guard list == nil || list == shown else { return }
        if let shown { log.notice("drag panel: closed for \(String(describing: shown), privacy: .public) (\(reason, privacy: .public))") }
        watch?.invalidate(); watch = nil
        panel?.orderOut(nil)
        panel = nil
        model = nil
    }

    /// Quits Pilot and opens it again through LaunchServices (so Info.plist's LSEnvironment applies) once this process
    /// has gone: a detached shell waits on the pid, then `open`s the bundle. In the settings process the main app does it,
    /// asked with `page-press relaunch` once the window has sent what changed, so `open` waits on the main app's pid.
    static func relaunch() { relaunch(for: "Screen Recording") }

    static func relaunch(for reason: String) {
        if SettingsRole.isOn { return SettingsRole.quit(relaunchingFor: reason) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = relaunchArguments(waitingOn: ProcessInfo.processInfo.processIdentifier, bundle: Bundle.main.bundlePath)
        do { try task.run() } catch { return log.error("relaunch: \(error.localizedDescription, privacy: .public)") }
        if reason == SetupChange.reason { SetupChange.letGo() }
        log.notice("relaunch: quitting for \(reason, privacy: .public)")
        NSApp.terminate(nil)
    }

    /// The relaunch's `/bin/sh` words: wait until `pid` has gone, then open a new instance of the bundle. `-n`, since a
    /// process of the same bundle can still be running then (the settings process that asked, or a spare the main app
    /// started as that one ended): a plain `open` hands the open to it, it ends a moment later, and no Pilot comes back
    /// (Sven's 1.4.6 VM check, 2026-12-07). The main app is gone by then, so `-n` never makes a second one.
    nonisolated static func relaunchArguments(waitingOn pid: pid_t, bundle: String, open: String = "/usr/bin/open") -> [String] {
        ["-c", "while /bin/kill -0 \(pid) 2>/dev/null; do /bin/sleep 0.2; done; \(open) -n \"$0\"", bundle]
    }

    /// Right of System Settings' window, top edges level, or left of it where the screen ends; with no room either side,
    /// inside Settings' bottom-left corner, over its sidebar's foot, never the middle of the list. While Settings has no
    /// window on screen, the panel stays where it is.
    private static func place(_ p: NSPanel, settings pid: pid_t) {
        guard let settings = settingsFrame(pid),
              let screen = NSScreen.screens.first(where: { $0.frame.intersects(settings) })?.visibleFrame else { return }
        let size = p.frame.size
        let right = settings.maxX + 12, left = settings.minX - 12 - size.width
        let beside: CGFloat? = right + size.width <= screen.maxX ? right : left >= screen.minX ? left : nil
        let origin = beside.map { CGPoint(x: $0, y: min(max(settings.maxY - size.height, screen.minY), screen.maxY - size.height)) }
            ?? CGPoint(x: max(settings.minX + 12, screen.minX), y: max(settings.minY + 12, screen.minY))
        if p.frame.origin != origin { p.setFrameOrigin(origin) }
    }

    /// Before Settings has a window: the focused screen's top-right corner, clear of the middle where Settings opens.
    private static func corner(_ p: NSPanel) {
        guard let f = Screens.focusedScreen?.visibleFrame else { return }
        p.setFrameOrigin(CGPoint(x: f.maxX - p.frame.width - 12, y: f.maxY - p.frame.height - 12))
    }

    /// System Settings is running: Access's first step, read with no grant.
    static var settingsRunning: Bool { settingsApp() != nil }

    private static func settingsApp() -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first { !$0.isTerminated }
    }

    /// System Settings' window from the window list, whose bounds need no grant (its Accessibility tree would need the one
    /// being asked for), turned from the list's top-left origin to AppKit's. Its largest, so a sheet over it is not taken
    /// for it.
    private static func settingsFrame(_ pid: pid_t) -> CGRect? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let top = NSScreen.screens.first?.frame.maxY else { return nil }
        let frames = windows.compactMap { w -> CGRect? in
            guard w[kCGWindowOwnerPID as String] as? pid_t == pid, w[kCGWindowLayer as String] as? Int == 0,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }
        guard let r = frames.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
        return CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height)
    }
}

/// The panel's face: Pilot's icon to drag, the title, the one line (27.3: the steps), Close; Screen Recording granted, or
/// Accessibility given for some apps only, Quit & Reopen Pilot.
struct PermissionDragView: View {
    @Environment(\.style) private var style
    let model: PermissionDragPanel.Model
    let close: () -> Void
    let relaunch: () -> Void

    private var title: String {
        model.granted ? "Screen Recording is on" : model.someApps ? PermissionDragPanel.List.someApps : model.list.title
    }
    private var line: String {
        model.granted ? "macOS applies it once Pilot reopens; captures fail until then."
            : model.someApps ? PermissionDragPanel.List.someAppsLine
            : AccessPage.current.takesDrag ? PermissionDragPanel.List.line : PermissionDragPanel.List.oldPilotLine
    }

    var body: some View {
        let steps = model.granted ? [] : model.list.steps
        HStack(alignment: steps.isEmpty ? .center : .top, spacing: 16) {
            if AccessPage.current.takesDrag { DraggableApp().frame(width: 64, height: 64).help("Drag Pilot into the list") } else { PilotIcon(size: 64) }
            VStack(alignment: .leading, spacing: 6) {
                Text(title).styleText(\.title).foregroundStyle(style.color(\.text)).fixedSize(horizontal: false, vertical: true)
                Text(line)
                    .styleText(\.body).foregroundStyle(style.color(\.text2))
                    .fixedSize(horizontal: false, vertical: true)
                if !steps.isEmpty { NumberedSteps(lines: steps).padding(.top, 4) }
                HStack(spacing: 8) {
                    Button(model.granted ? "Later" : "Close", action: close).buttonStyle(.pilot)
                    if model.granted || model.someApps { Button("Quit & Reopen Pilot", action: relaunch).buttonStyle(.pilotPrimary) }
                }
                .padding(.top, 4)
            }
            .frame(width: steps.isEmpty ? 260 : 320, alignment: .leading)
        }
        .padding(18)
    }
}

/// What to do in System Settings, a numbered line each, where its lists take no drag.
struct NumberedSteps: View {
    @Environment(\.style) private var style
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(i + 1)").styleText(\.strong).monospacedDigit().foregroundStyle(style.color(\.accent))
                    Text(line).styleText(\.body).foregroundStyle(style.color(\.text2)).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Pilot's own icon, where there is nothing to drag it into.
struct PilotIcon: View {
    let size: CGFloat
    var body: some View { Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: size, height: size).accessibilityHidden(true) }
}

/// Pilot's own icon as a drag source carrying the app's file URL, which the privacy lists take as a dropped app: in the
/// helper beside Settings, and in onboarding's Access.
struct DraggableApp: NSViewRepresentable {
    func makeNSView(context: Context) -> Source {
        let view = Source()
        view.image = NSApp.applicationIconImage
        view.imageScaling = .scaleProportionallyUpOrDown
        // The icon's own size would win over the frame SwiftUI gives it.
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateNSView(_ view: Source, context: Context) {}

    final class Source: NSImageView, NSDraggingSource {
        /// The panel never activates, so the first click must start the drag.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
            item.setDraggingFrame(bounds, contents: image)
            log.notice("drag panel: drag started")
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            log.notice("drag panel: drag ended, \(operation.isEmpty ? "not taken" : "dropped", privacy: .public)")
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? .copy : []
        }
    }
}
