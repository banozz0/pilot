import Foundation
import PilotCore

/// How much of each kind a setup holds, as a person counts it: a snippet, a note, an extension, not files.
public struct SetupAmount: Codable, Equatable, Sendable { public var count = 0, size = 0 }

/// Something that arrived off.
public struct SetupOff: Codable, Equatable, Sendable {
    /// "Scripts/backup.sh", "Extensions/mine", or an action's id.
    public var name: String
    /// Nil for an action: Pilot knows what it is called.
    public var title: String?
    /// One of this Mac's own has that name, and turning this on takes its place.
    public var replaces: Bool?
}

extension Setup {
    public func amounts() -> [String: SetupAmount] {
        var amounts: [SetupKind: SetupAmount] = [:], units: Set<String> = []
        for (place, value) in values {
            guard let kind = kinds[place] else { continue }
            amounts[kind, default: .init()].size += value.size
            amounts[kind, default: .init()].count += count(place, value, &units)
        }
        amounts[.extensions, default: .init()].count += contents.extensions.count + contents.webApps.count
        amounts[.theme, default: .init()].count += contents.themes.count
        amounts[.widgets, default: .init()].count += contents.widgets.count
        return Dictionary(uniqueKeysWithValues: amounts.filter { $0.value.count > 0 }.map { ($0.key.rawValue, $0.value) })
    }

    private func count(_ place: SetupPlace, _ value: SetupValue, _ units: inout Set<String>) -> Int {
        guard case .file(let root, let path) = place else {
            // An extension's settings are part of it; a Mac setting is one.
            if case .setting = place { return 1 } else { return 0 }
        }
        guard root == .support else { return path.contains("/") || !path.contains(".") || path.hasPrefix(".") || path == "pins.json" ? 0 : 1 }
        if path.hasPrefix("ThemeSystem/packs/") { return units.insert(path.split(separator: "/").prefix(3).joined(separator: "/")).inserted ? 1 : 0 }
        if let (folder, id) = SetupStore.code(path) { return units.insert("\(folder)/\(id)").inserted ? 1 : 0 }
        guard SetupMerge.lists[path] != nil, let data = try? value.data(), let json = try? SetupJSON.read(data) else { return path.hasPrefix("Scripts/") || path.hasPrefix("GIFs/") ? 1 : 0 }
        switch path {
        case "binds.json": return SetupMerge.custom(json).count + ["apps", "mouse", "holds"].reduce(0) { $0 + (json.fields[$1]?.items.count ?? 0) }
        case "rings.json": return json.fields["rings"]?.items.count ?? 0
        case "workspace-presets.json": return json.fields["presets"]?.fields.count ?? 0
        case "Speech/vocabulary.json": return (json.fields["words"]?.items.count ?? 0) + (json.fields["replacements"]?.items.count ?? 0)
        case "reminders.json": return json.fields["upcoming"]?.items.count ?? 0
        default: return json.items.count
        }
    }
}

private extension URL {
    var hasFiles: Bool { (try? resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
}

extension SetupStore {
    /// What arrived off and waits, each once: an action of a script or extension that waits is that one's.
    public func waitingOff() throws -> [SetupOff] {
        var units: Set<String> = []
        let base = setups.appending(path: "Off", directoryHint: .isDirectory)
        for folder in ["Scripts", "Extensions", "Widgets", "WebApps"] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: base.appending(path: folder).path(percentEncoded: false))) ?? []
            units.formUnion(names.filter { !$0.hasPrefix(".") }.compactMap { name in
                // A folder among the scripts keeps its name: only its files have the ending.
                folder != "Scripts" || base.appending(path: "Scripts/\(name)").hasFiles ? name : SetupStore.woken(name)?.path
            }.map { "\(folder)/\($0)" })
        }
        let links = (try? Data(contentsOf: url(.support, "quicklinks.json"))).flatMap { try? SetupJSON.read($0) }?.items ?? []
        func title(_ unit: String) -> String {
            let name = String(unit.split(separator: "/")[1])
            if unit.hasPrefix(SetupContents.WebApp.folder) {
                let app = (try? Data(contentsOf: base.appending(path: "\(unit)/app.json"))).flatMap { try? JSONDecoder().decode(SetupContents.WebApp.self, from: $0) }
                return "Add-ons of \(app?.name ?? "a web app")"
            }
            let file = unit + (unit.hasPrefix("Widgets/") ? "/widget.json" : "/extension.json")
            return [false, true].lazy.compactMap { runs in try? Data(contentsOf: self.url(.support, Self.waiting(file, runs: runs))) }.first.flatMap(Self.manifest(in:)).flatMap { $0.title.isEmpty ? nil : $0.title } ?? name
        }
        let ids = (settings.value(SetupMarks.offKey) as? [String] ?? []).filter { id in !units.contains { Self.unit($0, runs: id) } }
        func replaces(_ unit: String) -> Bool? { FileManager.default.fileExists(atPath: url(.support, unit).path(percentEncoded: false)) ? true : nil }
        return units.sorted().map { .init(name: $0, title: title($0), replaces: replaces($0)) } + ids.sorted().map { id in
            .init(name: id, title: links.first { id == Quicklink.prefix + ($0.fields["id"]?.string ?? "-") }?.fields["name"]?.string)
        }
    }

    /// Gives an extension or widget that came from Pilot's list the settings that waited for it: only what it has none of.
    public func settle() throws {
        for (data, file) in [("ExtensionData", "preferences.json"), ("WidgetData", "settings.json")] {
            let base = setups.appending(path: "Off/\(data)")
            for id in (try? FileManager.default.contentsOfDirectory(atPath: base.path(percentEncoded: false))) ?? [] where Extension.isName(id) {
                let path = "\(data)/\(id)/\(file)", held = setups.appending(path: "Off/\(path)")
                guard let manifest = manifest(for: path), case .object(let waiting)? = (try? Data(contentsOf: held)).flatMap({ try? SetupJSON.read($0) }) else { continue }
                let there = try reachable(.support, path) == .file
                guard case .object(var fields) = there ? try SetupJSON.read(Data(contentsOf: url(.support, path))) : .object([:]) else { continue }
                let new = waiting.filter { manifest.plain.contains($0.key) && fields[$0.key] == nil }
                if !new.isEmpty {
                    fields.merge(new) { old, _ in old }
                    try FileManager.default.createDirectory(at: url(.support, path).deletingLastPathComponent(), withIntermediateDirectories: true)
                    try SetupJSON.file(.object(fields)).write(to: url(.support, path), options: .atomic)
                }
                try FileManager.default.removeItem(at: held)
                rmdir(held.deletingLastPathComponent().path(percentEncoded: false))
            }
        }
    }
}
