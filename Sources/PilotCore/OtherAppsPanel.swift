import Foundation

/// How the Other apps panel orders its apps (spec dropdown-panel T7): macOS's own bar order, by name, or by the last
/// press from the panel. One setting on the Other apps item.
public enum OtherAppsSort: String, Codable, CaseIterable, Sendable {
    case bar, name, recent

    public var title: String {
        switch self {
        case .bar: "Bar order"
        case .name: "Name"
        case .recent: "Recently used"
        }
    }
}

/// The Other apps panel's model (spec dropdown-panel): every other app's menu bar items behind one chevron, in a grid, a
/// list or a row under the bar, typed to filter. A value with no AppKit, so `pilot list other-apps` and each layout read
/// the same rows. Ideas only from Drop Down (getdropdown.app), never its code or art.
public enum OtherAppsPanel {
    /// One app as the panel shows it.
    public struct App: Equatable, Sendable {
        public let name: String
        public let bundleId: String?
        /// Its place in macOS's bar, from the left.
        public let order: Int
        /// Its items' labels, in macOS's bar order.
        public let items: [String]
        public var news: News

        public init(name: String, bundleId: String?, order: Int, items: [String], news: News = .none) {
            self.name = name; self.bundleId = bundleId; self.order = order; self.items = items; self.news = news
        }

        /// One of macOS's own (Control Centre, MenuBarAgent…): it offers only its menu and Show in the bar.
        public var isSystem: Bool { bundleId.map { DriveRoute.systemMenuApps.contains($0.lowercased()) } ?? false }

        /// What its right-click menu offers, in order (T4).
        public var actions: [Action] { isSystem ? [.menu, .keep] : Action.allCases }
    }

    /// What a right-click on an app offers (T4): its menu (Return), Show in the bar (⌘Return), Open app, Show in Finder,
    /// Quit (⌘Q). A quit asks the app to quit, never forces it.
    public enum Action: String, CaseIterable, Sendable {
        case menu, keep, open, reveal, quit

        public func title(_ app: String) -> String {
            switch self {
            case .menu: "Open \(app)’s menu"
            case .keep: "Show in the bar"
            case .open: "Open \(app)"
            case .reveal: "Show in Finder"
            case .quit: "Quit \(app)"
            }
        }
    }

    /// Where an app's news comes from (T5): its Dock badge, or Pilot's notification bell.
    public enum NewsSource: String, Sendable { case dock, bell }

    /// An app's news: a count, or news with no count (a badge of "•" or "!"); none when `source` is nil.
    public struct News: Equatable, Sendable {
        public let count: Int?
        public let source: NewsSource?
        public static let none = News(count: nil, source: nil)
        public var has: Bool { source != nil }

        public init(count: Int?, source: NewsSource?) { self.count = count; self.source = source }

        /// The badge if it has one, else its unread bell rows, never both added: one message would count twice. An empty
        /// badge is none, a number its count, any other text news with no count.
        public static func of(badge: String?, bell: Int) -> News {
            let label = badge?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !label.isEmpty {
                if let n = Int(label) { return n > 0 ? News(count: n, source: .dock) : bell > 0 ? News(count: bell, source: .bell) : .none }
                return News(count: nil, source: .dock)
            }
            return bell > 0 ? News(count: bell, source: .bell) : .none
        }

        /// What a cell or row shows: the count, capped at 99+, or a dot's empty text.
        public var label: String { count.map { $0 > 99 ? "99+" : String($0) } ?? "" }
    }

    /// The panel's apps, kept ones out, in `sort`'s order; `recent` maps a bundle id to its last press.
    public static func ordered(_ apps: [App], kept: [String], sort: OtherAppsSort, recent: [String: Date]) -> [App] {
        let hidden = apps.filter { app in !(app.bundleId.map(kept.contains) ?? false) }
        switch sort {
        case .bar: return hidden.sorted { $0.order < $1.order }
        case .name: return hidden.sorted { ($0.name.localizedLowercase, $0.order) < ($1.name.localizedLowercase, $1.order) }
        case .recent:
            return hidden.sorted { a, b in
                let ra = a.bundleId.flatMap { recent[$0] }, rb = b.bundleId.flatMap { recent[$0] }
                switch (ra, rb) {
                case let (x?, y?): return x == y ? a.order < b.order : x > y
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return a.order < b.order
                }
            }
        }
    }

