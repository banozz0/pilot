import AppKit
import PilotCore
import SwiftUI

/// Tools › Captures, drawn: pictures and recordings side by side or one over the other, and the last captures under them.
struct DrawnCapturesHost: NSViewRepresentable {
    @Environment(Engine.self) private var engine
    @Environment(AppWindowModel.self) private var model
    @Environment(\.style) private var style
    @Environment(\.pageShown) private var shown
    @Environment(\.lookPreviewStill) private var still
    @Environment(\.blockLanding) private var landing
    let store: CaptureSettingsStore, history: CaptureHistoryStore
    let state: CapturesPageState
    let ringed: String?

    func makeNSView(context: Context) -> DrawnCapturesView { DrawnCapturesView(engine: engine, model: model, store: store, history: history, state: state, style: style) }
    func updateNSView(_ view: DrawnCapturesView, context: Context) {
        (view.style, view.shown, view.landing, view.ringed) = (style, shown, landing, ringed)
        view.still(still)
    }
}

final class DrawnCapturesView: DrawnPageView {
    private let store: CaptureSettingsStore, history: CaptureHistoryStore, state: CapturesPageState
    private let picture = DrawnPanel("Picture"), recording = DrawnPanel("Recording"), last = DrawnPanel("Last captures")
    private let desks = Dictionary(uniqueKeysWithValues: CaptureScenes.Scene.allCases.map { ($0, DrawnDesk(radius: 0)) })
    /// Where each picture's wallpaper lies in its card.
    private var scenes: [CaptureScenes.Scene: CGRect] = [:]

    /// The setting a search result landed on: its card comes in sight, and its row wears the ring.
    var ringed: String? {
        didSet {
            guard ringed != oldValue else { return }
            redo(picture)
            redo(recording)
            landed = nil
            guard ringed != nil else { return }
            Task {
                layoutSubtreeIfNeeded()
                if let (card, row) = landed { card.scrollToVisible(row) }
            }
        }
    }
    /// The ringed row, and its card.
    private var landed: (card: DrawnPanel, row: CGRect)?

    private static let gap: CGFloat = 18, side = DrawnParts.side, scene: CGFloat = 148, answer: CGFloat = 124, shot: CGFloat = 112, between: CGFloat = 12, foot: CGFloat = 62

    init(engine: Engine, model: AppWindowModel, store: CaptureSettingsStore, history: CaptureHistoryStore, state: CapturesPageState, style: StyleTokens) {
        (self.store, self.history, self.state) = (store, history, state)
        listed = history.revision
        super.init(engine: engine, model: model, style: style)
        for desk in desks.values {
            desk.layer?.cornerRadius = style.radii.card
            page.addSubview(desk)
        }
        add(picture, recording, last, to: page)
    }

    /// The camera's picture as wide as its tile gets: one for every width of the window.
    private static let camera = CGSize(width: 426, height: scene)

    override var hasBar: Bool { false }
    override var part: String { "captures" }
    func still(_ image: NSImage?) {
        for desk in desks.values { desk.still = image }
        if let image { DockDesk.shared.still = image }
    }

    override func attend() {
        guard shown, window != nil else { return }
        AfterCommit.observe(repeats: false) { [weak self] in
            guard let self else { return }
            Task { await self.state.read(self.history) }
        }
    }

    // MARK: Where things stand

    private var across: Bool { middle.width >= 900 }
    private var half: CGFloat { across ? ((middle.width - Self.gap) / 2).rounded() : middle.width }

    override func writeParts() {
        write(picture) { pictureCard(half) }
        write(recording) { recordingCard(half) }
        write(last) { lastCard(middle.width) }
    }

    override func stand() -> CGFloat {
        let gap = Self.gap, x = middle.x
        func at(_ panel: DrawnPanel, _ x: CGFloat, _ y: CGFloat) -> CGFloat {
            put(panel, CGRect(origin: CGPoint(x: x, y: y), size: panel.sheet.size))
            return panel.frame.maxY + gap
        }
        let left = at(picture, x, gap), right = across ? at(recording, x + half + gap, gap) : at(recording, x, left)
        for (scene, desk) in desks {
            guard let rect = scenes[scene] else { continue }
            let card = [.record, .pause, .talk].contains(scene) ? recording : picture
            put(desk, rect.offsetBy(dx: card.frame.minX, dy: card.frame.minY))
            desk.ground = style.colors.well
        }
        return at(last, x, max(left, right))
    }

