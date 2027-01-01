import AppKit
import PilotCore
import SwiftUI

/// The Pilot page's two halves, its permissions under them.
struct DrawnPilotHost: NSViewRepresentable {
    @Environment(Engine.self) private var engine
    @Environment(AppWindowModel.self) private var model
    @Environment(\.style) private var style
    @Environment(\.pageShown) private var shown
    @Environment(\.blockLanding) private var landing
    @Environment(\.lookPreviewStill) private var still
    let state: PilotPageState

    func makeNSView(context: Context) -> DrawnPilotView { DrawnPilotView(engine: engine, model: model, state: state, style: style) }
    func updateNSView(_ view: DrawnPilotView, context: Context) {
        (view.style, view.shown, view.landing) = (style, shown, landing)
        view.still(still)
    }
}

final class DrawnPilotView: DrawnPageView {
    private let state: PilotPageState
    private let needs = DrawnPanel("Needs you"), head = DrawnPanel("Pilot"), status = DrawnPanel("Status"), setup = DrawnPanel("Your setup"), mac = DrawnPanel("On this Mac")
    private let help = DrawnPanel("Help"), grants = DrawnPanel("Permissions"), foot = DrawnPanel("Uninstall")
    private let desk = DrawnDesk(radius: 4)

    /// This Mac's screen in the setup's picture.
    private var screen = CGRect.zero

    private static let gap: CGFloat = 18, side = DrawnParts.side, row: CGFloat = 82, line: CGFloat = 58, scene: CGFloat = 172, macSize = CGSize(width: 211, height: 132)

    init(engine: Engine, model: AppWindowModel, state: PilotPageState, style: StyleTokens) {
        self.state = state
        super.init(engine: engine, model: model, style: style)
        page.addSubview(desk)
        add(needs, head, status, setup, mac, help, grants, foot, to: page)
        watch(.default, NSApplication.didBecomeActiveNotification) { [weak self] in self?.attend() }
    }

    override var hasBar: Bool { false }
    override var part: String { "general" }
    func still(_ image: NSImage?) { desk.still = image }

    /// What the page reads from elsewhere, once it is on the screen; a page and its app that come up together ask once.
    override func attend() {
        guard shown, window != nil, !reading else { return }
        reading = true
        AfterCommit.observe(repeats: false) { [weak self] in
            guard let self else { return }
            reading = false
            if shown, window != nil { state.read(engine) }
        }
    }
    private var reading = false

    // MARK: Where things stand

    private var across: Bool { middle.width >= 900 }
    /// A column of the two, or the one.
    private var half: CGFloat { across ? ((middle.width - Self.gap) / 2).rounded() : middle.width }

    override func writeParts() {
        let gap = Self.gap, column = middle.width, half = half
        needs.isHidden = engine.gate.isTrusted
        if !needs.isHidden { write(needs) { needsCard(column) } }
        write(head) { headCard(half) }
        write(status) { statusLine(half) }
        write(help) { helpCard(half) }
        write(grants) { grantsCard(column) }
        write(foot) { footLine(column) }

        // The halves end together, and take some of the height the window has over.
        let top = head.sheet.size.height + gap, bottom = help.sheet.size.height + gap, title = kit.head + 1
        var tall = (setup: title + Self.scene + Self.row * 2, mac: title + Self.row * 4)
        if across {
            let least = max(top + tall.setup, tall.mac + bottom)
            let around = (needs.isHidden ? 0 : needs.sheet.size.height + gap) + grants.sheet.size.height + foot.sheet.size.height + gap * 3
            let both = max(least, min(least + 110, bounds.height - around))
            tall = (both - top, both - bottom)
        }
        for (panel, height) in [(setup, tall.setup), (mac, tall.mac)] where panel.sheet.size.height != height { panel.stale = true }
        write(setup) { setupCard(CGSize(width: half, height: tall.setup)) }
        write(mac) { macCard(CGSize(width: half, height: tall.mac)) }
    }

    override func stand() -> CGFloat {
        let gap = Self.gap, x = middle.x, second = across ? x + half + gap : x
        func at(_ panel: DrawnPanel, _ x: CGFloat, _ y: CGFloat) -> CGFloat {
            put(panel, CGRect(origin: CGPoint(x: x, y: y), size: panel.sheet.size))
            return panel.frame.maxY + gap
        }
        let top = needs.isHidden ? gap : at(needs, x, gap)
        let left = at(setup, x, at(head, x, top))
        put(status, CGRect(x: x, y: head.frame.maxY - Self.line, width: half, height: Self.line))
        let right = at(help, second, at(mac, second, across ? top : left))
        put(desk, screen.offsetBy(dx: setup.frame.minX, dy: setup.frame.minY))
        desk.ground = style.colors.well
        return at(foot, x, at(grants, x, right) - gap)
    }

