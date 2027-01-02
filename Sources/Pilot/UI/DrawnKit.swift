import AppKit
import PilotCore
import SwiftUI

// What a page drawn by hand is made of (speed spec T30; DrawnPage is its base): layout code writes a list of fills, words
// and pictures once, and one view paints it. No view, gesture or modifier per word: a page costs its measuring and a paint.

/// A piece of a page: its size, and how it writes itself into a sheet at a point.
@MainActor
struct Piece {
    var size: CGSize
    var put: (DrawnSheet, CGPoint) -> Void

    static func space(_ width: CGFloat, _ height: CGFloat = 0) -> Piece { Piece(size: CGSize(width: width, height: height)) { _, _ in } }

    static func row(_ pieces: [Piece], gap: CGFloat = 0) -> Piece {
        let height = pieces.map(\.size.height).max() ?? 0
        let width = pieces.reduce(0) { $0 + $1.size.width } + gap * CGFloat(max(0, pieces.count - 1))
        return Piece(size: CGSize(width: width, height: height)) { sheet, at in
            var x = at.x
            for piece in pieces {
                piece.put(sheet, CGPoint(x: x, y: at.y + (height - piece.size.height) / 2))
                x += piece.size.width + gap
            }
        }
    }

    static func column(_ pieces: [Piece], gap: CGFloat = 0, centred: Bool = false) -> Piece {
        let width = pieces.map(\.size.width).max() ?? 0
        let height = pieces.reduce(0) { $0 + $1.size.height } + gap * CGFloat(max(0, pieces.count - 1))
        return Piece(size: CGSize(width: width, height: height)) { sheet, at in
            var y = at.y
            for piece in pieces {
                piece.put(sheet, CGPoint(x: at.x + (centred ? (width - piece.size.width) / 2 : 0), y: y))
                y += piece.size.height + gap
            }
        }
    }

    /// Left to right, a new line where the next does not fit.
    static func flow(_ pieces: [Piece], width: CGFloat, gap: CGFloat, line: CGFloat) -> Piece {
        var places: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, tall: CGFloat = 0, widest: CGFloat = 0
        for piece in pieces {
            if x > 0, x + piece.size.width > width + 0.5 { x = 0; y += tall + line; tall = 0 }
            places.append(CGPoint(x: x, y: y))
            x += piece.size.width + gap
            widest = max(widest, x - gap)
            tall = max(tall, piece.size.height)
        }
        return Piece(size: CGSize(width: widest, height: pieces.isEmpty ? 0 : y + tall)) { sheet, at in
            for (piece, place) in zip(pieces, places) { piece.put(sheet, CGPoint(x: at.x + place.x, y: at.y + place.y)) }
        }
    }

    /// One at each end of a line `width` wide, both in its middle.
    static func ends(_ left: Piece, _ right: Piece, width: CGFloat, height: CGFloat = 0) -> Piece {
        let height = max(left.size.height, right.size.height, height)
        return Piece(size: CGSize(width: width, height: height)) { sheet, at in
            left.put(sheet, CGPoint(x: at.x, y: at.y + (height - left.size.height) / 2))
            right.put(sheet, CGPoint(x: at.x + width - right.size.width, y: at.y + (height - right.size.height) / 2))
        }
    }

    /// This with room round it, `width` wide where one is given.
    func inset(_ side: CGFloat, top: CGFloat = 0, bottom: CGFloat = 0, width: CGFloat? = nil) -> Piece {
        Piece(size: CGSize(width: width ?? size.width + side * 2, height: size.height + top + bottom)) { put($0, CGPoint(x: $1.x + side, y: $1.y + top)) }
    }

    /// This in a box at least `width` by `height`, `side` and `rise` round it, centred, over what `under` draws.
    func boxed(side: CGFloat = 0, rise: CGFloat = 0, width: CGFloat = 0, height: CGFloat = 0, under: ((DrawnSheet, CGRect) -> Void)? = nil) -> Piece {
        let box = CGSize(width: max(size.width + side * 2, width), height: max(size.height + rise * 2, height))
        return Piece(size: box) { [self] sheet, at in
            under?(sheet, CGRect(origin: at, size: box))
            put(sheet, CGPoint(x: at.x + (box.width - size.width) / 2, y: at.y + (box.height - size.height) / 2))
        }
    }

    /// This as something to press: what VoiceOver says of it and what a click does.
    func pressed(_ spot: DrawnSpot) -> Piece {
        Piece(size: size) { [self] sheet, at in
            var spot = spot
            spot.rect = CGRect(origin: at, size: size)
            sheet.press(spot) { put(sheet, at) }
        }
    }

    /// This as one thing VoiceOver calls `label`.
    func said(_ label: String) -> Piece {
        Piece(size: size) { sheet, at in sheet.quietly { put(sheet, at) }; sheet.said.append((label, CGRect(origin: at, size: size), false)) }
    }

    /// Exactly `height` tall, what is taller running over evenly, as a fixed frame does.
    func cut(to height: CGFloat) -> Piece {
        guard size.height != height else { return self }
        return Piece(size: CGSize(width: size.width, height: height)) { put($0, CGPoint(x: $1.x, y: $1.y + (height - size.height) / 2)) }
    }
}