    override func frame(of place: AppSection) -> CGRect? { place == .recording ? recording.frame.insetBy(dx: 0, dy: -Self.gap) : nil }

    // MARK: The halves

    private struct Way { let name: String, info: String, scene: CaptureScenes.Scene?, foot: Piece }
    private func way(_ key: (id: String, title: String), _ scene: CaptureScenes.Scene, _ tail: [Piece] = []) -> Way {
        Way(name: key.title, info: Abilities.what(key.id, label: key.title), scene: scene, foot: .row([kit.keyEnd(key.id, engine, name: key.title, room: false)] + tail, gap: 10))
    }

    /// Four pictures of what its keys do, a question answered by pictures, and where its files go.
    private func card(_ width: CGFloat, _ symbol: String, _ title: String, _ tail: [Piece], ways: [Way], camera: NSImage? = nil,
                      question: (title: String, info: String, rings: Set<String>), answers: [(CGSize) -> Piece], open: [CaptureScenes.Scene], folder: (CaptureKind, String)) -> Piece {
        let style = style, kit = kit, colors = style.colors, side = Self.side, room = width - side * 2, painter = CaptureScenes(kit: kit), ringed = ringed
        let wide = ((room - Self.between) / 2).rounded(.down), step = Self.scene + 58 + 18, top = kit.head + 1 + side
        let spots = ways.indices.map { CGRect(x: side + (wide + Self.between) * CGFloat($0 % 2), y: top + step * CGFloat($0 / 2), width: wide, height: Self.scene) }
        let asked = top + step * 2 + 4, name = Piece.row([kit.text(question.title, \.strong, colors.text, heading: true), kit.info(question.info)], gap: 8)
        let each = CGSize(width: ((room - Self.between * CGFloat(answers.count - 1)) / CGFloat(answers.count)).rounded(.down), height: Self.answer)
        let answers = answers.map { $0(each) }, answered = asked + name.size.height + 12, foot = answered + Self.answer + 24 + 14
        for (i, way) in ways.enumerated() { if let scene = way.scene { scenes[scene] = spots[i] } }
        for (i, scene) in open.enumerated() { scenes[scene] = CGRect(x: side + (each.width + Self.between) * CGFloat(i), y: answered, width: each.width, height: each.height) }
        let holes = (ways.compactMap(\.scene) + open).compactMap { scenes[$0] }.map { DrawnSheet.round($0, style.radii.card) }
        let files = folderRow(folder.0, width: room)
        let row: CGRect? = ringed.flatMap { key in
            if question.rings.contains(key) { return CGRect(x: side, y: asked, width: room, height: foot - 8 - asked) }
            return key == folder.1 ? CGRect(x: side, y: foot + 8, width: room, height: Self.foot - 16) : nil
        }
        if let row { landed = (folder.0 == .capture ? picture : recording, row) }
        return kit.headed(CGSize(width: width, height: foot + Self.foot), symbol, title, tail, holes: holes) { sheet in
            for (way, box) in zip(ways, spots) {
                sheet.clipped(box, style.radii.card) {
                    if let scene = way.scene { painter.draw(scene, sheet, box) } else {
                        sheet.fill(box, 0, colors.sunken)
                        if let camera { sheet.image(camera, MarkupRenderer.cover(camera.size, box)) }
                    }
                }
                sheet.ring(box, style.radii.card, colors.line2)
                let name = Piece.row([kit.text(way.name, \.strong, colors.text), kit.info(way.info)], gap: 6)
                name.put(sheet, CGPoint(x: box.midX - name.size.width / 2, y: box.maxY + 10 + (18 - name.size.height) / 2))
                way.foot.put(sheet, CGPoint(x: box.midX - way.foot.size.width / 2, y: box.maxY + 36 + (22 - way.foot.size.height) / 2))
            }
            if let row { kit.landed(sheet, row) }
            name.put(sheet, CGPoint(x: side, y: asked))
            for (i, answer) in answers.enumerated() { answer.put(sheet, CGPoint(x: side + (each.width + Self.between) * CGFloat(i), y: answered)) }
            files.put(sheet, CGPoint(x: side, y: foot))
        }
    }

