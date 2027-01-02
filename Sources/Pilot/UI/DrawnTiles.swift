import AppKit
import PilotCore

// What the pages with pictures to pick share.

extension DrawnParts {
    /// One of a few to pick, its name under its picture. No `ground` leaves the picture open to what lies under the panel (DrawnDesk).
    func tile(_ name: String, _ on: Bool, _ size: CGSize, ground: Paint?, enabled: Bool = true, tip: String? = nil, label: String, picture: @escaping (DrawnSheet, CGRect) -> Void, act: @escaping () -> Void) -> Piece {
        let radius = style.radii.card, words = text(name, on ? \.strong : \.caption, on ? colors.text : colors.text2)
        return Piece(size: CGSize(width: size.width, height: size.height + 24)) { sheet, at in
            let box = CGRect(origin: at, size: size)
            sheet.clipped(box, radius) {
                if let ground { sheet.fill(box, 0, ground) }
                picture(sheet, box)
            }
            sheet.ring(box, radius, on ? colors.accent : colors.line2, on ? 2 : 1)
            words.put(sheet, CGPoint(x: box.midX - words.size.width / 2, y: box.maxY + 6))
        }
        .pressed(DrawnSpot(label: label, tip: tip, on: on, enabled: enabled, shrinks: true, act: act))
    }

    /// An action's key, or Set key, which opens Binds' editor on it (BindKey). `room` leaves out who holds its default key where there is none for it: it goes on the chip's tip.
    func keyEnd(_ action: String, _ engine: Engine, name: String? = nil, room: Bool = true) -> Piece {
        if let bound = engine.binds.store.trigger(for: action)?.label { return keys(bound) }
        let taken = engine.binds.store.refusal(for: action).map { BindKey.taken($0, engine: engine) }
        let set = small("Set key", symbol: "plus", tip: room ? "Pick a key for it" : taken ?? "Pick a key for it", label: name.map { "Set a key for \($0)" } ?? "Set a key",
                        act: { AppWindowController.shared.open(AppPlace(.binds), editBind: action) })
        return .row((room ? taken.map { [text($0, \.caption, colors.text3)] } ?? [] : []) + [set], gap: 8)
    }

    /// The setting a search result opened wears the accent.
    func landed(_ sheet: DrawnSheet, _ box: CGRect) {
        let box = box.insetBy(dx: -8, dy: -4)
        sheet.fill(box, style.radii.control + 2, colors.accentSoft)
        sheet.ring(box, style.radii.control + 2, colors.accent, 2)
    }
}

extension CGSize {
    /// This size grown or shrunk until it covers `box`, in its middle.
    func filling(_ box: CGRect) -> CGRect {
        let scale = max(box.width / width, box.height / height)
        return CGRect(x: box.midX - width * scale / 2, y: box.midY - height * scale / 2, width: width * scale, height: height * scale)
    }
}
