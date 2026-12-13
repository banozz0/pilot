import Foundation
import Testing
@testable import WebApps

/// Lane C of spec pilot-web-apps (T8, T10–T12): the template's own CSS and JS, blocking and extensions, proved headless
/// on a stamped app against a local fixture server, each app with a WebKit store of its own. The T12 catalogue tests
/// download from GitHub and load example.com and github.com; the rest stay on the fixture.
/// Live only (each launches a stamped app headless): PILOT_LIVE=1 swift test --filter PowerTests.
@Suite("Web app power", .serialized)
struct PowerTests {
    static let live = ProcessInfo.processInfo.environment["PILOT_LIVE"] == "1"

    /// With the window buttons' corner (T9's inset) under Buttons on hover.
    @Test("Own CSS reaches the page under a strict Content-Security-Policy, own JS runs, and the window top's inset is set (T8)", .enabled(if: live))
    func ownCSSAndJS() throws {
        try Fixture.with { fixture in
            var spec = try fixture.spec(path: "/csp")
            spec.settings.css = "body{outline:3px solid red}"
            spec.settings.js = "window.__pilot=1"
            // The style too: WebKit reads a width of 3px ("medium") with no outline at all.
            let body = "getComputedStyle(document.body)", inset = "getComputedStyle(document.documentElement).getPropertyValue('\(Recipes.insetLeft)')"
            let out = try fixture.run(spec, env: ["PILOT_WINDOW_TOP": "hover",
                                                  "PILOT_EVAL": "[\(body).outlineWidth, \(body).outlineStyle, window.__pilot, \(inset)].join(' ')"])
            #expect(out.contains("PILOT_EVAL result=Optional(3px solid 1 78px)"), "\(out)")
        }
    }

    @Test("The converter takes ||host^ as a block rule and ##selector as a hiding rule, and skips and counts the rest (T10)")
    func convert() throws {
        let converted = ContentBlocking.convert("""
        [Adblock Plus 2.0]
        ! a comment
        ||ads.example^
        ##.banner
        ||ads.example^$third-party
        example.com##.promo
        ##div:has-text(Sponsored)
        ##a{color:red}
        /banner/ad.js
        @@||ads.example^
        ||bad host^
        """)
        #expect(converted.rules == [
            .init(trigger: .init(urlFilter: #"^[^:]+://+([^:/]+\.)?ads\.example[:/]"#), action: .init(type: "block", selector: nil)),
            .init(trigger: .init(urlFilter: ".*"), action: .init(type: "css-display-none", selector: ".banner")),
        ])
        #expect(converted.skipped == 7)
        let json = try #require(ContentBlocking.encoded(converted.rules).first)
        #expect(json.contains(#""url-filter":"^[^:]+:"#) && json.contains(#""type":"css-display-none""#))
    }

    @Test("A download is read up to its cap and refused one byte past it, or at once when its stated length is over (T10, T12)")
    func capped() async throws {
        func body(_ count: Int) -> AsyncStream<UInt8> { AsyncStream { for _ in 0..<count { $0.yield(1) }; $0.finish() } }
        #expect(try await ContentBlocking.capped(body(8), expected: -1, maxBytes: 8)?.count == 8)
        #expect(try await ContentBlocking.capped(body(9), expected: -1, maxBytes: 8) == nil)
        #expect(try await ContentBlocking.capped(body(8), expected: 8, maxBytes: 8)?.count == 8)
        #expect(try await ContentBlocking.capped(body(0), expected: 9, maxBytes: 8) == nil)  // refused before a byte is read
    }

    @Test("Cookie blocking on a list from a local file: the rules compile, and the banner is hidden (T10)", .enabled(if: live))
    func blocksFromList() throws {
        try Fixture.with { fixture in
            let list = fixture.folder.appending(path: "list.txt")
            try "! made up for this test\n||ads.fixture.test^\n##.banner\nexample.com##.promo\n".write(to: list, atomically: true, encoding: .utf8)
            var spec = try fixture.spec(path: "/")
            spec.settings.blockCookies = true
            let out = try fixture.run(spec, env: ["PILOT_BLOCK_LISTS": list.absoluteString,
                                                  "PILOT_EVAL": "getComputedStyle(document.querySelector('.banner')).display"])
            #expect(out.contains("PILOT_BLOCK rules=2 skipped=1"), "\(out)")
            #expect(out.contains("PILOT_EVAL result=Optional(none)"), "\(out)")
        }
    }

