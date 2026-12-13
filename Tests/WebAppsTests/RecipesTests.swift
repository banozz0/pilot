import Foundation
import Testing
@testable import WebApps

/// Spec pilot-web-apps T9: Pilot's recipes for the 15 recommended sites, and the rules every recipe keeps: no network,
/// no storage, no page text, no colours. The live check opens chatgpt.com headless, logged out.
@Suite("Web app recipes", .serialized)
struct RecipesTests {
    /// Install › Web apps' ideas (WebAppIdea.all, in the Pilot target), by start link.
    static let recommended = [
        "https://mail.google.com", "https://calendar.google.com", "https://drive.google.com", "https://web.whatsapp.com",
        "https://app.slack.com", "https://discord.com/app", "https://x.com", "https://www.youtube.com", "https://open.spotify.com",
        "https://chatgpt.com", "https://claude.ai", "https://www.notion.so", "https://linear.app", "https://www.figma.com",
        "https://github.com",
    ]

    @Test("Each of the 15 recommended sites has a recipe of its own, and no other Google site takes one")
    func everySiteHasOne() throws {
        for link in Self.recommended {
            let host = try #require(URL(string: link)?.host)
            #expect(Recipes.for(host: host) != nil, "no recipe for \(host)")
        }
        #expect(Recipes.table.count == Self.recommended.count)
        for host in ["docs.google.com", "google.com", "accounts.google.com", "example.com"] {
            #expect(Recipes.for(host: host) == nil, "\(host) took a recipe")
        }
    }

    @Test("A recipe fetches nothing, stores nothing, reads no page text and sets no colour")
    func recipesStayInBounds() {
        let banned = ["fetch(", "XMLHttpRequest", "sendBeacon", "WebSocket", "EventSource", "cookie", "localStorage",
                      "sessionStorage", "indexedDB", "innerText", "textContent", "innerHTML", ".value", "postMessage"]
        for (host, recipe) in Recipes.table {
            for word in ["url(", "@import", "color:", "background", "filter:"] {
                #expect(!recipe.css.contains(word), "\(host) CSS has \(word)")
            }
            for word in banned { #expect(!recipe.js.contains(word), "\(host) JS has \(word)") }
            #expect(recipe.css.filter { $0 == "{" }.count == recipe.css.filter { $0 == "}" }.count, "\(host) CSS braces")
        }
    }

    @Test("Only Buttons on hover makes room for the window buttons")
    func insets() {
        #expect(Recipes.insetScript(.hover).contains("--pilot-inset-left:78px;--pilot-inset-top:28px"))
        for top in [WindowTop.nothing, .strip, .standard] {
            #expect(Recipes.insetScript(top).contains("--pilot-inset-left:0px;--pilot-inset-top:0px"), "\(top)")
        }
    }

    /// The spec's check, logged out: under Buttons on hover the first header starts clear of the buttons, and nothing
    /// clickable sits in their corner (x < 72, y < 28). Live only: PILOT_LIVE=1 swift test --filter RecipesTests.
    @Test("chatgpt.com under Buttons on hover keeps its header and controls clear of the window buttons",
          .enabled(if: ProcessInfo.processInfo.environment["PILOT_LIVE"] == "1"))
    func chatGPTClearsTheButtons() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pilot-recipes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var spec = try WebAppSpec(name: "ChatGPT", url: "https://chatgpt.com")
        // An account of its own: its own bundle id and WebKit store, never Sven's ChatGPT app's.
        spec.account = "recipes-\(UUID().uuidString.prefix(8).lowercased())"
        spec.settings.windowTop = WindowTop.hover.rawValue
        defer {
            try? FileManager.default.removeItem(at: folder)
            WebAppStamperTests.webKitFolders(for: spec.bundleID).forEach { try? FileManager.default.removeItem(at: $0) }
        }
        let app = try WebAppStamper.stamp(spec, template: WebAppStamperTests.template, into: folder, icon: nil, signingIdentity: "-")
        let probe = """
        (() => { const h = document.querySelector('header'); const busy = [...document.querySelectorAll('a[href],button,[role=button]')]
          .filter((e) => { const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0 && r.left < 72 && r.top < 28; });
          return ['title=' + document.title, 'header=' + (h ? Math.round(h.getBoundingClientRect().left) : 'none'), 'busy=' + busy.length, ...busy.map((e) => e.tagName + '[' + (e.getAttribute('aria-label') || '') + ']@' + Math.round(e.getBoundingClientRect().left) + ',' + Math.round(e.getBoundingClientRect().top)),
          'sheets=' + document.adoptedStyleSheets.length].join(' '); })()
        """
        let out = try run(app.appending(path: "Contents/MacOS/PilotWebApp").path, [],
                          env: ["PILOT_HEADLESS": "1", "PILOT_WINDOW_TOP": "hover", "PILOT_EVAL": probe]).output
        if out.contains("Just a moment") { Issue.record("chatgpt.com sent a bot check, not its page: \(out)"); return }
        let line = try #require(out.split(separator: "\n").first { $0.hasPrefix("PILOT_EVAL") }, "\(out)")
        let header = line.firstMatch(of: /header=(\d+)/).flatMap { Int($0.1) }
        #expect((header ?? 0) >= 72, "\(line)")
        #expect(line.firstMatch(of: /busy=(\d+)/).flatMap { Int($0.1) } == 0, "\(line)")
    }
}
