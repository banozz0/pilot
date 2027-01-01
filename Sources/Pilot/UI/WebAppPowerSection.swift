import AppKit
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
    /// What the app last made of each extension (status.json), read when the page opens, not at each redraw.
    @State private var extensionStatus: [String: String] = [:]

    static let recipeInfo = "Pilot's own fixes for this site. They keep the page clear of the window buttons and hide clutter. Your own CSS and JavaScript are added after them."
    static let ownInfo = "This runs on every page of this app, in the main frame and with the site's cookies. CSS is added before the page shows, and JavaScript once it has loaded."

    var body: some View {
        own
        blocking
        extensions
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
        .task(id: app.id) {
            css = settings.css; js = settings.js
            extensionStatus = WebExtensionCatalogue.status(in: WebExtensionCatalogue.power(bundleID: app.bundleID))
        }
    }

    /// Three switches, one list each, downloaded from its authors when switched on and refreshed weekly (T10).
    private var blocking: some View {
        KitBlock(title: "Blocking", symbol: "hand.raised", note: "Pilot downloads these lists from their authors when you switch them on, and again every week.") {
            BlockRow(first: true) { Toggle("Ads", isOn: $settings.blockAds).toggleStyle(.pilotSwitchRow(info: Self.listInfo("ads"))) }
            BlockRow { Toggle("Trackers", isOn: $settings.blockTrackers).toggleStyle(.pilotSwitchRow(info: Self.listInfo("trackers"))) }
            BlockRow { Toggle("Cookie banners", isOn: $settings.blockCookies).toggleStyle(.pilotSwitchRow(info: Self.listInfo("cookies"))) }
        }
    }

    /// The catalogue's entries this site is offered (Refined GitHub on github.com only), each with what the app last made
    /// of it: a download that is not the pinned file is refused, and said here (T12).
    private var extensions: some View {
        KitBlock(title: "Extensions", symbol: "puzzlepiece.extension",
                        note: "Pilot downloads these from their authors when you switch them on, and checks that each one is the version it expects.") {
            ForEach(Array(WebExtensionCatalogue.offered(to: app.url.host() ?? "").enumerated()), id: \.element.id) { index, entry in
                BlockRow(first: index == 0) {
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle(entry.name, isOn: extensionBinding(entry.id))
                            .toggleStyle(.pilotSwitchRow(info: "\(entry.note) Version \(entry.version), \(entry.licence), from \(entry.url.host() ?? "")."))
                        if settings.extensions.contains(entry.id), let said = extensionStatus[entry.id], said != "loaded" {
                            FinePrint(text: said, color: ink.red)
                        }
                    }
                }
            }
        }
    }

    private func extensionBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { settings.extensions.contains(id) },
                set: { on in
                    settings.extensions.removeAll { $0 == id }
                    if on { settings.extensions.append(id) }
                })
    }

    /// What a list's switch does first, then whose list it is.
    static func listInfo(_ id: String) -> String {
        guard let list = ContentBlocking.lists.first(where: { $0.id == id }) else { return "" }
        let does = switch id {
        case "ads": "Stops ads loading on this site and hides the space they leave."
        case "trackers": "Stops trackers and analytics scripts that follow you across sites."
        case "cookies": "Hides the cookie consent banners and pop-ups that cover the page."
        default: ""
        }
        return "\(does) It uses \(list.name) from \(list.url.host() ?? ""), but only its simple rules: sites to block and parts of a page to hide."
    }

    private func editor(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(ink.ui(12)).foregroundStyle(ink.muted)
            CodeEditor(text: text, label: title)
                .frame(height: 90)
                .pilotField()
        }
        .padding(.vertical, 6)
    }
}

/// A plain code field: SwiftUI's TextEditor keeps macOS's smart quotes and dashes, which turn `"` and `--` in CSS and
/// JavaScript into curly quotes and an em dash, and the script then fails without a word (as MarkdownEditor does).
private struct CodeEditor: NSViewRepresentable {
    @Binding var text: String
    let label: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let view = scroll.documentView as! NSTextView
        view.delegate = context.coordinator
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        view.setAccessibilityLabel(label)
        view.string = text
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        if let view = scroll.documentView as? NSTextView, view.string != text { view.string = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func textDidChange(_ note: Notification) {
            if let view = note.object as? NSTextView { text.wrappedValue = view.string }
        }
    }
}