    /// The page embeds a frame of its own site and one from localhost, another site: the script asks for every frame of
    /// every site, and runs in the page and its own site's frame only.
    @Test("A local unpacked extension loads and runs its content script on the app's site, never on another (T11)", .enabled(if: live))
    func loadsExtension() throws {
        try Fixture.with { fixture in
            let ext = fixture.folder.appending(path: "pilot-test-ext")
            try FileManager.default.createDirectory(at: ext, withIntermediateDirectories: true)
            try #"{"manifest_version": 3, "name": "Pilot test", "version": "1.0", "content_scripts": [{"matches": ["<all_urls>"], "all_frames": true, "js": ["mark.js"], "run_at": "document_start"}]}"#
                .write(to: ext.appending(path: "manifest.json"), atomically: true, encoding: .utf8)
            try "document.documentElement.dataset.pilotExt = 'yes';".write(to: ext.appending(path: "mark.js"), atomically: true, encoding: .utf8)
            let out = try fixture.run(try fixture.spec(path: "/framed"), env: ["PILOT_EXTENSION_DIR": ext.path,
                                                                              "PILOT_WAIT": "window.__same && window.__other",
                                                                              "PILOT_EVAL": "[document.documentElement.dataset.pilotExt, window.__same, window.__other].join(' ')"])
            #expect(out.contains("PILOT_EXTENSION loaded pilot-test-ext"), "\(out)")
            #expect(out.contains("PILOT_WAIT met") && out.contains("PILOT_EVAL result=Optional(yes yes none)"), "\(out)")
        }
    }

    @Test("A download that is not the pinned file, and a list over plain HTTP, are refused and said (T10, T12)", .enabled(if: live))
    func refusals() throws {
        try Fixture.with { fixture in
            let fake = fixture.folder.appending(path: "fake.zip")
            try Data("not Dark Reader".utf8).write(to: fake)
            var spec = try fixture.spec(path: "/")
            spec.settings.extensions = ["dark-reader"]
            spec.settings.blockCookies = true
            let out = try fixture.run(spec, env: ["PILOT_EXTENSION_SOURCE": fake.absoluteString,
                                                  "PILOT_BLOCK_LISTS": fixture.url("/list.txt"),
                                                  "PILOT_EVAL": "document.title"])
            #expect(out.contains("PILOT_EXTENSION_FAILED dark-reader Dark Reader was refused"), "\(out)")
            #expect(out.contains("PILOT_BLOCK_FAILED cookies not an HTTPS address"), "\(out)")
            #expect(WebExtensionCatalogue.status(in: fixture.power)["dark-reader"]?.contains("not the file Pilot pinned") == true)
            let unpacked = (try? FileManager.default.contentsOfDirectory(atPath: WebExtensionCatalogue.folder(in: fixture.power).path)) ?? []
            #expect(unpacked == ["status.json"], "written: \(unpacked)")  // the refusal said, nothing unpacked
        }
    }

    /// On the fixture's white page, not example.com: example.com is dark already on a Mac in dark mode
    /// (light-dark(#eee,#222)), and Dark Reader then leaves its body as it is.
    @Test("Dark Reader from the catalogue darkens a white page (T12; live, downloads it from GitHub)", .enabled(if: live))
    func darkReader() throws {
        try Fixture.with { fixture in
            var spec = try fixture.spec(path: "/")
            spec.settings.extensions = ["dark-reader"]
            let out = try fixture.run(spec, env: ["PILOT_WAIT": "document.documentElement.dataset.darkreaderScheme === 'dark'",
                                                  "PILOT_EVAL": "getComputedStyle(document.body).backgroundColor"])
            #expect(out.contains("PILOT_EXTENSION loaded dark-reader") && out.contains("PILOT_WAIT met"), "\(out)")
            let rgb = try #require(out.firstMatch(of: /PILOT_EVAL result=Optional\(rgb\((\d+), (\d+), (\d+)\)\)/), "\(out)")
            #expect([rgb.1, rgb.2, rgb.3].allSatisfy { Int($0)! < 80 }, "not dark: \(rgb.0)")
            #expect(WebExtensionCatalogue.status(in: fixture.power) == ["dark-reader": "loaded"])
        }
    }

    @Test("uBlock Origin Lite loads on any site, Refined GitHub on github.com and nowhere else (T12; live)", .enabled(if: live))
    func catalogueLoads() throws {
        try Fixture.with { fixture in
            var spec = try fixture.spec(url: "https://example.com")
            spec.settings.extensions = ["ublock-origin-lite", "refined-github"]
            let out = try fixture.run(spec, env: ["PILOT_EVAL": "1"])
            #expect(out.contains("PILOT_EXTENSION loaded ublock-origin-lite") && !out.contains("loaded refined-github"), "\(out)")
            #expect(WebExtensionCatalogue.status(in: fixture.power)["refined-github"] == "not offered to this site")
        }
        try Fixture.with { fixture in
            var spec = try fixture.spec(url: "https://github.com/refined-github/refined-github")
            spec.settings.extensions = ["refined-github"]
            let out = try fixture.run(spec, env: ["PILOT_EVAL": "1"])
            #expect(out.contains("PILOT_EXTENSION loaded refined-github"), "\(out)")
        }
    }

