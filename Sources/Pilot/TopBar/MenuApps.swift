import AppKit
import ApplicationServices
import Observation
import PilotCore

/// A running app that may own menu bar items.
struct MenuExtrasApp: Equatable, Sendable {
    let pid: pid_t
    let name: String
    let bundleId: String?
}

/// One menu bar item as Accessibility gives it, with the element a press acts on.
struct MenuExtrasRaw: Sendable {
    let title: String?
    let description: String?
    let help: String?
    let handle: MenuItemHandle
    /// Where the item sits in the macOS menu bar, in global points from the top left (the panel's pictures and its
    /// clicks); nil when the app did not say.
    var frame: CGRect? = nil
    /// Its AXIdentifier ("com.apple.menuextra.clock"); nil when the app gives none.
    var identifier: String? = nil
}

/// An Accessibility element (any CF object in tests), equal when CoreFoundation says so; AXUIElement is thread-safe
/// to pass around, only slow to ask.
struct MenuItemHandle: Hashable, @unchecked Sendable {
    let element: AnyObject
    init(_ element: AnyObject) { self.element = element }
    static func == (a: Self, b: Self) -> Bool { CFEqual(a.element, b.element) }
    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
}

struct MenuExtrasTimeout: Error {}

extension MenuExtrasReading {
    /// Off the main thread, since a busy app can take its timeout to answer; the task says whether it took.
    func pressOffMain(_ item: MenuApps.Item) -> Task<Bool, Never> {
        Task.detached(priority: .userInitiated) { press(item.handle) }
    }
}

/// Other apps' menu bar items through Accessibility, behind a protocol so tests use a fake tree.
protocol MenuExtrasReading: Sendable {
    /// Called on the main thread: NSWorkspace updates its running apps there, and a read off it raced that update into
    /// a freed app (card agent-bo-95423303).
    func running() -> [MenuExtrasApp]
    /// The app's items, nil when it has no menu bar items; throws when the app did not answer in time.
    func items(of pid: pid_t) throws -> [MenuExtrasRaw]?
    func press(_ handle: MenuItemHandle) -> Bool
    /// The item's frame now, as `MenuExtrasRaw.frame`, read again while MenuItemOpener moves it.
    func frame(of handle: MenuItemHandle) -> CGRect?
    /// The item's own menu as Accessibility shows it closed, for Pilot to draw (MenuApps.press); empty when it shows none.
    func menu(of handle: MenuItemHandle) -> [MenuItemNode]
    /// Presses the item at `path` inside the item's menu, never the item itself.
    func press(_ path: [String], in handle: MenuItemHandle) -> Bool
    /// The items MenuBarAgent (`agent`) hosts for other apps, by owning pid: macOS 27.2 gives no app an AXExtrasMenuBar.
    /// Throws when MenuBarAgent did not answer in time.
    func hosted(by agent: pid_t) throws -> [pid_t: [MenuExtrasRaw]]
}

extension MenuExtrasReading {
    func hosted(by agent: pid_t) -> [pid_t: [MenuExtrasRaw]] { [:] }
    func frame(of handle: MenuItemHandle) -> CGRect? { nil }
    func menu(of handle: MenuItemHandle) -> [MenuItemNode] { [] }
    func press(_ path: [String], in handle: MenuItemHandle) -> Bool { false }
}

/// The real tree: each app's AXExtrasMenuBar, else MenuBarAgent's bar on macOS 27.2 (`hosted`) (top bar spike, vault
/// note Projects/Pilot/Top bar spike.md). Pilot never moves or hides another app's item; it pictures one only with Show
/// exact menu bar items on (MenuItemPictures, ADR 0012); a press is AXPress on the item, never a synthesized click or
/// keystroke (ADR 0001).
struct AXMenuExtras: MenuExtrasReading {
    /// Which bar it reads: other apps' items (AXExtrasMenuBar), or an app's own menus (AXMenuBar, AppMenus).
    var bar = "AXExtrasMenuBar"
    /// Description and help read too; an app's own menus are named by their title alone, one ask each.
    var details = true

    /// Each app's activation policy, asked once per app rather than at every scan.
    let policies = PolicyCache()

