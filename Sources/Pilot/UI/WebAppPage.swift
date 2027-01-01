import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebApps

/// A web app's own page (spec pilot-web-apps T2–T4): Extras › Web apps opens it on a made app, and its build form is
/// this page in create mode. App (name, address, icon), Window and Behaviour, then lane B's Modes and lane C's Power
/// once the app is made. Nothing is saved until Save: each save quits the app if it runs and stamps it again in place,
/// with its bundle id, and so its logins, kept (WebAppEdit).
struct WebAppPage: View {
    @Environment(\.dismiss) private var dismiss
    /// The app shown, nil while it is being made; replaced by what reads back after each save.
    @State private var app: InstalledWebApp?
    @State private var name: String
    @State private var url: String
    @State private var settings: WebAppSettings
    @State private var icon = WebAppEdit.Icon.keep
    /// The made app's icon, read once and again after each save, not on every redraw.
    @State private var current: NSImage?
    @State private var nameEdited = false
    @State private var working = false
    @State private var said: String?
    @State private var error: String?
    @State private var built: URL?

    /// Create mode, on the link pasted on Extras › Web apps; its name is fetched from the page at once.
    init(link: String = "") {
        _name = State(initialValue: "")
        _url = State(initialValue: link)
        _settings = State(initialValue: WebAppSettings())
    }

    /// A made app's page.
    init(app: InstalledWebApp) {
        _app = State(initialValue: app)
        _name = State(initialValue: app.name)
        _url = State(initialValue: app.url.absoluteString)
        _settings = State(initialValue: app.spec.settings)
        _nameEdited = State(initialValue: true)
        _current = State(initialValue: WebAppStamper.icon(of: app).flatMap(NSImage.init(data:)))
    }

