import AppKit
import Observation
import PilotCore
import SwiftUI

/// What the recording toolbar records, picked on the live screen as Loom does (Sven, 2026-12-12): Display rings the
/// display under the pointer, Window the window under it, and a click picks it; Area is dragged out, with eight handles
/// to adjust it. See-through panels, one a display, show it under the toolbar and the camera. They take the clicks until
/// Record or Esc, so a pick never presses what is under it, and go with the toolbar.
@Observable @MainActor
final class RecordingPicker {
    struct Display: Equatable, Identifiable {
        let id: CGDirectDisplayID
        /// Global points from the main display's top left, y down, as the window list and the recorder have them.
        let frame: CGRect
        var name = ""
        var scale: CGFloat = 2
    }

    let displays: [Display]
    private let home: CGDirectDisplayID?
    private(set) var mode: CaptureSettings.RecordMode
    /// What Record records; nil until a window is clicked or an area is dragged.
    private(set) var pick: RecordingSource?
    /// The display the pointer is on; nil over the toolbar or the camera.
    private(set) var over: CGDirectDisplayID?
    private(set) var selections: [CGDirectDisplayID: CaptureSelection]
    /// The picked window's frame on its display, followed as the window moves.
    private(set) var window: (id: UInt32, frame: CGRect, on: CGDirectDisplayID)?
    /// The pointer on `over`, in its points.
    @ObservationIgnored private var pointer: CGPoint?
    @ObservationIgnored private var gripping: (grip: CaptureBox.Grip, start: CGPoint, from: CGRect)?
    /// Told of each pick: the toolbar takes the camera to its display.
    @ObservationIgnored var picked: (RecordingSource) -> Void = { _ in }
    /// Whether a place (AppKit's global points) is the toolbar's or the camera's, which nothing under them is picked at.
    @ObservationIgnored var covered: (CGPoint) -> Bool = { _ in false }

    @ObservationIgnored private var panels: [RecordingPanel] = []
    @ObservationIgnored private var stopTicks: (@MainActor () -> Void)?
    @ObservationIgnored private var lastMouse: CGPoint?
    @ObservationIgnored private var listed = ContinuousClock.now - .seconds(1)
    @ObservationIgnored private var listing = false
    @ObservationIgnored private var shape: NSCursor?

    /// `home`, the toolbar's display, is picked for Display from the start.
    init(displays: [Display], home: CGDirectDisplayID? = nil, mode: CaptureSettings.RecordMode) {
        self.displays = displays
        self.mode = mode
        self.home = home ?? displays.first?.id
        selections = Dictionary(uniqueKeysWithValues: displays.map { ($0.id, CaptureSelection(size: $0.frame.size, pointer: CGPoint(x: -1, y: -1))) })
        turn(mode)
    }

    /// A mode pressed on the toolbar: Window and Area start with nothing picked.
    func turn(_ mode: CaptureSettings.RecordMode) {
        self.mode = mode
        pick = nil
        window = nil
        gripping = nil
        for display in displays {
            let old = selections[display.id]
            selections[display.id] = CaptureSelection(size: display.frame.size, windows: old?.windows ?? [], mode: mode == .window ? .window : .area,
                                                      pointer: old?.pointer ?? .zero)
        }
        if mode == .display { pick = home.map { .display($0) } }
        listed = .now - .seconds(1)
        lastMouse = nil
        showPanels()
    }

    /// The area picked on `display`, in its points.
    func area(on display: CGDirectDisplayID) -> CGRect? {
        if case .area(let rect, display) = pick { return rect }
        return nil
    }

    // MARK: The pointer, in a display's points

    func move(to point: CGPoint, on display: CGDirectDisplayID) {
        if over != display { over = display }
        pointer = point
        guard var moved = selections[display] else { return }
        let hovered = moved.hovered
        moved.move(to: point)
        // Kept, and so drawn again, only when it changes what shows: a drag, or another window under the pointer.
        if moved.isDragging || moved.hovered != hovered { selections[display] = moved }
    }

