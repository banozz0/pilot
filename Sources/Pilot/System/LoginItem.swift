import Observation
import PilotCore
import ServiceManagement

/// Pilot's login item (story 40, card agent-bo-95422770): SMAppService.mainApp, registered or unregistered to match the
/// Launch at login setting at launch and on each change. The service is a seam: tests never touch the real login items.
@Observable @MainActor
final class LoginItem {
    struct Service {
        /// Asks another process, so a page reads it off the main thread (`read`).
        var status: @Sendable () -> LaunchAtLogin.Status
        var register: () throws -> Void
        var unregister: () throws -> Void

        static var live: Service { Service(status: {
            switch SMAppService.mainApp.status {
            case .enabled: .enabled
            case .requiresApproval: .requiresApproval
            case .notFound: .notFound
            default: .notRegistered
            }
        }, register: { try SMAppService.mainApp.register() }, unregister: { try SMAppService.mainApp.unregister() }) }

        /// For a Pilot that does not own the login item (LaunchAtLogin.owns): reads it, never changes it.
        static var handsOff: Service {
            let refused = { throw LoginItemRefused() }
            return Service(status: live.status, register: refused, unregister: refused)
        }
    }

    struct LoginItemRefused: LocalizedError {
        var errorDescription: String? { "Only an installed Pilot can open at login. This copy isn't installed, so it changes nothing." }
    }

    /// A launch probe (off-until-onboarding T4) shares the bundle id's login item with the installed Pilot: hands off.
    static let shared: LoginItem = {
        if PilotFolder.readOnly { return LoginItem(service: .handsOff, main: { await SettingsMirror.shared.loginItem() }) }
        let owns = LaunchAtLogin.owns(bundlePath: Bundle.main.bundlePath, debugBuild: isDebugBuild, environment: ProcessInfo.processInfo.environment)
        return LoginItem(service: owns && !LaunchProbe.isOn ? .live : .handsOff)
    }()
    #if DEBUG
    private static let isDebugBuild = true
    #else
    private static let isDebugBuild = false
    #endif

    @ObservationIgnored private let service: Service
    /// In the settings process, the main app's word on its login item (`status --part loginItem`, empty without an answer):
    /// the item is the main app's alone, which registers it as the setting reaches it. Nil in the main app.
    @ObservationIgnored private let main: (@MainActor () async -> [String: JSONValue])?
    /// Read live, so an approval given in System Settings shows at onboarding's next check.
    var status: LaunchAtLogin.Status { mainStatus ?? service.status() }
    /// `status` for a page: read off the main thread, as the read waits for another process (a fifth of a second each time the
    /// Pilot page drew, with no answer from the main app yet).
    func read() async -> LaunchAtLogin.Status {
        if let main {
            let said = await main()
            // A later ask has its own answer.
            if !said.isEmpty, !Task.isCancelled { adopt(said) }
            if let mainStatus { return mainStatus }
        }
        let asked = wanted
        let now = await Task.detached { [status = service.status] in status() }.value
        // What the last press asked for is so after all (an approval in System Settings): its failure is over. Not by an
        // answer from before that press.
        if problem != nil, asked == wanted, LaunchAtLogin.step(wanted: wanted, status: now) == nil { problem = nil }
        return now
    }
    /// The last register or unregister failure, shown on Settings › General.
    private(set) var problem: String?
    /// What the last press or launch asked for, which `problem` is about.
    @ObservationIgnored private var wanted = false
    /// The main app's login item, in the settings process, which registers none (`status --part loginItem`).
    private(set) var mainStatus: LaunchAtLogin.Status?

    /// The settings process's: the main app's status and problem.
    func adopt(_ fields: [String: JSONValue]) {
        guard main != nil else { return }
        let read = fields["status"]?.string.flatMap(LaunchAtLogin.Status.init(rawValue:))
        if read != mainStatus { mainStatus = read }
        let said = fields["problem"]?.string
        if said != problem { problem = said }
    }

    init(service: Service, main: (@MainActor () async -> [String: JSONValue])? = nil) {
        self.service = service
        self.main = main
    }

    func apply(_ wanted: Bool) {
        guard main == nil else { return }
        self.wanted = wanted
        guard let step = LaunchAtLogin.step(wanted: wanted, status: status) else { return problem = nil }
        do {
            try step == .register ? service.register() : service.unregister()
            problem = nil
        } catch {
            problem = error.localizedDescription
            log.error("launch at login: \(String(describing: step), privacy: .public) failed: \(self.problem ?? "", privacy: .public)")
        }
        log.notice("launch at login: \(String(describing: step), privacy: .public), \(self.problem == nil ? "done" : "refused", privacy: .public)")
    }
}
