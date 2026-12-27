import AppKit
import PilotCore
import SwiftUI

/// What a Talk and mark up session shows: a see-through canvas over each display, which clicks pass through but while the
/// draw key is held, and the tools with dictation's words pill at the bottom of the screen in use. None of it is in the
/// pictures. The modifier monitors live as long as the session.
@MainActor
final class TalkMarkupOverlay {
    /// Dictation's pill, on this overlay's own panel: its words, its waveform, its ✕ and ✓.
    let pill = DictationOverlay(shows: false, setup: { .init(colour: PilotDictation.shared.setup().colour) })
    private let tools = TalkMarkupTools()
    private weak var session: TalkMarkup?
    private var canvases: [CGDirectDisplayID: (panel: NSPanel, view: TalkMarkupCanvas)] = [:]
    private var bar: NSPanel?
    private var anchor = CGPoint.zero
    private var watches: [Watch] = []

    /// The windows the pictures leave out.
    var windowNumbers: Set<UInt32> { Set((canvases.values.map(\.panel) + [bar].compactMap { $0 }).compactMap { UInt32(exactly: $0.windowNumber) }) }

    var toolsNumber: UInt32? { bar.flatMap { UInt32(exactly: $0.windowNumber) } }
    /// The display the tools are on.
    var display: CGDirectDisplayID? { bar?.screen?.displayID }

    func size(of display: CGDirectDisplayID) -> CGSize { canvases[display]?.view.bounds.size ?? .zero }

    func open(key: DragModifier, session: TalkMarkup) {
        close()
        self.session = session
        (tools.key, tools.drawing, tools.count, tools.writing) = (key, false, 0, false)
        tools.undo = { [weak session] in session?.undo() }
        pill.bind(cancel: { [weak session] in session?.cancel() }, finish: { [weak session] in session?.finish() }, recover: { _ in })
        pill.started(microphone: nil, words: true)
        cover()
        openBar()
        let flags: @MainActor (UInt64) -> Void = { [weak self] in self?.held(key.matches(flags: $0)) }
        let monitors = [NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { flags(UInt64($0.modifierFlags.rawValue)) },
                        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { flags(UInt64($0.modifierFlags.rawValue)); return $0 }]
        tools.isHeld = { [weak self] in
            self?.held(key.matches(flags: UInt64(NSEvent.modifierFlags.rawValue)))
            return self?.tools.drawing == true
        }
        watches = [Watch { monitors.compactMap { $0 }.forEach(NSEvent.removeMonitor) },
                   Watch.observing(NSApplication.didChangeScreenParametersNotification) { [weak self] _ in MainActor.assumeIsolated { self?.cover() } }]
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
        watches.forEach { $0.cancel() }
        watches = []
        canvases.values.forEach { $0.panel.orderOut(nil) }
        canvases = [:]
    }

    /// The draw key went down or up. A drag it was let go in goes on to its end.
    private func held(_ down: Bool) {
        guard down != tools.drawing else { return }
        tools.drawing = down
        canvases.values.forEach { $0.view.takeClicks() }
        if down { NSCursor.crosshair.set() } else { NSCursor.arrow.set() }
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
            let panel = WindowBorderPanel.overlay()
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.contentView = view
            panel.setFrame(screen.frame, display: true)
            // Under the tools, so their buttons work while the key is held too.
            panel.level = NSWindow.Level(rawValue: HUD.level.rawValue - 1)
            view.takeClicks()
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
    var tool = MarkTool.arrow
    var colour = 0
    var key = DragModifier.ctrl
    /// The draw key is held.
    var drawing = false
    var writing = false
    var count = 0
    @ObservationIgnored var undo: @MainActor () -> Void = {}
    /// Asked at each press: the key can be let go where no monitor sees it (a password field), and the canvas must let go too.
    @ObservationIgnored var isHeld: @MainActor () -> Bool = { true }
    static let palette = [EditorModel.red, EditorModel.amber, EditorModel.green, EditorModel.blue]
}

/// The tools over the words: the editor's caps and swatches, no key on them, as a session takes none but Esc.
struct TalkMarkupBar: View {
    @Environment(\.style) private var style
    let tools: TalkMarkupTools
    let pill: DictationOverlay

