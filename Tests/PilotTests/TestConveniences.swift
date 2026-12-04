import AppKit
import SwiftUI
@testable import Pilot
@testable import PilotCore

// Members only the tests call, moved out of the app (code audit 2026-12-04, Q479): the tests drive them as before.

extension EditorLayout {
    /// Where the room sits in a window `size` big: under the top bar and its hairline, over Mark up's rows or Frame's strip.
    static func room(in size: CGSize, tokens: StyleTokens, framing: Bool = false) -> CGRect {
        let top = bar(tokens) + 1
        return CGRect(x: 0, y: top, width: size.width, height: size.height - top - under(tokens, framing: framing))
    }

    /// The window that holds `capture` at `fit` in Mark up, or in Frame (`panel`), and nothing more, which the renders draw;
    /// never under `least`.
    static func window(_ capture: CGSize, fit: CGFloat, tokens: StyleTokens, panel framing: Bool = false) -> CGSize {
        CGSize(width: max(minWidth, capture.width * fit + 2 * margin),
               height: max(minHeight, bar(tokens) + 1 + under(tokens, framing: framing) + capture.height * fit + 2 * margin))
    }
}

extension EditorModel {
    /// Changes the backdrop there is, or a new one in the accent's wash; one undo step.
    func setBackdrop(_ change: (inout Backdrop) -> Void) {
        var b = backdrop ?? BackdropLibrary.standard(accent: accent)
        change(&b)
        setBackdrop(b)
    }
}

extension AISettings {
    /// The picked API provider with the `pilot` tool (Q193), on the CLI agents' prompt (the bundle's, unless given); nil
    /// for a subscription.
    func apiAgent(instructions given: String? = nil) -> Result<AIChat.APIAgent, QuickAI.Failure>? { apiAgent(of: provider, instructions: given) }
}

extension BarDrops {
    /// The drop's key (T4's bar item and T7's binds): closes it when open, else opens it with `face`.
    func toggle(_ drop: BarDropKind, face: @autoclosure () -> BarDropFace) {
        keys.open.contains(drop) ? close(drop) : open(drop, face: face())
    }
}

extension BarMetrics {
    /// Every word and number: the Strip's mono face at 12.
    static let font = Theme.mono(12, weight: .medium)
}

extension TipView {
    init(text: String, action: HUD.TipAction? = nil) {
        self.init(model: TipModel(text: text, action: action))
    }
}

extension Look {
    /// The clear room round `surface`'s panel for the shadow its own face draws (PopSurface.margins); none for a face with
    /// no soft shadow.
    func chromeMargins(_ surface: StyleSurface) -> NSEdgeInsets { PopSurface.margins(chromeTokens(surface)) }
}
