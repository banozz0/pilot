import AppKit
import PilotCore
import SwiftUI

/// What a Talk and mark up session shows: a see-through canvas over each display, which takes the mouse in Draw and lets it
/// through in Click, and the tools with dictation's words pill at the bottom of the screen in use. None of it is in the
/// pictures.
@MainActor
final class TalkMarkupOverlay {
    /// Dictation's pill, on this overlay's own panel: its words, its waveform, its ✕ and ✓.
    let pill = DictationOverlay(shows: false, setup: { .init(colour: PilotDictation.shared.setup().colour) })
    private let tools = TalkMarkupTools()
    private weak var session: TalkMarkup?
    private var canvases: [CGDirectDisplayID: (panel: NSPanel, view: TalkMarkupCanvas)] = [:]
    private var bar: NSPanel?
    private var anchor = CGPoint.zero
    private var screens: Watch?

    /// The windows the pictures leave out.
    var windowNumbers: Set<UInt32> { Set((canvases.values.map(\.panel) + [bar].compactMap { $0 }).compactMap { UInt32(exactly: $0.windowNumber) }) }

    var toolsNumber: UInt32? { bar.flatMap { UInt32(exactly: $0.windowNumber) } }
    /// The display the tools are on.
    var display: CGDirectDisplayID? { bar?.screen?.displayID }

    func size(of display: CGDirectDisplayID) -> CGSize { canvases[display]?.view.bounds.size ?? .zero }

    func open(session: TalkMarkup) {
        close()
        self.session = session
        (tools.drawing, tools.count, tools.writing) = (true, 0, false)
        tools.changed = { [weak self] in self?.follow() }
        tools.undo = { [weak session] in session?.undo() }
        pill.bind(cancel: { [weak session] in session?.cancel() }, finish: { [weak session] in session?.finish() }, recover: { _ in })
        pill.started(microphone: nil, words: true)
        cover()
        openBar()
        screens = Watch.observing(NSApplication.didChangeScreenParametersNotification) { [weak self] _ in MainActor.assumeIsolated { self?.cover() } }
    }

    /// The session ended: the tools and the marks go, the pill stays while the words are written down.
    func writing() {
        endDrawing()
        tools.writing = true
        pill.writing()
    }

    func close() {
        endDrawing()
        pill.ended()
        bar?.orderOut(nil)
        bar = nil
    }

    func refresh() {
        tools.count = session?.count ?? 0
        for (display, canvas) in canvases { canvas.view.marks = session?.shown(on: display) ?? [] }
    }

    private func endDrawing() {
        screens?.cancel()
        screens = nil
        canvases.values.forEach { $0.panel.orderOut(nil) }
        if !canvases.isEmpty { NSCursor.arrow.set() }
        canvases = [:]
    }

    /// Draw or Click was picked, or a colour: the canvases take the mouse or let it through, and their frame says which.
    private func follow() {
        canvases.values.forEach { $0.view.follow() }
        if tools.drawing { NSCursor.crosshair.set() } else { NSCursor.arrow.set() }
    }

    /// A canvas over every display, made again as one comes or goes.
    private func cover() {
        guard let session else { return }
        let screens = Dictionary(NSScreen.screens.compactMap { s in s.displayID.map { ($0, s) } }, uniquingKeysWith: { a, _ in a })
        for gone in canvases.keys where screens[gone] == nil { canvases.removeValue(forKey: gone)?.panel.orderOut(nil) }
        for (display, screen) in screens {
            if let canvas = canvases[display] { canvas.panel.setFrame(screen.frame, display: true); continue }
            let view = TalkMarkupCanvas(display: display, session: session, tools: tools)
            view.frame.size = screen.frame.size
            // Following the mouse, for the crosshair.
            let panel = WindowBorderPanel.overlay(clicks: true)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.contentView = view
            panel.setFrame(screen.frame, display: true)
            // Under the tools, so their buttons work while it draws too.
            panel.level = NSWindow.Level(rawValue: HUD.level.rawValue - 1)
            view.follow()
            canvases[display] = (panel, view)
            panel.orderFrontRegardless()
        }
        refresh()
    }

    private func openBar() {
        let look = Look.shared
        let host = NSHostingView(rootView: TalkMarkupBar(tools: tools, pill: pill)
            .onGeometryChange(for: CGSize.self, of: \.size) { [weak self] in self?.fit($0) }
            .styled(.hud, look: look).pilotTheme(look: look))
        host.frame.size = host.fittingSize
        let screen = (Screens.focusedScreen ?? NSScreen.main)?.visibleFrame ?? .zero
        anchor = CGPoint(x: screen.midX, y: screen.minY + 10)
        let panel = Self.panel(host)
        bar = panel
        fit(host.frame.size)
        panel.orderFrontRegardless()
    }

    private func fit(_ size: CGSize) {
        guard let bar, size.width > 0, size.height > 0 else { return }
        bar.setFrame(CGRect(x: (anchor.x - size.width / 2).rounded(), y: anchor.y, width: size.width.rounded(.up), height: size.height.rounded(.up)), display: true)
    }

    /// Never key, as dictation's: the app in front keeps the keyboard, and the paste.
    private static func panel(_ view: NSView) -> NSPanel {
        let panel = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = HUD.level
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = view
        return panel
    }
}

/// What the tools show and pick.
@Observable @MainActor
final class TalkMarkupTools {
    private(set) var tool = MarkTool.arrow
    private(set) var colour = 0
    /// Draw: a drag draws. Else Click: the mouse is the apps'.
    var drawing = true
    var writing = false
    var count = 0
    @ObservationIgnored var undo: @MainActor () -> Void = {}
    @ObservationIgnored var changed: @MainActor () -> Void = {}
    static let palette = [EditorModel.red, EditorModel.amber, EditorModel.green, EditorModel.blue]
    var ink: UInt32 { Self.palette[colour] }