    var body: some View {
        Form {
            appSection
            WebAppWindowSection(settings: $settings)
            WebAppBehaviourSection(settings: $settings)
            if let app {
                WebAppModesSection(app: app, settings: $settings)
                WebAppPowerSection(app: app, settings: $settings)
            } else {
                Section("Not inside web apps") {
                    ForEach(WebAppSpec.limits, id: \.self) { Text($0) }
                    Text(WebAppSpec.unverified).foregroundStyle(Theme.muted)
                }
            }
            if let built {
                Section {
                    HStack {
                        Text("Done: \(built.lastPathComponent) in ~/Applications")
                        Spacer()
                        Button("Open") { NSWorkspace.shared.openApplication(at: built, configuration: .init()) }
                    }
                }
            }
            if let said { Text(said).foregroundStyle(Theme.muted) }
            if let error { Text(error).foregroundStyle(Theme.red) }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .frame(minHeight: 420, idealHeight: 640)
        .onChange(of: url) { if app == nil { built = nil; error = nil } }
        .onAppear { if app == nil, !url.isEmpty { suggestName() } }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(built == nil && !changed ? "Close" : "Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                if app == nil {
                    Button(working ? "Building…" : "Create app", action: create).disabled(working || url.isEmpty || built != nil)
                } else {
                    Button(working ? "Saving…" : "Save", action: save).disabled(working || !changed)
                }
            }
        }
        // After the toolbar, so its buttons keep the system's look too.
        .pilotSheet()
    }

    // MARK: App: name, address, icon

    private var appSection: some View {
        Section {
            TextField("Name", text: Binding(get: { name }, set: { name = $0; nameEdited = true }), prompt: Text("from the page title"))
            LabeledContent {
                TextField("Address", text: $url, prompt: Text("https://x.com")).labelsHidden().onSubmit(suggestName)
            } label: {
                WebAppInfoLabel(title: "Address", info: app == nil ? Self.newAddressInfo : Self.addressInfo)
            }
            LabeledContent("Icon") {
                HStack(spacing: 8) {
                    iconPicture.frame(width: 28, height: 28)
                    Text(iconWords).foregroundStyle(Theme.muted)
                    Menu("Change") {
                        Button("From the site") { icon = .site }
                        Button("Choose…", action: chooseIcon)
                        Button("Remove") { icon = .none }
                        if app != nil, icon != .keep { Divider(); Button("Keep the one it has") { icon = .keep } }
                    }
                    .fixedSize()
                }
            }
        } header: {
            Text("App")
        }
    }

    static let newAddressInfo = "The page the app opens on. The app is only for this site, and its logins stay inside it, separate from your browser."
    static let addressInfo = "The page the app opens on. You can change it to another page of this site, but not to another site, so the app keeps its logins."

    /// The icon the app has, or will have once saved.
    @ViewBuilder private var iconPicture: some View {
        if case .image(let data) = icon, let chosen = NSImage(data: data) {
            Image(nsImage: chosen).resizable().interpolation(.high)
        } else if icon == .keep, let current {
            Image(nsImage: current).resizable().interpolation(.high)
        } else {
            Image(systemName: "globe").resizable().scaledToFit().foregroundStyle(Theme.muted).padding(4)
        }
    }

    private var iconWords: String {
        switch icon {
        case .keep: app == nil ? "From the site" : "As it is"
        case .site: "From the site, fetched on save"
        case .image: "Chosen"
        case .none: "None"
        }
    }

    /// PNG, JPEG, WebP or ICNS; an image is drawn into the app icon shape as a site's is.
    private func chooseIcon() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .webP, .icns]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let file = panel.url else { return }
        Task {
            do throws(WebAppEdit.Refused) {
                icon = try await WebAppEdit.icon(file.path)
                error = nil
            } catch {
                self.error = error.message
            }
        }
    }

    // MARK: Save and create

    /// Something differs from the app as it is.
    private var changed: Bool {
        guard let app else { return false }
        return name != app.name || url != app.url.absoluteString || settings != app.spec.settings || icon != .keep
    }

    private func save() {
        guard let app else { return }
        working = true
        error = nil
        said = nil
        Task {
            defer { working = false }
            do {
                var spec = try WebAppEdit.set("name", name, in: app.spec)
                if url != app.url.absoluteString { spec = try WebAppEdit.address(url, for: spec) }
                spec.settings = settings
                let back = try await WebAppEdit.save(app, as: spec, icon: icon)
                alog.notice("web app edited: \(back.bundleID, privacy: .public)")
                self.app = back
                name = back.name
                url = back.url.absoluteString
                settings = back.spec.settings
                icon = .keep
                current = WebAppStamper.icon(of: back).flatMap(NSImage.init(data:))
                said = "Saved. \(back.name) was built again and kept its logins. Open it to see the change."
            } catch let refused as WebAppEdit.Refused {
                error = refused.message
            } catch {
                self.error = "The app could not be saved: \(String(describing: error))"
                alog.error("web app edit failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Fills the name from the page once the address is entered, unless it was typed by hand.
    private func suggestName() {
        guard app == nil, !nameEdited, let page = URL(string: url), page.host != nil else { return }
        Task {
            let suggested = await WebAppSpec.suggestedName(for: page)
            if !nameEdited { name = suggested }
        }
    }

    private func create() {
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                if name.isEmpty, let page = URL(string: url) { name = await WebAppSpec.suggestedName(for: page) }
                var spec = try WebAppSpec(name: name, url: url)
                spec.settings = settings
                if let problem = WebAppEdit.check(settings) { throw WebAppEdit.Refused(problem) }
                let made = spec
                built = try await InstallModule.newWebApp {
                    switch icon {
                    case .keep, .site: try await WebAppStamper.install(made)
                    case .image(let data): try await Self.stamp(made, icon: data)
                    case .none: try await Self.stamp(made, icon: nil)
                    }
                }
                alog.notice("web app built: \(spec.bundleID, privacy: .public) at \(built?.path ?? "", privacy: .public)")
            } catch let refused as WebAppEdit.Refused {
                error = refused.message
            } catch {
                self.error = "The app could not be built: \(String(describing: error))"
                alog.error("web app build failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Install with the icon chosen here, never fetched; off the main thread (codesign and the keychain lookup block).
    @concurrent private static func stamp(_ spec: WebAppSpec, icon: Data?) async throws -> URL {
        let folder = WebAppStamper.applicationsFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try WebAppStamper.stamp(spec, template: WebAppStamper.bundledTemplate, into: folder, icon: icon,
                                       signingIdentity: SigningIdentity.resolve())
    }
}

/// Window (spec pilot-web-apps T3): the first size, the window top, on top and a dark frame.
struct WebAppWindowSection: View {
    @Binding var settings: WebAppSettings
    private var pilotTop: WindowTop { WebAppWindow.shared.top }

    var body: some View {
        Section {
            LabeledContent {
                Picker("Size", selection: sizeChoice) {
                    ForEach(WindowSize.presets, id: \.id) { preset in
                        Text("\(preset.title) · \(Int(preset.size.width))×\(Int(preset.size.height))").tag(preset.id)
                    }
                    Text("Custom").tag("custom")
                }
                .labelsHidden().fixedSize()
            } label: {
                WebAppInfoLabel(title: "Size", info: Self.sizeInfo)
            }
            if sizeChoice.wrappedValue == "custom" {
                HStack {
                    TextField("Width", value: side(0), format: .number.grouping(.never))
                    Text("×").foregroundStyle(Theme.muted)
                    TextField("Height", value: side(1), format: .number.grouping(.never))
                }
            }
            LabeledContent {
                Picker("Window top", selection: $settings.windowTop) {
                    Text("Use Pilot's setting (\(pilotTop.title))").tag("pilot")
                    ForEach(WindowTop.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                .labelsHidden().fixedSize()
            } label: {
                WebAppInfoLabel(title: "Window top", info: Self.windowTopInfo)
            }
            Toggle("Always on top", isOn: $settings.windowOnTop).toggleStyle(.pilotSwitchRow(info: Self.onTopInfo))
            Toggle("Dark window frame", isOn: $settings.windowDark).toggleStyle(.pilotSwitchRow(info: Self.darkInfo))
        } header: {
            Text("Window")
        }
    }

    static let sizeInfo = "How big the app's first window opens. Once you move or resize it, it opens where you left it."
    static let windowTopInfo = "What sits at the top of this app's window. Use Pilot's setting follows Extras › Web apps. Any other "
        + "pick is only for this app."
    static let onTopInfo = "Keeps the window on top of your other apps, even when you switch away. This is handy for a chat, a player or "
        + "notes you want to keep an eye on while you work."
    /// The window's appearance alone: the find bar and downloads sit in the page's view, which keeps the Mac's (WebWindow).
    static let darkInfo = "Makes the frame of the window dark, even when your Mac is light: the title bar with Standard on top, the "
        + "window buttons and the edges. The page itself doesn't change. Without a title bar, you see very little of this."

    /// A preset's id, else custom.
    private var sizeChoice: Binding<String> {
        Binding(get: { WindowSize.presets.contains { $0.id == settings.windowSize } ? settings.windowSize : "custom" },
                set: { settings.windowSize = $0 == "custom" ? Self.custom(WindowSize.opening(settings.windowSize)) : $0 })
    }

    /// One side of a custom size; a side out of bounds is not taken.
    private func side(_ index: Int) -> Binding<Int> {
        Binding(get: {
            let size = WindowSize.opening(settings.windowSize)
            return Int(index == 0 ? size.width : size.height)
        }, set: { value in
            var size = WindowSize.opening(settings.windowSize)
            if index == 0 { size.width = CGFloat(value) } else { size.height = CGFloat(value) }
            let text = Self.custom(size)
            if WindowSize.size(text) != nil { settings.windowSize = text }
        })
    }

    private static func custom(_ size: NSSize) -> String { "\(Int(size.width))x\(Int(size.height))" }
}

/// Behaviour (spec pilot-web-apps T4): reopen the last page and ⌘N windows; ⌘P and Home are always there.
struct WebAppBehaviourSection: View {
    @Binding var settings: WebAppSettings

    var body: some View {
        Section {
            Toggle("Reopen the last page", isOn: $settings.reopenLastPage).toggleStyle(.pilotSwitchRow(info: Self.reopenInfo))
            Toggle("New windows with ⌘N", isOn: $settings.multipleWindows).toggleStyle(.pilotSwitchRow(info: Self.windowsInfo))
        } header: {
            Text("Behaviour")
        } footer: {
            Text("⌘P prints the page and ⇧⌘H goes back to the start page.").foregroundStyle(Theme.muted)
        }
    }

    static let reopenInfo = "The app opens on the page of this site you had open last, instead of its start page. Pages on other sites, "
        + "like a sign-in, are never kept."
    static let windowsInfo = "Press ⌘N to open another window of this site, like in a browser. Each extra window needs "
        + "about 125–243 MB more memory. When this is off, the app keeps one window."
}

/// A settings row's title with its ⓘ (InfoMark), for a row whose control draws no label of its own: a picker or a field.
struct WebAppInfoLabel: View {
    let title: String
    let info: String

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            InfoMark(text: info)
        }
    }
}