    override func frame(of place: AppSection) -> CGRect? {
        switch place {
        case .yourSetup: setup.frame.insetBy(dx: 0, dy: -Self.gap)
        case .permissions: grants.frame.insetBy(dx: 0, dy: -Self.gap)
        case .about: help.frame.insetBy(dx: 0, dy: -Self.gap)
        default: nil
        }
    }

    // MARK: Cards

    private func needsCard(_ width: CGFloat) -> Piece {
        let grant = PilotGrants.access(engine)
        return kit.headed(CGSize(width: width, height: kit.head + 1 + 64), "exclamationmark.triangle", "Needs you") { [style, kit, engine] sheet in
            let words = kit.titled(grant.name, "Your keys and windows don't work without it", width: width - 220)
            let left = Piece.row([kit.icon("xmark.circle", style.colors.problem), words, kit.info(grant.info)], gap: 10)
            Piece.ends(left, kit.button("Grant", kind: .primary) { engine.gate.request() }, width: width - Self.side * 2, height: 64).put(sheet, CGPoint(x: Self.side, y: kit.head + 1))
        }
    }

    /// Who Pilot is, and whether all of it runs.
    private func headCard(_ width: CGFloat) -> Piece {
        let style = style, kit = kit, colors = style.colors, updates = PilotUpdates.shared, room = width - Self.side * 2
        let version = state.copied ? "Copied" : [GeneralPage.version, updates.shortCommit].compactMap(\.self).joined(separator: " · ")
        let mark = kit.mark(34, colors.text2, colors.accent).boxed(width: 60, height: 60) { sheet, box in
            kit.card(sheet, box, depth: style.depth.control, fill: Paint(colors.raised.rgb, colors.raised.alpha * 0.5), radius: style.radii.card)
            sheet.ring(box, style.radii.card, colors.line)
        }
        let buttons = Piece.row((updates.counts ? [kit.pill(updates.label, tip: "New commits on main in \(updates.source ?? "the checkout") since this build. git-sync keeps main up to date")] : []) + [
            kit.button("Check for updates", tip: updates.checkHelp, enabled: updates.canCheck && updates.state != .checking) { updates.check() },
            kit.button("Support", symbol: "heart", tip: "Support Pilot on GitHub Sponsors") { NSWorkspace.shared.open(GeneralPage.supportURL) },
        ], gap: 10)
        let name = kit.text("Pilot", \.pageTitle, colors.text, heading: true), beside = room - 76 - 14 - buttons.size.width
        let full = kit.text(version, \.caption, colors.text2), fits = max(name.size.width, full.size.width) <= beside
        let said = (fits ? full : kit.text(version, \.caption, colors.text2, width: room - 76))
            .pressed(DrawnSpot(id: "version", label: "Version \(version)", tip: "Copy the version", act: { [state] in state.copy(version) }))
        let words = Piece.column(fits ? [name, said] : [name, said, .space(0, 2), buttons], gap: 4)
        let top = Piece.ends(.row([mark, words], gap: 16), fits ? buttons : .space(0), width: room, height: max(60, words.size.height))

        return kit.surface(kit.ruled([top.inset(Self.side, top: Self.side, bottom: Self.side, width: width), .space(width, Self.line)], width: width),
                           depth: style.depth.card, fill: colors.panel, radius: style.radii.card)
    }

    /// The Pilot card's last line, a panel of its own: what Pilot uses changes every few seconds.
    private func statusLine(_ width: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, missing = state.grants.missing(engine)
        var own = [kit.text(engine.bindsArmed ? "Running" : "Not running", \.strong, colors.text)]
        if let use = state.use { own.append(kit.text([use.pilot.memory, use.pilot.cpu.map(Activity.cpuText)].compactMap(\.self).joined(separator: " · "), \.caption, colors.text2)) }
        let ask = missing == 0 ? [] : [kit.text("\(ExtensionsPageView.plural(missing, "permission")) to allow", \.caption, colors.text)]
        let details = kit.button("Details…", label: "Status details", tip: "How much Pilot uses, and if all its parts are running") { [state] in state.popup = .status }
        return Piece.ends(.row(own, gap: 10), .row(ask + [details], gap: 14), width: width - Self.side * 2, height: Self.line).inset(Self.side, width: width)
    }

