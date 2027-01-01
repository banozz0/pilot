import AppKit
import IOKit.hid
import PilotCore
import SwiftUI

/// What the Pilot page shows from outside its settings: nothing is read until it first shows, and again as it or Pilot comes
/// back to the front.
@MainActor @Observable
final class PilotPageState {
    /// Kept while the window's process lives, so a page opened again comes with what it knew.
    static let shared = PilotPageState()
    /// The page's popups; nothing of one is built while it is closed.
    enum Popup: String, Identifiable {
        case save, open, hidden, tools, folder, status, credits, uninstall
        var id: String { rawValue }
        /// The one a link or a search for `place` opens.
        init?(_ place: AppSection) {
            switch place {
            case .openSetup: self = .open
            case .hiddenApps: self = .hidden
            case .helpers: self = .tools
            case .data: self = .folder
            case .status: self = .status
            default: return nil
            }
        }
    }
    var popup: Popup?
    private(set) var use: OwnUse?
    let item: LoginItem, hiddenApps: HiddenApps, grants = PilotGrants()

    /// What macOS says of Launch at login: read off the main thread, never as the page draws.
    private(set) var login: LaunchAtLogin.Status?
    private(set) var tools: Set<String>?
    /// The newest of Pilot's crash reports from the last week (SH12).
    private(set) var crash: CrashReports.Report?
    /// A few of the hidden apps, and the dock's first in the picture of this Mac.
    private(set) var few: [NSImage] = []
    private(set) var dock: [NSImage] = []
    private(set) var copied = false
    private var asked: Task<Void, Never>?

    init(item: LoginItem = .shared, hiddenApps: HiddenApps = .shared) { (self.item, self.hiddenApps) = (item, hiddenApps) }

    func read(_ engine: Engine) {
        grants.read(engine)
        readLogin()
        pickFew()
        dock = Self.icons(engine.dock.pinList(nil).compactMap(\.bundleID), 7)
        Task {
            async let tools = Task.detached { Helper.installed() }.value
            async let crash = Task.detached { CrashReports.newest() }.value
            (self.tools, self.crash) = await (tools, crash)
        }
    }

    /// A new reason to ask ends the ask before it, so an older answer never lands last.
    func readLogin() {
        asked?.cancel()
        asked = Task {
            let said = await item.read()
            if !Task.isCancelled { login = said }
        }
    }

    /// What macOS says of it, on a line under the switch: a failure, or that it waits for an approval.
    var loginLine: (text: String, problem: Bool)? {
        if let problem = item.problem { return ("Launch at login: \(problem)", true) }
        return (item.mainStatus ?? login) == .requiresApproval ? ("Waiting for your OK in System Settings › General › Login Items.", false) : nil
    }

    func pickFew() { few = Self.icons(hiddenApps.bundles.sorted(), 5) }

    /// The first `most` of `bundles` that have an icon; no more are read.
    private static func icons(_ bundles: [String], _ most: Int) -> [NSImage] {
        var found: [NSImage] = []
        for bundle in bundles where found.count < most { if let icon = AppsModule.icon(bundle: bundle) { found.append(icon) } }
        return found
    }

