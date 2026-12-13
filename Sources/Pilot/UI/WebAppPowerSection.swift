import SwiftUI
import WebApps

/// A web app's page, Power (spec pilot-web-apps T8–T12, lane C): Pilot's recipe, own CSS and JS, blocking, extensions.
/// The page (WebAppPage, lane A) owns the settings and their saving; this edits them through the binding. The CSS and JS
/// are drafts until Apply, so typing never re-stamps the app at each key.
struct WebAppPowerSection: View {
    let app: InstalledWebApp
    @Binding var settings: WebAppSettings
    @Environment(\.ink) private var ink
    @State private var css = ""
    @State private var js = ""

    static let recipeInfo = "Pilot's own fixes for this site: content clear of the window buttons, clutter hidden. Your CSS and JavaScript go in after it."
    static let ownInfo = "Runs in every page of this app, in the main frame, with the site's cookies. CSS goes in before the page draws, JavaScript once it has loaded."

    var body: some View {
        own
        blocking
    }

    private var own: some View {
        KitBlock(title: "Power", symbol: "bolt", note: "Pilot's recipe and your own CSS and JavaScript.") {
            BlockRow(first: true) {
                Toggle(Recipes.for(host: app.url.host() ?? "") == nil ? "Pilot's recipe (none for this site yet)" : "Pilot's recipe",
                       isOn: $settings.recipe).toggleStyle(.pilotSwitchRow(info: Self.recipeInfo))
            }
            BlockRow { editor("Your CSS", text: $css) }
            BlockRow { editor("Your JavaScript", text: $js) }
            BlockRow {
                HStack {
                    FinePrint(text: Self.ownInfo)
                    Spacer()
                    Button("Apply") { settings.css = css; settings.js = js }
                        .buttonStyle(.pilotPrimary).disabled(css == settings.css && js == settings.js)
                }
            }
        }
        .task(id: app.id) { css = settings.css; js = settings.js }
    }

    /// Three switches, one list each, downloaded from its authors when switched on and refreshed weekly (T10).
    private var blocking: some View {
        KitBlock(title: "Blocking", symbol: "hand.raised", note: "Lists download from their authors when you switch them on, then weekly.") {
            BlockRow(first: true) { Toggle("Ads", isOn: $settings.blockAds).toggleStyle(.pilotSwitchRow(info: Self.listInfo("ads"))) }
            BlockRow { Toggle("Trackers", isOn: $settings.blockTrackers).toggleStyle(.pilotSwitchRow(info: Self.listInfo("trackers"))) }
            BlockRow { Toggle("Cookie banners", isOn: $settings.blockCookies).toggleStyle(.pilotSwitchRow(info: Self.listInfo("cookies"))) }
        }
    }

    static func listInfo(_ id: String) -> String {
        guard let list = ContentBlocking.lists.first(where: { $0.id == id }) else { return "" }
        return "\(list.name), from \(list.url.host() ?? ""). Pilot uses its plain rules (blocked hosts, hidden elements) and skips the rest."
    }

    private func editor(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(ink.ui(12)).foregroundStyle(ink.muted)
            TextEditor(text: text)
                .font(.system(.caption, design: .monospaced))
                .autocorrectionDisabled()
                .frame(height: 90)
                .pilotField()
        }
        .padding(.vertical, 6)
    }
}