/// Something a click, a key or VoiceOver acts on.
@MainActor
struct DrawnSpot {
    /// What it is, for finding it again once the sheet is written anew; its label where it has none.
    var id: String?
    var label: String
    var tip: String?
    var on = false
    var enabled = true
    /// Shrinks to 0.96 while held, as the window's buttons do.
    var shrinks = false
    var act: () -> Void = {}
    /// A press that opens something beside the spot: it is given the panel and the spot's place in it.
    var opens: ((DrawnPanel, CGRect) -> Void)?
    /// An ⓘ's words, in a popover on a press or once the pointer rests on it (InfoMark).
    var info: String?
    var twice: (() -> Void)?
    var pointed: ((Bool) -> Void)?
    /// Dragged from here once the mouse moved 4 pt; less is a press.
    var drag: DrawnDrag?
    /// What VoiceOver offers beside the press ("Move up").
    var actions: [(name: String, act: () -> Void)] = []
    /// A switch, which VoiceOver says is on or off.
    var switches = false
    /// What a right click on it offers, made as it is asked for.
    var menu: (() -> [NSMenuItem])?
    var rect = CGRect.zero
    /// Its strokes in the sheet, for the press.
    var ops: Range<Int> = 0..<0
}

/// A drag, told with the mouse's place in the window. It goes on while its panel's sheet is written anew, and over other panels:
/// who started it draws what is carried and decides where it lands.
@MainActor
struct DrawnDrag {
    var began: (CGPoint) -> Void
    var moved: (CGPoint) -> Void
    var ended: (CGPoint) -> Void
    /// Escape, or the window lost the mouse.
    var cancelled: () -> Void
}

/// What a panel paints, back to front, what it says and what can be pressed.
@MainActor
final class DrawnSheet {
    enum Op {
        case fill(CGPath, Paint)
        case line(CGPath, Paint, CGFloat)
        case words(DrawnWords, CGPoint, Paint, CGFloat)
        /// In its own colours, or all in one.
        case image(NSImage, CGRect, CGFloat, Paint?)
        case clip(CGPath), unclip
        /// What is between, see-through as one.
        case fade(CGFloat, CGRect), unfade
        /// A fill only while the pointer is on the spot it is in.
        case hover(CGPath, Paint)
    }
    var size = CGSize.zero
    var ops: [(op: Op, rect: CGRect)] = []
    var spots: [DrawnSpot] = []
    /// Words outside any button, and what VoiceOver calls each place.
    var said: [(text: String, rect: CGRect, heading: Bool)] = []
    /// The system's own controls, each made once the panel is in sight.
    var fittings: [(rect: CGRect, make: () -> NSView)] = []
    private var inSpot = false
    private let line: Paint
    /// A control's corners, for the ring full keyboard access draws.
    let corner: CGFloat

    init(_ style: StyleTokens? = nil) { (line, corner) = (style?.colors.line ?? Paint(0, 0), style?.radii.control ?? 0) }

    static func round(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
        radius <= 0 ? CGPath(rect: rect, transform: nil)
            : Path(roundedRect: rect, cornerRadius: min(radius, rect.width / 2, rect.height / 2), style: .continuous).cgPath
    }
    func fill(_ rect: CGRect, _ radius: CGFloat, _ paint: Paint) {
        guard paint.alpha > 0 else { return }
        ops.append((.fill(Self.round(rect, radius), paint), rect))
    }
    func fill(_ path: CGPath, _ paint: Paint) { ops.append((.fill(path, paint), path.boundingBox)) }
    /// A line inside `rect`'s edge, as SwiftUI's strokeBorder draws one.
    func ring(_ rect: CGRect, _ radius: CGFloat, _ paint: Paint, _ width: CGFloat = 1) {
        ops.append((.line(Self.round(rect.insetBy(dx: width / 2, dy: width / 2), radius - width / 2), paint, width), rect))
    }
    func line(_ path: CGPath, _ paint: Paint, _ width: CGFloat) { ops.append((.line(path, paint, width), path.boundingBox.insetBy(dx: -width, dy: -width))) }
    func rule(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat) { fill(CGRect(x: x, y: y, width: width, height: 1), 0, line) }
    func words(_ words: DrawnWords, _ at: CGPoint, _ paint: Paint, _ opacity: CGFloat = 1, heading: Bool = false) {
        let rect = CGRect(origin: at, size: words.size)
        ops.append((.words(words, at, paint, opacity), rect.insetBy(dx: -2, dy: -2)))
        if !inSpot { said.append((words.text, rect, heading)) }
    }
    func image(_ image: NSImage, _ rect: CGRect, _ opacity: CGFloat = 1, tint: Paint? = nil) { ops.append((.image(image, rect, opacity, tint), rect)) }
    func clipped(_ rect: CGRect, _ radius: CGFloat = 0, _ body: () -> Void) { clipped(Self.round(rect, radius), body) }
    func clipped(_ path: CGPath, _ body: () -> Void) {
        ops.append((.clip(path), .infinite)); body(); ops.append((.unclip, .infinite))
    }
    /// `body`, all in `rect`, at `opacity` as one.
    func faded(_ opacity: CGFloat, _ rect: CGRect, _ body: () -> Void) {
        guard opacity < 1 else { return body() }
        ops.append((.fade(opacity, rect), rect)); body(); ops.append((.unfade, rect))
    }
    func hover(_ path: CGPath, _ paint: Paint) { ops.append((.hover(path, paint), path.boundingBox)) }
    /// What can be pressed inside `body` lies over it, and comes after it for Tab.
    func press(_ spot: DrawnSpot, _ body: () -> Void) {
        let start = ops.count, at = spots.count
        quietly(body)
        var spot = spot
        spot.ops = start..<ops.count
        spots.insert(spot, at: at)
    }
    /// Where spot `i` is in `next`, written after this; nil once it is gone, or when one of several alike is.
    func place(of i: Int, in next: DrawnSheet) -> Int? {
        guard spots.indices.contains(i) else { return nil }
        let name = spots[i].id ?? spots[i].label
        func alike(_ sheet: DrawnSheet) -> [Int] { sheet.spots.indices.filter { (sheet.spots[$0].id ?? sheet.spots[$0].label) == name } }
        let old = alike(self), new = alike(next)
        return old.count == new.count ? old.firstIndex(of: i).map { new[$0] } : nil
    }
    /// `body`'s words left to what it is part of.
    func quietly(_ body: () -> Void) { let was = inSpot; inSpot = true; body(); inSpot = was }
}