    /// Background daemons (activation policy prohibited) own no menu bar items and are never asked.
    func running() -> [MenuExtrasApp] {
        policies.allowed(NSWorkspace.shared.runningApplications, pid: \.processIdentifier, ask: \.activationPolicy).map {
            MenuExtrasApp(pid: $0.processIdentifier, name: $0.localizedName ?? $0.bundleIdentifier ?? "?", bundleId: $0.bundleIdentifier)
        }
    }

    /// The timeout is per element (AXUIElementSetMessagingTimeout), so the bar and each item get it too: a hung app
    /// costs half a second per ask, never the default 6 s.
    func items(of pid: pid_t) throws -> [MenuExtrasRaw]? {
        // Never Pilot's own, as AXMenu.menuBar.
        guard pid != getpid(), let bar = try Self.copy(AXUIElementCreateApplication(pid), bar),
              let items = try Self.copy(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement], !items.isEmpty else { return nil }
        return try items.map(raw)
    }

    private func raw(_ item: AXUIElement) throws -> MenuExtrasRaw {
        MenuExtrasRaw(title: try Self.copy(item, kAXTitleAttribute) as? String,
                      description: details ? try Self.copy(item, kAXDescriptionAttribute) as? String : nil,
                      help: details ? try Self.copy(item, kAXHelpAttribute) as? String : nil, handle: MenuItemHandle(item),
                      frame: details ? try Self.frame(item) : nil,
                      identifier: details ? try Self.copy(item, kAXIdentifierAttribute) as? String : nil)
    }

