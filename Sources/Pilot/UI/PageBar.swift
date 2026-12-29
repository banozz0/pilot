import PilotCore
import SwiftUI

/// What a page keeps at the right end of the bar over it, on its title's line (simpler Settings, Sven 2026-12-29): its one
/// switch or its main buttons, so they stay in sight while the page scrolls. The page sets them with `.pageBar`; PartFrame
/// draws them over its toolbar.
private struct PageBarKey: PreferenceKey {
    static var defaultValue: AnyView? { nil }
    static func reduce(value: inout AnyView?, nextValue: () -> AnyView?) { value = nextValue() ?? value }
}

extension View {
    func pageBar(@ViewBuilder _ controls: () -> some View) -> some View {
        preference(key: PageBarKey.self, value: AnyView(HStack(spacing: 8) { controls() }))
    }

    /// Draws the page's own bar controls at the toolbar's height and edges; `whole` when the page is panes across the window,
    /// so its title stands at the window's edge (InstrumentToolbar.fullPane).
    func drawsPageBar(whole: Bool) -> some View { modifier(PageBarDrawn(whole: whole)) }
}

private struct PageBarDrawn: ViewModifier {
    @Environment(\.style) private var style
    let whole: Bool

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(PageBarKey.self, alignment: .top) { controls in
            if let controls {
                controls.fixedSize()
                    .padding(.horizontal, style.density.page).frame(height: style.points(52))
                    .frame(maxWidth: whole ? .infinity : PageMeasure.most + style.density.page * 2, alignment: .trailing)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}
