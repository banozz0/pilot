import PilotCore
import SwiftUI

/// Settings › Desktop › Dock: the dock live on the wallpaper, a tray of all it can hold under it, and its look (Sven's pick,
/// everything in reach). Drawn by DockPageView; this holds what it reads.
struct DockPage: View {
    @Environment(Engine.self) private var engine
    let model: AppWindowModel
    let focus: DockPageFocus
    let extensionBar: ExtensionBar
    /// A render's ground for Glass, which draws nothing offscreen.
    let backing: ((AnyView) -> AnyView)?
    /// The extensions and their preferences, read as the page opens and saved as they change (the Extensions page's own
    /// model, which asks an extension's bar answer again after a save).
    @State private var prefs: ExtensionsSettings

    /// A render passes `prefs` loaded from its own folder, as nothing loads before it draws.
    init(model: AppWindowModel, folder: URL = Extension.folder, focus: DockPageFocus = .shared, extensionBar: ExtensionBar = .shared,
         prefs: ExtensionsSettings? = nil, backing: ((AnyView) -> AnyView)? = nil) {
        self.model = model; self.focus = focus; self.extensionBar = extensionBar; self.backing = backing
        _prefs = State(initialValue: prefs ?? ExtensionsSettings(folder: folder))
    }

    var body: some View {
        DockPageHost(model: model) {
            let state = DockPageState(engine: engine, prefs: prefs, focus: focus, extensionBar: extensionBar)
            state.backing = backing
            return state
        }
    }
}

private struct DockPageHost: NSViewRepresentable {
    @Environment(Engine.self) private var engine
    @Environment(\.style) private var style
    @Environment(\.pageShown) private var shown
    @Environment(\.blockLanding) private var landing
    @Environment(\.landingRing) private var ring
    @Environment(\.lookPreviewStill) private var still
    let model: AppWindowModel
    let make: () -> DockPageState

    func makeNSView(context: Context) -> DockPageView { DockPageView(engine: engine, model: model, state: make(), style: style, still: still) }
    func updateNSView(_ view: DockPageView, context: Context) { (view.style, view.shown, view.landing, view.ringed) = (style, shown, landing, ring) }
}