    /// A row of the two halves' cards: its picture, its words and what it does.
    private struct Row { let symbol: String, title: String; var detail: String?, info: String?, warns = false; let right: [Piece] }

    private func rows(_ rows: [Row], _ sheet: DrawnSheet, in box: CGRect) {
        let colors = style.colors, each = box.height / CGFloat(rows.count), room = box.width - Self.side * 2
        for (i, row) in rows.enumerated() {
            let y = (box.minY + each * CGFloat(i)).rounded()
            if i > 0 { sheet.rule(box.minX, y, box.width) }
            let tile = kit.symbol(row.symbol, size: 17, colors.text).boxed(width: 44, height: 44) { [kit, style] in
                kit.raised($0, $1, Paint(colors.raised.rgb, colors.raised.alpha * 0.5), style.radii.card)
            }
            let right = Piece.row(row.right, gap: 14), words = room - 44 - 18 - right.size.width - 14
            let title = Piece.row([kit.text(row.title, \.strong, colors.text, width: words)] + (row.info.map { [kit.info($0)] } ?? []), gap: 8)
            let detail = row.detail.map { [kit.text($0, \.caption, row.warns ? colors.problem : colors.text2, width: words)] } ?? []
            Piece.ends(.row([tile, .column([title] + detail, gap: 3)], gap: 18), right, width: room, height: each).put(sheet, CGPoint(x: box.minX + Self.side, y: y))
        }
    }

    private var setupRows: [Row] {
        let engine = engine, state = state
        return [
            Row(symbol: "square.and.arrow.down", title: "Save to a file", detail: "Everything you set up, in one file",
                right: [kit.button("Save…", label: "Save your setup to a file") { state.popup = .save }]),
            Row(symbol: "folder", title: "Open a setup", detail: "From another Mac, or from before a change",
                right: [kit.button("Open…", label: "Open a setup") { state.popup = .open }]),
            // Q847: onboarding again from its first screen; nothing set up is undone, a run in progress resumes.
            Row(symbol: "arrow.clockwise", title: "Run setup again", detail: "Keeps everything you already set up",
                info: "Opens Welcome from the start. You go through the Hyper key and \(AccessPage.current.name), and then set up what isn't on this Mac yet. If a setup is still running, it goes on where it is.",
                right: [kit.button("Run setup again") { OnboardingWindow.again(engine: engine) }]),
        ]
    }

