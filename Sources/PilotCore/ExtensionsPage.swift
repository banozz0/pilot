import Foundation

/// What the Extensions page shows (card agent-bo-95423247): every extension in the Extensions folder with its commands,
/// what it says it touches in plain words, and a field per preference holding its value; then the folders whose
/// extension.json does not read, each with why. Since pilot-1-1 (Q600, Q601) one list holds the installed ones, or under
/// Get the catalogue's others, the picked one's detail beside it.
public enum ExtensionsPage {
    public struct Row: Equatable, Sendable, Identifiable {
        public let ext: Extension
        /// What it says it touches, a line each (notEnforced goes under them).
        public let permissions: [Permission]
        /// Its preferences in the manifest's order, each with the value a run gets now (nil when it has none).
        public var fields: [Field]
        public var id: String { ext.id }

        public init(ext: Extension, permissions: [Permission], fields: [Field]) { self.ext = ext; self.permissions = permissions; self.fields = fields }

        /// Its manifest's version; nil when it says none.
        public var version: String? { ext.version }
        /// Where it shows, each with its pace (pilot-1-1 T6).
        public var surfaces: [Surface] { ExtensionsPage.surfaces(ext) }
        /// The commands only its own views reach, never listed on the page.
        public var hiddenCommands: Int { ext.commands.count - ext.listed.count }
    }