    @Test("Each catalogue entry's pinned SHA-256 is its download's (T12; live, about 11 MB)", .enabled(if: live))
    func pins() async throws {
        for entry in WebExtensionCatalogue.entries {
            let (data, _) = try await URLSession.shared.data(from: entry.url)
            #expect(WebExtensionCatalogue.matches(data, entry), "\(entry.id)")
        }
    }
}

/// A local web server for one test, a stamped app on it with an account of its own (so a WebKit store of its own), and
/// every folder the run made removed after it.
struct Fixture {
    let port: Int
    let folder: URL
    /// The app's Power folder (PILOT_POWER_DIR): lists, extensions and compiled rules.
    let power: URL
    let account = "power-\(UUID().uuidString.prefix(8).lowercased())"
    /// Every app the run stamped (the catalogue tests stamp example.com and github.com too), to clear their WebKit data.
    let stamped = Stamped()
    final class Stamped: @unchecked Sendable { var ids: Set<String> = [] }

    /// `/` is a plain page; `/csp` the same page with `style-src 'self'`, as GitHub and X send; `/framed` embeds `/inner`
    /// from 127.0.0.1 (its own site) and from localhost (another), each posting its host and its extension mark, or none.
    static let server = """
    import http.server
    PAGE = b"<!doctype html><html><head><title>Fixture</title></head><body><p class='banner'>Banner</p><p>Fixture</p></body></html>"
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            port = self.server.server_address[1]
            body = PAGE
            if self.path.startswith("/framed"):
                body = ("<!doctype html><html><body><script>addEventListener('message', e => { "
                        "window[e.data[0] === 'localhost' ? '__other' : '__same'] = e.data[1] })</script>"
                        "<iframe src='http://127.0.0.1:%d/inner'></iframe><iframe src='http://localhost:%d/inner'></iframe>"
                        "</body></html>" % (port, port)).encode()
            elif self.path.startswith("/inner"):
                body = (b"<!doctype html><html><body><script>parent.postMessage([location.hostname, "
                        b"document.documentElement.dataset.pilotExt || 'none'], '*')</script></body></html>")
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            if self.path.startswith("/csp"):
                self.send_header("Content-Security-Policy", "default-src 'self'; style-src 'self'")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        def log_message(self, *args):
            pass
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    print(server.server_address[1], flush=True)
    server.serve_forever()
    """

    static func with(_ body: (Fixture) throws -> Void) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/python3")
        process.arguments = ["-I", "-c", server]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        defer { process.terminate(); process.waitUntilExit() }
        var line = Data()
        while let byte = try pipe.fileHandleForReading.read(upToCount: 1), !byte.isEmpty, byte != Data("\n".utf8) { line += byte }
        let port = try #require(Int(String(decoding: line, as: UTF8.self)), "the fixture server gave no port")
        let folder = FileManager.default.temporaryDirectory.appending(path: "pilot-power-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fixture = Fixture(port: port, folder: folder, power: folder.appending(path: "power"))
        defer {
            try? FileManager.default.removeItem(at: folder)
            // Only this run's: its account gives each app a bundle id no other app has.
            for id in fixture.stamped.ids {
                WebAppStamperTests.webKitFolders(for: id).forEach { try? FileManager.default.removeItem(at: $0) }
                // Its defaults too: through cfprefsd first, so the domain is not written back, then the empty file it keeps.
                _ = try? WebApps.run("/usr/bin/defaults", ["delete", id], env: [:])
                try? FileManager.default.removeItem(at: URL.libraryDirectory.appending(path: "Preferences/\(id).plist"))
            }
        }
        try body(fixture)
    }

    func url(_ path: String) -> String { "http://127.0.0.1:\(port)\(path)" }

    func spec(path: String) throws -> WebAppSpec { try spec(url: url(path)) }

    func spec(url: String) throws -> WebAppSpec {
        var spec = try WebAppSpec(name: "Power", url: url)
        spec.account = account
        return spec
    }

    /// Stamps the spec ad hoc (no Keychain), runs it headless and returns everything it printed.
    func run(_ spec: WebAppSpec, env: [String: String]) throws -> String {
        stamped.ids.insert(spec.bundleID)
        let app = try WebAppStamper.stamp(spec, template: WebAppStamperTests.template, into: folder, icon: nil, signingIdentity: "-")
        let env = env.merging(["PILOT_HEADLESS": "1", "PILOT_POWER_DIR": power.path]) { $1 }
        return try WebApps.run(app.appending(path: "Contents/MacOS/PilotWebApp").path, [], env: env).output
    }
}