    func press(at point: CGPoint, on display: CGDirectDisplayID) {
        move(to: point, on: display)
        guard mode == .area else { return }
        if let held = area(on: display), let grip = CaptureBox.grip(at: point, of: held) {
            gripping = (grip, point, held)
            return
        }
        pick = nil
        selections[display]?.press(at: point)
    }

    func drag(to point: CGPoint, on display: CGDirectDisplayID) {
        guard let bounds = selections[display]?.bounds else { return }
        if let gripping {
            pick = .area(CaptureBox.adjusted(gripping.from, gripping.grip, from: gripping.start, to: point, within: bounds), on: display)
        }
        move(to: point, on: display)
    }

    /// The button let go: the display or the window under the pointer is picked, or the area dragged.
    func release(at point: CGPoint, on display: CGDirectDisplayID) {
        defer { gripping = nil }
        move(to: point, on: display)
        switch mode {
        case .display: pick = .display(display)
        case .window:
            guard let hit = selections[display]?.hovered else { return }
            window = (hit.id, hit.frame, display)
            pick = hit.owner > 0 ? .window(hit.id, owner: hit.owner, on: display) : .display(display)
        case .area:
            if gripping == nil {
                // A click, or a sliver no one means, picks nothing.
                guard case .area(let rect) = selections[display]?.release(at: point), rect.width >= Self.least, rect.height >= Self.least else { return }
                pick = .area(rect, on: display)
            }
        case .camera: return
        }
        if let pick { picked(pick) }
    }

    /// The least an area may be either way, in points.
    static let least: CGFloat = 24

    /// The windows on screen, front first, in global points: each display gets its own, and the picked one is followed;
    /// one that closed is no longer picked.
    func land(_ windows: [CaptureSelection.Window]) {
        for display in displays {
            let mine = CaptureSelection.windows(windows, on: display.frame)
            guard var now = selections[display.id], now.windows != mine else { continue }
            now.land(mine)
            if over == display.id, let pointer { now.move(to: pointer) }
            selections[display.id] = now
        }
        guard let picked = window else { return }
        if let now = selections[picked.on]?.windows.first(where: { $0.id == picked.id }) {
            if now.frame != picked.frame { window?.frame = now.frame }
        } else {
            window = nil
            pick = nil
        }
    }

    // MARK: On screen

    private var shows = false

    func show() {
        shows = true
        showPanels()
    }

    func close() {
        shows = false
        showPanels()
    }

