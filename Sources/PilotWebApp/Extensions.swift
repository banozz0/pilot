import AppKit
import WebKit
import WebApps

/// Browser extensions in a web app (spec pilot-web-apps T11, T12): one WKWebExtensionController per app, on every
/// page's configuration, with the app's windows as its windows and each window's page as its one tab. An extension is
/// third-party code with the page and its cookies in reach, so only a catalogue entry loads, from the app's own folder,
/// unpacked from a download whose SHA-256 is the pinned one; and it may touch only the app's own site. A headless run
/// may load one unpacked folder instead (PILOT_EXTENSION_DIR) and prints PILOT_EXTENSION loaded <id> for each.
@MainActor final class Extensions: NSObject, WKWebExtensionControllerDelegate {
    static let shared = Extensions()

    /// The catalogue entries the settings switch on, and a headless run's test folder.
    static var wanted: Bool { !settings.extensions.isEmpty || (headless && env["PILOT_EXTENSION_DIR"] != nil) }

    private var controller: WKWebExtensionController?

    /// Puts the app's controller on a page's configuration; the first one makes it, with the app's own website data.
    func configure(_ config: WKWebViewConfiguration) {
        guard Self.wanted else { return }
        if controller == nil {
            // Keyed by the app's data store id, so an extension's own storage (Dark Reader's settings) stays across launches.
            let id = (info[WebAppKey.dataStoreID] as? String).flatMap(UUID.init(uuidString:))
            let configuration = id.map(WKWebExtensionController.Configuration.init(identifier:)) ?? .default()
            configuration.defaultWebsiteDataStore = config.websiteDataStore
            let made = WKWebExtensionController(configuration: configuration)
            made.delegate = self
            controller = made
        }
        config.webExtensionController = controller
    }

    /// Loads every wanted extension; `done` once each is in or has failed, true when one went in.
    func start(folder power: URL, done: @escaping @MainActor (Bool) -> Void) {
        guard let controller else { return done(false) }
        Task {
            var any = false
            var status = WebExtensionCatalogue.status(in: power)
            if headless, let dir = env["PILOT_EXTENSION_DIR"] {
                let folder = URL(filePath: dir, directoryHint: .isDirectory)
                if await load(folder, id: folder.lastPathComponent, into: controller) { any = true }
            }
            for id in settings.extensions {
                guard let entry = WebExtensionCatalogue.offered(to: startURL.host ?? "").first(where: { $0.id == id }) else {
                    status[id] = "not offered to this site"; continue
                }
                do {
                    let folder = try await unpacked(entry, in: WebExtensionCatalogue.folder(in: power))
                    if await load(folder, id: entry.id, into: controller) { any = true; status[id] = "loaded" } else { status[id] = "did not load in WebKit" }
                } catch {
                    status[id] = error.localizedDescription
                    say("PILOT_EXTENSION_FAILED \(id) \(error.localizedDescription)")
                }
            }
            write(status, in: power)
            done(any)
        }
    }

    /// One extension from its folder: the app's site hosts granted, every API permission it asks for granted, and no
    /// other site.
    private func load(_ folder: URL, id: String, into controller: WKWebExtensionController) async -> Bool {
        do {
            let ext = try await WKWebExtension(resourceBaseURL: folder)
            let context = WKWebExtensionContext(for: ext)
            context.uniqueIdentifier = id  // its storage, the same at every launch
            for permission in ext.requestedPermissions { context.setPermissionStatus(.grantedExplicitly, for: permission) }
            for pattern in Self.sitePatterns { context.setPermissionStatus(.grantedExplicitly, for: pattern) }
            try controller.load(context)
            say("PILOT_EXTENSION loaded \(id)")
            return true
        } catch {
            say("PILOT_EXTENSION_FAILED \(id) \(error.localizedDescription)")
            return false
        }
    }

