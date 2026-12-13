import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebApps

/// A web app's own page (spec pilot-web-apps T2–T4): Install › Web apps opens it on a made app, and its build form is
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
    /// The chosen image's picture, shown before it is saved.
    @State private var chosen: NSImage?
    @State private var nameEdited = false
    @State private var working = false
    @State private var said: String?
    @State private var error: String?
    @State private var built: URL?

    /// Create mode, on the link pasted on Install › Web apps; its name is fetched from the page at once.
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
            TextField("Address", text: $url, prompt: Text("https://x.com")).onSubmit(suggestName)
            LabeledContent("Icon") {
                HStack(spacing: 8) {
                    iconPicture.frame(width: 28, height: 28)
                    Text(iconWords).foregroundStyle(Theme.muted)
                    Menu("Change") {
                        Button("From the site") { icon = .site; chosen = nil }
                        Button("Choose…", action: chooseIcon)
                        Button("Remove") { icon = .none; chosen = nil }
                        if app != nil, icon != .keep { Divider(); Button("Keep the one it has") { icon = .keep; chosen = nil } }
                    }
                    .fixedSize()
                }
            }
        } header: {
            Text("App")
        } footer: {
            if app != nil { Text("The address stays on this site, so the app keeps its logins.").foregroundStyle(Theme.muted) }
        }
    }

    /// The icon the app has, or will have once saved.
    @ViewBuilder private var iconPicture: some View {
        if let chosen {
            Image(nsImage: chosen).resizable().interpolation(.high)
        } else if icon == .keep, let app, let has = NSImage(contentsOf: app.location.appending(path: "Contents/Resources/\(WebAppSpec.iconName).icns")) {
            Image(nsImage: has).resizable().interpolation(.high)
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
        do {
            guard let data = try SiteIcon.icns(fromFile: file) else { error = "\(file.lastPathComponent) is not an image"; return }
            icon = .image(data)
            chosen = NSImage(data: data)
            error = nil
        } catch {
            self.error = "\(file.lastPathComponent) does not read: \(error.localizedDescription)"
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
                chosen = nil
                said = "Saved. \(back.name) was built again with its logins kept; open it to see the change."
            } catch let refused as WebAppEdit.Refused {
                error = refused.message
            } catch let still as WebAppRebuild.StillRunning {
                error = still.message
            } catch {
                self.error = "Could not save it: \(String(describing: error))"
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
                switch icon {
                case .keep, .site: built = try await WebAppStamper.install(spec)
                case .image(let data): built = try await Self.stamp(spec, icon: data)
                case .none: built = try await Self.stamp(spec, icon: nil)
                }
                alog.notice("web app built: \(spec.bundleID, privacy: .public) at \(built?.path ?? "", privacy: .public)")
            } catch let refused as WebAppEdit.Refused {
                error = refused.message
            } catch {
                self.error = "Could not build it: \(String(describing: error))"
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
            Picker("Size", selection: sizeChoice) {
                ForEach(WindowSize.presets, id: \.id) { preset in
                    Text("\(preset.title) · \(Int(preset.size.width))×\(Int(preset.size.height))").tag(preset.id)
                }
                Text("Custom").tag("custom")
            }
            if sizeChoice.wrappedValue == "custom" {
                HStack {
                    TextField("Width", value: side(0), format: .number.grouping(.never))
                    Text("×").foregroundStyle(Theme.muted)
                    TextField("Height", value: side(1), format: .number.grouping(.never))
                }
            }
            Picker("Window top", selection: $settings.windowTop) {
                Text("Use Pilot's setting (\(pilotTop.title))").tag("pilot")
                ForEach(WindowTop.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
            }
            Toggle("Always on top", isOn: $settings.windowOnTop)
            Toggle("Dark window frame", isOn: $settings.windowDark)
        } header: {
            Text("Window")
        } footer: {
            Text("The size is the first window's until you move or resize it. The dark frame darkens the window, never the page.")
                .foregroundStyle(Theme.muted)
        }
    }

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
            Toggle("Reopen the last page", isOn: $settings.reopenLastPage)
            Toggle("New windows with ⌘N", isOn: $settings.multipleWindows)
        } header: {
            Text("Behaviour")
        } footer: {
            Text("Each extra window is its own page process, about 125–243 MB more. ⌘P prints the page and ⇧⌘H goes back to the start page.")
                .foregroundStyle(Theme.muted)
        }
    }
}
