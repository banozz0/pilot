import Foundation
import Synchronization
import Testing
@testable import PilotCore

/// The extension catalogue (2026-10-10): its index read and checked, versions and where an entry stands, GitHub with
/// gh as the fallback, and install, update and remove in temporary folders. The fixture is the catalogue's
/// index.json on 2026-10-10 (then in a repo of its own) trimmed to three entries, with the Ports extension's two files it lists
/// (Fixtures/extension-catalogue); nothing reaches the network, runs gh or touches the real Trash.
@Suite("Extension catalogue")
struct ExtensionCatalogueTests {
    static let fixture = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/extension-catalogue")
    /// The repo, for its catalogue folder and Pilot's own packs.
    static let repo = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../..").standardizedFileURL

    /// Serves the repo's files from `root`, as raw.githubusercontent.com would, counting what it was asked.
    final class Folder: Sendable {
        let root: URL
        let asked = Mutex<[String]>([])
        /// A path whose bytes are swapped for these, a file changed on the way.
        let swapped: [String: Data]
        /// Paths held back until `open`: files that land behind the ones read first.
        let holding: Set<String>
        let open = Mutex(false)
        init(_ root: URL = ExtensionCatalogueTests.fixture, swapped: [String: Data] = [:], holding: Set<String> = []) {
            self.root = root; self.swapped = swapped; self.holding = holding
        }

        var source: ExtensionCatalogue.Source {
            ExtensionCatalogue.Source { [self] path, limit in
                asked.withLock { $0.append(path) }
                while holding.contains(path), !open.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
                let data = try swapped[path] ?? Data(contentsOf: root.appending(path: path))
                guard data.count <= limit else { throw ExtensionCatalogue.Problem.tooBig(path: path, limit: limit) }
                return data
            }
        }
    }