    /// One place an extension shows (pilot-1-1 T6): its top-bar item, its Hyper+Space branch, its page in the window;
    /// `every` how often Pilot asks it again in seconds, nil for Hyper+Space, asked only as it is typed into.
    public struct Surface: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case bar, menu, page }
        public let kind: Kind, every: Int?
        public init(_ kind: Kind, every: Int? = nil) { self.kind = kind; self.every = every }
    }

    /// Where `ext` shows: its bar item, Hyper+Space while it lists a command, its page.
    public static func surfaces(_ ext: Extension) -> [Surface] {
        var surfaces: [Surface] = []
        if let bar = ext.bar { surfaces.append(Surface(.bar, every: bar.every)) }
        if !ext.listed.isEmpty { surfaces.append(Surface(.menu)) }
        if let page = ext.page { surfaces.append(Surface(.page, every: page.every)) }
        return surfaces
    }

    /// "in the menu bar, Hyper+Space and a page"; nil when it shows nowhere.
    public static func whereItShows(_ surfaces: [Surface]) -> String? {
        guard !surfaces.isEmpty else { return nil }
        return "in " + spokenList(surfaces.map { switch $0.kind { case .bar: "the menu bar"; case .menu: "Hyper+Space"; case .page: "a page" } })
    }

    // MARK: The one list

    /// One row of the one Extensions list (Q601): an installed extension, or a catalogue entry not installed.
    public struct Entry: Equatable, Sendable, Identifiable {
        public enum Kind: Equatable, Sendable { case installed, catalogue }
        /// What the row's right says: ✓, Update or Get.
        public enum Mark: Equatable, Sendable { case installed, update, get }
        public let id: String, title: String, icon: String?
        /// Its one line: what it is for, in its own words.
        public let line: String
        public let version: String?
        public let kind: Kind, mark: Mark

        public init(id: String, title: String, icon: String?, line: String, version: String?, kind: Kind, mark: Mark) {
            self.id = id; self.title = title; self.icon = icon; self.line = line; self.version = version; self.kind = kind; self.mark = mark
        }
    }

    /// The list's filters: the installed ones, the catalogue's not installed (Get: browsing it never lists an installed
    /// one, Sven 2026-11-22), the installed ones the catalogue has newer.
    public enum Filter: String, CaseIterable, Sendable {
        case installed, get, updates
        public var title: String { switch self { case .installed: "Installed"; case .get: "Get"; case .updates: "Updates" } }
    }

    /// What the list shows under a filter and a search, and the counts its filters and search wear, which neither moves.
    public struct Listing: Equatable, Sendable {
        /// The rows the filter and the search leave: installed ones, or under Get the catalogue's others.
        public let shown: [Entry]
        /// The installed ones, and the catalogue's others (its size, past what is installed).
        public let installedCount: Int, catalogueCount: Int
        /// The installed ones the catalogue has newer, by id, whatever the filter and search show: Update all's.
        public let updatable: [String]
        public var updates: Int { updatable.count }

        public func count(_ filter: Filter) -> Int {
            switch filter { case .installed: installedCount; case .get: catalogueCount; case .updates: updates }
        }
    }

    /// Under Installed and Updates the installed ones, A to Z as the folder reads; under Get the catalogue's entries not
    /// installed as the catalogue sorts them (nil before it is read); `query` narrows them, the counts stay whole.
    public static func listing(_ rows: [Row], catalogue: [ExtensionCatalogue.Entry]?, filter: Filter = .installed, query: String = "") -> Listing {
        let installed = Dictionary(rows.map { ($0.id, ExtensionCatalogue.Installed(id: $0.id, version: $0.version, folder: $0.ext.folder)) }) { a, _ in a }
        let offered = Dictionary((catalogue ?? []).map { ($0.id, $0) }) { a, _ in a }
        func entry(_ row: Row) -> Entry {
            let update = offered[row.id].map { ExtensionCatalogue.standing(of: $0, installed: installed) == .update } ?? false
            return Entry(id: row.id, title: row.ext.title, icon: row.ext.icon, line: row.ext.description, version: row.version,
                         kind: .installed, mark: update ? .update : .installed)
        }
        let mine = rows.map(entry)
        let others = ExtensionCatalogue.offered(catalogue ?? [], installed: installed)
        let q = query.trimmingCharacters(in: .whitespaces)
        // Only the search the filter shows runs.
        let shown: [Entry]
        if filter == .get {
            shown = ExtensionCatalogue.search(others, q).map {
                Entry(id: $0.id, title: $0.title, icon: $0.icon, line: $0.description, version: $0.version, kind: .catalogue, mark: .get)
            }
        } else {
            let found = q.isEmpty ? mine : FuzzyRanker.Filter(q).filter(rows) { row in
                [row.ext.title, row.id, row.ext.description] + row.ext.examples + row.ext.listed.map(\.title)
            }.map(entry)
            shown = filter == .updates ? found.filter { $0.mark == .update } : found
        }
        return Listing(shown: shown, installedCount: mine.count, catalogueCount: others.count,
                       updatable: mine.filter { $0.mark == .update }.map(\.id))
    }

    public struct Field: Equatable, Sendable, Identifiable {
        @Held public private(set) var preference: Extension.Preference
        public let value: JSONValue?
        public var id: String { preference.name }

        public init(preference: Extension.Preference, value: JSONValue?) { self.preference = preference; self.value = value }

        /// A required preference with no value: its command does not run.
        public var isMissing: Bool { preference.isMissing(value) }
    }

    /// One thing an extension says it touches, in plain words, with its kind so the page can draw its symbol.
    public struct Permission: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case network, clipboard, files, actions, nothing }
        public let kind: Kind, text: String
        public init(_ kind: Kind, _ text: String) { self.kind = kind; self.text = text }
    }

    /// The line under every extension's permissions.
    public static let notEnforced = "This is what the extension says it uses. Pilot can't stop it from using more."

    /// The page's rows: `found`'s extensions by title with their values from `values`, a Pilot action named by `label`
    /// when it has one.
    public static func rows(_ found: Extension.Found, values: (Extension) -> [String: JSONValue],
                            label: (String) -> String? = { _ in nil }) -> [Row] {
        found.extensions.map { ext in
            let values = values(ext)
            return Row(ext: ext, permissions: permissions(ext.permissions, label: label),
                       fields: ext.preferences.map { Field(preference: $0, value: values[$0.name]) })
        }
    }

    /// `permissions` in plain words, a line per kind it declares; "Doesn't say that it uses anything" when none. `label` is the
    /// registry's: an action it names no label for is not on this Mac. The actions an extension row is never let run
    /// (ExtensionList.allowsPilot against that registry: one Pilot lacks, Wi-Fi, power, a shell, …) get a line of their
    /// own, so the page never says it runs one (T52 review).
    public static func permissions(_ permissions: Extension.Permissions, label: (String) -> String? = { _ in nil }) -> [Permission] {
        var lines: [Permission] = []
        if !permissions.network.isEmpty { lines.append(Permission(.network, "Connects to \(spokenList(permissions.network))")) }
        if permissions.clipboard { lines.append(Permission(.clipboard, "Reads and writes the clipboard")) }
        if !permissions.files.isEmpty { lines.append(Permission(.files, "Reads and writes \(spokenList(permissions.files))")) }
        let (runs, refused) = permissions.actions.reduce(into: ([String](), [String]())) { split, id in
            if ExtensionList.allowsPilot(id, isRegistered: { label($0) != nil }) { split.0.append(id) } else { split.1.append(id) }
        }
        if !runs.isEmpty { lines.append(Permission(.actions, "Runs Pilot actions: \(spokenList(runs.map { label($0) ?? $0 }))")) }
        if !refused.isEmpty {
            lines.append(Permission(.actions, "Asks for Pilot actions that Pilot won't let it run: \(spokenList(refused.map { label($0) ?? $0 }))"))
        }
        return lines.isEmpty ? [Permission(.nothing, "Doesn't say that it uses anything")] : lines
    }
}
