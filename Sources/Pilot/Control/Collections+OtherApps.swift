import Foundation
import PilotCore

extension ControlVerbs {
    /// `pilot list other-apps` (spec dropdown-panel): the Other apps panel as it would list now, read-only: each app's
    /// name, bundle id, kept or not, place in the panel's order, news and its source, item count and right-click actions,
    /// beside the item's style and sort; with --filter, what typing that leaves, prefix matches first, and its "n of m".
    /// A module not shown (a sandbox host, Other apps off) scans once first. Never an item's own words beyond its label.
    func registerOtherApps(_ bar: @escaping @Sendable @MainActor () -> BarItemsStore, _ reach: BarReach) {
        register(ControlCollection(
            "other-apps",
            help: "Other apps' menu bar apps as the top bar's Other apps panel lists them: style (grid, list, row or oneButton), sort (bar, name or recent), each app's name, bundle id, kept (shown in the bar, left of the chevron, and last in the panel), order in the panel, news (its Dock badge, else its unread notifications in Pilot's bell) and source, items (0 for a kept app with no icon now) and right-click actions; the list style adds its sections. --filter lists what typing that leaves, prefix matches first.",
            listFlags: [.init("filter", help: "what is typed in the panel's filter", required: false)]
        ) { args throws(ControlError) in
            guard let apps = reach.menuApps() else { throw ControlError(.notReady, "Pilot's bar is not up yet; ask again in a moment") }
            if !apps.isFollowing { await apps.refresh() }
            await OtherAppsNews.read(apps)
            return Self.otherApps(apps, entry: bar().settings.entry(.otherApps), query: args.value("filter") ?? "")
        })
    }

    static func otherApps(_ apps: MenuApps, entry: BarEntry, query: String) -> JSONValue {
        let all = apps.panelApps { apps.news(for: $0) }
        let recent = OtherAppsRecent.shared.record.pressed
        let ordered = OtherAppsPanel.ordered(all, kept: entry.keptApps, sort: entry.appSort, recent: recent, name: AppsModule.displayName)
        let shown = OtherAppsPanel.filter(ordered, query)
        func row(_ app: OtherAppsPanel.App, order: Int) -> JSONValue {
            .object(["name": .string(app.name), "bundleId": app.bundleId.map(JSONValue.string) ?? .null,
                     "kept": .bool(app.inBar), "order": .number(Double(order)),
                     "news": .number(Double(app.news.count ?? 0)), "hasNews": .bool(app.news.has),
                     "newsSource": app.news.source.map { .string($0.rawValue) } ?? .null,
                     "items": .number(Double(app.items.count)),
                     "actions": .array(app.actions.map { .string($0.rawValue) })])
        }
        var answer: [String: JSONValue] = [
            "style": .string(entry.style.rawValue), "sort": .string(entry.appSort.rawValue),
            "filter": .string(query), "count": OtherAppsPanel.count(shown: shown.count, of: ordered.count, query: query).map(JSONValue.string) ?? .null,
            "news": .bool(ordered.contains { $0.news.has && !$0.inBar }),
            "apps": .array(shown.enumerated().map { row($1, order: $0) }),
            "kept": .array(ordered.enumerated().filter(\.element.inBar).map { row($1, order: $0) }),
        ]
        if entry.style == .list {
            answer["sections"] = .array(OtherAppsPanel.sections(ordered, sort: entry.appSort, recent: recent, query: query).map { section in
                .object(["title": .string(section.title), "apps": .array(section.apps.map { .string($0.name) })])
            })
        }
        return .object(answer)
    }
}