    /// The Trash in a test: what was moved there, moved into a folder of its own.
    final class Bin: Sendable {
        let folder: URL
        let moved = Mutex<[String]>([])
        init(_ folder: URL) { self.folder = folder }
        var trash: @Sendable (URL) throws -> Void {
            { [self] url in
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: url, to: folder.appending(path: "\(url.lastPathComponent)-\(UUID().uuidString)"))
                moved.withLock { $0.append(url.lastPathComponent) }
            }
        }
    }

    static func scratch(in base: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let url = base.appendingPathComponent("pilot-catalogue-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func index() throws -> ExtensionCatalogue.Index {
        try ExtensionCatalogue.index(Data(contentsOf: fixture.appending(path: "index.json")))
    }

    /// An extension folder `name` under `dir` with `manifest` and an executable `run`.
    static func write(_ manifest: String, as name: String, in dir: URL) throws {
        let ext = dir.appending(path: name)
        try FileManager.default.createDirectory(at: ext, withIntermediateDirectories: true)
        try Data(manifest.utf8).write(to: ext.appending(path: Extension.manifestName))
        try Data("#!/bin/sh\n".utf8).write(to: ext.appending(path: "run"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ext.appending(path: "run").path)
    }

    // MARK: The index

    @Test("The real index reads: entries by title, hidden commands left out, files with their sizes, sha256 and modes")
    func fixtureReads() throws {
        let index = try Self.index()
        #expect(index.entries.map(\.id) == ["claude-sessions", "pomodoro", "ports"] && index.skipped.isEmpty)
        let sessions = try #require(index.entry("claude-sessions"))
        #expect(sessions.commands.map(\.name) == ["sessions"], "its pushed Claude session detail is hidden")
        #expect(sessions.version == "1.0.1" && sessions.requires == ["python3"] && sessions.permissions.files == ["~/.claude/projects"])
        let ports = try #require(index.entry("ports"))
        #expect(ports.title == "Ports" && ports.icon == "🔌" && ports.commands == [.init(name: "kill-port", title: "Kill port", mode: .list)])
        #expect(ports.files.map(\.path) == ["extension.json", "main.py"] && ports.files.map(\.executable) == [false, true])
        #expect(ExtensionCatalogue.needs(ports) == "Needs python3 and lsof")
        for file in ports.files {
            let data = try Data(contentsOf: Self.fixture.appending(path: "extensions/ports/\(file.path)"))
            #expect(data.count == file.size && ExtensionCatalogue.sha256(data) == file.sha256, "\(file.path)")
        }
    }

    /// An entry line with `change` applied to its JSON object.
    static func line(_ id: String = "demo", version: String = "1.0.0", files: [[String: Any]]? = nil) -> [String: Any] {
        let sha = String(repeating: "a", count: 64)
        return ["id": id, "title": id.capitalized, "version": version, "description": "A demo.",
                "files": files ?? [["path": "extension.json", "sha256": sha, "size": 10], ["path": "bin/run", "sha256": sha, "size": 10, "executable": true]]]
    }

    static func data(_ entries: [[String: Any]], schema: Int = 1) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["schema": schema, "extensions": entries])
    }

    @Test("An entry that breaks a rule is skipped with why; the others still list")
    func rules() throws {
        let sha = String(repeating: "b", count: 64)
        let many = (0...ExtensionCatalogue.mostFiles).map { ["path": $0 == 0 ? "extension.json" : "f\($0)", "sha256": sha, "size": 1] }
        let heavy = (0..<6).map { ["path": $0 == 0 ? "extension.json" : "f\($0)", "sha256": sha, "size": 1_900_000] }
        let entries: [[String: Any]] = [
            Self.line("good"),
            Self.line("Bad!"),
            Self.line("vers", version: "1.0.0-beta"),
            Self.line("up", files: [["path": "extension.json", "sha256": sha, "size": 1], ["path": "../../evil", "sha256": sha, "size": 1]]),
            Self.line("abs", files: [["path": "/etc/passwd", "sha256": sha, "size": 1]]),
            Self.line("nomanifest", files: [["path": "run", "sha256": sha, "size": 1]]),
            Self.line("nosha", files: [["path": "extension.json", "sha256": "abc", "size": 1]]),
            Self.line("big", files: [["path": "extension.json", "sha256": sha, "size": ExtensionCatalogue.fileLimit + 1]]),
            Self.line("many", files: many),
            Self.line("heavy", files: heavy),
            ["id": "shape", "title": 3],
            Self.line("good"),
        ]
        let index = try ExtensionCatalogue.index(Self.data(entries))
        #expect(index.entries.map(\.id) == ["good"])
        let why = Dictionary(index.skipped.map { ($0.id, $0.reason) }) { a, b in "\(a) | \(b)" }
        #expect(why["Bad!"] == "id must be lowercase letters, digits and hyphens")
        #expect(why["vers"] == #"version "1.0.0-beta" is not like 1.2.0"#)
        #expect(why["up"] == #"file path "../../evil" leaves its folder"# && why["abs"] == #"file path "/etc/passwd" leaves its folder"#)
        #expect(why["nomanifest"] == "it has no extension.json" && why["nosha"] == "extension.json has no sha256")
        #expect(why["big"] == "extension.json is larger than the 2 MB a file may be" && why["many"] == "it must have 1 to 200 files")
        #expect(why["heavy"] == "it is larger than the 10 MB an extension may be")
        #expect(why["shape"] == "title has the wrong type", "\(why)")
        #expect(why["good"] == "listed twice")
    }

    @Test("The index refuses to read when it is too large, not JSON or in a newer format")
    func refused() throws {
        #expect(throws: ExtensionCatalogue.Problem.tooBig(path: "index.json", limit: ExtensionCatalogue.indexLimit)) {
            try ExtensionCatalogue.index(Data(count: ExtensionCatalogue.indexLimit + 1))
        }
        #expect(throws: ExtensionCatalogue.Problem.unreadable("does not read")) { try ExtensionCatalogue.index(Data("<html>".utf8)) }
        #expect(throws: ExtensionCatalogue.Problem.newerSchema(3)) { try ExtensionCatalogue.index(Self.data([], schema: 3)) }
        #expect(ExtensionCatalogue.Problem.newerSchema(3).reason == "The catalogue needs a newer Pilot (format 3). Update Pilot first.")
    }

    @Test("A path stays inside its folder: subfolders yes; absolute, dot, dot-dot and empty parts no")
    func safePaths() {
        for path in ["main.py", "bin/run", "a/b/c.json", ".hidden/x"] { #expect(ExtensionCatalogue.isSafe(path), "\(path)") }
        for path in ["", "/abs", "../x", "a/../b", "a/./b", "a//b", "a/", "a\\b", "..", "."] { #expect(!ExtensionCatalogue.isSafe(path), "\(path)") }
    }

    // MARK: Versions and standing

    @Test("Versions compare part by part, a missing part counting 0; anything else is no version")
    func versions() {
        typealias V = ExtensionCatalogue.Version
        #expect(V("1.0.1")! > V("1.0.0")! && V("1.10")! > V("1.9.9")! && V("1.0")! == V("1.0.0")! && V("2")! > V("1.99")!)
        for bad in ["", "1.0.0-beta", "v1", "1..0", "1.0.0.0.0", "１.0"] { #expect(V(bad) == nil, "\(bad)") }
    }

    @Test("An entry is Install when absent, Installed at its version or newer, Update when older or without a version; its words follow")
    func standing() throws {
        let entry = try #require(try Self.index().entry("pomodoro"))
        func at(_ version: String?) -> [String: ExtensionCatalogue.Installed] {
            ["pomodoro": .init(id: "pomodoro", version: version, folder: URL(filePath: "/x"))]
        }
        #expect(ExtensionCatalogue.standing(of: entry, installed: [:]) == .install)
        #expect(ExtensionCatalogue.standing(of: entry, installed: at("1.0.0")) == .installed)
        #expect(ExtensionCatalogue.standing(of: entry, installed: at("1.2")) == .installed)
        #expect(ExtensionCatalogue.standing(of: entry, installed: at("0.9.0")) == .update)
        #expect(ExtensionCatalogue.standing(of: entry, installed: at(nil)) == .update)
        #expect(ExtensionCatalogue.standing(of: entry, installed: at("dev")) == .update)
        #expect(ExtensionCatalogue.button(entry, .install) == "Install" && ExtensionCatalogue.button(entry, .update) == "Update to 1.0.0"
                && ExtensionCatalogue.button(entry, .installed) == "Installed")
        #expect(ExtensionCatalogue.subtitle(entry, .update) == "\(entry.description) · Update to 1.0.0")
        #expect(ExtensionCatalogue.installedLine(entry, updated: false) == "Pomodoro installed. Its commands are in Hyper+Space.")
        #expect(ExtensionCatalogue.search(try Self.index().entries, "kill").map(\.id) == ["ports"], "a command's title finds it")
        #expect(ExtensionCatalogue.search(try Self.index().entries, " ").count == 3)
    }

    @Test("A manifest's version is read when it is a string; any other value leaves none and the extension still reads")
    func manifestVersion() throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.write(#"{"id": "a", "title": "A", "version": "1.2.0", "commands": [{"name": "go", "title": "Go", "mode": "no-view", "run": "run"}]}"#, as: "a", in: dir)
        try Self.write(#"{"id": "b", "title": "B", "version": 3, "commands": [{"name": "go", "title": "Go", "mode": "no-view", "run": "run"}]}"#, as: "b", in: dir)
        let installed = ExtensionCatalogue.installed(Extension.find(in: dir))
        #expect(installed["a"]?.version == "1.2.0" && installed["b"] != nil && installed["b"]?.version == nil)
    }

    @Test("A read is kept ten minutes, then asked again")
    func kept() throws {
        var kept = ExtensionCatalogue.Kept()
        let t = Date(timeIntervalSince1970: 1_000_000)
        #expect(kept.fresh(at: t) == nil)
        kept.keep(try Self.index(), at: t)
        #expect(kept.fresh(at: t.addingTimeInterval(599)) != nil && kept.fresh(at: t.addingTimeInterval(600)) == nil)
    }

    // MARK: GitHub, then gh

    final class Calls: Sendable { let gh = Mutex<[[String]]>([]) }

    static func github(status: Int, body: Data = Data("{}".utf8), gh: Result<Data, ChildProcess.Failure>? = nil, cli: String? = "/opt/homebrew/bin/gh",
                       calls: Calls = Calls()) -> ExtensionCatalogue.Source {
        .github(get: { url in
            #expect(url.absoluteString.hasPrefix("https://raw.githubusercontent.com/banozz0/pilot/main/catalogue/"))
            return (body, status)
        }, gh: { tool, arguments in
            calls.gh.withLock { $0.append([tool] + arguments) }
            return try (gh ?? .success(Data())).get()
        }, cli: { cli })
    }

    @Test("raw.githubusercontent.com's 200 is the answer; gh is never run")
    func rawAnswers() async throws {
        let calls = Calls()
        let data = try await Self.github(status: 200, body: Data("hello".utf8), calls: calls).fetch("index.json", 100)
        #expect(data == Data("hello".utf8) && calls.gh.withLock { $0 }.isEmpty)
        // A test build's Info.plist names its pushed branch; a release's names none, and an odd name reads main.
        #expect(ExtensionCatalogue.branch(info: nil) == "main" && ExtensionCatalogue.branch(info: ["PilotCatalogueBranch": "ext-clean-work"]) == "ext-clean-work")
        #expect(ExtensionCatalogue.branch(info: ["PilotCatalogueBranch": "../x"]) == "main" && ExtensionCatalogue.branch(info: ["PilotCatalogueBranch": "a b"]) == "main")
        await #expect(throws: ExtensionCatalogue.Problem.tooBig(path: "index.json", limit: 3)) {
            try await Self.github(status: 200, body: Data("hello".utf8)).fetch("index.json", 3)
        }
    }

    @Test("A 401, 403 or 404 (the repo is private) asks gh api for the raw file", arguments: [401, 403, 404])
    func ghFallback(_ status: Int) async throws {
        let calls = Calls()
        let data = try await Self.github(status: status, gh: .success(Data([0, 255, 1])), calls: calls).fetch("extensions/ports/main.py", 100)
        #expect(data == Data([0, 255, 1]), "bytes as sent, not text")
        #expect(calls.gh.withLock { $0 } == [["/opt/homebrew/bin/gh", "api", "-H", "Accept: application/vnd.github.raw",
                                               "repos/banozz0/pilot/contents/catalogue/extensions/ports/main.py?ref=main"]])
    }

    @Test("Once raw refused the index, that read's files go straight to gh; the next index read asks raw again")
    func rawRefusedOnce() async throws {
        let raw = Calls(), calls = Calls()
        let source = ExtensionCatalogue.Source.github(get: { url in
            raw.gh.withLock { $0.append([url.lastPathComponent]) }
            return (Data(), 404)
        }, gh: { tool, arguments in
            calls.gh.withLock { $0.append([tool] + arguments) }
            return Data("x".utf8)
        }, cli: { "/opt/homebrew/bin/gh" })
        _ = try await source.fetch("index.json", 100)
        _ = try await source.fetch("extensions/ports/main.py", 100)
        _ = try await source.fetch("extensions/ports/extension.json", 100)
        #expect(raw.gh.withLock { $0 } == [["index.json"]] && calls.gh.withLock { $0 }.count == 3)
        _ = try await source.fetch("index.json", 100)
        #expect(raw.gh.withLock { $0 } == [["index.json"], ["index.json"]])
    }

    @Test("Neither answering says why: no gh, gh signed out, gh's own line, another HTTP status, no network")
    func unreachable() async throws {
        func reason(_ source: ExtensionCatalogue.Source) async -> String? {
            do { _ = try await source.fetch("index.json", 100); return nil } catch { return (error as? ExtensionCatalogue.Problem)?.reason }
        }
        #expect(await reason(Self.github(status: 404, cli: nil))
                == "Pilot's catalogue could not be reached: the catalogue is private; install gh and sign in to GitHub with gh auth login.")
        let signedOut = ChildProcess.Failure(tool: "gh", status: 4, message: "To get started with GitHub CLI, please run:  gh auth login")
        #expect(await reason(Self.github(status: 404, gh: .failure(signedOut)))
                == "Pilot's catalogue could not be reached: the catalogue is private; sign in to GitHub with gh auth login.")
        let other = ChildProcess.Failure(tool: "gh", status: 1, message: "error connecting to api.github.com\ncheck your internet connection")
        #expect(await reason(Self.github(status: 404, gh: .failure(other))) == "Pilot's catalogue could not be reached: gh said: error connecting to api.github.com.")
        #expect(await reason(Self.github(status: 500)) == "Pilot's catalogue could not be reached: GitHub answered 500.")
        let offline = ExtensionCatalogue.Source.github(get: { _ in throw URLError(.notConnectedToInternet) }, gh: { _, _ in Data() }, cli: { nil })
        #expect(await reason(offline)?.hasPrefix("Pilot's catalogue could not be reached: GitHub did not answer (") == true)
    }

    // MARK: Install, update, remove

    @Test("Install fetches each file, checks it, sets its mode, and lands Extensions/<id> reading as the extension; nothing left behind")
    func install() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exts = dir.appending(path: "Extensions"), bin = Bin(dir.appending(path: "Trash")), served = Folder()
        let installer = ExtensionInstaller(extensions: exts, source: served.source, trash: bin.trash)
        let index = try await installer.index()
        let progress = Mutex<[String]>([])
        let ext = try await installer.install(try #require(index.entry("ports"))) { done, all in progress.withLock { $0.append("\(done)/\(all)") } }
        #expect(ext.id == "ports" && ext.version == "1.0.0" && ext.folder.lastPathComponent == "ports" && ext.listed.map(\.name) == ["kill-port"])
        #expect(progress.withLock { $0 } == ["1/2", "2/2"])
        // The files are asked at once, so in either order.
        let asked = served.asked.withLock { $0 }
        #expect(asked.first == "index.json" && asked.dropFirst().sorted() == ["extensions/ports/extension.json", "extensions/ports/main.py"])
        func mode(_ name: String) throws -> Int { try #require(try FileManager.default.attributesOfItem(atPath: exts.appending(path: "ports/\(name)").path)[.posixPermissions] as? Int) }
        #expect(try mode("main.py") == 0o755 && mode("extension.json") == 0o644)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["Extensions"], "no temporary folder left, nothing trashed")
        #expect(bin.moved.withLock { $0 }.isEmpty)
    }

    @Test("A file that does not match its sha256, or arrives short, installs nothing: the copy installed stays, no temporary folder is left",
          arguments: ["changed", "short"])
    func mismatch(arrived: String) async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exts = dir.appending(path: "Extensions"), bin = Bin(dir.appending(path: "Trash"))
        try Self.write(#"{"id": "ports", "title": "Old ports", "version": "0.9.0", "commands": [{"name": "go", "title": "Go", "mode": "no-view", "run": "run"}]}"#,
                       as: "ports", in: exts)
        // main.py at its own size with other bytes, or its first 100 bytes alone.
        let real = try Data(contentsOf: Self.fixture.appending(path: "extensions/ports/main.py"))
        let served = Folder(swapped: ["extensions/ports/main.py": arrived == "short" ? real.prefix(100) : Data(repeating: UInt8(ascii: "x"), count: real.count)])
        let installer = ExtensionInstaller(extensions: exts, source: served.source, trash: bin.trash)
        await #expect(throws: ExtensionCatalogue.Problem.mismatch(path: "main.py")) { try await installer.install(try #require(try Self.index().entry("ports"))) }
        #expect(Extension.find(in: exts).extensions.map(\.title) == ["Old ports"] && bin.moved.withLock { $0 }.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["Extensions"])
    }

    @Test("A download asks its files at once, never more than four in flight, and counts each as it lands (speed spec T8)")
    func together() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let flight = Mutex((now: 0, most: 0))
        let source = ExtensionCatalogue.Source { path, _ in
            flight.withLock { $0.now += 1; $0.most = max($0.most, $0.now) }
            defer { flight.withLock { $0.now -= 1 } }
            try await Task.sleep(for: .milliseconds(20))
            return Data(path.utf8)
        }
        let files = (1...9).map { n in
            let body = Data("pack/f\(n)".utf8)
            return ExtensionCatalogue.File(path: "f\(n)", sha256: ExtensionCatalogue.sha256(body), size: body.count)
        }
        let progress = Mutex<[String]>([])
        try await source.download(files, from: "pack", limit: 100, into: dir, mode: { _ in 0o644 }) { done, all in progress.withLock { $0.append("\(done)/\(all)") } }
        #expect((2...4).contains(flight.withLock { $0.most }))
        #expect(progress.withLock { $0 } == (1...9).map { "\($0)/9" })
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == files.map(\.path).sorted())
    }

    @Test("Two fetches of a shipped pack's pictures at once download each file once (speed spec T9)")
    func shippedOnce() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let none = dir.appending(path: "none").path
        let shipped = try ThemePackStore(root: none, writableRoot: none, factoryRoot: Self.repo.appending(path: "Packaging/ThemePacks").path).load("tokyo-night")
        let theme = try #require(try ExtensionCatalogue.index(Data(contentsOf: Self.repo.appending(path: "catalogue/index.json"))).theme("tokyo-night"))
        let asked = Mutex(0)
        let source = ExtensionCatalogue.Source { path, _ in
            asked.withLock { $0 += 1 }
            try await Task.sleep(for: .milliseconds(20))
            return try Data(contentsOf: Self.repo.appending(path: "catalogue/\(path)"))
        }
        let wallpapers = ShippedWallpapers(root: dir.appending(path: "wallpapers").path, source: source, trash: { _ in })
        async let one = wallpapers.fetch(theme, for: shipped, first: [])
        async let two = wallpapers.fetch(theme, for: shipped, first: [])
        for behind in try await [one, two] { try await behind?.value }
        #expect(asked.withLock { $0 } == theme.files.count && !wallpapers.picturing(shipped).images.isEmpty)
    }

    /// Gruvbox, one of Pilot's own, its catalogue copy served from the repo by `served`, into `dir`'s wallpapers.
    static func gruvbox(_ dir: URL, _ served: Folder) throws
        -> (shipped: ThemePackStore.Loaded, theme: ExtensionCatalogue.Theme, wallpapers: ShippedWallpapers, copy: URL) {
        let none = dir.appending(path: "none").path
        let shipped = try ThemePackStore(root: none, writableRoot: none, factoryRoot: Self.repo.appending(path: "Packaging/ThemePacks").path).load("gruvbox")
        let theme = try #require(try ExtensionCatalogue.index(Data(contentsOf: Self.repo.appending(path: "catalogue/index.json"))).theme("gruvbox"))
        let root = dir.appending(path: "wallpapers")
        return (shipped, theme, ShippedWallpapers(root: root.path, source: served.source, trash: { _ in }), root.appending(path: "gruvbox"))
    }

    /// Gruvbox's pictures in the catalogue, by name: read from index.json, so a picture change needs no edit here.
    static let gruvboxPictures: [String] = {
        let index = try? ExtensionCatalogue.index(Data(contentsOf: repo.appending(path: "catalogue/index.json")))
        return (index?.theme("gruvbox")?.files.map(\.path) ?? []).filter { $0.hasPrefix("wallpapers/") }.sorted()
    }()
    static let gruvboxFirst = gruvboxPictures.first { !$0.contains("-tall") } ?? ""
    static let gruvboxTall = gruvboxPictures.first { $0.contains("-tall") } ?? ""

    @Test("A shipped pack's copy holds its plan's pick when the fetch returns, and never reads as whole while the rest land behind; a fetch then asks nothing, and the copy ends whole with no stage left (speed spec T34)")
    func firstPictures() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let all = try #require(try ExtensionCatalogue.index(Data(contentsOf: Self.repo.appending(path: "catalogue/index.json"))).theme("gruvbox")).files.map { "themes/gruvbox/\($0.path)" }
        let ahead: Set<String> = ["manifest.json", "PROVENANCE.md", Self.gruvboxFirst]
        let served = Folder(Self.repo.appending(path: "catalogue"), holding: Set(all.filter { !ahead.contains(String($0.dropFirst("themes/gruvbox/".count))) }))
        let (shipped, theme, wallpapers, copy) = try Self.gruvbox(dir, served)
        #expect(theme.firstPictures(for: [.landscape, .portrait], in: copy) == [Self.gruvboxFirst, Self.gruvboxTall])
        #expect(theme.firstPictures(for: [], in: copy) == [Self.gruvboxFirst])
        let behind = try #require(try await wallpapers.fetch(theme, for: shipped, first: theme.firstPictures(for: [], in: copy)))
        #expect(wallpapers.picturing(shipped).images.map { URL(filePath: $0).lastPathComponent } == [URL(filePath: Self.gruvboxFirst).lastPathComponent])
        #expect(ThemeInstaller.digest(of: copy) != theme.digest && wallpapers.landing("gruvbox"))
        let before = served.asked.withLock { $0.count }
        #expect(try await wallpapers.fetch(theme, for: shipped, first: []) == nil && served.asked.withLock { $0.count } == before)
        served.open.withLock { $0 = true }
        try await behind.value
        #expect(ThemeInstaller.digest(of: copy) == theme.digest && wallpapers.picturing(shipped).images.count == Self.gruvboxPictures.count && !wallpapers.landing("gruvbox"))
        #expect(served.asked.withLock { $0 }.sorted() == all.sorted())
        #expect(try FileManager.default.contentsOfDirectory(atPath: copy.deletingLastPathComponent().path) == ["gruvbox"])
        let first = wallpapers.picturing(shipped).images.prefix(1).map { $0 }
        #expect(wallpapers.completing(first) == wallpapers.picturing(shipped).images && wallpapers.completing(["/elsewhere/x.heic"]) == ["/elsewhere/x.heic"])
    }

    @Test("A copy fetched before the catalogue changed its pictures is stale, unless kept, and a refresh makes it the catalogue's; a whole copy or a part one is not (Sven Q777)")
    func staleCopy() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let index = try ExtensionCatalogue.index(Data(contentsOf: Self.repo.appending(path: "catalogue/index.json")))
        let (shipped, theme, wallpapers, copy) = try Self.gruvbox(dir, Folder(Self.repo.appending(path: "catalogue")))
        // Sven's 2026-12-21 Dracula: the copy kept a picture the catalogue dropped that day, so the Carousel showed it.
        for file in ["manifest.json", "PROVENANCE.md", Self.gruvboxFirst] {
            let to = copy.appending(path: file)
            try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: Self.repo.appending(path: "catalogue/themes/gruvbox/\(file)"), to: to)
        }
        #expect(wallpapers.stale(in: index, keep: []).isEmpty, "a part copy takes its rest at Apply")
        try Data("old".utf8).write(to: copy.appending(path: "wallpapers/gruvbox-1-great-wave.heic"))
        #expect(wallpapers.stale(in: index, keep: []).map(\.id) == ["gruvbox"])
        #expect(wallpapers.stale(in: index, keep: ["gruvbox"]).isEmpty)
        #expect(await wallpapers.refresh(wallpapers.stale(in: index, keep: []), shipped: { $0 == "gruvbox" ? shipped : nil }) == ["gruvbox"])
        #expect(ThemeInstaller.digest(of: copy) == theme.digest && wallpapers.stale(in: index, keep: []).isEmpty)
    }

    @Test("With the wallpapers shuffled, the picture asked first is the one the plan picks from the whole copy, and the part copy's pick is the same (speed spec T34)")
    func shuffledFirst() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let theme = try #require(try ExtensionCatalogue.index(Data(contentsOf: Self.repo.appending(path: "catalogue/index.json"))).theme("gruvbox"))
        let copy = dir.appending(path: "wallpapers/gruvbox")
        let seed = try #require((1...64).map(UInt64.init).first { theme.firstPictures(for: [], order: .shuffle, seed: $0, in: copy) != [Self.gruvboxFirst] })
        let first = theme.firstPictures(for: [], order: .shuffle, seed: seed, in: copy)
        let served = Folder(Self.repo.appending(path: "catalogue"),
                            holding: Set(theme.files.map(\.path).filter { !first.contains($0) && $0 != "manifest.json" && $0 != "PROVENANCE.md" }.map { "themes/gruvbox/\($0)" }))
        let (shipped, _, wallpapers, _) = try Self.gruvbox(dir, served)
        func pick() -> String? {
            WallpaperCycle.ordered(wallpapers.picturing(shipped).images.map { URL(fileURLWithPath: $0) }, order: .shuffle, seed: seed).first?.lastPathComponent
        }
        let behind = try #require(try await wallpapers.fetch(theme, for: shipped, first: first))
        let early = pick()
        served.open.withLock { $0 = true }
        try await behind.value
        #expect(wallpapers.picturing(shipped).images.count == Self.gruvboxPictures.count && early != nil && early == pick() && first.map { URL(filePath: $0).lastPathComponent } == [early])
    }

    @Test("A later file that does not match leaves the copy's pictures and what else landed, no stage, and the next fetch asks only the missing file (speed spec T34)")
    func laterMismatch() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bad = "wallpapers/gruvbox-4-the-backwater.heic"
        let real = try Data(contentsOf: Self.repo.appending(path: "catalogue/themes/gruvbox/\(bad)"))
        let one = try Self.gruvbox(dir, Folder(Self.repo.appending(path: "catalogue"), swapped: ["themes/gruvbox/\(bad)": Data(real.reversed())]))
        let behind = try #require(try await one.wallpapers.fetch(one.theme, for: one.shipped, first: [Self.gruvboxFirst]))
        await #expect(throws: ExtensionCatalogue.Problem.self) { try await behind.value }
        let held = try #require(ShippedWallpapers.held(one.copy, of: one.theme))
        #expect(held.contains(Self.gruvboxFirst) && !held.contains(bad) && !one.wallpapers.picturing(one.shipped).images.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: one.copy.deletingLastPathComponent().path) == ["gruvbox"])
        let served = Folder(Self.repo.appending(path: "catalogue"))
        let two = try Self.gruvbox(dir, served)
        let rest = try await two.wallpapers.fetch(two.theme, for: two.shipped, first: [Self.gruvboxFirst])
        try await rest?.value
        #expect(Set(served.asked.withLock { $0 }) == Set(one.theme.files.map(\.path).filter { !held.contains($0) }.map { "themes/gruvbox/\($0)" }))
        #expect(ThemeInstaller.digest(of: two.copy) == two.theme.digest)
    }

    @Test("A card picture fetched before stands in for its download only when it hashes as the index lists it; a changed one, or a pipe in its place, is removed and fetched (speed spec T10)",
          arguments: ["good", "changed", "pipe"])
    func seeded(copy kind: String) async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        var theme = try #require(try ExtensionCatalogue.index(Data(contentsOf: Self.repo.appending(path: "catalogue/index.json"))).theme("abyss"))
        theme.archive = nil  // its files one by one, as without an archive; the archive's path is archive(_:)
        let card = try #require(theme.picture)
        let real = try Data(contentsOf: Self.repo.appending(path: "catalogue/themes/abyss/\(card.path)"))
        let copy = dir.appending(path: "card/\(card.path)")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        let good = kind == "good"
        if kind == "pipe" { #expect(mkfifo(copy.path, 0o600) == 0) } else { try (good ? real : Data(real.reversed())).write(to: copy) }
        let asked = Mutex<[String]>([])
        let source = ExtensionCatalogue.Source { path, _ in
            asked.withLock { $0.append(path) }
            return try Data(contentsOf: Self.repo.appending(path: "catalogue/\(path)"))
        }
        let library = dir.appending(path: "themes").path
        let installer = ThemeInstaller(store: ThemePackStore(root: library, writableRoot: library), source: source, trash: { _ in })
        try await installer.install(theme, expecting: nil, seeded: [card.path: copy])
        #expect(asked.withLock { $0 }.contains("themes/abyss/\(card.path)") == !good && asked.withLock { $0 }.count == theme.files.count - (good ? 1 : 0))
        let landed = try Data(contentsOf: URL(filePath: library).appending(path: "abyss/\(card.path)"))
        #expect(installer.installed(["abyss"])["abyss"] == theme.digest && landed == real)
        var info = stat()
        #expect((lstat(copy.path, &info) == 0) == good, "a copy that did not match is gone, so the tile fetches it again")
    }

    /// `id` from the repo's index with its archive as publish-packs.py builds it, written into `dir/releases/theme-packs/`.
    static func archived(_ id: String, into dir: URL) async throws -> ExtensionCatalogue.Theme {
        var theme = try #require(try ExtensionCatalogue.index(Data(contentsOf: repo.appending(path: "catalogue/index.json"))).theme(id))
        let out = try await ChildProcess.data("/usr/bin/python3", [repo.appending(path: "catalogue/scripts/publish-packs.py").path, "--out", dir.path, id],
                                              timeout: .seconds(60))
        struct Line: Decodable { let name: String, size: Int, sha256: String }
        let line = try #require(try JSONDecoder().decode([String: Line].self, from: out)[id])
        theme.archive = .init(name: line.name, size: line.size, sha256: line.sha256)
        return theme
    }

    /// Its archive and its files are asked side by side; each way alone is enough, the other refused, stuck, cut off or
    /// changed. With both bad, or stopped on the way, nothing is installed.
    @Test("A pack whose index names its archive comes whole from the archive or from its files, whichever is there first; one byte changed in the archive, nothing of it is taken (speed spec T36, W50)",
          arguments: ["files refused", "files cut off", "files stuck", "archive changed", "archive cut off", "archive stuck", "both bad", "stopped"])
    func archive(_ kind: String) async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let theme = try await Self.archived("abyss", into: dir), archive = try #require(theme.archive)
        let asset = dir.appending(path: ExtensionCatalogue.Source.release(archive.name))
        if kind == "archive changed" || kind == "both bad" {
            var bytes = try Data(contentsOf: asset)
            bytes[bytes.count / 2] ^= 1
            try bytes.write(to: asset)
        }
        let asked = Mutex<[String]>([])
        let source = ExtensionCatalogue.Source { path, _ in
            asked.withLock { $0.append(path) }
            let whole = path.hasPrefix("releases/"), manifest = path.hasSuffix("/manifest.json")
            if kind == "stopped" || kind == (whole ? "archive stuck" : "files stuck") { try await Task.sleep(for: .seconds(60)) }
            if !whole, kind == "files refused" { throw ExtensionCatalogue.Problem.unreachable("refused") }
            // The bad way answers first, so it is the one that could be taken.
            if kind == "files cut off" ? whole : !whole && ["archive changed", "archive cut off"].contains(kind) { try await Task.sleep(for: .milliseconds(200)) }
            let data = try Data(contentsOf: (whole ? dir : Self.repo.appending(path: "catalogue")).appending(path: path))
            let cut = whole ? kind == "archive cut off" : !manifest && ["files cut off", "both bad"].contains(kind)
            return cut ? data.prefix(data.count / 2) : data
        }
        let library = dir.appending(path: "themes").path
        let installer = ThemeInstaller(store: ThemePackStore(root: library, writableRoot: library), source: source, trash: { _ in })
        let start = ContinuousClock.now
        if kind == "both bad" || kind == "stopped" {
            let get = Task { _ = try await installer.install(theme, expecting: nil) }
            if kind == "stopped" {
                while asked.withLock({ $0.count }) < 5, ContinuousClock.now - start < .seconds(10) { try await Task.sleep(for: .milliseconds(10)) }
                get.cancel()
                await #expect(throws: CancellationError.self) { try await get.value }
                #expect(ContinuousClock.now - start < .seconds(20), "both ways stop at once")
            } else {
                await #expect(throws: ExtensionCatalogue.Problem.self) { try await get.value }
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: library).isEmpty, "nothing of it is left")
            return
        }
        try await installer.install(theme, expecting: nil)
        #expect(ContinuousClock.now - start < .seconds(20), "a stuck way is let go once the other has them all")
        #expect(asked.withLock { $0 }.contains(ExtensionCatalogue.Source.release(archive.name)), "GitHub counts the download")
        #expect(installer.installed(["abyss"])["abyss"] == theme.digest)
    }

    @Test("A pack's archive is GitHub's release download, which counts it; a refusal there is the archive's alone, never asked of gh")
    func releaseDownload() async throws {
        let asked = Mutex<[String]>([]), ghRan = Mutex(0), status = Mutex(200)
        let source = ExtensionCatalogue.Source.github(get: { url in
            asked.withLock { $0.append(url.absoluteString) }
            return (Data("tar".utf8), status.withLock { $0 })
        }, gh: { _, _ in ghRan.withLock { $0 += 1 }; return Data() }, cli: { "/usr/bin/false" })
        let path = ExtensionCatalogue.Source.release("abyss-7e27b5750dc8.tar")
        #expect(try await source.fetch(path, 10) == Data("tar".utf8))
        status.withLock { $0 = 404 }
        await #expect(throws: ExtensionCatalogue.Problem.self) { try await source.fetch(path, 10) }
        #expect(asked.withLock { $0 } == Array(repeating: "https://github.com/banozz0/pilot/releases/download/theme-packs/abyss-7e27b5750dc8.tar", count: 2))
        #expect(ghRan.withLock { $0 } == 0)
    }

    /// An archive as pack_archive writes one, each member `(name, bytes, type)`.
    static func tar(_ members: [(String, Data, UInt8)]) -> Data {
        var out = Data()
        for (name, body, type) in members {
            var header = [UInt8](repeating: 0, count: 512)
            func put(_ at: Int, _ text: String) { for (i, b) in text.utf8.enumerated() { header[at + i] = b } }
            put(0, name); put(100, "0000644\0"); put(108, "0000000\0"); put(116, "0000000\0")
            put(124, String(format: "%011o\0", body.count)); put(136, "00000000000\0"); put(148, "        ")
            header[156] = type; put(257, "ustar\0"); put(263, "00")
            put(148, String(format: "%06o\0 ", header.reduce(0) { $0 + Int($1) }))
            out += header + body + Data(count: (512 - body.count % 512) % 512)
        }
        return out + Data(count: 1024)
    }

    @Test("An archive is taken only as the pack lists it: a link, a name not listed, a path out of the pack, a file twice or missing, or another size, and none of it is")
    func archiveRefused() throws {
        let a = Data("manifest".utf8), b = Data("picture".utf8), file = UInt8(ascii: "0")
        let listing = [ExtensionCatalogue.File(path: "manifest.json", sha256: ExtensionCatalogue.sha256(a), size: a.count),
                       ExtensionCatalogue.File(path: "wallpapers/w.heic", sha256: ExtensionCatalogue.sha256(b), size: b.count)]
        let good = try PackArchive.members(Self.tar([("manifest.json", a, file), ("wallpapers/w.heic", b, file)]), listing: listing)
        #expect(good == ["manifest.json": a, "wallpapers/w.heic": b])
        let bad: [[(String, Data, UInt8)]] = [
            [("manifest.json", a, file), ("wallpapers/w.heic", b, UInt8(ascii: "2"))],
            [("manifest.json", a, file), ("wallpapers/w.heic", b, file), ("extra", b, file)],
            [("manifest.json", a, file), ("../wallpapers/w.heic", b, file)],
            [("manifest.json", a, file), ("manifest.json", a, file), ("wallpapers/w.heic", b, file)],
            [("manifest.json", a, file)],
            [("manifest.json", a, file), ("wallpapers/w.heic", b + b, file)],
        ]
        for members in bad { #expect(throws: ExtensionCatalogue.Problem.self) { try PackArchive.members(Self.tar(members), listing: listing) } }
    }

    @Test("A look hashes a pack again only once a file in it is written, added or removed; the others keep their digest (speed spec T10)")
    func digestsKept() throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = dir.appending(path: "themes")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        for id in ["abyss", "floe"] { try FileManager.default.copyItem(at: Self.repo.appending(path: "catalogue/themes/\(id)"), to: library.appending(path: id)) }
        let installer = ThemeInstaller(store: ThemePackStore(root: library.path, writableRoot: library.path), source: .init { _, _ in Data() })
        let known = ThemeInstaller.Digests()
        let first = installer.installed(["abyss", "floe"], known: known)
        #expect(first == installer.installed(["abyss", "floe"]))
        // A kept digest is what a look answers while the pack's files stay as they were: nothing is read again.
        known.kept.withLock { $0["abyss"]?.digest = "kept"; $0["floe"]?.digest = "kept" }
        #expect(installer.installed(["abyss", "floe"], known: known) == ["abyss": "kept", "floe": "kept"])
        let manifest = library.appending(path: "floe/manifest.json")
        try (try Data(contentsOf: manifest) + Data(" ".utf8)).write(to: manifest)
        try Data("x".utf8).write(to: library.appending(path: "abyss/note.txt"))
        let after = installer.installed(["abyss", "floe"], known: known)
        #expect(after == installer.installed(["abyss", "floe"]) && after["abyss"] != first["abyss"] && after["floe"] != first["floe"])
    }

    @Test("An update trashes the copy installed in whatever folder, lands Extensions/<id> and leaves the extension's data alone")
    func update() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exts = dir.appending(path: "Extensions"), bin = Bin(dir.appending(path: "Trash"))
        try Self.write(#"{"id": "ports", "title": "Ports", "version": "0.9.0", "commands": [{"name": "go", "title": "Go", "mode": "no-view", "run": "run"}]}"#,
                       as: "my-ports", in: exts)
        let prefs = dir.appending(path: "ExtensionData/ports/preferences.json")
        try FileManager.default.createDirectory(at: prefs.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"x": "kept"}"#.utf8).write(to: prefs)
        let installer = ExtensionInstaller(extensions: exts, source: Folder().source, trash: bin.trash)
        let ext = try await installer.install(try #require(try Self.index().entry("ports")))
        #expect(bin.moved.withLock { $0 } == ["my-ports"])
        #expect(ext.version == "1.0.0" && Extension.find(in: exts).extensions.map(\.folder.lastPathComponent) == ["ports"])
        #expect(try String(contentsOf: prefs, encoding: .utf8) == #"{"x": "kept"}"#)
    }

    @Test("An update over Extensions/<id> itself (Sven on build 21: 'The file \"ghostex\" doesn't exist.') trashes the old copy once and lands the new one, its data kept")
    func updateInPlace() async throws {
        // Not under /var: there resolving symlinks rewrites both URLs alike and hid the bug; Pilot's folder has none.
        let dir = try Self.scratch(in: URL.cachesDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let exts = dir.appending(path: "Extensions"), bin = Bin(dir.appending(path: "Trash"))
        try Self.write(#"{"id": "ports", "title": "Ports", "version": "0.9.0", "commands": [{"name": "go", "title": "Go", "mode": "no-view", "run": "run"}]}"#,
                       as: "ports", in: exts)
        let prefs = dir.appending(path: "ExtensionData/ports/preferences.json")
        try FileManager.default.createDirectory(at: prefs.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"x": "kept"}"#.utf8).write(to: prefs)
        let installer = ExtensionInstaller(extensions: exts, source: Folder().source, trash: bin.trash)
        let ext = try await installer.install(try #require(try Self.index().entry("ports")))
        #expect(bin.moved.withLock { $0 } == ["ports"])
        #expect(ext.version == "1.0.0" && Extension.find(in: exts).extensions.map { "\($0.folder.lastPathComponent) \($0.version ?? "-")" } == ["ports 1.0.0"])
        #expect(try String(contentsOf: prefs, encoding: .utf8) == #"{"x": "kept"}"#)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["ExtensionData", "Extensions", "Trash"], "nothing left aside")
    }

    @Test("An update whose download fails leaves the old version installed and nothing trashed")
    func updateDownloadFails() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exts = dir.appending(path: "Extensions"), bin = Bin(dir.appending(path: "Trash"))
        try Self.write(#"{"id": "ports", "title": "Ports", "version": "0.9.0", "commands": [{"name": "go", "title": "Go", "mode": "no-view", "run": "run"}]}"#,
                       as: "ports", in: exts)
        let offline = ExtensionCatalogue.Source { path, _ in
            guard path.hasSuffix("main.py") else { return try Data(contentsOf: ExtensionCatalogueTests.fixture.appending(path: path)) }
            throw URLError(.notConnectedToInternet)
        }
        let installer = ExtensionInstaller(extensions: exts, source: offline, trash: bin.trash)
        await #expect(throws: URLError.self) { try await installer.install(try #require(try Self.index().entry("ports"))) }
        #expect(Extension.find(in: exts).extensions.map { "\($0.folder.lastPathComponent) \($0.version ?? "-")" } == ["ports 0.9.0"] && bin.moved.withLock { $0 }.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["Extensions"])
    }

    @Test("A folder named the id that holds another extension, or none, is refused with why and left as it was")
    func folderTaken() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exts = dir.appending(path: "Extensions"), bin = Bin(dir.appending(path: "Trash"))
        let installer = ExtensionInstaller(extensions: exts, source: Folder().source, trash: bin.trash)
        let entry = try #require(try Self.index().entry("ports"))
        try Self.write(#"{"id": "other", "title": "Other", "commands": [{"name": "go", "title": "Go", "mode": "no-view", "run": "run"}]}"#, as: "ports", in: exts)
        await #expect(throws: ExtensionCatalogue.Problem.folderTaken(id: "ports", why: #"holds extension "other""#)) { try await installer.install(entry) }
        try FileManager.default.removeItem(at: exts.appending(path: "ports"))
        try FileManager.default.createDirectory(at: exts.appending(path: "ports"), withIntermediateDirectories: true)
        await #expect(throws: ExtensionCatalogue.Problem.folderTaken(id: "ports", why: "is not an extension (no extension.json)")) { try await installer.install(entry) }
        #expect(bin.moved.withLock { $0 }.isEmpty && Extension.find(in: exts).extensions.isEmpty)
        #expect(ExtensionCatalogue.Problem.folderTaken(id: "ports", why: "is not an extension (no extension.json)").reason
                == "Extensions already has a folder named ports that is not an extension (no extension.json). Move it away first.")
    }

    @Test("What arrives must read as an extension with the entry's id")
    func wrongID() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let manifest = Data(#"{"id": "kill", "title": "Kill", "commands": [{"name": "go", "title": "Go", "mode": "no-view", "run": "run"}]}"#.utf8)
        let run = Data("#!/bin/sh\n".utf8)
        let served = Folder(swapped: ["extensions/ports/extension.json": manifest, "extensions/ports/run": run])
        let entry = ExtensionCatalogue.Entry(id: "ports", title: "Ports", version: "1.0.0", description: "", files: [
            .init(path: "extension.json", sha256: ExtensionCatalogue.sha256(manifest), size: manifest.count),
            .init(path: "run", sha256: ExtensionCatalogue.sha256(run), size: run.count, executable: true),
        ])
        let installer = ExtensionInstaller(extensions: dir.appending(path: "Extensions"), source: served.source, trash: Bin(dir.appending(path: "Trash")).trash)
        await #expect(throws: ExtensionCatalogue.Problem.wrongID(found: "kill", expected: "ports")) { try await installer.install(entry) }
        let noRun = ExtensionCatalogue.Entry(id: "ports", title: "Ports", version: "1.0.0", description: "", files: [entry.files[0]])
        await #expect(throws: ExtensionCatalogue.Problem.notAnExtension("command go: run is not an executable file in the folder")) {
            try await installer.install(noRun)
        }
    }

    @Test("Remove moves the extension's folder to the Trash and keeps its data; one not installed says so")
    func remove() throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exts = dir.appending(path: "Extensions"), bin = Bin(dir.appending(path: "Trash"))
        try Self.write(#"{"id": "ports", "title": "Ports", "commands": [{"name": "go", "title": "Go", "mode": "no-view", "run": "run"}]}"#, as: "p", in: exts)
        let installer = ExtensionInstaller(extensions: exts, source: Folder().source, trash: bin.trash)
        #expect(try installer.remove("ports") == "Ports")
        #expect(bin.moved.withLock { $0 } == ["p"] && Extension.find(in: exts).extensions.isEmpty)
        #expect(throws: ExtensionCatalogue.Problem.notInstalled("ports")) { try installer.remove("ports") }
        #expect(ExtensionCatalogue.removedLine("Ports") == "Ports moved to the Bin. Pilot keeps its settings.")
    }

    // MARK: The page's place

    @Test("pilot://open?page=extensions&tab=catalogue opens the one Extensions list at its catalogue, Install's old catalogue Pilot's command-line tools; Extensions has no tabs (Q601)")
    func place() {
        #expect(AppPlace.linked(URL(string: "pilot://open?page=extensions&tab=catalogue")!) == AppPlace(.extensions, .extensionCatalogue))
        #expect(AppPlace.linked(URL(string: "pilot://open?page=install&tab=catalogue")!) == AppPlace(.general, .helpers))
        #expect(AppPlace.linked(URL(string: "pilot://open?page=pomodoro")!) == AppPlace(.extensions, .extensionCatalogue))
        #expect(AppPage.extensions.tabs.isEmpty)
        #expect(AppPlace.search("pomodoro").first == AppPlace(.extensionCatalogue) && AppPlace.search("install extension") == [AppPlace(.extensionCatalogue)])
    }
}
