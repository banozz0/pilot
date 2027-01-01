import SwiftUI
import WebApps

/// A web app's page, Modes (spec pilot-web-apps T5–T7): window or menu-bar popover, sleep, another account.
/// The page (WebAppPage, lane A) owns the settings and their saving; this edits them through the binding. Another
/// account is an action of its own: it stamps a new app at once, as Create app does.
struct WebAppModesSection: View {
    let app: InstalledWebApp
    @Binding var settings: WebAppSettings
    @State private var label = ""
    @State private var adding = false
    @State private var added: String?
    @State private var error: String?

    /// Sleep's choices: minutes, 0 never, -1 automatic.
    private static let waits: [(minutes: Int, title: String)] = [
        (-1, "Automatic"), (5, "After 5 min"), (15, "After 15 min"), (30, "After 30 min"), (60, "After 1 hour"), (0, "Never"),
    ]

    /// Whether Sven let this site notify, as the app itself keeps it: Automatic keeps such an app awake. Read once.
    @State private var mayNotify = false

    var body: some View {
        Section("Modes") {
            LabeledContent {
                Picker("Opens as", selection: Binding(get: { settings.mode }, set: { mode in
                    settings.mode = mode
                    if mode == "popover" { settings.multipleWindows = false }  // one page, under its menu-bar item
                })) {
                    Text("Window").tag("window")
                    Text("Menu-bar popover").tag("popover")
                }
                .labelsHidden().fixedSize()
            } label: {
                WebAppInfoLabel(title: "Opens as", info: Self.modeInfo)
            }
            LabeledContent {
                Picker("Sleep", selection: $settings.sleepAfter) {
                    ForEach(Self.waits, id: \.minutes) { Text($0.title).tag($0.minutes) }
                    if !Self.waits.contains(where: { $0.minutes == settings.sleepAfter }) {
                        Text("After \(settings.sleepAfter) min").tag(settings.sleepAfter)
                    }
                }
                .labelsHidden().fixedSize()
            } label: {
                WebAppInfoLabel(title: "Sleep", info: Self.sleepInfo)
            }
            Text(IdlePolicy.summary(sleepAfter: settings.sleepAfter, mayNotify: mayNotify))
                .font(.caption).foregroundStyle(Theme.muted)
            LabeledContent {
                HStack {
                    TextField("Another account", text: $label, prompt: Text("Work")).labelsHidden()
                    Button(adding ? "Adding…" : "Add account", action: addAccount)
                        .disabled(adding || label.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } label: {
                WebAppInfoLabel(title: "Another account", info: accountInfo)
            }
            if let added { Text(added).font(.caption) }
            if let error { Text(error).font(.caption).foregroundStyle(Theme.red) }
        }
        .task(id: app.bundleID) {
            mayNotify = UserDefaults(suiteName: app.bundleID).map { NotificationDecisions(defaults: $0).decision == .allowed } ?? false
        }
    }

    static let modeInfo = "Window gives you an app with its own windows and Dock icon. Menu-bar popover shows one page under a menu-bar item, "
        + "without a Dock icon or a place in ⌘Tab. Click the item, or press a Pilot key bound to the app, to show or hide it."
    static let sleepInfo = "How long the app can stay hidden before it sleeps. Its pages then close to free up memory, and each one "
        + "loads again when you show it. A sleeping app shows no badges or alerts, so Automatic keeps a site awake if it may notify you."

    /// Names the copy the label makes, so the ⓘ says what Add account will build.
    private var accountInfo: String {
        let typed = label.trimmingCharacters(in: .whitespaces)
        return "Makes the same site again as a second app, \(Accounts.name(copying: app, label: typed.isEmpty ? "Work" : typed)), with "
            + "its own logins. That way you can stay signed in to two accounts at once, like work and personal."
    }

    private func addAccount() {
        adding = true
        added = nil
        error = nil
        Task {
            defer { adding = false }
            do {
                let folder = app.location.deletingLastPathComponent()
                let spec = try Accounts.checked(copying: app, label: label, in: folder)
                let built = try await InstallModule.newWebApp { try await WebAppStamper.install(spec, into: folder) }
                alog.notice("web app account built: \(spec.bundleID, privacy: .public)")
                added = "Done. \(built.lastPathComponent) has its own logins."
                label = ""
            } catch {
                self.error = "Not added: \(String(describing: error))"
            }
        }
    }
}