    func draw(_ on: Bool) { drawing = on; changed() }
    /// A tool or a colour is picked to draw with it.
    func pick(_ tool: MarkTool) { self.tool = tool; draw(true) }
    func pick(colour: Int) { self.colour = colour; draw(true) }
}

/// The tools over the words: Draw or Click first, then the editor's caps and swatches, no key on them, as a session takes
/// none but Esc. In Click no tool is lit.
struct TalkMarkupBar: View {
    @Environment(\.style) private var style
    let tools: TalkMarkupTools
    let pill: DictationOverlay

    var body: some View {
        VStack(spacing: 0) {
            if !tools.writing {
                HStack(spacing: 6) {
                    HStack(spacing: 2) {
                        mode("Draw", "pencil.tip", on: true, help: "Drag to draw on the screen")
                        mode("Click", "cursorarrow", on: false, help: "Use your apps as usual")
                    }
                    .padding(2).instrumentWell()
                    EditorRule().padding(.horizontal, 4)
                    HStack(spacing: 2) {
                        ForEach(TalkMarkUpRules.tools, id: \.self) { tool in
                            Button { tools.pick(tool) } label: { ActionCap(symbol: ToolCap.symbol(tool), label: tool.name, lit: tools.drawing && tools.tool == tool) }
                                .buttonStyle(.plain).help(tool.name)
                        }
                    }
                    EditorRule().padding(.horizontal, 4)
                    Swatches(palette: TalkMarkupTools.palette, picked: tools.drawing ? tools.colour : -1) { tools.pick(colour: $0) }
                    EditorRule().padding(.horizontal, 4)
                    Button { tools.undo() } label: { ActionCap(symbol: "arrow.uturn.backward", label: "Undo the last mark") }
                        .buttonStyle(.plain).help("Undo the last mark").disabled(tools.count == 0)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .editorPill(radius: \.pop)
                .padding(.top, 12)
            }
            DictationOverlayView(overlay: pill)
        }
        .fixedSize()
    }

    /// The one in use is filled: Draw in the ink it draws with, as the screen's frame is.
    private func mode(_ title: String, _ symbol: String, on: Bool, help: String) -> some View {
        let lit = tools.drawing == on, radius = style.radii.control - 2
        let onInk: Color = Contrast.luminance(Contrast.rgb(tools.ink)) > 0.3 ? .black : .white
        return Button { tools.draw(on) } label: {
            Label(title, systemImage: symbol).styleText(\.strong)
                .foregroundStyle(!lit ? style.color(\.text2) : on ? onInk : style.color(\.text))
                .padding(.horizontal, 10).frame(height: EditorTopBar.cap(style).height)
                .background { if lit, on { RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color(Paint(tools.ink))) } }
                .instrumentRaised(lit && !on, radius: radius)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityAddTraits(lit ? .isSelected : [])
    }
}

/// One display's canvas: the marks on its newest picture, and the one being drawn.
final class TalkMarkupCanvas: NSView {
    var marks: [Mark] = [] { didSet { if marks != oldValue { needsDisplay = true } } }
    private let display: CGDirectDisplayID
    private weak var session: TalkMarkup?
    private let tools: TalkMarkupTools
    /// The drag so far, and its mark's number once it is long enough to be one: a click takes no picture.
    private var draft: (id: Int?, points: [CGPoint])?
    private var drafted = CGRect.null

    init(display: CGDirectDisplayID, session: TalkMarkup, tools: TalkMarkupTools) {
        self.display = display; self.session = session; self.tools = tools
        super.init(frame: .zero)
        wantsLayer = true
        // The crosshair, though Pilot is never in front here.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// In Draw the mouse is the canvas's and a frame in the ink goes round the display; in Click it is the apps'.
    func follow() {
        window?.ignoresMouseEvents = !tools.drawing
        layer?.borderWidth = tools.drawing ? 4 : 0
        layer?.borderColor = NSColor(Color(Paint(tools.ink))).cgColor
    }

    override func cursorUpdate(with _: NSEvent) { if tools.drawing { NSCursor.crosshair.set() } }

    private var mark: Mark? {
        guard let draft, let kind = TalkMarkUpRules.kind(tools.tool, through: draft.points) else { return nil }
        return Mark(id: 0, kind: kind, colour: tools.ink, size: 3)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        MarkupRenderer.draw(marks + [mark].compactMap { $0 }, in: ctx, image: CanvasRender.blankImage, scale: 1, size: bounds.size)
    }

    override func mouseDown(with event: NSEvent) {
        draft = (nil, [convert(event.locationInWindow, from: nil)])
        NSCursor.crosshair.set()
    }

    override func rightMouseDown(with _: NSEvent) { session?.clicked() }

    override func mouseDragged(with event: NSEvent) {
        guard draft != nil else { return }
        draft?.points.append(convert(event.locationInWindow, from: nil))
        let mark = mark
        if mark != nil, draft?.id == nil { draft?.id = session?.began(on: display) }
        // Round the mark and where it was, never the whole display.
        let now = mark.map { $0.bounds.insetBy(dx: -$0.lineWidth * 5 - 8, dy: -$0.lineWidth * 5 - 8) } ?? .null
        let area = drafted.union(now)
        if !area.isNull { setNeedsDisplay(area) }
        drafted = now
    }

    override func mouseUp(with _: NSEvent) {
        guard let draft else { return }
        let mark = mark
        self.draft = nil
        drafted = .null
        needsDisplay = true
        if let id = draft.id { session?.drew(id, mark?.kind, colour: tools.ink) } else { session?.clicked() }
    }
}
