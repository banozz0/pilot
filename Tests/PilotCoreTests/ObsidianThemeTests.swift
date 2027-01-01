import Foundation
import Testing
@testable import PilotCore

struct ObsidianThemeTests {
    /// Obsidian takes a changed snippet by itself; only the theme that turns the snippet on in a vault needs it opened again.
    @Test func onlyAVaultsFirstThemeAsksForAReopen() throws {
        func plan(_ settings: String, removing: Bool = false) throws -> [ThemeMutation] {
            let bytes = Data(settings.utf8), on = try ThemeDigest.encoded(ObsidianThemeAdapter.element)
            let selector = ThemeSelector.jsonMembership(path: ObsidianThemeAdapter.membershipPath, element: ObsidianThemeAdapter.element, removeEmptyContainer: false)
            return [ThemeMutation(target: ThemeSnapshot(root: "/vault", path: ".obsidian/appearance.json", resolved: "/vault/.obsidian/appearance.json",
                                                         anchor: "/vault", inode: nil, mode: 0o644, bytes: bytes),
                                  selector: selector, before: try ThemeRegions.owned(selector, in: bytes), after: removing ? nil : on, replacement: nil)]
        }
        let first = try plan(#"{"enabledCssSnippets":["mine"]}"#), next = try plan(#"{"enabledCssSnippets":["mine","pilot-theme"]}"#)
        #expect(ObsidianThemeAdapter.followUp(first, root: "/vault")?.contains("open it again once") == true)
        #expect(ObsidianThemeAdapter.followUp(first, root: "/other") == nil)
        #expect(ObsidianThemeAdapter.followUp(next, root: "/vault") == nil)
        #expect(ObsidianThemeAdapter.followUp(try plan(#"{"enabledCssSnippets":["pilot-theme"]}"#, removing: true), root: "/vault") == nil)
    }

    /// Every theme Pilot ships or offers, in Obsidian's dark and light mode: its text on its four backgrounds, and the text
    /// on a coloured button.
    @Test func everyThemeReadsInObsidian() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../..").standardizedFileURL
        let folders = try ["Packaging/ThemePacks", "catalogue/themes"].flatMap {
            try FileManager.default.contentsOfDirectory(at: root.appending(path: $0), includingPropertiesForKeys: nil)
        }.filter { FileManager.default.fileExists(atPath: $0.appending(path: "manifest.json").path) }
        #expect(folders.count > 30)
        for folder in folders {
            let pack = try ThemePack.decode(Data(contentsOf: folder.appending(path: "manifest.json")))
            let css = String(decoding: try ObsidianThemeAdapter.asset(pack), as: UTF8.self), rules = css.matches(of: /([^{}]+)\{([^{}]+)\}/)
            for mode in ["dark", "light"] {
                let rule = try #require(rules.first { $0.1.contains(".theme-" + mode) })
                let inks = Dictionary(uniqueKeysWithValues: rule.2.matches(of: /--([a-z-]+): (#[0-9A-Fa-f]{6});/).map { (String($0.1), Contrast.hex(String($0.2))) })
                let texts = inks.filter { name, _ in name != "text-on-accent" && name != "text-selection" && ["text-", "color-", "code-"].contains { name.hasPrefix($0) } }
                #expect(texts.count == 22)
                for (name, ink) in texts {
                    for (ground, back) in inks where ground.hasPrefix("background-primary") || ground.hasPrefix("background-secondary") {
                        #expect(Contrast.ratio(ink, back) >= 4.5, "\(pack.id) \(mode): \(name) on \(ground)")
                    }
                }
                let button = try #require(inks["interactive-accent"]), label = try #require(inks["text-on-accent"])
                #expect(Contrast.ratio(label, button) >= 4.5, "\(pack.id) \(mode): text on a button")
            }
        }
    }
}