    /// The panels while a screen mode shows, and the pointer followed at the screen's frames; neither for Camera only or
    /// once closed.
    private func showPanels() {
        guard shows, mode != .camera else {
            stopTicks?()
            stopTicks = nil
            if shape != nil { NSCursor.arrow.set(); shape = nil }
            over = nil
            panels.forEach { $0.orderOut(nil) }
            panels = []
            return
        }
        guard panels.isEmpty else { return }
        for display in displays {
            guard let screen = NSScreen.with(displayID: display.id) else { continue }
            let panel = RecordingPanel(RecordingPickerView(picker: self, display: display).styled(.hud).pilotTheme())
            panel.setFrame(screen.frame, display: true)
            // Under the toolbar, the camera and the tips, over every app's windows.
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
            panel.draggable = false
            // Said outright, so the see-through middle takes the click too instead of the app under it.
            panel.ignoresMouseEvents = false
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        stopTicks = DragFollower.displayTicker(rate: 60) { [weak self] in self?.tick() }
    }

    /// The pointer read at a frame: a panel that is not the key window is not told of every move.
    private func tick() {
        let mouse = NSEvent.mouseLocation
        let moved = mouse != lastMouse
        guard moved || (mode == .window && ContinuousClock.now - listed > .seconds(1)) else { return }
        lastMouse = mouse
        if covered(mouse) {
            if over != nil { over = nil }
            point(.arrow)
        } else if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }), let id = screen.displayID,
                  NSEvent.pressedMouseButtons == 0 {
            let at = CGPoint(x: mouse.x - screen.frame.minX, y: screen.frame.maxY - mouse.y)
            move(to: at, on: id)
            point(cursor(at: at, on: id))
        }
        list()
    }

    private func cursor(at point: CGPoint, on display: CGDirectDisplayID) -> NSCursor {
        guard mode == .area else { return .arrow }
        return CaptureBoxChrome.cursor(for: area(on: display).flatMap { CaptureBox.grip(at: point, of: $0) }, dragging: false) ?? .crosshair
    }

    private func point(_ cursor: NSCursor) {
        guard cursor !== shape else { return }
        shape = cursor
        cursor.set()
    }

    /// The window list read again off the main thread, at most four times a second and only while Window is picked from.
    private func list() {
        guard mode == .window, !listing, ContinuousClock.now - listed > .milliseconds(250) else { return }
        listing = true
        listed = .now
        Task { @MainActor [weak self] in
            let windows = await Task.detached(priority: .userInitiated) { Self.onScreen() }.value
            guard let self else { return }
            listing = false
            if shows { land(windows) }
        }
    }

    /// The windows a person would pick, front first: the apps in the Dock and Pilot's own. No capture runs for it, so a
    /// background app's see-through overlay, which the capture overlay measures, is left out with its other windows.
    nonisolated static func onScreen() -> [CaptureSelection.Window] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let me = Bundle.main.bundleIdentifier
        var apps: [Int32: Bool] = [:]
        return info.compactMap { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0, let id = w[kCGWindowNumber as String] as? UInt32,
                  let owner = w[kCGWindowOwnerPID as String] as? Int32, let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), (w[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { return nil }
            let counts = apps[owner] ?? {
                let app = NSRunningApplication(processIdentifier: owner)
                return app?.activationPolicy == .regular || (me != nil && app?.bundleIdentifier == me)
            }()
            apps[owner] = counts
            return counts ? CaptureSelection.Window(id: id, frame: frame, owner: owner) : nil
        }
    }
}

extension RecordingPicker.Display {
    init?(_ screen: NSScreen) {
        guard let id = screen.displayID else { return nil }
        self.init(id: id, frame: CGDisplayBounds(id), name: screen.localizedName, scale: screen.backingScaleFactor)
    }
}

/// One display's picker: everything but the pick dimmed, the pick ringed in the accent, what is under the pointer tinted,
/// and a chip that names it. A press goes to the picker in the display's points.
struct RecordingPickerView: View {
    @Environment(\.style) private var style
    let picker: RecordingPicker
    let display: RecordingPicker.Display
    @State private var pressed = false