    private func pictureCard(_ width: CGFloat) -> Piece {
        let kit = kit, state = state, store = store, after = store.settings.afterCapture, place = store.settings.thumbnailPlace, painter = CaptureScenes(kit: kit), keys = CapturesPage.keys
        func answer(_ name: String, _ value: CaptureSettings.AfterCapture, _ scene: CaptureScenes.Scene) -> (CGSize) -> Piece {
            { kit.tile(name, after == value, $0, ground: nil, label: name, picture: { painter.draw(scene, $0, $1) }) { store.settings.afterCapture = value } }
        }
        let thumbnail = answer("Thumbnail, \(place.title.lowercased())", .thumbnail, .thumbnail)
        // A place in the picture is pressed by itself.
        let placed: (CGSize) -> Piece = { size in
            let tile = thumbnail(size)
            return Piece(size: tile.size) { sheet, at in
                tile.put(sheet, at)
                for spot in CaptureSettings.ThumbnailPlace.allCases {
                    let rect = CaptureScenes.spot(spot, picked: spot == place, in: CGRect(origin: at, size: size))
                    Piece(size: rect.size) { painter.thumbnail($0, CGRect(origin: $1, size: rect.size), picked: spot == place, on: after == .thumbnail) }
                        .pressed(DrawnSpot(label: "Thumbnail at the \(spot.title.lowercased())", tip: spot.title, on: after == .thumbnail && spot == place, act: {
                            var settings = store.settings
                            (settings.afterCapture, settings.thumbnailPlace) = (.thumbnail, spot)
                            store.settings = settings
                        }))
                        .put(sheet, rect.origin)
                }
            }
        }
        return card(width, "camera.viewfinder", "Picture", [
            kit.button("More keys…", kind: .raised) { state.popup = .keys }, .space(6), kit.button("Options…", label: "Capture options") { state.popup = .options },
        ], ways: [way(keys[1], .area), way(keys[2], .window), way(keys[3], .full), way(keys[0], .tool)],
            question: ("After capture", CapturesPage.Info.afterCapture, ["capture.afterCapture", "capture.thumbnailPlace"]),
            answers: [placed, answer("Open editor", .editor, .editor), answer("Copy only", .copy, .copied)],
            open: [.thumbnail, .editor, .copied], folder: (.capture, "capture.folder"))
    }

    private func recordingCard(_ width: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, state = state, store = store, heard = store.settings.audio, keys = CapturesPage.recordKeys
        func change(_ popup: CapturesPageState.Popup, _ label: String) -> Piece { kit.small("Change…", label: label) { state.popup = popup } }
        let sounds: [(CaptureSettings.Audio, String, [String])] = [(.none, "None", ["speaker.slash"]), (.system, "Mac", ["speaker.wave.2"]), (.mic, "Microphone", ["mic"]), (.both, "Both", ["speaker.wave.2", "mic"])]
        let answers: [(CGSize) -> Piece] = sounds.map { value, name, symbols in
            let on = heard == value
            return { kit.tile(name, on, $0, ground: colors.sunken, label: "\(name) sound", picture: { sheet, box in
                let row = Piece.row(symbols.map { kit.symbol($0, size: 24, on ? colors.text : colors.text2) }, gap: 10)
                row.boxed(width: box.width, height: box.height).put(sheet, box.origin)
            }) { store.settings.audio = value } }
        }
        return card(width, "record.circle", "Recording", [kit.button("Change…", label: "Change how a recording is made") { state.popup = .recording }],
                    ways: [way(keys[0], .record), way(keys[1], .pause), way(CapturesPage.talkKey, .talk, [change(.talk, "Change Talk and mark up")]),
                           Way(name: "Camera", info: CapturesPage.cameraNote, scene: nil, foot: change(.camera, "Change the camera"))],
                    camera: state.camera.image(CameraLook(store.settings), Self.camera),
                    question: ("Sound", CapturesPage.Info.sound, ["capture.audio"]), answers: answers, open: [], folder: (.recording, "capture.recordingsFolder"))
    }

    private func folderRow(_ kind: CaptureKind, width: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, store = store, folder = store.folder(kind), capture = kind == .capture, name = capture ? "Captures" : "Recordings"
        let own = (capture ? store.settings.capturesFolder : store.settings.recordingsFolder) != nil
        let buttons = Piece.row([
            kit.button("Show", label: "Show the \(name) folder") {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                NSWorkspace.shared.open(folder)
            },
            kit.button("Change…", label: "Change the \(name) folder") { [weak self] in self?.choose(kind) },
        ] + (own ? [kit.button("Default", label: "Use the default \(name) folder") { [weak self] in if let self { Self.set(kind, nil, in: self.store) } }] : []), gap: 8)
        let words = kit.titled(name, PilotCapture.shortPath(folder), width: width - buttons.size.width - 70)
        return .ends(.row([kit.icon(capture ? "folder" : "film", colors.text3).boxed(width: 20), words, kit.info(capture ? CapturesPage.Info.capturesFolder : CapturesPage.Info.recordingsFolder)], gap: 10),
                     buttons, width: width, height: Self.foot)
    }

