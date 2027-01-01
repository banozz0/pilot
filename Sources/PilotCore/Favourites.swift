import Foundation

/// The launcher's favourites: which rows they are, by frecency key, and the order he put them in. A favourite he never
/// placed stands after the placed ones, by name, so with no order at all they stand by name.
public struct Favourites: Equatable, Sendable, ExpressibleByArrayLiteral {
    public private(set) var rows: Set<String>
    /// The placed ones, first to last; a key here that is no favourite (an older Pilot took it out) is only a stale string.
    public private(set) var order: [String]
    /// False when favourites-order.json is there and does not read: no change may write over it (FavouriteBook.move says so).
    public internal(set) var orderReads = true

    public init(_ rows: Set<String> = [], order: [String] = []) { (self.rows, self.order) = (rows, order) }
    public init(arrayLiteral rows: String...) { self.init(Set(rows)) }

    public var isEmpty: Bool { rows.isEmpty }
    public func contains(_ row: String) -> Bool { rows.contains(row) }

    /// A new favourite goes last once every one there has a place; before one that never got any (an older Pilot added it) it
    /// would push that one's number on, so it stands with those, by name.
    public mutating func set(_ row: String, _ on: Bool) {
        guard on != rows.contains(row) else { return }
        order.removeAll { $0 == row }
        if on {
            if !order.isEmpty, rows.isSubset(of: order) { order.append(row) }
            rows.insert(row)
        } else { rows.remove(row) }
    }

    /// Puts `row` before `next`, last with none, among the favourites as `shown` lists them. It moves that row alone: it adds
    /// and takes out no favourite, and one `shown` does not know yet stays last.
    public mutating func move(_ row: String, before next: String?, shown: [String]) {
        guard orderReads, rows.contains(row), row != next else { return }
        var placed = shown.filter { $0 != row && rows.contains($0) }
        placed.insert(row, at: next.flatMap(placed.firstIndex) ?? placed.endIndex)
        order = placed
    }

    /// One favourite as its place is told: `late` is a bookmark, read once the launcher is up, which stands last so no
    /// number already on a row moves then.
    public typealias Named = (key: String, title: String, late: Bool)

    /// Whether `a` stands before `b`: the launcher and the Launcher page both ask this.
    public func leads(_ a: Named, _ b: Named) -> Bool {
        if a.late != b.late { return b.late }
        let places = (order.firstIndex(of: a.key) ?? .max, order.firstIndex(of: b.key) ?? .max)
        if places.0 != places.1 { return places.0 < places.1 }
        return a.title.localizedStandardCompare(b.title) == .orderedAscending
    }
}

/// The favourites on disk: favourites.json, a JSON list of row keys as every Pilot since the first has kept it, and beside
/// it favourites-order.json, his order, which an older Pilot neither reads nor touches.
public struct FavouritesStore: Sendable {
    /// ~/Library/Application Support/Pilot/favourites.json
    public static let standard = FavouritesStore(url: PilotFolder.support.appending(path: "favourites.json"))

    public let url: URL
    public var orderURL: URL { url.deletingLastPathComponent().appending(path: url.deletingPathExtension().lastPathComponent + "-order.json") }

    public init(url: URL) { self.url = url }

    /// None before the first favourite. A favourites.json that does not decode throws, so no save wipes it; with an order
    /// that does not, the favourites themselves still list, by name (`orderReads`).
    public func load() throws -> Favourites {
        let rows = try JSONFile<[String]>(url: url).load(or: []), order = try? JSONFile<[String]>(url: orderURL).load(or: [])
        var read = Favourites(Set(Self.current(rows)), order: Self.current(order ?? []))
        read.orderReads = order != nil
        return read
    }

    /// Writes what differs from `old`, the order first: one without its favourite means nothing.
    public func save(_ favourites: Favourites, over old: Favourites = []) throws {
        if favourites.order != old.order { try JSONFile(url: orderURL).save(favourites.order) }
        if favourites.rows != old.rows || !FileManager.default.fileExists(atPath: url.path) { try JSONFile(url: url).save(favourites.rows.sorted()) }
    }

    private static func current(_ keys: [String]) -> [String] { keys.compactMap { RetiredActions.current(key: $0) } }
}