    /// The app's own site, the hosts it counts as the same site, and their subdomains, on any scheme.
    static var sitePatterns: [WKWebExtension.MatchPattern] {
        let hosts = [SameSite.normalized(startURL.host ?? "")] + (info[WebAppKey.sameSiteHosts] as? [String] ?? [])
        return hosts.filter { !$0.isEmpty }.flatMap { host in
            ["*://\(host)/*", "*://*.\(host)/*"].compactMap { try? WKWebExtension.MatchPattern(string: $0) }
        }
    }

    /// The entry's unpacked folder, downloaded, checked and unpacked first when it is not there: a download that is not
    /// the pinned file is refused and never written.
    private func unpacked(_ entry: ExtensionEntry, in folder: URL) async throws -> URL {
        let target = folder.appending(path: "\(entry.id)-\(entry.version)", directoryHint: .isDirectory)
        if let manifest = Self.manifestFolder(in: target) { return manifest }
        // A headless run's PILOT_EXTENSION_SOURCE (a file URL) stands in for the address, the pin kept, so a test sees a refusal.
        let source = headless ? env["PILOT_EXTENSION_SOURCE"].flatMap(URL.init(string:)) ?? entry.url : entry.url
        let data = try await download(source, maxBytes: WebExtensionCatalogue.maxBytes)
        guard await Task.detached(operation: { WebExtensionCatalogue.matches(data, entry) }).value else {
            throw PowerError("\(entry.name) was not added, because its download is not the file Pilot expected")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let zip = folder.appending(path: ".\(entry.id).zip")
        let staging = folder.appending(path: ".\(entry.id)-unpacking", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: zip); try? FileManager.default.removeItem(at: staging) }
        try data.write(to: zip)
        try? FileManager.default.removeItem(at: staging)
        let ditto = Process()
        ditto.executableURL = URL(filePath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, staging.path]
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            ditto.terminationHandler = { _ in done.resume() }  // set before run, so a quick exit is never missed
            do { try ditto.run() } catch { ditto.terminationHandler = nil; done.resume(throwing: error) }
        }
        guard ditto.terminationStatus == 0 else { throw PowerError("\(entry.name) could not be unpacked") }
        // An older version goes; the new one takes its place.
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent.hasPrefix("\(entry.id)-") && old.lastPathComponent.dropFirst(entry.id.count + 1).first?.isNumber == true {
            try? FileManager.default.removeItem(at: old)
        }
        try FileManager.default.moveItem(at: staging, to: target)
        guard let manifest = Self.manifestFolder(in: target) else { throw PowerError("\(entry.name) is missing its manifest.json") }
        return manifest
    }

    /// The folder holding manifest.json: the unpacked folder itself, or the one folder in it.
    static func manifestFolder(in folder: URL) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: folder.appending(path: "manifest.json").path) { return folder }
        let inside = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return inside.first { fm.fileExists(atPath: $0.appending(path: "manifest.json").path) }
    }

    private func write(_ status: [String: String], in power: URL) {
        let file = WebExtensionCatalogue.statusFile(in: power)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(status).write(to: file, options: .atomic)
    }

    // MARK: windows and tabs

    func opened(_ window: WebWindow) {
        controller?.didOpenWindow(window)
        controller?.didOpenTab(window.page)
    }

    func focused(_ window: WebWindow) { controller?.didFocusWindow(window) }

    private var app: AppDelegate? { NSApp.delegate as? AppDelegate }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        app?.windows ?? []
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        app?.windows.first { $0.window.isKeyWindow }
    }
}

/// A web app window is an extension window with one tab, its page.
extension WebWindow: WKWebExtensionWindow {
    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { [page] }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { page }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { false }
    func frame(for context: WKWebExtensionContext) -> CGRect { window.frame }
}

extension WebPage: WKWebExtensionTab {
    func webView(for context: WKWebExtensionContext) -> WKWebView? { webView }
    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        (NSApp.delegate as? AppDelegate)?.windows.first { $0.page === self }
    }
}