    /// This Mac into a file, and the file onto the next.
    private func setupCard(_ size: CGSize) -> Piece {
        let style = style, kit = kit, colors = style.colors, state = state, list = setupRows, top = kit.head + 1
        let over = size.height - top - Self.scene - Self.row * CGFloat(list.count), scene = CGRect(x: 0, y: top, width: size.width, height: Self.scene + (over * 0.35).rounded())
        // Two Macs, a file and two arrows: closer together where the half is narrow, then smaller (`k`).
        let room = size.width - Self.side * 2, k = min(1, room / (Self.macSize.width * 2 + 70 + 38 * 2 + 6 * 4))
        let mac = CGSize(width: Self.macSize.width * k, height: Self.macSize.height * k), file = CGSize(width: 70 * k, height: 86 * k), arrow = 38 * k
        let gap = min(20, max(6 * k, (room - mac.width * 2 - file.width - arrow * 2) / 4))
        var x = ((size.width - mac.width * 2 - file.width - arrow * 2 - gap * 4) / 2).rounded()
        let first = CGRect(x: x, y: (scene.midY - mac.height / 2).rounded(), width: mac.width, height: mac.height)
        x = first.maxX + gap
        let arrows = [x, x + arrow + gap * 2 + file.width], paper = CGRect(x: x + arrow + gap, y: (scene.midY - file.height / 2).rounded(), width: file.width, height: file.height)
        let second = first.offsetBy(dx: arrows[1] + arrow + gap - first.minX, dy: 0)
        let screen = first.insetBy(dx: 5, dy: 5)
        self.screen = screen
        let hole = DrawnSheet.round(screen, 4)
        let dock = state.dock
        return kit.headed(size, "laptopcomputer", "Your setup", holes: [hole]) { [weak self] sheet in
            for (i, frame) in [first, second].enumerated() {
                let edge = DrawnSheet.round(frame, 9)
                sheet.fill(i == 0 ? edge.subtracting(hole) : edge, colors.sunken)
                sheet.ring(frame, 9, colors.line3, 1.5)
            }
            let icons = dock, each = 15 * k, step = each + 3.5 * k
            var left = screen.midX - (CGFloat(icons.count) * step - 3.5 * k) / 2
            for icon in icons {
                sheet.image(icon, CGRect(x: left, y: screen.maxY - 6 * k - each, width: each, height: each))
                left += step
            }
            sheet.ring(second.insetBy(dx: 5, dy: 5), 4, colors.line)
            kit.mark(30 * k, colors.line3, colors.line3).put(sheet, CGPoint(x: second.midX - 15 * k, y: second.midY - 15 * k))
            for x in arrows {
                let line = CGMutablePath()
                line.addLines(between: [CGPoint(x: x + 1, y: scene.midY), CGPoint(x: x + arrow - 1, y: scene.midY)])
                line.addLines(between: [CGPoint(x: x + arrow - 8, y: scene.midY - 6), CGPoint(x: x + arrow - 1, y: scene.midY), CGPoint(x: x + arrow - 8, y: scene.midY + 6)])
                sheet.line(line, colors.text2, 1.3)
            }
            let fold = 22 * k, flap = CGMutablePath()
            flap.addLines(between: [CGPoint(x: paper.maxX - fold, y: paper.minY - 1), CGPoint(x: paper.maxX + 1, y: paper.minY - 1), CGPoint(x: paper.maxX + 1, y: paper.minY + fold)])
            flap.closeSubpath()
            sheet.fill(DrawnSheet.round(paper, 5).subtracting(flap), colors.inverse)
            let turned = CGMutablePath()
            turned.addLines(between: [CGPoint(x: paper.maxX - fold, y: paper.minY), CGPoint(x: paper.maxX - fold, y: paper.minY + fold), CGPoint(x: paper.maxX, y: paper.minY + fold)])
            turned.closeSubpath()
            sheet.fill(turned, Paint(colors.onInverse.rgb, colors.onInverse.alpha * 0.25))
            kit.mark(25 * k, colors.onInverse, colors.accentLine).put(sheet, CGPoint(x: paper.midX - 12.5 * k, y: paper.minY + 38 * k))
            sheet.rule(0, scene.maxY, size.width)
            self?.rows(list, sheet, in: CGRect(x: 0, y: scene.maxY + 1, width: size.width, height: size.height - scene.maxY - 1))
        }
    }

    private func macCard(_ size: CGSize) -> Piece {
        let settings = engine.settings, state = state, hidden = state.hiddenApps.bundles.count, top = kit.head + 1
        let line = state.loginLine, few = state.few.prefix(size.width < 560 ? 3 : 5).map { icon in Piece(size: CGSize(width: 18, height: 18)) { $0.image(icon, CGRect(origin: $1, size: CGSize(width: 18, height: 18))) } }
        let list = [
            Row(symbol: "power", title: "Launch at login", detail: line?.text, info: "Opens Pilot when you log in, so Hyper and your binds work right away.", warns: line?.problem == true,
                right: [kit.toggle("Launch at login", on: settings.launchAtLogin) { settings.launchAtLogin.toggle(); state.readLogin() }]),
            Row(symbol: "eye.slash", title: "Hidden apps", detail: hidden == 0 ? "Hide one from Pilot's lists" : "\(hidden) hidden from search and lists",
                right: (few.isEmpty ? [] : [Piece.row(few, gap: 9)]) + [kit.button(hidden == 0 ? "Hide an app…" : "Show all…", id: "hidden apps", label: "Show the hidden apps") { state.popup = .hidden }]),
            Row(symbol: "shippingbox", title: "Command-line tools", detail: HelpersList.count(state.tools) ?? "…", right: [kit.button("Show all…", label: "Show the command-line tools") { state.popup = .tools }]),
            Row(symbol: "folder", title: "Pilot's folder", detail: "Binds, settings and history", right: [kit.button("Show…", label: "Show Pilot's folder and command") { state.popup = .folder }]),
        ]
        return kit.headed(size, "slider.horizontal.3", "On this Mac") { [weak self] sheet in
            self?.rows(list, sheet, in: CGRect(x: 0, y: top, width: size.width, height: size.height - top))
        }
    }