/// Words laid out: one or more lines in one face.
@MainActor
final class DrawnWords {
    let text: String
    let lines: [CTLine]
    let size: CGSize
    let rise: CGFloat, step: CGFloat

    private struct Face { let font: NSFont, rise: CGFloat, step: CGFloat, attributes: [NSAttributedString.Key: Any] }
    private struct FaceKey: Hashable { let name: String, size: Double, tracking: Double }
    private static var faces: [FaceKey: Face] = [:]
    /// The words made lately, so a page made again (a pick, a return) lays out only what is new.
    private struct Key: Hashable { let text: String, face: FaceKey, width: CGFloat }
    private static var made: [Key: DrawnWords] = [:]
    /// The pixels a point of the window has: words stand on whole ones, as SwiftUI's do.
    static var scale = NSScreen.main?.backingScaleFactor ?? 2 { didSet { faces = [:]; made = [:] } }
    static func up(_ length: CGFloat) -> CGFloat { (length * scale).rounded(.up) / scale }
    static func near(_ length: CGFloat) -> CGFloat { (length * scale).rounded() / scale }

    static func of(_ text: String, _ role: TypeRole, width: CGFloat = .infinity) -> DrawnWords {
        let name = switch role.face { case .system(let weight): "system\(weight)"; case .bundled(let face): "\(face.family)\(face.weight)" }
        let face = FaceKey(name: name, size: role.size, tracking: role.tracking)
        let key = Key(text: role.uppercase ? text.uppercased() : text, face: face, width: width)
        if let known = made[key] { return known }
        if made.count > 1500 { made = [:] }
        let words = DrawnWords(key.text, face: Self.face(face, role), width: width)
        made[key] = words
        return words
    }

    private static func face(_ key: FaceKey, _ role: TypeRole) -> Face {
        if let known = faces[key] { return known }
        let font = StyleTokens.nsFont(role)
        // SwiftUI's line at any scale: the face's rise and fall, each to the nearest point; the system's fall goes up.
        let rise = CTFontGetAscent(font).rounded(), below = CTFontGetDescent(font)
        let fall = if case .system = role.face { below.rounded(.up) } else { below.rounded() }
        let face = Face(font: font, rise: rise, step: rise + fall + CTFontGetLeading(font),
                        attributes: [.font: font, NSAttributedString.Key(kCTTrackingAttributeName as String): role.size * role.tracking,
                                     NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true])
        faces[key] = face
        return face
    }

    private init(_ text: String, face: Face, width: CGFloat) {
        self.text = text
        let string = NSAttributedString(string: text, attributes: face.attributes)
        var lines: [CTLine] = []
        let whole = CTLineCreateWithAttributedString(string)
        let long = CGFloat(CTLineGetTypographicBounds(whole, nil, nil, nil))
        var widest = long
        if long <= width + 0.01, !text.contains("\n") {
            lines = [whole]
        } else {
            let setter = CTTypesetterCreateWithAttributedString(string)
            var at = 0
            widest = 0
            while at < string.length {
                let count = max(1, CTTypesetterSuggestLineBreak(setter, at, Double(width)))
                let line = CTTypesetterCreateLine(setter, CFRange(location: at, length: count))
                lines.append(line)
                widest = max(widest, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)))
                at += count
            }
        }
        self.lines = lines
        rise = face.rise
        step = face.step
        size = CGSize(width: Self.up(widest), height: face.step * CGFloat(lines.count))
    }

    /// In a flipped view.
    func draw(_ context: CGContext, at origin: CGPoint) {
        for (i, line) in lines.enumerated() {
            context.textPosition = CGPoint(x: Self.near(origin.x), y: Self.near(origin.y + rise + CGFloat(i) * step))
            CTLineDraw(line, context)
        }
    }

    /// `name` where it fits `width`, else as much of it as does, with an ellipsis.
    static func fitted(_ name: String, _ role: TypeRole, _ width: CGFloat) -> String {
        guard of(name, role).size.width > width else { return name }
        var name = name
        while !name.isEmpty, of(name + "…", role).size.width > width { name.removeLast() }
        return name.trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// SF Symbols' shapes, kept: a page shows the same few dozen.
@MainActor
enum DrawnSymbols {
    private struct Key: Hashable { let name: String, size: CGFloat, weight: CGFloat }
    private static var made: [Key: NSImage] = [:]

    static func image(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSImage? {
        let key = Key(name: name, size: size, weight: weight.rawValue)
        if let known = made[key] { return known }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: weight))
        made[key] = image
        return image
    }
}

extension Paint {
    var cg: CGColor { MarkupRenderer.cg(rgb, alpha) }
}

