import AppKit
import PilotCore
import SwiftUI

// A page drawn by hand (speed spec T30, a trial): layout code writes a list of fills, words and pictures once, and one
// view paints it. No view, gesture or modifier per word, so a page costs its measuring and one paint.

/// A piece of a page: its size, and how it writes itself into a sheet at a point.
@MainActor
struct Piece {
    var size: CGSize
    var put: (DrawnSheet, CGPoint) -> Void

    static func space(_ width: CGFloat, _ height: CGFloat = 0) -> Piece { Piece(size: CGSize(width: width, height: height)) { _, _ in } }

    static func row(_ pieces: [Piece], gap: CGFloat = 0, top: Bool = false) -> Piece {
        let height = pieces.map(\.size.height).max() ?? 0
        let width = pieces.reduce(0) { $0 + $1.size.width } + gap * CGFloat(max(0, pieces.count - 1))
        return Piece(size: CGSize(width: width, height: height)) { sheet, at in
            var x = at.x
            for piece in pieces {
                piece.put(sheet, CGPoint(x: x, y: at.y + (top ? 0 : (height - piece.size.height) / 2)))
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
}

/// Something a click, a key or VoiceOver acts on.
@MainActor
struct DrawnSpot {
    var label: String
    var tip: String?
    var on = false
    var enabled = true
    /// Shrinks to 0.96 while held, as the window's buttons do.
    var shrinks = false
    var act: () -> Void
    var twice: (() -> Void)?
    var pointed: ((Bool) -> Void)?
    var rect = CGRect.zero
    /// Its strokes in the sheet, for the press.
    var ops: Range<Int> = 0..<0
}

/// What a panel paints, back to front, what it says and what can be pressed.
@MainActor
final class DrawnSheet {
    enum Op {
        case fill(CGPath, Paint)
        case line(CGPath, Paint, CGFloat)
        case words(DrawnWords, CGPoint, Paint, CGFloat)
        case image(NSImage, CGRect, CGFloat)
        case clip(CGRect), unclip
        /// What is between, see-through as one.
        case fade(CGFloat), unfade
        /// A fill only while the pointer is on the spot it is in.
        case hover(CGPath, Paint)
    }
    var size = CGSize.zero
    var ops: [(op: Op, rect: CGRect)] = []
    var spots: [DrawnSpot] = []
    /// Words outside any button, and what VoiceOver calls each place.
    var said: [(text: String, rect: CGRect, heading: Bool)] = []
    private var inSpot = false
    let style: StyleTokens

    init(_ style: StyleTokens) { self.style = style }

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
    func rule(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat) { fill(CGRect(x: x, y: y, width: width, height: 1), 0, style.colors.line) }
    func words(_ words: DrawnWords, _ at: CGPoint, _ paint: Paint, _ opacity: CGFloat = 1, heading: Bool = false, silent: Bool = false) {
        let rect = CGRect(origin: at, size: words.size)
        ops.append((.words(words, at, paint, opacity), rect.insetBy(dx: -2, dy: -2)))
        if !inSpot, !silent { said.append((words.text, rect, heading)) }
    }
    func image(_ image: NSImage, _ rect: CGRect, _ opacity: CGFloat = 1) { ops.append((.image(image, rect, opacity), rect)) }
    func clipped(_ rect: CGRect, _ body: () -> Void) {
        ops.append((.clip(rect), .infinite)); body(); ops.append((.unclip, .infinite))
    }
    func fade(_ opacity: CGFloat, _ rect: CGRect) { ops.append((.fade(opacity), .infinite)) }
    func unfade() { ops.append((.unfade, .infinite)) }
    func hover(_ path: CGPath, _ paint: Paint) { ops.append((.hover(path, paint), path.boundingBox)) }
    func press(_ spot: DrawnSpot, _ body: () -> Void) {
        let start = ops.count
        let was = inSpot
        inSpot = true
        body()
        inSpot = was
        var spot = spot
        spot.ops = start..<ops.count
        spots.append(spot)
    }
    func say(_ text: String, _ rect: CGRect, heading: Bool = false) { said.append((text, rect, heading)) }
    /// `body`'s words left to `say`.
    func quietly(_ body: () -> Void) { let was = inSpot; inSpot = true; body(); inSpot = was }
}

/// Words laid out: one or more lines in one face.
@MainActor
final class DrawnWords {
    let text: String
    let role: TypeRole
    let lines: [CTLine]
    let size: CGSize
    let rise: CGFloat, step: CGFloat

    private struct Face { let font: NSFont, rise: CGFloat, step: CGFloat, attributes: [NSAttributedString.Key: Any] }
    private struct FaceKey: Hashable { let name: String, size: Double, tracking: Double }
    private static var faces: [FaceKey: Face] = [:]
    /// The words made lately, so a page made again (a pick, a return) lays out only what is new.
    private struct Key: Hashable { let text: String, face: FaceKey, width: CGFloat, most: Int }
    private static var made: [Key: DrawnWords] = [:]

    static func of(_ text: String, _ role: TypeRole, width: CGFloat = .infinity, most: Int = 0) -> DrawnWords {
        let name = switch role.face { case .system(let weight): "system\(weight)"; case .bundled(let face): "\(face.family)\(face.weight)" }
        let face = FaceKey(name: name, size: role.size, tracking: role.tracking)
        let key = Key(text: role.uppercase ? text.uppercased() : text, face: face, width: width, most: most)
        if let known = made[key] { return known }
        if made.count > 1500 { made = [:] }
        let words = DrawnWords(key.text, role, face: Self.face(face, role), width: width, most: most)
        made[key] = words
        return words
    }
    static func forget() { made = [:] }

    private static func face(_ key: FaceKey, _ role: TypeRole) -> Face {
        if let known = faces[key] { return known }
        let font = StyleTokens.nsFont(role)
        // SwiftUI's line: the face's rise and fall, each to a whole pixel.
        let rise = (CTFontGetAscent(font) * 2).rounded(.up) / 2, fall = (CTFontGetDescent(font) * 2).rounded(.up) / 2
        let face = Face(font: font, rise: rise, step: rise + fall + CTFontGetLeading(font),
                        attributes: [.font: font, NSAttributedString.Key(kCTTrackingAttributeName as String): role.size * role.tracking,
                                     NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true])
        faces[key] = face
        return face
    }

    private init(_ text: String, _ role: TypeRole, face: Face, width: CGFloat, most: Int) {
        self.text = text
        self.role = role
        let string = NSAttributedString(string: text, attributes: face.attributes)
        var lines: [CTLine] = []
        let whole = CTLineCreateWithAttributedString(string)
        let long = CGFloat(CTLineGetTypographicBounds(whole, nil, nil, nil))
        var widest = long
        if long <= width + 0.01, !text.contains("\n") {
            lines = [whole]
        } else if most == 1 {
            let end = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: face.attributes))
            lines = [CTLineCreateTruncatedLine(whole, Double(width), .end, end) ?? whole]
            widest = CGFloat(CTLineGetTypographicBounds(lines[0], nil, nil, nil))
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
        size = CGSize(width: (widest * 2).rounded(.up) / 2, height: (face.step * CGFloat(lines.count) * 2).rounded(.up) / 2)
    }

    /// In a flipped view.
    func draw(_ context: CGContext, at origin: CGPoint) {
        for (i, line) in lines.enumerated() {
            context.textPosition = CGPoint(x: origin.x, y: ((origin.y + rise + CGFloat(i) * step) * 2).rounded() / 2)
            CTLineDraw(line, context)
        }
    }
}

/// SF Symbols in one colour, kept: a page shows the same few dozen.
@MainActor
enum DrawnSymbols {
    private struct Key: Hashable { let name: String, size: CGFloat, weight: CGFloat, rgb: UInt32, alpha: Double }
    private static var made: [Key: NSImage] = [:]

    static func image(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular, _ paint: Paint) -> NSImage? {
        let key = Key(name: name, size: size, weight: weight.rawValue, rgb: paint.rgb, alpha: paint.alpha)
        if let known = made[key] { return known }
        let shape = NSImage.SymbolConfiguration(pointSize: size, weight: weight).applying(.init(paletteColors: [paint.ns]))
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(shape)
        made[key] = image
        return image
    }
}

extension Paint {
    var cg: CGColor { CGColor(srgbRed: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255, alpha: alpha) }
    var ns: NSColor { NSColor(srgbRed: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255, alpha: alpha) }
}

/// One view that paints a sheet, and passes its presses, hovers, tips and VoiceOver on.
@MainActor
class DrawnPanel: NSView {
    var sheet: DrawnSheet { didSet { pointed = nil; held = nil; spoken = nil; needsDisplay = true } }
    private var held: Int?
    private var pointed: Int?
    private var area: NSTrackingArea?
    private var spoken: [NSAccessibilityElement]?
    /// What VoiceOver calls the panel.
    var name: String?
    /// Empty room moves the window, as a title bar's does.
    var movesWindow = false
    /// The spot full keyboard access is on.
    var ringed: Int? { didSet { if ringed != oldValue { needsDisplay = true } } }
    /// The system's own controls in the sheet, each made once the panel is in sight.
    private var fittings: [(rect: CGRect, make: () -> NSView)] = []

    func fit(_ rect: CGRect, _ make: @escaping () -> NSView) { fittings.append((rect, make)) }
    func furnish() {
        for fitting in fittings { let view = fitting.make(); view.frame = fitting.rect; addSubview(view) }
        fittings = []
    }
    func unfurnish() { fittings = []; subviews.forEach { $0.removeFromSuperview() } }

    init(_ sheet: DrawnSheet) {
        self.sheet = sheet
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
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
        context.setShouldSmoothFonts(false)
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
            case .image(let image, let rect, let opacity):
                context.interpolationQuality = .high
                image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: opacity, respectFlipped: true, hints: nil)
            case .clip(let rect): context.saveGState(); context.clip(to: rect)
            case .unclip: context.restoreGState()
            case .fade(let opacity):
                context.saveGState()
                context.setAlpha(opacity)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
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
            context.addPath(DrawnSheet.round(sheet.spots[ringed].rect.insetBy(dx: -1.5, dy: -1.5), sheet.style.radii.control + 1.5))
            context.strokePath()
        }
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        self.area = area
    }