    private func helpCard(_ width: CGFloat) -> Piece {
        let kit = kit, style = style, colors = style.colors, state = state, keys = engine.settings.layerKeys, room = width - Self.side * 2, gap: CGFloat = 12, tall: CGFloat = 36
        func wide(_ title: String, _ symbol: String?, tip: String, _ act: @escaping () -> Void) -> (CGFloat) -> Piece {
            { width in
                let face = Piece.row((symbol.map { [kit.icon($0, colors.text)] } ?? []) + [kit.text(title, \.strong, colors.text, width: width - 24)], gap: 8)
                return face.boxed(width: width, height: tall) { kit.raised($0, $1, colors.raised, style.radii.control) }.pressed(DrawnSpot(label: title, tip: tip, act: act))
            }
        }
        // A new GitHub issue in the browser; nothing is sent until he submits it.
        var faces = Feedback.Kind.allCases.map { kind in
            wide(kind.label, kind == .bug ? "ladybug" : "lightbulb", tip: "Opens a new GitHub issue in your browser, with the details of this Mac filled in. Nothing is sent until you submit it.") { SendFeedback.open(kind, layerKeys: keys) }
        }
        // SH12 (Sven Q315): the report stays on this Mac; Finder shows it for the person to attach.
        if let crash = state.crash {
            faces.append(wide("Reveal crash reports", nil, tip: "\(crash.process) left a crash report on \(crash.date.formatted(date: .abbreviated, time: .shortened)). You can attach \(crash.name) to a bug report if you want. It can contain names of folders on this Mac.") {
                NSWorkspace.shared.activateFileViewerSelecting([crash.url])
            })
        }
        faces.append(wide("Acknowledgements…", nil, tip: "The software Pilot includes or downloads, each with its own licence") { state.popup = .credits })
        let half = ((room - gap) / 2).rounded(.down)
        let lines = stride(from: 0, to: faces.count, by: 2).map { i in
            i + 1 < faces.count ? Piece.row([faces[i](half), faces[i + 1](room - gap - half)], gap: gap) : faces[i](room)
        }
        let body = Piece.column(lines, gap: gap), top = kit.head + 1 + Self.side
        return kit.headed(CGSize(width: width, height: top + body.size.height + Self.side), "info.circle", "Help") { body.put($0, CGPoint(x: Self.side, y: top)) }
    }

    /// Every permission Pilot asks for, as macOS's Privacy & Security lists them.
    private func grantsCard(_ width: CGFloat) -> Piece {
        let style = style, kit = kit, colors = style.colors, list = state.grants.rows(engine), columns = across ? 2 : 1
        let each = width / CGFloat(columns), tall: CGFloat = 54, top = kit.head + 1, lines = (list.count + columns - 1) / columns
        return kit.headed(CGSize(width: width, height: top + tall * CGFloat(lines)), "lock.shield", "Permissions") { sheet in
            for (i, row) in list.enumerated() {
                let x = each * CGFloat(i % columns), y = top + tall * CGFloat(i / columns)
                let end = switch row.grant {
                case .granted?: kit.pill("granted")
                case .notChecked?: kit.pill("not checked")
                case nil: kit.pill("…")
                case .ask?: kit.button("Allow", label: "Allow \(row.name)", act: row.ask)
                case .openSettings?: kit.button("Open Settings", label: "Open Settings for \(row.name)", act: row.ask)
                }
                let name = kit.text(row.name, \.strong, colors.text, width: each - Self.side * 2 - end.size.width - 70)
                let left = Piece.row([kit.icon(row.symbol, colors.text).boxed(width: 20), name, kit.info(row.info)], gap: 10)
                Piece.ends(left, end, width: each - Self.side * 2, height: tall).put(sheet, CGPoint(x: x + Self.side, y: y))
                if i >= columns { sheet.rule(x, y, each) }
            }
            if columns == 2 { sheet.fill(CGRect(x: each.rounded(), y: top, width: 1, height: tall * CGFloat(lines)), 0, colors.line) }
        }
    }

    private func footLine(_ width: CGFloat) -> Piece {
        .ends(kit.text("MIT, free and open source", \.caption, style.colors.text2),
              kit.button("Uninstall…", kind: .ghost, symbol: "trash", tip: "Moves speech models, caches, your data or Pilot itself to the Trash. You can put them back from there") { [state] in state.popup = .uninstall },
              width: width, height: 54)
    }
}