    var body: some View {
        VStack(spacing: 0) {
            if !tools.writing {
                HStack(spacing: 6) {
                    Text(tools.drawing ? "Drag to draw" : "Hold \(tools.key.spoken) to draw").styleText(\.caption)
                        .foregroundStyle(tools.drawing ? style.color(\.text) : style.color(\.text2))
                        .frame(width: 142)
                    EditorRule().padding(.horizontal, 4)
                    HStack(spacing: 2) {
                        ForEach(TalkMarkUpRules.tools, id: \.self) { tool in
                            Button { tools.tool = tool } label: { ActionCap(symbol: ToolCap.symbol(tool), label: tool.name, lit: tools.tool == tool) }
                                .buttonStyle(.plain).help(tool.name)
                        }
                    }
                    EditorRule().padding(.horizontal, 4)
                    Swatches(palette: TalkMarkupTools.palette, picked: tools.colour) { tools.colour = $0 }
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
}

/// One display's canvas: the marks on its newest picture, and the one being drawn.
final class TalkMarkupCanvas: NSView {
    var marks: [Mark] = [] { didSet { if marks != oldValue { needsDisplay = true } } }
    private let display: CGDirectDisplayID
    private weak var session: TalkMarkup?
    private let tools: TalkMarkupTools
    private var draft: (id: Int, points: [CGPoint])? { didSet { takeClicks() } }
    private var drafted = CGRect.null

    init(display: CGDirectDisplayID, session: TalkMarkup, tools: TalkMarkupTools) {
        self.display = display; self.session = session; self.tools = tools
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// Control and a click draws, as any other: never a menu.
    override func menu(for event: NSEvent) -> NSMenu? { nil }

    /// Its clicks draw while the draw key is held, and until a drag it was let go in ends.
    func takeClicks() { window?.ignoresMouseEvents = !tools.drawing && draft == nil }

    private var mark: Mark? {
        guard let draft, let kind = TalkMarkUpRules.kind(tools.tool, through: draft.points) else { return nil }
        return Mark(id: 0, kind: kind, colour: TalkMarkupTools.palette[tools.colour], size: 3)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        MarkupRenderer.draw(marks + [mark].compactMap { $0 }, in: ctx, image: CanvasRender.blankImage, scale: 1, size: bounds.size)
    }

    override func mouseDown(with event: NSEvent) { begin(event) }
    override func mouseDragged(with event: NSEvent) { drag(event) }
    override func mouseUp(with event: NSEvent) { end(event) }
    // The right button draws too: Control makes a click a right one.
    override func rightMouseDown(with event: NSEvent) { begin(event) }
    override func rightMouseDragged(with event: NSEvent) { drag(event) }
    override func rightMouseUp(with event: NSEvent) { end(event) }

    private func begin(_ event: NSEvent) {
        guard draft == nil, tools.isHeld(), let id = session?.began(on: display) else { return }
        draft = (id, [convert(event.locationInWindow, from: nil)])
        NSCursor.crosshair.set()
    }

    private func drag(_ event: NSEvent) {
        guard draft != nil else { return }
        draft?.points.append(convert(event.locationInWindow, from: nil))
        // Round the mark and where it was, never the whole display.
        let now = mark.map { $0.bounds.insetBy(dx: -$0.lineWidth * 5 - 8, dy: -$0.lineWidth * 5 - 8) } ?? .null
        let area = drafted.union(now)
        if !area.isNull { setNeedsDisplay(area) }
        drafted = now
    }

    private func end(_ event: NSEvent) {
        guard let draft else { return }
        let mark = mark
        self.draft = nil
        drafted = .null
        needsDisplay = true
        session?.drew(draft.id, mark?.kind, colour: TalkMarkupTools.palette[tools.colour])
    }
}
