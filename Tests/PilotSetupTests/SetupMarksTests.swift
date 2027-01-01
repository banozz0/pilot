import Foundation
import Testing
@testable import PilotSetup

/// Every setting Pilot saves and every file it keeps has a mark in Packaging/setup-items.json: it goes along to another
/// Mac, or it stays and says why. A new one without a mark fails here, by name.
@Suite struct SetupMarksTests {
    let marks = MadeUpMac.marks

    /// Names the sources hold the same way that are no setting of Pilot's: actions, files, other apps' names.
    static let notSettings: Set<String> = [
        "CFBundleIdentifier", "CreateDesktop", "ai.ask", "ai.fix", "ai.selection", "ai.selectionTools", "apps.clipboard", "apps.generatePassword", "bar.otherApps",
        "canvas.list", "canvas.new", "com.apple.coregraphics.", "com.apple.mouse.scaling", "com.apple.quarantine", "com.bitwarden.desktop", "cursor.spotlight",
        "dev.banozz.pilot", "dock.nextSet", "file.all", "folders.dress", "folders.reset", "index.html", "legacy", "notes.pin", "notes.tile", "notes.toggle",
        "pilot.page.menu", "pilot.theme.css", "return", "speech.readAloud", "wand.and.sparkles", "widget.json", "workbench.colorCustomizations",
    ]

    private static let sources: [String] = {
        let folder = MadeUpMac.repo.appending(path: "Sources")
        let paths = FileManager.default.enumerator(atPath: folder.path(percentEncoded: false))?.compactMap { $0 as? String } ?? []
        return paths.filter { $0.hasSuffix(".swift") && !$0.hasPrefix("PilotSetup") }.sorted().compactMap { try? String(contentsOf: folder.appending(path: $0), encoding: .utf8) }
    }()

    @Test func everySettingHasAMark() throws {
        let used = try Regex(#"forKey:\s*"([^"\\]+)""#, as: (Substring, Substring).self)
        let named = try Regex(#"\b\w*(?:[kK]ey|Carried|Moved|marker|more|saved|picked|applied)\s*(?::\s*String)?\s*=\s*"([^"\\ ]+)""#, as: (Substring, Substring).self)
        let dotted = try Regex(#"= "([a-zA-Z]+\.[\w.]+)""#, as: (Substring, Substring).self)
        var found: Set<String> = []
        for source in Self.sources where source.contains("efaults") || source.contains("static let key") || source.contains("Key = \"") {
            for line in source.split(separator: "\n") where line.contains("\"") {
                found.formUnion(line.matches(of: used).map { String($0.output.1) })
                found.formUnion(line.matches(of: named).map { String($0.output.1) })
                if ["static let", "private let", "enum Key", "Key"].contains(where: line.contains) { found.formUnion(line.matches(of: dotted).map { String($0.output.1) }) }
            }
        }
        #expect(found.count > 200, "the scan finds the settings")
        // A name that ends in a dot is the start of several: "ai.model.openai".
        let missing = found.subtracting(Self.notSettings).filter { marks.mark(setting: $0) == nil && marks.mark(setting: $0 + "x") == nil }.sorted()
        #expect(missing == [], "no mark in Packaging/setup-items.json: does it go along, or stay?")
    }

    @Test func everyFileInPilotsFolderHasAMark() throws {
        let kept = try Regex(#"PilotFolder\.support\.appending\((?:path|component): "([^"\\]+)""#, as: (Substring, Substring).self)
        let found = Set(Self.sources.flatMap { $0.matches(of: kept).map { String($0.output.1) } })
        #expect(found.count > 20, "the scan finds the files")
        let missing = found.filter { path in
            marks.mark(file: "support/" + path) == nil && !marks.globs(in: .support).contains { SetupMarks.names($0[0], path.split(separator: "/").first.map(String.init) ?? path) }
        }.sorted()
        #expect(missing == [], "no mark in Packaging/setup-items.json: does it go along, or stay?")
    }

    @Test func aNameHasOneMark() {
        let going = marks.settings.values.flatMap(\.self) + marks.after.keys, staying = marks.stays.values.flatMap(\.self)
        #expect(Set(going).count == going.count && Set(staying).count == staying.count)
        #expect(going.filter { key in staying.contains { SetupMarks.names($0, key) } } == [])
        // What may delete is marked, so its test covers it (aLimitNeverGetsLower).
        for key in ["clipboard.keepCount", "clipboard.keepDays", "clipboard.expireSecrets", "clipboard.secretMinutes", "capture.historyCap"] { #expect(marks.keepsMore[key] != nil) }
        #expect(marks.settings.keys.allSatisfy { SetupKind(rawValue: $0) != nil } && marks.files.keys.allSatisfy { SetupKind(rawValue: $0) != nil })
    }

    /// Pilot's own themes, extensions and widgets go by name: the list keeps up with the catalogue.
    @Test func pilotsOwnAreKnown() throws {
        func folders(_ path: String) throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: MadeUpMac.repo.appending(path: path).path(percentEncoded: false)).filter { !$0.contains(".") && !["kit"].contains($0) })
        }
        #expect(try marks.pilots.themes == folders("catalogue/themes").union(folders("Packaging/ThemePacks")))
        #expect(try marks.pilots.extensions == folders("catalogue/extensions"))
        #expect(try marks.pilots.widgets == folders("catalogue/widgets").union(folders("Packaging/widgets")))
    }
}