    var body: some View {
        let picked = picked, hover = hover, size = display.frame.size
        ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                if let hole = picked ?? hover { path.addRect(hole) }
            }
            .fill(Color.black.opacity(0.35), style: FillStyle(eoFill: true))
            if let hover, hover != picked {
                Rectangle().path(in: hover).fill(style.color(\.accent).opacity(0.16))
                Rectangle().path(in: hover.insetBy(dx: 1, dy: 1)).stroke(style.color(\.accent).opacity(0.75), lineWidth: 2)
            }
            if let picked {
                Rectangle().path(in: picker.mode == .area ? picked : picked.insetBy(dx: 2, dy: 2))
                    .stroke(style.color(\.accent), lineWidth: picker.mode == .area ? 1.5 : 4)
                if picker.mode == .area, picker.area(on: display.id) != nil { handles(picked) }
            }
            if let chip = chip(picked: picked, hover: hover) { label(chip.text, near: chip.rect, inside: chip.inside) }
            if let hint { self.hint(hint) }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                if !pressed {
                    pressed = true
                    picker.press(at: value.startLocation, on: display.id)
                }
                picker.drag(to: value.location, on: display.id)
            }
            .onEnded { value in
                pressed = false
                picker.release(at: value.location, on: display.id)
            })
    }

    private var selection: CaptureSelection? { picker.selections[display.id] }
    private var whole: CGRect { CGRect(origin: .zero, size: display.frame.size) }

    /// What Record would record here, or the area while it is dragged.
    private var picked: CGRect? {
        switch picker.mode {
        case .display: picker.pick == .display(display.id) ? whole : nil
        case .window: picker.window.flatMap { $0.on == display.id ? $0.frame : nil }
        case .area: picker.area(on: display.id) ?? selection?.area.flatMap { selection?.isDragging == true ? $0 : nil }
        case .camera: nil
        }
    }

    /// What a click would pick here.
    private var hover: CGRect? {
        guard picker.over == display.id else { return nil }
        return switch picker.mode {
        case .display: whole
        case .window: selection?.hovered?.frame
        case .area, .camera: nil
        }
    }

    /// What to do, while nothing is picked on any display.
    private var hint: String? {
        guard picker.pick == nil, selection?.isDragging != true else { return nil }
        return switch picker.mode {
        case .window: "Click a window to record it"
        case .area: "Drag over the area to record"
        case .display, .camera: nil
        }
    }

    private func pixels(_ size: CGSize) -> String { "\(Int(size.width * display.scale)) × \(Int(size.height * display.scale))" }

    private func chip(picked: CGRect?, hover: CGRect?) -> (text: String, rect: CGRect, inside: Bool)? {
        switch picker.mode {
        case .display:
            if picked != nil { return ("\(display.name) · \(pixels(whole.size))", whole, true) }
            return hover != nil ? ("Click to record \(display.name)", whole, true) : nil
        case .window:
            guard let rect = hover ?? picked else { return nil }
            let owner = hover != nil ? selection?.hovered?.owner : pickedOwner
            let name = owner.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
            return ([name, pixels(rect.size)].compactMap { $0 }.joined(separator: " · "), rect, true)
        case .area: return picked.map { (pixels($0.size), $0, false) }
        case .camera: return nil
        }
    }

    private var pickedOwner: Int32? { if case .window(_, let owner, _) = picker.pick { owner } else { nil } }

    /// A chip at the top of `rect`, or just above an area, kept on the display.
    private func label(_ text: String, near rect: CGRect, inside: Bool) -> some View {
        let y = inside ? rect.minY + 34 : rect.minY - 22 > 14 ? rect.minY - 22 : min(rect.maxY + 22, whole.maxY - 14)
        return pill(text, strong: false)
            .position(x: min(max(rect.midX, 90), max(whole.maxX - 90, 90)), y: max(y, 18))
    }

    private func hint(_ text: String) -> some View {
        pill(text, strong: true).position(x: whole.midX, y: (whole.height * 0.4).rounded())
    }

    private func pill(_ text: String, strong: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: style.radii.control, style: .continuous)
        return Text(text).styleText(strong ? \.strong : \.body).monospacedDigit().foregroundStyle(style.color(\.text)).lineLimit(1).fixedSize()
            .padding(.horizontal, strong ? 16 : 10).padding(.vertical, strong ? 10 : 5)
            .background(style.color(\.canvas), in: shape)
            .overlay { shape.strokeBorder(style.color(\.line2)) }
            .allowsHitTesting(false)
    }

    private func handles(_ rect: CGRect) -> some View {
        ForEach(CaptureBox.Grip.handles.indices, id: \.self) { i in
            if let point = CaptureBox.Grip.handles[i].point(on: rect) {
                RoundedRectangle(cornerRadius: 2).fill(.white).overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(style.color(\.accent), lineWidth: 1.5) }
                    .frame(width: 10, height: 10).position(point)
            }
        }
    }
}