/// One view that paints a sheet, and passes its presses, hovers, tips and VoiceOver on.
@MainActor
final class DrawnPanel: NSView {
    /// What VoiceOver calls the panel.
    let name: String?
    /// Empty room moves the window, as a title bar's does.
    let movesWindow: Bool
    var sheet = DrawnSheet() {
        didSet {
            ringed = ringed.flatMap { oldValue.place(of: $0, in: sheet) }
            if spoken != nil { NSAccessibility.post(element: self, notification: .layoutChanged) }
            (pointed, held, spoken) = (nil, nil, nil)
            fitted.forEach { $0.removeFromSuperview() }
            fitted = []
            needsDisplay = true
        }
    }
    /// Whether what it shows has changed since it was written, and what it read then (DrawnView.write).
    var stale = true
    let reads = DrawnReads()
    private var held: Int?
    private var pointed: Int?
    private var spoken: [NSAccessibilityElement]?
    private var fitted: [NSView] = []
    /// The view that writes it.
    weak var owner: DrawnView?
    /// The spot full keyboard access is on.
    var ringed: Int? { didSet { if ringed != oldValue { needsDisplay = true } } }

    /// Makes the system's own controls the sheet asks for.
    func furnish() {
        guard fitted.isEmpty else { return }
        fitted = sheet.fittings.map { let view = $0.make(); view.frame = $0.rect; addSubview(view); return view }
    }

    init(_ name: String?, movesWindow: Bool = false) {
        (self.name, self.movesWindow) = (name, movesWindow)
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not from a nib") }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirty: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        PageBench.part("paint") { paint(context, dirty) }
    }

