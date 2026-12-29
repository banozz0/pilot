import AppKit
import PilotCore
import SwiftUI

extension View {
    /// The ground of a sheet over the window (Hidden apps, the bind editor, a new web app): the window's own, on Glass while
    /// it is, else whole (Sven, 2026-12-29: "hidden apps popup dont follow glass"). A sheet over onboarding, which takes no
    /// Glass, stays solid with it.
    func sheetGround() -> some View { modifier(SheetGround()) }
}

struct SheetGround: ViewModifier {
    @Environment(\.windowLayers) private var layers

    func body(content: Content) -> some View {
        let look = Look.shared
        let material = Self.material(look, layers: layers)
        content
            .background(material == .solid ? look.colors.ground : .clear)
            .background { SheetBackdrop(material: material, tint: look.glassTint(on: .window), ground: NSColor(look.colors.ground)).ignoresSafeArea() }
    }

    /// What a sheet is made of where the view that opened it was handed `layers`: the window's material there, solid elsewhere.
    static func material(_ look: Look, layers: Layers?) -> WindowMaterial { layers == nil ? .solid : look.windowMaterial }
}

/// The glass behind a sheet's content. SwiftUI keeps a sheet's window opaque on the Mac whatever its content draws, so the
/// view under the content clears that window and puts the material there itself, as AppWindowController.applyLook does.
private struct SheetBackdrop: NSViewRepresentable {
    let material: WindowMaterial
    let tint, ground: NSColor

    func makeNSView(context: Context) -> SheetBackdropView { SheetBackdropView() }
    func updateNSView(_ view: SheetBackdropView, context: Context) { view.wear(material, tint: tint, ground: ground) }
}

final class SheetBackdropView: NSView {
    private let backdrop = MaterialBackdrop(content: NSView())
    private var worn: (material: WindowMaterial, ground: NSColor)?

    init() {
        super.init(frame: .zero)
        backdrop.autoresizingMask = [.width, .height]
        addSubview(backdrop)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Blur stays Full whatever Look's: a sheet lies on a page's own words, which read through Light and Off.
    func wear(_ material: WindowMaterial, tint: NSColor, ground: NSColor) {
        worn = (material, ground)
        backdrop.show(material, tint: tint, blur: .full)
        clearWindow()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didUpdateNotification, object: nil)
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(hideBacking), name: NSWindow.didUpdateNotification, object: window)
        clearWindow()
    }

    private func clearWindow() {
        guard let window, let worn else { return }
        let solid = worn.material == .solid
        window.isOpaque = solid
        window.backgroundColor = solid ? worn.ground : .clear
        hideBacking()
    }

    /// The system's own frosted sheet, nearly solid under the glass (Sven, 2026-12-29: "doesnt really show liquid"). AppKit
    /// takes it off a clear window and puts it back as the sheet opens, so it is looked for at each of the window's updates;
    /// the first comes before the sheet shows.
    @objc private func hideBacking() {
        guard let worn else { return }
        let hides = worn.material != .solid
        for case let effect as NSVisualEffectView in window?.contentView?.superview?.subviews ?? [] where effect.isHidden != hides { effect.isHidden = hides }
    }
}
