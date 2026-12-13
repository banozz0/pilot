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
            Picker("Opens as", selection: Binding(get: { settings.mode }, set: { mode in
                settings.mode = mode
                if mode == "popover" { settings.multipleWindows = false }  // one page, under its menu-bar item
            })) {
                Text("Window").tag("window")
                Text("Menu-bar popover").tag("popover")
            }
            if settings.mode == "popover" {
                Text("No Dock icon: its menu-bar item, or a Pilot key bound to it, shows and hides it.")
                    .font(.caption).foregroundStyle(Theme.muted)
            }
            Picker("Sleep", selection: $settings.sleepAfter) {
                ForEach(Self.waits, id: \.minutes) { Text($0.title).tag($0.minutes) }
                if !Self.waits.contains(where: { $0.minutes == settings.sleepAfter }) {
                    Text("After \(settings.sleepAfter) min").tag(settings.sleepAfter)
                }
            }
            Text(IdlePolicy.summary(sleepAfter: settings.sleepAfter, mayNotify: mayNotify))
                .font(.caption).foregroundStyle(Theme.muted)
            HStack {
                TextField("Another account", text: $label, prompt: Text("Work"))
                Button(adding ? "Adding…" : "Add account", action: addAccount)
                    .disabled(adding || label.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("The same site again, with its own logins, as \(Accounts.name(copying: app, label: label.trimmingCharacters(in: .whitespaces).isEmpty ? "Work" : label)).")
                .font(.caption).foregroundStyle(Theme.muted)
            if let added { Text(added).font(.caption) }
            if let error { Text(error).font(.caption).foregroundStyle(Theme.red) }
        }
        .task(id: app.bundleID) {
            mayNotify = UserDefaults(suiteName: app.bundleID).map { NotificationDecisions(defaults: $0).decision == .allowed } ?? false
        }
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
                let built = try await WebAppStamper.install(spec, into: folder)
                alog.notice("web app account built: \(spec.bundleID, privacy: .public)")
                added = "Done: \(built.lastPathComponent), with logins of its own."
                label = ""
            } catch {
                self.error = "Not added: \(String(describing: error))"
            }
        }
    }
}