    /// The kept apps, in macOS's bar order: they draw left of the chevron.
    public static func kept(_ apps: [App], kept: [String]) -> [App] {
        apps.filter { $0.bundleId.map(kept.contains) ?? false }.sorted { $0.order < $1.order }
    }

    /// `apps` that match `query`, case aside, on the app's name or an item's label: prefix matches first, each group in
    /// the order given. An empty query keeps them all.
    public static func filter(_ apps: [App], _ query: String) -> [App] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return apps }
        func words(_ app: App) -> [String] { ([app.name] + app.items).map { $0.lowercased() } }
        let prefix = apps.filter { words($0).contains { $0.hasPrefix(q) } }
        let inside = apps.filter { app in !prefix.contains(app) && words(app).contains { $0.contains(q) } }
        return prefix + inside
    }

    /// "4 of 13" while typing; nil with nothing typed.
    public static func count(shown: Int, of total: Int, query: String) -> String? {
        query.trimmingCharacters(in: .whitespaces).isEmpty ? nil : "\(shown) of \(total)"
    }

    /// One of the list layout's sections (T6).
    public struct Section: Equatable, Sendable {
        public let title: String
        public let apps: [App]
    }

    /// The list layout's sections: News, Recently used (the five last pressed), then All in `sort`'s order, each app
    /// once; while typing, one flat list with no title.
    public static func sections(_ ordered: [App], sort: OtherAppsSort, recent: [String: Date], query: String) -> [Section] {
        guard query.trimmingCharacters(in: .whitespaces).isEmpty else { return [Section(title: "", apps: filter(ordered, query))] }
        let news = ordered.filter(\.news.has)
        let used = ordered.filter { app in !news.contains(app) && app.bundleId.flatMap { recent[$0] } != nil }
            .sorted { ($0.bundleId.flatMap { recent[$0] } ?? .distantPast) > ($1.bundleId.flatMap { recent[$0] } ?? .distantPast) }
            .prefix(recentShown)
        let rest = ordered.filter { !news.contains($0) && !used.contains($0) }
        return [Section(title: "News", apps: news), Section(title: "Recently used", apps: Array(used)),
                Section(title: "All · \(sort.title)", apps: rest)].filter { !$0.apps.isEmpty }
    }

    /// How many recently used apps the list layout shows in their own section.
    public static let recentShown = 5

    /// The grid's columns.
    public static let columns = 5

    /// The selection moved by an arrow in a grid of `columns` (1 for a list, `count` for a row): left and right by one,
    /// up and down by a row, kept inside; nil with nothing to select.
    public static func move(_ selection: Int, _ arrow: Arrow, columns: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let step = switch arrow {
        case .left: -1
        case .right: 1
        case .up: -max(columns, 1)
        case .down: max(columns, 1)
        }
        let next = selection + step
        return (0..<count).contains(next) ? next : min(max(selection, 0), count - 1)
    }

    public enum Arrow: Sendable { case left, right, up, down }
}

/// The Other apps panel's Recently used record (T7): bundle id to the time of the last press from the panel, at most
/// `limit`, kept in Pilot's defaults, never sent anywhere.
public struct RecentApps: Codable, Equatable, Sendable {
    public static let limit = 50
    public private(set) var pressed: [String: Date] = [:]

    public init(pressed: [String: Date] = [:]) { self.pressed = pressed }

    /// A press of `bundle` at `date`; the oldest go past `limit`.
    public mutating func record(_ bundle: String, at date: Date) {
        pressed[bundle] = date
        guard pressed.count > Self.limit else { return }
        for (old, _) in pressed.sorted(by: { $0.value < $1.value }).prefix(pressed.count - Self.limit) { pressed[old] = nil }
    }
}