    private func paint(_ context: CGContext, _ dirty: CGRect) {
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let pressed = held.map { sheet.spots[$0] }, over = pointed.map { sheet.spots[$0] }
        for (i, entry) in sheet.ops.enumerated() where entry.rect.isInfinite || entry.rect.intersects(dirty) || i == pressed?.ops.lowerBound || i == pressed.map({ $0.ops.upperBound - 1 }) {
            if let pressed, pressed.shrinks, i == pressed.ops.lowerBound {
                context.saveGState()
                context.translateBy(x: pressed.rect.midX, y: pressed.rect.midY)
                context.scaleBy(x: 0.96, y: 0.96)
                context.translateBy(x: -pressed.rect.midX, y: -pressed.rect.midY)
            }
            switch entry.op {
            case .fill(let path, let paint):
                context.setFillColor(paint.cg)
                context.addPath(path)
                context.fillPath()
            case .line(let path, let paint, let width):
                context.setStrokeColor(paint.cg)
                context.setLineWidth(width)
                context.addPath(path)
                context.strokePath()
            case .words(let words, let at, let paint, let opacity):
                context.setFillColor(opacity < 1 ? paint.cg.copy(alpha: paint.alpha * opacity)! : paint.cg)
                words.draw(context, at: at)
            case .image(let image, let rect, let opacity, let tint):
                context.interpolationQuality = .high
                guard let tint else { image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: opacity, respectFlipped: true, hints: nil); break }
                // The symbol's shape, then its colour where that is: on a layer of its own, or the ground would take it too.
                context.saveGState()
                context.setAlpha(opacity * tint.alpha)
                context.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
                image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                context.setBlendMode(.sourceIn)
                context.setFillColor(Paint(tint.rgb).cg)
                context.fill(rect)
                context.endTransparencyLayer()
                context.restoreGState()
            case .clip(let path): context.saveGState(); context.addPath(path); context.clip()
            case .unclip: context.restoreGState()
            case .fade(let opacity, let rect):
                context.saveGState()
                context.setAlpha(opacity)
                context.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
            case .unfade:
                context.endTransparencyLayer()
                context.restoreGState()
            case .hover(let path, let paint):
                guard let over, over.ops.contains(i) else { break }
                context.setFillColor(paint.cg)
                context.addPath(path)
                context.fillPath()
            }
            if let pressed, pressed.shrinks, i == pressed.ops.upperBound - 1 { context.restoreGState() }
        }
        if let ringed, sheet.spots.indices.contains(ringed) {
            context.setStrokeColor(NSColor.keyboardFocusIndicatorColor.cgColor)
            context.setLineWidth(3)
            context.addPath(DrawnSheet.round(sheet.spots[ringed].rect.insetBy(dx: -1.5, dy: -1.5), sheet.corner + 1.5))
            context.strokePath()
        }
    }

    // MARK: Mouse

    func spot(at point: CGPoint) -> Int? { sheet.spots.lastIndex { $0.enabled && $0.rect.contains(point) } }

    private func point(_ next: Int?) {
        guard next != pointed else { return }
        for i in [pointed, next].compactMap({ $0 }) where sheet.spots.indices.contains(i) {
            let ops = sheet.spots[i].ops
            if sheet.ops[ops].contains(where: { if case .hover = $0.op { true } else { false } }) { setNeedsDisplay(sheet.spots[i].rect) }
        }
        if let pointed, sheet.spots.indices.contains(pointed) { sheet.spots[pointed].pointed?(false) }
        if [pointed, next].contains(where: { $0.map { sheet.spots.indices.contains($0) && sheet.spots[$0].info != nil } == true }) { rested(on: next) }
        pointed = next
        next.map { sheet.spots[$0].pointed?(true) }
        // One tip, the pointed thing's: none is kept for the rest of the page.
        toolTip = next.flatMap { sheet.spots[$0].tip }
    }
    override func mouseMoved(with event: NSEvent) { point(spot(at: convert(event.locationInWindow, from: nil))) }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { point(nil) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    override func mouseDown(with event: NSEvent) {
        owner?.touched()
        owner?.unring()
        guard let i = spot(at: convert(event.locationInWindow, from: nil)) else { return movesWindow ? window?.performDrag(with: event) ?? () : super.mouseDown(with: event) }
        held = i
        (drag, downAt) = (sheet.spots[i].drag, event.locationInWindow)
        if sheet.spots[i].shrinks { setNeedsDisplay(sheet.spots[i].rect) }
        if event.clickCount == 2 { sheet.spots[i].twice?() }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return super.mouseDragged(with: event) }
        let at = event.locationInWindow
        if escape == nil {
            guard hypot(at.x - downAt.x, at.y - downAt.y) >= 4 else { return }
            held = nil
            needsDisplay = true
            // The keys go to the window's first view, not to this panel.
            escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return event }
                self?.endDrag()?.cancelled()
                return nil
            }
            lost = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.endDrag()?.cancelled() }
            }
            drag.began(downAt)
        }
        drag.moved(at)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let i = spot(at: convert(event.locationInWindow, from: nil)), let items = sheet.spots[i].menu?(), !items.isEmpty else { return super.menu(for: event) }
        let menu = NSMenu()
        menu.items = items
        return menu
    }

    /// The drag in hand, kept by itself: the sheet it began on may be gone.
    private var drag: DrawnDrag?
    private var downAt = CGPoint.zero
    private var escape: Any?, lost: (any NSObjectProtocol)?
    private func endDrag() -> DrawnDrag? {
        defer { drag = nil }
        guard let escape else { return nil }
        NSEvent.removeMonitor(escape)
        lost.map(NotificationCenter.default.removeObserver)
        (self.escape, lost) = (nil, nil)
        return drag
    }
    override func viewWillMove(toWindow next: NSWindow?) {
        super.viewWillMove(toWindow: next)
        if next !== window { endDrag()?.cancelled() }
    }
    override func mouseUp(with event: NSEvent) {
        if let drag = endDrag() { return drag.ended(event.locationInWindow) }
        guard let i = held, sheet.spots.indices.contains(i) else { return super.mouseUp(with: event) }
        held = nil
        let spot = sheet.spots[i]
        if spot.shrinks { setNeedsDisplay(spot.rect) }
        if spot.rect.contains(convert(event.locationInWindow, from: nil)) { press(i) }
    }

    /// What a click, a key and VoiceOver do on spot `i`.
    func press(_ i: Int) {
        guard sheet.spots.indices.contains(i), sheet.spots[i].enabled else { return }
        let spot = sheet.spots[i]
        owner?.touched()
        if let text = spot.info { show(text, spot.rect) } else if let opens = spot.opens { opens(self, spot.rect) } else { spot.act() }
    }

    // MARK: Info

    private var popover: NSPopover?
    private var rest: Task<Void, Never>?
    /// The pointer came to rest on spot `i`, an ⓘ, or left one.
    private func rested(on i: Int?) {
        let info = i.flatMap { i in sheet.spots[i].info.map { ($0, sheet.spots[i].rect) } }
        rest?.cancel()
        rest = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(info == nil ? 150 : 350))
            if Task.isCancelled { return }
            if let info { self?.show(info.0, info.1) } else { self?.popover?.close() }
        }
    }
    private func show(_ text: String, _ rect: CGRect) {
        popover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: InfoCard(text: text).floating().styled(.window).pilotTheme())
        popover.show(relativeTo: rect, of: self, preferredEdge: .maxY)
        self.popover = popover
    }

    // MARK: VoiceOver

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { name }

    /// Made only once something asks: a visit without VoiceOver pays nothing.
    override func accessibilityChildren() -> [Any]? {
        if let spoken { return spoken + subviews }
        var all: [(CGRect, NSAccessibilityElement)] = sheet.said.map { said in
            let element = NSAccessibilityElement()
            element.setAccessibilityRole(said.heading ? NSAccessibility.Role(rawValue: "AXHeading") : .staticText)
            if said.heading { element.setAccessibilityLabel(said.text) } else { element.setAccessibilityValue(said.text) }
            return (said.rect, element)
        }
        all += sheet.spots.enumerated().map { i, spot in
            let element = DrawnButtonElement()
            element.setAccessibilityRole(spot.switches ? .checkBox : .button)
            if spot.switches {
                element.setAccessibilitySubrole(.switch)
                element.setAccessibilityValue(spot.on ? 1 : 0)
            }
            if !spot.actions.isEmpty {
                element.setAccessibilityCustomActions(spot.actions.map { action in NSAccessibilityCustomAction(name: action.name) { [weak owner] in owner?.touched(); action.act(); return true } })
            }
            element.setAccessibilityLabel(spot.label)
            element.setAccessibilityHelp(spot.tip)
            element.setAccessibilitySelected(spot.on)
            element.setAccessibilityEnabled(spot.enabled)
            // VoiceOver may hold this one while the sheet is written anew: it presses what it named, or nothing.
            element.act = { [weak self, sheet = self.sheet] in
                guard let self else { return }
                if let at = self.sheet === sheet ? i : sheet.place(of: i, in: self.sheet) { press(at) }
            }
            return (spot.rect, element)
        }
        all.sort { abs($0.0.midY - $1.0.midY) > 12 ? $0.0.midY < $1.0.midY : $0.0.minX < $1.0.minX }
        for (rect, element) in all {
            element.setAccessibilityParent(self)
            element.setAccessibilityFrameInParentSpace(CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height))
        }
        spoken = all.map(\.1)
        return spoken! + subviews
    }
}

private final class DrawnButtonElement: NSAccessibilityElement {
    var act: (() -> Void)?
    override func accessibilityPerformPress() -> Bool {
        act?()
        return act != nil
    }
}

// MARK: - The window's parts, drawn