    private static func set(_ kind: CaptureKind, _ path: String?, in store: CaptureSettingsStore) {
        if kind == .capture { store.settings.capturesFolder = path } else { store.settings.recordingsFolder = path }
    }

    /// Panels begin rather than run modal, so the main run loop and the tap keep going while one is open. The pick counts
    /// when the page has gone meanwhile too.
    private func choose(_ kind: CaptureKind) {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories) = (true, false, true)
        panel.directoryURL = store.folder(kind)
        panel.begin { [store] response in
            guard response == .OK, let url = panel.url else { return }
            Self.set(kind, url.path(percentEncoded: false), in: store)
        }
    }

    // MARK: The last captures

    /// As tall while they are read, and with none.
    private func lastCard(_ width: CGFloat) -> Piece {
        let style = style, kit = kit, colors = style.colors, model = model, newest = state.newest, thumbnails = state.thumbnails, side = Self.side
        // A file saved or binned while the page shows.
        if history.revision != listed { listed = history.revision; attend() }
        let columns = across ? CapturesPageState.most : 3, room = width - side * 2, wide = ((room - Self.between * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
        let step = Self.shot + 24 + 14, size = CGSize(width: width, height: kit.head + 1 + side * 2 + step * CGFloat(CapturesPageState.most / columns) - 14)
        let all = kit.button("Show all", label: "Show all captures") { model.pick(.captureHistory, of: .captures) }
        return kit.headed(size, "clock.arrow.circlepath", "Last captures", [all]) { sheet in
            if let newest, newest.isEmpty {
                let none = kit.text("Nothing captured yet.", \.body, colors.text3)
                return none.put(sheet, CGPoint(x: (width - none.size.width) / 2, y: (size.height + kit.head - none.size.height) / 2))
            }
            for i in 0..<CapturesPageState.most {
                let box = CGRect(x: side + (wide + Self.between) * CGFloat(i % columns), y: kit.head + 1 + side + step * CGFloat(i / columns), width: wide, height: Self.shot)
                guard let newest else { sheet.fill(box, style.radii.card, colors.sunken); continue }
                guard newest.indices.contains(i) else { continue }
                let entry = newest[i], date = entry.date.formatted(.dateTime.day().month(.abbreviated).hour().minute()), movie = entry.kind == .recording
                Piece(size: CGSize(width: wide, height: Self.shot + 24)) { sheet, at in
                    sheet.clipped(box, style.radii.card) {
                        sheet.fill(box, 0, colors.sunken)
                        if let image = thumbnails.image(entry.url) { sheet.image(image, MarkupRenderer.cover(image.size, box)) } else {
                            let sign = kit.symbol(movie ? "film" : "photo", size: 20, colors.text3)
                            sign.boxed(width: box.width, height: box.height).put(sheet, box.origin)
                        }
                    }
                    if movie {
                        let sign = kit.symbol("film", size: 10, weight: .semibold, Paint(0xFFFFFF)).boxed(side: 6, rise: 3) { $0.fill($1, $1.height / 2, Paint(0x000000, 0.55)) }
                        sign.put(sheet, CGPoint(x: box.minX + 6, y: box.maxY - 6 - sign.size.height))
                    }
                    sheet.hover(DrawnSheet.round(box, style.radii.card), Paint(0xFFFFFF, 0.08))
                    sheet.ring(box, style.radii.card, colors.line2)
                    let words = kit.text(date, \.caption, colors.text3, width: wide)
                    words.put(sheet, CGPoint(x: box.midX - words.size.width / 2, y: box.maxY + 7))
                }
                .pressed(DrawnSpot(id: entry.id, label: "\(entry.kind.word) from \(entry.app ?? "an unknown app"), \(date)", tip: entry.url.lastPathComponent, shrinks: true, act: { CaptureHistoryPage.open(entry) }))
                .put(sheet, box.origin)
            }
        }
    }
    private var listed: Int
}