    /// Reads what Pilot itself uses every 5 s, as Activity Monitor does, until its task ends.
    func readUse() async {
        // The main app: this process's parent in the settings process.
        let app = SettingsRole.isOn ? getppid() : getpid(), window = SettingsRole.isOn ? getpid() : nil
        var last: OwnUse.Reading?
        while !Task.isCancelled {
            let now = await Task.detached(priority: .utility) { OwnUse.Reading.now(app: app) }.value
            guard !Task.isCancelled else { return }
            let new = OwnUse(now, since: last, window: window, before: use)
            if new != use { use = new }
            try? await Task.sleep(for: .seconds(last == nil ? 2 : 5), tolerance: .milliseconds(300))
            last = now
        }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

/// The permissions Pilot asks for: each state read without a prompt; its button asks, or opens Privacy & Security once macOS
/// will not ask again.
@MainActor @Observable
final class PilotGrants {
    /// A permission: granted, its ask, Privacy & Security, or not read.
    enum Grant: Equatable { case granted, ask, openSettings, notChecked }
    private(set) var fullDisk: Bool?
    private(set) var screenRecording: Grant?
    private(set) var inputMonitoring: Grant?
    /// System Events' last answer, kept while it sits idle (`systemEvents(answer:last:)`); nil before the first.
    private(set) var systemEvents: Grant?
    /// macOS said so itself: idle, System Events may be allowed already.
    private var answered = false

    /// Screen Recording as Menu bar › Other apps and the Window shelf read it (ADR 0012): not read at all while Show exact
    /// menu bar items is off and the shelf has not read it (Window pictures Off, or no Stage workspace shown yet); else
    /// their checks, and the pane they open.
    static func screenRecording(exactItems: Bool, shelf: Bool = false, lacks: Bool) -> Grant {
        guard exactItems || shelf else { return .notChecked }
        return lacks ? .openSettings : .granted
    }

    /// Input Monitoring as Binds › Mouse reads it (IOHIDCheckAccess, no prompt).
    static func inputMonitoring(_ access: IOHIDAccessType) -> Grant {
        switch access {
        case kIOHIDAccessTypeGranted: .granted
        case kIOHIDAccessTypeDenied: .openSettings
        default: .ask
        }
    }

    /// AEDeterminePermissionToAutomateTarget's answer for System Events, as onboarding reads it (Onboarding.systemEvents):
    /// 0 allowed; -1743 refused, so macOS will not ask again; -600 says System Events is idle, whatever the grant, so the
    /// last answer stands; anything else (-1744) is not asked yet.
    static func systemEvents(answer: Int32, last: Grant?) -> Grant {
        switch answer {
        case 0: .granted
        case -1743: .openSettings
        case -600: last ?? .ask
        default: .ask
        }
    }

    static let automationPane = "com.apple.preference.security?Privacy_Automation"

    func read(_ engine: Engine) {
        fullDisk = FileIndex.hasFullDiskAccess()
        MicrophoneGrant.shared.refresh()
        // Each lacksPermission is false while its switch is off, before any Screen Recording read.
        let shelf = engine.shelf.pictures
        screenRecording = Self.screenRecording(exactItems: BarItemsStore.shared.settings.exactMenuItems, shelf: shelf.mode != .off && shelf.checked,
                                               lacks: engine.barSources.readings.menuApps.pictures.lacksPermission || shelf.lacksPermission)
        inputMonitoring = Self.inputMonitoring(IOHIDCheckAccess(kIOHIDRequestTypeListenEvent))
        Task { await probeSystemEvents() }
    }

    /// The TCC read runs off the main thread, as onboarding's does.
    private func probeSystemEvents() async {
        let answer = await Task.detached { ControlStatus.mayControlSystemEvents() }.value
        if answer != -600 { answered = true }
        systemEvents = Self.systemEvents(answer: answer, last: systemEvents)
    }

    struct Row {
        let symbol: String, name: String, info: String, grant: Grant?
        /// Off while macOS has not said so itself: the row shows its guess, the count leaves it out.
        var sure = true
        let ask: () -> Void
    }

    static func access(_ engine: Engine) -> Row {
        Row(symbol: "hand.raised", name: AccessPage.current.name, info: "Pilot needs this one first. The Hyper key, your binds and tiling all work through it.",
            grant: engine.gate.isTrusted ? .granted : .ask) { engine.gate.request() }
    }

    func rows(_ engine: Engine) -> [Row] {
        let microphone: Grant? = switch MicrophoneGrant.shared.status { case .authorized: .granted; case .notDetermined: .ask; case nil: nil; default: .openSettings }
        return [
            Self.access(engine),
            Row(symbol: "internaldrive", name: "Full Disk Access", info: "Lets Hyper+Space find files anywhere on your Mac. macOS doesn't ask for this one, so turn Pilot on yourself in the window that opens.",
                grant: fullDisk.map { $0 ? .granted : .openSettings }) { SystemModule.openFullDiskAccess() },
            Row(symbol: "mic", name: "Microphone", info: "Pilot uses it to hear you when you dictate, and to record your voice in a screen recording.", grant: microphone) {
                Task { await MicrophoneGrant.shared.ask() }
            },
            Row(symbol: "display", name: "Screen Recording", info: "Pilot needs this for captures, screen recordings and pictures of your windows, like the ones in "
                + "\(AppPlace(.windowShelf).path). Menu bar › Other apps › Show exact menu bar items uses it too.",
                grant: screenRecording) { PermissionDragPanel.openScreenRecording() },
            Row(symbol: "computermouse", name: "Input Monitoring", info: "\(AppPlace(.mouse).path) needs it to tell a media key on your mouse from the same key on your keyboard.",
                grant: inputMonitoring) {
                engine.mouseButtons.requestAccess()
                self.inputMonitoring = Self.inputMonitoring(engine.mouseButtons.access)
            },
            Row(symbol: "chevron.left.forwardslash.chevron.right", name: "Automation: System Events", info: "Pilot uses System Events to put your Mac to sleep, restart it, shut it down or log you out. It is the only app Pilot controls. "
                + "macOS can't always tell if it is allowed, so you can see Allow here when it already is.", grant: systemEvents, sure: answered) {
                Task {
                    await ControlPermits.allow(.automation, engine: engine)
                    // The answer is there once System Events has run.
                    try? await Task.sleep(for: .seconds(2))
                    await self.probeSystemEvents()
                }
            },
        ]
    }

    /// How many are known to be missing: one not read, or that macOS has not said, is not.
    func missing(_ engine: Engine) -> Int { rows(engine).count { $0.sure && ($0.grant == .ask || $0.grant == .openSettings) } }
}

/// The Pilot page, drawn by hand (four settings pages, Sven 2027-01-01: two halves, the long lists in popups).
struct GeneralPage: View {
    @Environment(Engine.self) private var engine
    @Environment(AppWindowModel.self) private var model
    @Environment(\.pageShown) private var shown
    @Environment(\.blockLanding) private var landing
    @State private var state: PilotPageState

    /// A store of their own is for the renders.
    init(hiddenApps: HiddenApps = .shared) { _state = State(initialValue: hiddenApps === HiddenApps.shared ? .shared : PilotPageState(hiddenApps: hiddenApps)) }

    var body: some View {
        // What Pilot uses is read only while the page or its Status shows in the window in use.
        let reads = shown && model.onScreen && (model.isKey || state.popup == .status)
        DrawnPilotHost(state: state)
            .sheet(item: $state.popup) { PilotPopup(popup: $0, state: state).pilotSheet() }
            .onChange(of: landing?.place, initial: true) {
                guard let landing, let popup = landing.place.flatMap(PilotPageState.Popup.init) else { return }
                state.popup = popup
                landing.landed()
            }
            .onFirstShown {
                PilotUpdates.shared.countOnce()
                AfterCommit.observe(repeats: false) { [hidden = state.hiddenApps] in hidden.reflag() }
            }
            .onDisappear { state.popup = nil }
            .task(id: reads) { if reads { await state.readUse() } }
    }

    /// Support (Sven 2026-10-10): Pilot's GitHub Sponsors page.
    static let supportURL = URL(string: "https://github.com/sponsors/banozz0")!

    /// "0.1.0" from the bundle, "dev" for a bare binary: Instrument's sidebar foot.
    static let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"

    /// "0.1.0 · build 1" from the bundle; a bare binary has none.
    static let version: String = {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String else { return "development build" }
        return "\(short) · build \(info?["CFBundleVersion"] as? String ?? "?")"
    }()
}

extension View {
    /// `action` once, in the frame its page first shows; never while PageDeck builds it hidden, ahead (T17). General's
    /// grant reads and the programs it starts (the update count, the login shell's PATH) wait for a look, so it can be
    /// built ahead without them, and its rows show their state in the first frame they are seen.
    func onFirstShown(_ action: @escaping () -> Void) -> some View {
        modifier(FirstShown(action: action))
    }
}

private struct FirstShown: ViewModifier {
    @Environment(\.pageShown) private var shown
    @State private var ran = false
    let action: () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: shown, initial: true) {
            guard shown, !ran else { return }
            ran = true
            action()
        }
    }
}