/// Instrument's parts as pieces: each says what InstrumentKit's view of the same name draws.
@MainActor
struct DrawnParts {
    let style: StyleTokens
    let layerKeys: [LayerKey]
    var colors: StyleColors { style.colors }
    var type: StyleTypography { style.type }

    func text(_ text: String, _ role: KeyPath<StyleTypography, TypeRole>, _ paint: Paint, width: CGFloat = .infinity, opacity: CGFloat = 1, heading: Bool = false) -> Piece {
        let words = DrawnWords.of(text, type[keyPath: role], width: width)
        return Piece(size: words.size) { $0.words(words, $1, paint, opacity, heading: heading) }
    }

    func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular, _ paint: Paint, opacity: CGFloat = 1) -> Piece {
        guard let image = DrawnSymbols.image(name, size, weight) else { return .space(0) }
        return Piece(size: image.size) { $0.image(image, CGRect(origin: $1, size: image.size), opacity, tint: paint) }
    }
    func icon(_ name: String, _ paint: Paint) -> Piece { symbol(name, size: type.icon.size, paint) }

    /// A key's legend (InstrumentLegend).
    func legend(_ text: String, _ paint: Paint) -> Piece {
        if let symbol = InstrumentKey.symbols[text] { return self.symbol(symbol, size: type.key.size, weight: .medium, paint) }
        return self.text(text, \.key, paint)
    }

    /// A key chip (InstrumentKey).
    func key(_ text: String, hyper: Bool = false) -> Piece {
        legend(text, hyper ? colors.onHyper : colors.text2).boxed(side: 5, width: style.points(19), height: style.points(19)) { sheet, box in
            sheet.fill(box, style.radii.chip, hyper ? colors.hyper : colors.raised)
            sheet.ring(box, style.radii.chip, hyper ? colors.accentLine : colors.line2)
        }
    }

    /// A bind's chips from its label (InstrumentBindKeys).
    func keys(_ label: String) -> Piece {
        .row(InstrumentBindKeys.caps(label, layerKeys: layerKeys).map { key($0.text, hyper: $0.hyper) }, gap: 3)
    }

    func raised(_ sheet: DrawnSheet, _ box: CGRect, _ fill: Paint, _ radius: CGFloat) {
        sheet.fill(box, radius, fill)
        sheet.ring(box, radius, colors.line2)
    }

    /// A button (InstrumentButtonStyle).
    func button(_ title: String, id: String? = nil, kind: InstrumentButtonStyle.Kind = .raised, symbol: String? = nil, sign: String? = nil, label: String? = nil, tip: String? = nil,
                tail: [Piece] = [], enabled: Bool = true, opens: ((DrawnPanel, CGRect) -> Void)? = nil, act: @escaping () -> Void) -> Piece {
        let ink = kind == .primary ? colors.onInverse : kind == .ghost ? colors.text2 : colors.text
        var parts: [Piece] = []
        if let symbol { parts.append(self.symbol(symbol, size: title.isEmpty ? type.icon.size : type.caption.size, weight: title.isEmpty ? .regular : .medium, dim(ink, enabled))) }
        if !title.isEmpty { parts.append(text(title, \.strong, dim(ink, enabled))) }
        if let sign { parts.append(key(sign)) }
        parts += tail
        return Piece.row(parts, gap: 7).boxed(side: kind == .ghost ? 8 : 11, height: style.density.control) { sheet, box in
            switch kind {
            case .primary: sheet.fill(box, style.radii.control, dim(colors.inverse, enabled))
            case .raised:
                sheet.fill(box, style.radii.control, dim(colors.raised, enabled))
                sheet.ring(box, style.radii.control, dim(colors.line2, enabled))
            default: break
            }
        }
        .cut(to: style.density.control)
        .pressed(DrawnSpot(id: id, label: label ?? title, tip: tip, enabled: enabled, shrinks: true, act: act, opens: opens))
    }
    private func dim(_ paint: Paint, _ enabled: Bool) -> Paint { enabled ? paint : Paint(paint.rgb, paint.alpha * 0.45) }

    /// A filter chip (InstrumentChip).
    func chip(_ title: String, count: Int? = nil, on: Bool, swatch: Paint? = nil, tip: String? = nil, act: @escaping () -> Void) -> Piece {
        var parts: [Piece] = []
        if let swatch { parts.append(Piece(size: CGSize(width: 9, height: 9)) { $0.fill(CGRect(origin: $1, size: CGSize(width: 9, height: 9)), 2.5, swatch) }) }
        parts.append(text(title, \.caption, on ? colors.onInverse : colors.text2))
        if let count { parts.append(text("\(count)", \.key, on ? colors.onInverse : colors.text3, opacity: on ? 0.6 : 1)) }
        return Piece.row(parts, gap: 6).boxed(side: 10, height: 26) { sheet, box in capsule(sheet, box, on) }
            .cut(to: 26)
            .pressed(DrawnSpot(label: count.map { "\(title), \($0) binds" } ?? title, tip: tip, on: on, act: act))
    }
    private func capsule(_ sheet: DrawnSheet, _ box: CGRect, _ on: Bool) {
        // A capsule's ends are round, not continuous.
        let path = CGPath(roundedRect: on ? box : box.insetBy(dx: 0.5, dy: 0.5), cornerWidth: on ? 13 : 12.5, cornerHeight: on ? 13 : 12.5, transform: nil)
        if on { sheet.fill(path, colors.inverse) } else { sheet.line(path, colors.line, 1) }
    }

    /// The Kit's chip: 22 pt, a glyph before it or an × after it.
    func small(_ title: String, symbol: String? = nil, tip: String? = nil, label: String? = nil, act: @escaping () -> Void, remove: (() -> Void)? = nil) -> Piece {
        var parts: [Piece] = []
        if let symbol { parts.append(self.symbol(symbol, size: 9.5, weight: .semibold, colors.text2)) }
        parts.append(text(title, \.caption, colors.text2))
        if let remove {
            // 16 pt round the ×, drawn in 2 and out 6 of the chip's own air.
            let cross = self.symbol("xmark", size: 8.5, weight: .medium, colors.text3)
            parts.append(Piece(size: CGSize(width: 8, height: 16)) { sheet, at in
                cross.boxed(width: 16, height: 16).pressed(DrawnSpot(label: "Remove \(title)", tip: "Remove \(title)", shrinks: true, act: remove))
                    .put(sheet, CGPoint(x: at.x - 2, y: at.y))
            })
        }
        let face = Piece.row(parts, gap: 6).boxed(side: 10, height: 22) { sheet, box in
            sheet.line(CGPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 10.5, cornerHeight: 10.5, transform: nil), colors.line, 1)
        }.cut(to: 22)
        return remove == nil ? face.pressed(DrawnSpot(label: label ?? title, tip: tip, shrinks: true, act: act)) : face
    }

    /// A word on how something is (Chip).
    func pill(_ title: String, tip: String? = nil) -> Piece {
        let piece = text(title, \.caption, colors.text2).boxed(side: 9, height: 22) { [colors] sheet, box in sheet.ring(box, 11, colors.line2) }.cut(to: 22)
        return tip.map { piece.pressed(DrawnSpot(label: title, info: $0)) } ?? piece
    }

    /// An on/off switch (InstrumentSwitchFace).
    func toggle(_ label: String, on: Bool, enabled: Bool = true, tip: String? = nil, flip: @escaping () -> Void) -> Piece {
        Piece(size: CGSize(width: 28, height: 16)) { sheet, at in
            let box = CGRect(origin: at, size: CGSize(width: 28, height: 16))
            sheet.fill(CGPath(roundedRect: box, cornerWidth: 8, cornerHeight: 8, transform: nil), dim(on ? colors.accent : colors.line3, enabled))
            sheet.fill(CGPath(ellipseIn: CGRect(x: on ? box.maxX - 14 : box.minX + 2, y: box.minY + 2, width: 12, height: 12), transform: nil), dim(colors.knob, enabled))
        }
        .pressed(DrawnSpot(id: "switch \(label)", label: label, tip: tip, on: on, enabled: enabled, act: flip, switches: true))
    }

    /// Choices on a sunk track (InstrumentSegments).
    func segments(_ options: [(title: String, on: Bool, act: () -> Void)]) -> Piece {
        Piece.row(options.map { option in
            text(option.title, option.on ? \.strong : \.body, option.on ? colors.text : colors.text2).boxed(side: 10, height: 24) { sheet, box in
                if option.on { raised(sheet, box, colors.panel, style.radii.control - 2) }
            }
            .cut(to: 24)
            .pressed(DrawnSpot(label: option.title, on: option.on, act: option.act))
        }, gap: 2)
        .boxed(side: 2, rise: 2) { sheet, box in
            sheet.fill(box, style.radii.control, colors.sunken)
            sheet.ring(box, style.radii.control, colors.line)
        }
    }

    /// A card's face and ring, its lit top over glass (styleSurface(\.card)). `hole` stays open to what lies under the panel (DrawnDesk).
    func card(_ sheet: DrawnSheet, _ box: CGRect, depth: StyleDepth, fill: Paint, radius: CGFloat, hole: CGPath? = nil) {
        func face(_ box: CGRect, _ paint: Paint) {
            guard let hole else { return sheet.fill(box, radius, paint) }
            if paint.alpha > 0 { sheet.fill(DrawnSheet.round(box, radius).subtracting(hole), paint) }
        }
        for shadow in depth.shadows { face(box.offsetBy(dx: 0, dy: shadow.y), shadow.color) }
        face(box, fill)
        if let lit = depth.highlight {
            sheet.clipped(CGRect(x: box.minX, y: box.minY, width: box.width, height: 1.5)) { sheet.ring(box, radius, lit) }
        }
        if let ring = depth.ring { sheet.ring(box, radius, ring) }
    }

    /// Pilot's mark, its first box in `first` (InstrumentMark).
    func mark(_ side: CGFloat, _ paint: Paint, _ first: Paint) -> Piece {
        Piece(size: CGSize(width: side, height: side)) { sheet, at in
            var move = CGAffineTransform(translationX: at.x, y: at.y)
            for (boxes, paint) in [(1..<4, paint), (0..<1, first)] {
                PilotMarkShape.path(side, flipped: true, boxes: boxes).normalized(using: .evenOdd).copy(using: &move).map { sheet.fill($0, paint) }
            }
        }
    }

    /// A card's head, and the room left and right in one.
    var head: CGFloat { style.points(44) }
    static let side: CGFloat = 18
    /// What a card of `size` has under its head, inside its margins.
    func room(in size: CGSize) -> CGRect {
        CGRect(x: Self.side, y: head + 1 + Self.side, width: size.width - Self.side * 2, height: size.height - head - 1 - Self.side * 2)
    }
    /// A card of a set size with its head, at its panel's corner; `holes` in it show what lies under the panel (DrawnDesk).
    func headed(_ size: CGSize, _ symbol: String, _ title: String, info: String? = nil, _ tail: [Piece] = [], holes: [CGPath] = [], _ inside: @escaping (DrawnSheet) -> Void) -> Piece {
        let hole = holes.dropFirst().reduce(holes.first) { $0?.union($1) }
        let start = Piece.row([icon(symbol, colors.text3).boxed(width: 20), text(title, \.title, colors.text, heading: true)] + (info.map { [self.info($0)] } ?? []), gap: 10)
        let line = Piece.ends(start, .row(tail, gap: 2), width: size.width - Self.side * 2, height: head)
        return Piece(size: size) { sheet, at in
            card(sheet, CGRect(origin: at, size: size), depth: style.depth.card, fill: colors.panel, radius: style.radii.card, hole: hole)
            line.put(sheet, CGPoint(x: at.x + Self.side, y: at.y))
            sheet.edge(at.x, at.y + head, size.width)
            inside(sheet)
        }
    }

    /// `piece` on a card's face.
    func surface(_ piece: Piece, depth: StyleDepth, fill: Paint, radius: CGFloat) -> Piece { piece.boxed { card($0, $1, depth: depth, fill: fill, radius: radius) } }

    /// A titled block of rows, each at least 43 pt with a rule over all but the first.
    func block(_ title: String, _ symbol: String, note: String? = nil, width: CGFloat, rows: [Piece]) -> Piece {
        let colors = colors, style = style
        let side = style.density.padding, top = style.density.padding, header = style.points(44), least = style.points(40)
        let head = Piece.row([icon(symbol, colors.text3), text(title, \.title, colors.text, heading: true)], gap: 10)
        let noted = note.map { text($0, \.caption, colors.text3, width: width - side * 2) }
        let heights = rows.map { max(least, $0.size.height) }
        let inner = InstrumentKitPage.blockPadding * 2 + (noted.map { $0.size.height + 10 } ?? 0) + heights.reduce(0, +)
        return Piece(size: CGSize(width: width, height: top + header + 1 + inner)) { sheet, at in
            card(sheet, CGRect(x: at.x, y: at.y + top, width: width, height: header + 1 + inner), depth: style.depth.card, fill: colors.panel, radius: style.radii.card)
            head.put(sheet, CGPoint(x: at.x + 18, y: at.y + top + (header - head.size.height) / 2))
            sheet.edge(at.x, at.y + top + header, width)
            var y = at.y + top + header + 1 + InstrumentKitPage.blockPadding
            if let noted { noted.put(sheet, CGPoint(x: at.x + side, y: y)); y += noted.size.height + 10 }
            for (i, row) in rows.enumerated() {
                if i > 0 { sheet.rule(at.x + side, y, width - side * 2) }
                row.put(sheet, CGPoint(x: at.x + side, y: y + (heights[i] - row.size.height) / 2))
                y += heights[i]
            }
        }
    }

    /// A row's label and what stands at its right end; the right end goes on a line of its own where both do not fit.
    func row(_ width: CGFloat, _ left: (CGFloat) -> [Piece], _ right: [Piece] = []) -> Piece {
        let end = Piece.row(right, gap: 10), room = width - (right.isEmpty ? 0 : end.size.width + 10)
        let narrow = room < 160
        let start = Piece.row(left(narrow ? width : room), gap: 10)
        if narrow { return .column([start, .ends(.space(0), end, width: width)], gap: 6).boxed(rise: 6) }
        return .ends(start, end, width: width)
    }

    /// A card's parts one under the other, `width` wide, an edge between: their own room parts them.
    func parted(_ pieces: [Piece], width: CGFloat) -> Piece {
        let edge = Piece(size: CGSize(width: width, height: 1)) { $0.edge($1.x, $1.y, width) }
        return .column([.space(width)] + pieces.enumerated().flatMap { $0 > 0 ? [edge, $1] : [$1] })
    }

    /// A page's bar: what leads it and what stands at its right end, 52 pt high (InstrumentPageBar).
    func bar(_ leading: [Piece], _ trailing: Piece, side: CGFloat, width: CGFloat) -> Piece {
        Piece.ends(.row(leading), trailing, width: width - side * 2, height: style.points(52)).inset(side)
    }

    /// An ⓘ.
    func info(_ text: String) -> Piece { symbol("info.circle", size: small.size, colors.text3).pressed(DrawnSpot(label: text, info: text)) }

    /// The system's own pop-up button.
    func popUp(_ label: String, _ titles: [String], at index: Int, pick: @escaping (Int) -> Void) -> Piece {
        let size = DrawnPopUp.size(titles)
        return Piece(size: size) { sheet, at in sheet.fittings.append((CGRect(origin: at, size: size), { DrawnPopUp(label, titles, at: index, pick: pick) })) }
    }

    /// The window's plain words, 13 pt a step bigger, and its small ones (ink.ui(12)).
    var words: TypeRole { TypeRole(face: .system(400), size: 13 * PilotStyle.scale) }
    var small: TypeRole { TypeRole(face: .bundled(StyleTokens.geist(400)), size: 12 * PilotStyle.scale) }
    func plain(_ text: String, _ role: TypeRole, _ paint: Paint, width: CGFloat = .infinity, opacity: CGFloat = 1) -> Piece {
        let words = DrawnWords.of(text, role, width: width)
        return Piece(size: words.size) { $0.words(words, $1, paint, opacity) }
    }
    func titled(_ title: String, _ detail: String?, width: CGFloat, opacity: CGFloat = 1) -> Piece {
        return Piece.column([plain(title, words, colors.text, width: width, opacity: opacity)] + (detail.map { [plain($0, small, colors.text3, width: width, opacity: opacity)] } ?? []), gap: 1).boxed(rise: 4)
    }
}