    /// macOS 27.2 draws every app's items in MenuBarAgent's bar windows: each item a group there, its child the owning
    /// app's own button (that app's pid, AXPress). One bar's buttons are read, the main display's first (its origin is
    /// Accessibility's 0,0), as each screen's bar may host its own copy; a group holding the app's whole AXApplication
    /// (another screen's bar) is never walked. An app's items keep their order across the bar. macOS's own items there
    /// (Control Centre, the clock, Screen Mirroring, Audio and Video Controls while the mic or camera runs; each a
    /// com.apple.menuextra identifier) are listed as MenuBarAgent's, whichever process owns them, and never end the
    /// search for the apps' buttons: every bar window holds them, but only one holds the buttons (2026-12-08).
    func hosted(by agent: pid_t) throws -> [pid_t: [MenuExtrasRaw]] {
        guard bar == "AXExtrasMenuBar",
              let windows = try Self.copy(AXUIElementCreateApplication(agent), kAXWindowsAttribute) as? [AXUIElement] else { return [:] }
        let children = { (element: AXUIElement) throws in try Self.copy(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
        let main = windows.filter { (try? Self.frame($0))?.origin == .zero }
        var buttons: [(pid_t, AXUIElement)] = [], system: [AXUIElement] = []
        for window in main + windows where buttons.isEmpty || system.isEmpty {
            var found: [(pid_t, AXUIElement)] = [], extras: [AXUIElement] = []
            // macOS's own items are looked for in the window too, not only in its groups: which one holds them is unverified.
            let top = try children(window)
            for (index, item) in try (top + top.flatMap(children)).enumerated() {
                var pid: pid_t = 0
                // Never Pilot's own button: read off the main thread, it would run AppKit in-process there (T59).
                guard AXUIElementGetPid(item, &pid) == .success, pid != getpid(),
                      let role = (try? Self.copy(item, kAXRoleAttribute)) as? String, ["AXButton", "AXMenuBarItem"].contains(role) else { continue }
                if role == "AXMenuBarItem", ((try? Self.copy(item, kAXIdentifierAttribute)) as? String)?.hasPrefix(MenuApps.systemExtra) == true {
                    extras.append(item)
                } else if pid != agent, index >= top.count {
                    found.append((pid, item))
                }
            }
            if buttons.isEmpty { buttons = found }
            if system.isEmpty { system = extras }
        }
        var hosted: [pid_t: [MenuExtrasRaw]] = [:]
        for (pid, item) in buttons + system.map({ (agent, $0) }) {
            guard let raw = try? raw(item) else { continue }
            hosted[pid, default: []].append(raw)
        }
        return hosted.mapValues { $0.sorted { ($0.frame?.minX ?? 0) < ($1.frame?.minX ?? 0) } }
    }

    func frame(of handle: MenuItemHandle) -> CGRect? { try? Self.frame(handle.element as! AXUIElement) }

    /// The element's position and size, two asks.
    private static func frame(_ element: AXUIElement) throws -> CGRect? {
        guard let position = try copy(element, kAXPositionAttribute), let size = try copy(element, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    /// One attribute within 0.5 s: nil when the element lacks it, a throw when the app did not answer in time.
    private static func copy(_ element: AXUIElement, _ attribute: String) throws -> AnyObject? {
        AXUIElementSetMessagingTimeout(element, 0.5)
        var value: AnyObject?
        switch AXUIElementCopyAttributeValue(element, attribute as CFString, &value) {
        case .success: return value
        case .cannotComplete: throw MenuExtrasTimeout()
        default: return nil
        }
    }

    func press(_ handle: MenuItemHandle) -> Bool {
        let item = handle.element as! AXUIElement
        AXUIElementSetMessagingTimeout(item, 1)
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }

    func menu(of handle: MenuItemHandle) -> [MenuItemNode] { AXMenuItems.read(menu: handle.element as! AXUIElement) }

    func press(_ path: [String], in handle: MenuItemHandle) -> Bool {
        let item = handle.element as! AXUIElement
        var pid: pid_t = 0
        // The whole app's timeout, so the walk's menu items wait 1 s too, never AX's default 6 s.
        if AXUIElementGetPid(item, &pid) == .success { AXUIElementSetMessagingTimeout(AXUIElementCreateApplication(pid), 1) }
        AXUIElementSetMessagingTimeout(item, 1)
        return AXMenu.press(path, under: item)
    }
}

/// Which running apps are background daemons, by pid (2026-10-10, idle CPU): each activation policy ask is a round trip
/// to LaunchServices, and asking every running app held the main thread 25 to 50 ms at each scan, at each launch or
/// quit. Answers are kept while their app runs and all asked afresh every `life`, so an app that changes its
/// policy is followed. Used on the main thread only, as `running` is.
final class PolicyCache: @unchecked Sendable {
    nonisolated static let life: TimeInterval = 300
    private var prohibited: [pid_t: Bool] = [:]
    private var since: Date
    private let now: () -> Date
    init(now: @escaping () -> Date = Date.init) { self.now = now; since = now() }

    /// `apps` less the daemons, asking only the apps not seen before; a gone app's pid, reused, is asked afresh.
    func allowed<App>(_ apps: [App], pid: (App) -> pid_t, ask: (App) -> NSApplication.ActivationPolicy) -> [App] {
        if now().timeIntervalSince(since) >= Self.life { prohibited = [:]; since = now() }
        var kept: [pid_t: Bool] = [:]
        let allowed = apps.filter { app in
            let id = pid(app), daemon = prohibited[id] ?? (ask(app) == .prohibited)
            kept[id] = daemon
            return !daemon
        }
        prohibited = kept
        return allowed
    }
}

/// The menu bar apps module (card agent-bo-95422853): every other app's menu bar items, by the app's icon and name,
/// read off the main thread, several apps at once, while the module shows, again when an app launches or quits (KVO on
/// runningApplications, since NSWorkspace's notifications never arrive for menu-bar-only apps, AppWatcher) and when the
/// pointer comes over them, at most once per `hoverGap`, and when the panel opens; one scan at a time. No poll (Sven, 2026-10-10: a 30 s scan of every app was idle CPU), so an
/// item a running app adds shows at the next hover, but for macOS's privacy item: the mic or a camera starting or
/// stopping scans again (`captureChanged`). Each scan ends by picturing the items afresh, with Show exact menu bar
/// items on (MenuItemPictures). A click presses the item itself; from the panel its menu opens under the panel's cell
/// (`press(_:under:)`), except a MenuBarAgent item's (macOS 27.2), which opens where it sits. An app that does not answer
/// in time keeps what it last listed.
@Observable @MainActor
final class MenuApps {
    struct Item: Equatable {
        let label: String
        let handle: MenuItemHandle
        /// Where it sits in the macOS menu bar (MenuExtrasRaw.frame).
        var frame: CGRect? = nil
        /// MenuBarAgent's (macOS 27.2): Accessibility shows its menu only open and no room moves it (Sven's clicks on
        /// 1.0.2 test build 4 logged 0 menu items read closed and landed false for each), so it opens where it sits.
        var hosted = false
        /// Its AXIdentifier (MenuExtrasRaw.identifier).
        var identifier: String? = nil
        /// A macOS privacy item shown while the camera or mic is in use (`privacy`): never in the panel, the indicators
        /// press it.
        var isPrivacy: Bool { identifier.map(MenuApps.privacy.contains) ?? false }
    }
    struct Entry: Equatable {
        let app: MenuExtrasApp
        let items: [Item]
    }

    private(set) var list: [Entry] = []
    /// Whether the Other apps panel shows (spec dropdown-panel), the one place the items are pictured (ADR 0012).
    var isPanelOpen = false
    /// Each app's news (spec dropdown-panel T5), by bundle id, else by name: its Dock badge, else its unread bell rows.
    /// Read at the panel's open, a hover, a launch or quit and each bell change; never polled.
    var news: [String: OtherAppsPanel.News] = [:]

    func news(for app: MenuExtrasApp) -> OtherAppsPanel.News { news[app.bundleId ?? app.name] ?? .none }
    /// The items as macOS draws them, with Show exact menu bar items on.
    @ObservationIgnored let pictures: MenuItemPictures
    /// Opens an item's menu under the panel's cell.
    @ObservationIgnored let opener: MenuItemOpener
    /// Draws an item's menu under the panel's cell and returns once it closes; a pick hands back its title path.
    typealias ShowMenu = @MainActor ([MenuItemNode], NSView, @escaping ([String]) -> Void) -> Void
    @ObservationIgnored private let showMenu: ShowMenu
    @ObservationIgnored private let reader: any MenuExtrasReading
    @ObservationIgnored private let ownPid: pid_t
    @ObservationIgnored private var launches: AnyObject?
    /// Calls back at each launch or quit for as long as what it returns is kept; the tests' never calls.
    @ObservationIgnored private let watchLaunches: (@escaping @Sendable () -> Void) -> AnyObject
    @ObservationIgnored private var scanning = false
    /// When the last scan ended, so a pointer passing to and fro scans once per `hoverGap`.
    @ObservationIgnored private var scanned = Date.distantPast
    @ObservationIgnored private let now: () -> Date
    nonisolated static let hoverGap: TimeInterval = 10
    /// A refresh asked for during a scan, run once that scan ends, so a launch or a hover is never missed.
    @ObservationIgnored private var again = false

    /// Whether an app records from the mic, and whether a camera runs.
    struct Capturing: Equatable {
        var mic = false
        var camera = false
    }
    /// What runs now, as last read: the top bar's indicators (`indicators`).
    private(set) var capturing = Capturing()
    @ObservationIgnored private let readCapturing: @MainActor () -> Capturing
    /// Calls back at each change of the mic's or the cameras' use (StatusLights' listeners: nothing polls); the tests' never call.
    @ObservationIgnored private let watchCapture: @MainActor (@escaping @MainActor () -> Void) -> [Watch]
    @ObservationIgnored private var captureWatches: [Watch] = []
    /// macOS adds or takes its privacy item a moment after the device starts or stops (how long is unmeasured), so a
    /// change scans at once and again after each of these waits (1, 3 and 6 s in), until the privacy items change.
    nonisolated static let privacyLags: [Duration] = [.zero, .seconds(1), .seconds(2), .seconds(3)]
    @ObservationIgnored private var following: Task<Void, Never>?
    /// The com.apple.menuextra identifiers the last scan found, logged when they change.
    @ObservationIgnored private var systemSeen: [String] = []
    /// What the last scan read of MenuBarAgent's bar windows (`refresh`), logged when it changes.
    @ObservationIgnored private var agentRead = ""

    init(reader: any MenuExtrasReading = SandboxMenuExtras.standIn ?? AXMenuExtras(), ownPid: pid_t = ProcessInfo.processInfo.processIdentifier,
         pictures: MenuItemPictures = MenuItemPictures(),
         opener: MenuItemOpener? = nil, now: @escaping () -> Date = Date.init,
         showMenu: @escaping ShowMenu = { BarMenu.show(appMenu: $0, under: $1, pick: $2) },
         watchLaunches: @escaping (@escaping @Sendable () -> Void) -> AnyObject = { changed in
             NSWorkspace.shared.observe(\.runningApplications) { _, _ in changed() }
         },
         readCapturing: @escaping @MainActor () -> Capturing = {
             Capturing(mic: !StatusLights.micInUse().apps.isEmpty, camera: StatusLights.cameraInUse())
         },
         watchCapture: @escaping @MainActor (@escaping @MainActor () -> Void) -> [Watch] = { changed in
             [StatusLights.watchMic(changed), StatusLights.watchCamera(changed)].compactMap { $0 }
         }) {
        self.reader = reader
        self.now = now
        self.watchLaunches = watchLaunches
        self.readCapturing = readCapturing
        self.watchCapture = watchCapture
        self.pictures = pictures
        self.opener = opener ?? MenuItemOpener(reader: reader)
        self.showMenu = showMenu
        self.ownPid = ownPid
    }

    /// macOS's own items that do nothing from Pilot's bar, left out of the list (Sven on build 60: "essentially useless as
    /// theyre like menubar only items"): Control Centre's own button and its clock, which Pilot's Clock item is instead.
    nonisolated static let menuBarOnly: Set<String> = ["com.apple.menuextra.controlcenter", "com.apple.menuextra.clock"]
    /// macOS 27 moved that button and the clock to MenuBarAgent, which gives them no name and none of those identifiers:
    /// Sven's clicks on both on build 66 logged "other apps: MenuBarAgent pid 35024" (P44). On macOS 27.2 its bar windows
    /// name them and give their identifiers (`hosted`), and those are read first.
    nonisolated static let menuBarAgent = "com.apple.MenuBarAgent"
    /// macOS's items that show only while the camera or mic is in use, by identifier, with the symbol each draws as: read
    /// live on macOS 27.2 with the mic in use (2026-12-08), "Audio and Video Controls" in MenuBarAgent's bar windows,
    /// gone once it stopped. Others (screen recording) are not known yet, so they show in the panel under their own
    /// name, and each scan logs the com.apple.menuextra identifiers it found.
    nonisolated static let privacy: Set<String> = ["com.apple.menuextra.audiovideo"]
    /// What a camera in use draws as.
    nonisolated static let cameraSymbol = "video.fill"
    /// The identifiers macOS's own menu bar items carry.
    nonisolated static let systemExtra = "com.apple.menuextra."

    /// The privacy items in use now, each its own entry in list order: kept out of the panel; an indicator's click
    /// presses the first (`privacyItem`).
    var inUse: [Entry] {
        list.flatMap { entry in entry.items.filter(\.isPrivacy).map { Entry(app: entry.app, items: [$0]) } }
    }

    /// One privacy indicator the top bar draws: the mic or the camera in use, macOS's colour for it.
    struct Indicator: Equatable {
        let symbol: String
        let label: String
        /// Its Privacy & Security pane, where a click goes when macOS's own item was not read.
        let pane: String
        let camera: Bool
    }

    /// The mic and the camera in use, each its own indicator, drawn from Pilot's own listeners (`capturing`). Drawing
    /// them from macOS's Audio and Video Controls item alone showed nothing on Sven's Mac in a Zoom call (2026-12-10):
    /// Accessibility never listed that item there, though macOS drew it.
    var indicators: [Indicator] {
        var all: [Indicator] = []
        if capturing.mic {
            all.append(Indicator(symbol: "mic.fill", label: "Microphone in use", pane: "com.apple.preference.security?Privacy_Microphone", camera: false))
        }
        if capturing.camera {
            all.append(Indicator(symbol: Self.cameraSymbol, label: "Camera in use", pane: StatusLights.cameraPane, camera: true))
        }
        return all
    }

    /// macOS's Audio and Video Controls, when Accessibility listed it: an indicator's click opens it where it sits.
    var privacyItem: Entry? { inUse.first }

    /// The panel's apps: the list less its privacy items, an app left with none dropped.
    var folded: [Entry] {
        list.compactMap { entry in
            let rest = entry.items.filter { !$0.isPrivacy }
            return rest.isEmpty ? nil : Entry(app: entry.app, items: rest)
        }
    }

    /// The app's items Pilot's bar lists: never a `menuBarOnly` one, nor a MenuBarAgent item with no name to show.
    nonisolated static func shown(_ raws: [MenuExtrasRaw], of app: MenuExtrasApp) -> [MenuExtrasRaw] {
        raws.filter { raw in
            !menuBarOnly.contains(raw.identifier ?? "")
                && !(app.bundleId == menuBarAgent && name(raw) == nil)
        }
    }

    /// Description first (Control Centre's items carry their name there), then title, help; else the app's name.
    nonisolated static func label(_ raw: MenuExtrasRaw, app: String) -> String { name(raw) ?? app }

    nonisolated static func name(_ raw: MenuExtrasRaw) -> String? {
        [raw.description, raw.title, raw.help].compactMap { $0 }.first { !$0.isEmpty }
    }

    func refresh() async {
        guard !scanning else { again = true; return }
        scanning = true
        defer {
            scanning = false
            scanned = now()
            if again { again = false; refreshSoon() }
        }
        let reader = reader, previous = list
        let apps = reader.running().filter { $0.pid != ownPid }
        let agent = apps.first { $0.bundleId == Self.menuBarAgent }?.pid
        let (fresh, read) = await Task.detached(priority: .utility) {
            // macOS 27.2: the apps' items are MenuBarAgent's, read once for every app that gives none of its own; when
            // MenuBarAgent does not answer in time, those apps keep what they last listed.
            let hosted = Result { try agent.map(reader.hosted) ?? [:] }
            let entries = Entries(count: apps.count)
            DispatchQueue.concurrentPerform(iterations: apps.count) { i in
                let app = apps[i]
                do {
                    // MenuBarAgent's own bar names nothing (P44), so its bar windows' items (`hosted`) win; it keeps
                    // its own bar only when those did not answer.
                    let fromAgent = app.pid == agent ? (try? hosted.get())?[app.pid] : nil
                    let own = fromAgent == nil ? try reader.items(of: app.pid) : nil
                    entries.set(i, try (fromAgent ?? own ?? hosted.get()[app.pid]).flatMap { raws in
                        let shown = MenuApps.shown(raws, of: app)
                        return shown.isEmpty ? nil : Entry(app: app, items: shown.map {
                            Item(label: MenuApps.label($0, app: app.name), handle: $0.handle, frame: $0.frame, hosted: own == nil,
                                 identifier: $0.identifier)
                        })
                    })
                } catch {
                    entries.set(i, previous.first { $0.app.pid == app.pid })
                }
            }
            // What MenuBarAgent's bar windows gave, macOS's own identifiers before `shown` filters them: why the
            // privacy item is or is not listed (Sven's Mac logged none of them in a Zoom call, 2026-12-10).
            let read: String
            switch (agent, hosted) {
            case (nil, _): read = "no MenuBarAgent"
            case (_, .failure): read = "MenuBarAgent did not answer"
            case (let agent?, .success(let all)):
                let ids = (all[agent] ?? []).compactMap(\.identifier).filter { $0.hasPrefix(MenuApps.systemExtra) }
                read = "MenuBarAgent hosts \(all.count) apps, its own \(ids.isEmpty ? "none" : ids.joined(separator: ", "))"
            }
            return (entries.all, read)
        }.value
        if agentRead != read {
            agentRead = read
            tblog.notice("other apps: \(read, privacy: .public)")
        }
        if fresh != list { list = fresh }
        // macOS's own items by identifier, so Sven's call names any privacy item not yet in `privacy`.
        let system = fresh.flatMap(\.items).compactMap(\.identifier).filter { $0.hasPrefix(Self.systemExtra) }
        if system != systemSeen {
            systemSeen = system
            tblog.notice("other apps: macOS items \(system.joined(separator: ", "), privacy: .public)")
        }
        // Pictured only for the open panel, the one place they are drawn.
        if isPanelOpen { await pictures.refresh(list.flatMap(\.items)) }
    }

    /// The concurrent reads' results, each in its app's slot.
    private final class Entries: @unchecked Sendable {
        private var slots: [Entry?]
        private let lock = NSLock()
        init(count: Int) { slots = Array(repeating: nil, count: count) }
        func set(_ i: Int, _ entry: Entry?) { lock.withLock { slots[i] = entry } }
        var all: [Entry] { lock.withLock { slots.compactMap { $0 } } }
    }

    /// Presses the item where it sits; with `under`, its app's pid and the panel's cell clicked, its menu opens under
    /// that: Pilot's own native menu of the item's items as Accessibility shows them closed, a pick AXPress on the item
    /// by its title path, as App menus draw the front app's (build 21). macOS hangs an app's own menu only under where the
    /// item sits in its own bar, and Pilot cannot put its room right of the other apps' items there to move one (Sven on
    /// build 43: an app's menu still opened at the screen's right edge), so only an item with no menu to read (a popover,
    /// a menu made as it opens) goes to MenuItemOpener. A `hosted` item is pressed where it sits at once: neither works
    /// for it, and the opener's room only cost a wait and a jump in the bar.
    @discardableResult
    func press(_ item: Item, under target: (pid: pid_t, view: NSView)? = nil) -> Task<Bool, Never> {
        if target != nil, item.hosted { tblog.notice("other apps: \(item.label, privacy: .public) is MenuBarAgent's, pressed where it sits") }
        guard let target, !item.hosted, let x = target.view.screenFrame?.minX else { return reader.pressOffMain(item) }
        let reader = reader, handle = item.handle, label = item.label
        return Task {
            let nodes = await Task.detached(priority: .userInitiated) { reader.menu(of: handle) }.value
            tblog.notice("other apps: \(label, privacy: .public) pid \(target.pid): \(nodes.count) menu items read closed")
            guard !nodes.isEmpty else { return await opener.open(item, of: target.pid, under: x).value }
            let showMenu = showMenu
            await BarMenu.fromRunLoop {
                showMenu(nodes, target.view) { path in
                    Task.detached(priority: .userInitiated) {
                        let took = reader.press(path, in: handle)
                        // Never the item's title: an app's menu may name an account.
                        tblog.notice("other apps: \(label, privacy: .public) picked an item \(path.count) deep, took \(took)")
                    }
                }
            }
            return true
        }
    }

    /// The module shows: list now and follow launches and quits.
    func start() {
        guard launches == nil else { return }
        capturing = readCapturing()
        refreshSoon()
        launches = watchLaunches { [weak self] in Task { @MainActor in self?.refreshSoon() } }
        captureWatches = watchCapture { [weak self] in self?.captureChanged() }
    }

    func stop() {
        launches = nil
        captureWatches.forEach { $0.cancel() }
        captureWatches = []
        following?.cancel()
        following = nil
    }

    /// The mic or a camera started or stopped for some app: list afresh now and once macOS has put up or taken down its
    /// privacy item. Any other audio change (a process that only plays) changes nothing and asks nothing.
    private func captureChanged() {
        let now = readCapturing()
        guard now != capturing, launches != nil else { return }
        capturing = now
        let before = inUse.map { $0.items[0].handle }
        following?.cancel()
        following = Task { [weak self] in
            for lag in Self.privacyLags {
                try? await Task.sleep(for: lag)
                guard let self, !Task.isCancelled, launches != nil else { return }
                await refresh()
                if inUse.map({ $0.items[0].handle }) != before { break }
            }
            guard let self, !Task.isCancelled else { return }
            // What Sven's QA leaves behind: what the listeners read, and whether macOS's own item was listed.
            let listed = systemSeen.joined(separator: ", ")
            tblog.notice("other apps: capture mic \(now.mic) camera \(now.camera), macOS privacy items \(self.inUse.count), macOS items \(listed, privacy: .public); \(self.agentRead, privacy: .public)")
        }
    }

    /// The pointer came over the apps: list them afresh while followed, unless a scan is under way or just ended.
    func hovered() {
        guard launches != nil, !scanning, now().timeIntervalSince(scanned) >= Self.hoverGap else { return }
        refreshSoon()
    }

    /// The panel opened: list and picture the items afresh, whatever the hover gap, as a click asked for them. A scan
    /// under way pictures them as it ends; one just ended (the hover before the click) leaves only the picturing.
    func opened() {
        guard launches != nil, !scanning else { return }
        if now().timeIntervalSince(scanned) < 1 { Task { await pictures.refresh(list.flatMap(\.items)) } } else { refreshSoon() }
    }

    /// Whether an item opens where it sits in the macOS menu bar rather than under the panel (`Item.hosted`).
    var opensInPlace: Bool { list.contains { $0.items.contains(where: \.hosted) } }

    /// Following launches: the module shows.
    var isFollowing: Bool { launches != nil }

    /// The panel's apps (`folded`) as its model reads them, each `order` its place in `folded`, with each app's news.
    func panelApps(news: (MenuExtrasApp) -> OtherAppsPanel.News = { _ in .none }) -> [OtherAppsPanel.App] {
        folded.enumerated().map { i, entry in
            OtherAppsPanel.App(name: entry.app.name, bundleId: entry.app.bundleId, order: i, items: entry.items.map(\.label), news: news(entry.app))
        }
    }

    private func refreshSoon() { Task { await refresh() } }
}