    func spot(at point: CGPoint) -> Int? { sheet.spots.lastIndex { $0.enabled && $0.rect.contains(point) } }

    private func point(_ next: Int?) {
        guard next != pointed else { return }
        for i in [pointed, next].compactMap({ $0 }) where sheet.spots.indices.contains(i) {
            let ops = sheet.spots[i].ops
            if sheet.ops[ops].contains(where: { if case .hover = $0.op { true } else { false } }) { setNeedsDisplay(sheet.spots[i].rect) }
        }
        if let pointed, sheet.spots.indices.contains(pointed) { sheet.spots[pointed].pointed?(false) }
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
        guard let i = spot(at: convert(event.locationInWindow, from: nil)) else { return movesWindow ? window?.performDrag(with: event) ?? () : super.mouseDown(with: event) }
        held = i
        if sheet.spots[i].shrinks { setNeedsDisplay(sheet.spots[i].rect) }
        if event.clickCount == 2 { sheet.spots[i].twice?() }
    }
    override func mouseUp(with event: NSEvent) {
        guard let i = held, sheet.spots.indices.contains(i) else { return super.mouseUp(with: event) }
        held = nil
        let spot = sheet.spots[i]
        if spot.shrinks { setNeedsDisplay(spot.rect) }
        if spot.rect.contains(convert(event.locationInWindow, from: nil)) { spot.act() }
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
        all += sheet.spots.map { spot in
            let element = DrawnButtonElement()
            element.setAccessibilityRole(.button)
            element.setAccessibilityLabel(spot.label)
            element.setAccessibilityHelp(spot.tip)
            element.setAccessibilitySelected(spot.on)
            element.setAccessibilityEnabled(spot.enabled)
            element.act = spot.act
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

    func text(_ text: String, _ role: KeyPath<StyleTypography, TypeRole>, _ paint: Paint, width: CGFloat = .infinity, most: Int = 0, opacity: CGFloat = 1,
              heading: Bool = false, silent: Bool = false) -> Piece {
        let words = DrawnWords.of(text, type[keyPath: role], width: width, most: most)
        return Piece(size: words.size) { $0.words(words, $1, paint, opacity, heading: heading, silent: silent) }
    }

    func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular, _ paint: Paint, opacity: CGFloat = 1) -> Piece {
        guard let image = DrawnSymbols.image(name, size, weight, paint) else { return .space(0) }
        return Piece(size: image.size) { $0.image(image, CGRect(origin: $1, size: image.size), opacity) }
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
    func button(_ title: String, kind: InstrumentButtonStyle.Kind = .raised, symbol: String? = nil, sign: String? = nil, label: String? = nil, tip: String? = nil,
                tail: ((Paint) -> [Piece])? = nil, enabled: Bool = true, act: @escaping () -> Void) -> Piece {
        let ink = kind == .primary ? colors.onInverse : kind == .ghost ? colors.text2 : colors.text
        var parts: [Piece] = []
        if let symbol { parts.append(self.symbol(symbol, size: title.isEmpty ? type.icon.size : type.caption.size, weight: title.isEmpty ? .regular : .medium, dim(ink, enabled))) }
        if !title.isEmpty { parts.append(text(title, \.strong, dim(ink, enabled))) }
        if let sign { parts.append(key(sign)) }
        parts += tail?(ink) ?? []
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
        .pressed(DrawnSpot(label: label ?? title, tip: tip, enabled: enabled, shrinks: true, act: act))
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

    /// An ⓘ: its words in a popover (InfoMark).
    func info(_ text: String, show: @escaping (String, CGRect) -> Void) -> Piece {
        let glyph = symbol("info.circle", size: type.caption.size, colors.text3)
        return Piece(size: glyph.size) { sheet, at in
            let rect = CGRect(origin: at, size: glyph.size)
            glyph.pressed(DrawnSpot(label: text, act: { show(text, rect) })).put(sheet, at)
        }
    }

    /// A card's face and ring, its lit top over glass (styleSurface(\.card)).
    func card(_ sheet: DrawnSheet, _ box: CGRect, depth: StyleDepth, fill: Paint, radius: CGFloat) {
        for shadow in depth.shadows { sheet.fill(box.offsetBy(dx: 0, dy: shadow.y), radius, shadow.color) }
        sheet.fill(box, radius, fill)
        if let lit = depth.highlight {
            sheet.clipped(CGRect(x: box.minX, y: box.minY, width: box.width, height: 1.5)) { sheet.ring(box, radius, lit) }
        }
        if let ring = depth.ring { sheet.ring(box, radius, ring) }
    }
}

extension Piece {
    /// Exactly `height` tall, what is taller running over evenly, as a fixed frame does.
    func cut(to height: CGFloat) -> Piece {
        guard size.height != height else { return self }
        return Piece(size: CGSize(width: size.width, height: height)) { [self] sheet, at in put(sheet, CGPoint(x: at.x, y: at.y + (height - size.height) / 2)) }
    }
    func moved(_ x: CGFloat, _ y: CGFloat) -> Piece { Piece(size: size) { [self] in put($0, CGPoint(x: $1.x + x, y: $1.y + y)) } }
}
