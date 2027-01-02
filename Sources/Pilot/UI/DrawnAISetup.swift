import AppKit
import PilotCore
import SwiftUI

/// AI › Setup, drawn: the account that answers and the others, selected text, and the chat.
struct DrawnAISetupHost: NSViewRepresentable {
    @Environment(Engine.self) private var engine
    @Environment(AppWindowModel.self) private var model
    @Environment(\.style) private var style
    @Environment(\.pageShown) private var shown
    @Environment(\.blockLanding) private var landing
    let settings: AISettings, book: AICommandBook, state: AISetupState

    func makeNSView(context: Context) -> DrawnAISetupView { DrawnAISetupView(engine: engine, model: model, settings: settings, book: book, state: state, style: style) }
    func updateNSView(_ view: DrawnAISetupView, context: Context) { (view.style, view.shown, view.landing) = (style, shown, landing) }
}

final class DrawnAISetupView: DrawnPageView {
    private let settings: AISettings, book: AICommandBook, state: AISetupState
    private let accounts = DrawnPanel("Accounts"), selected = DrawnPanel("Selected text"), chat = DrawnPanel("Chat")
    /// The apps without the pill, as the card shows them.
    private var skipped = AppSkipRow.pill.read()

    private static let gap: CGFloat = 18, side = DrawnParts.side, between: CGFloat = 12, tall: CGFloat = 56

    init(engine: Engine, model: AppWindowModel, settings: AISettings, book: AICommandBook, state: AISetupState, style: StyleTokens) {
        (self.settings, self.book, self.state) = (settings, book, state)
        super.init(engine: engine, model: model, style: style)
        add(accounts, selected, chat, to: page)
    }

    override var hasBar: Bool { false }
    override var part: String { "ai.setup" }

    override func attend() {
        guard shown, window != nil else { return }
        AfterCommit.observe(repeats: false) { [weak self] in
            guard let self else { return }
            self.readSkipped()
            Task { await CalendarAllow.shared.read() }
        }
    }
    private func readSkipped() {
        let now = AppSkipRow.pill.read()
        if now != skipped { skipped = now; redo(selected) }
    }
    private func skip(_ next: [String]) {
        AppSkipRow.pill.write(next)
        readSkipped()
    }

    // MARK: Where things stand

    private var across: Bool { middle.width >= 1150 }
    private var textWidth: CGFloat { across ? ((middle.width - Self.gap) * 0.62).rounded() : middle.width }
    private var chatWidth: CGFloat { across ? middle.width - Self.gap - textWidth : middle.width }

    override func writeParts() {
        write(accounts) { accountsCard(middle.width) }
        let tall = selected.sheet.size.height
        write(selected) { selectedCard(textWidth) }
        if across, selected.sheet.size.height != tall { chat.stale = true }
        write(chat) { chatCard(chatWidth, least: across ? selected.sheet.size.height : 0) }
    }

    override func stand() -> CGFloat {
        let gap = Self.gap, x = middle.x
        put(accounts, CGRect(origin: CGPoint(x: x, y: gap), size: accounts.sheet.size))
        let y = accounts.frame.maxY + gap
        put(selected, CGRect(origin: CGPoint(x: x, y: y), size: selected.sheet.size))
        put(chat, CGRect(origin: across ? CGPoint(x: x + textWidth + gap, y: y) : CGPoint(x: x, y: selected.frame.maxY + gap), size: chat.sheet.size))
        return max(selected.frame.maxY, chat.frame.maxY) + gap
    }

    override func frame(of place: AppSection) -> CGRect? {
        let card: DrawnPanel? = switch place {
        case .aiSetup, .aiFallback: accounts
        case .aiKeys, .aiCommands: selected
        case .aiNewChat: chat
        default: nil
        }
        return card.map { $0.frame.insetBy(dx: 0, dy: -Self.gap) }
    }

    private func named(_ title: String, _ info: String) -> Piece { .row([kit.text(title, \.strong, style.colors.text), kit.info(info)], gap: 8) }
    private func line(_ title: String, _ info: String, _ end: Piece, width: CGFloat, height: CGFloat = tall) -> Piece {
        kit.row(width, { _ in [named(title, info)] }, [end]).boxed(height: height)
    }
    private func rule(_ width: CGFloat) -> Piece { Piece(size: CGSize(width: width, height: 1)) { $0.rule($1.x, $1.y, width) } }
    private func lined(_ rows: [Piece], _ width: CGFloat) -> Piece { .column(rows.enumerated().flatMap { $0 > 0 ? [rule(width), $1] : [$1] }) }
    private func keyLine(_ title: String, _ info: String, _ action: String, width: CGFloat, height: CGFloat = tall) -> Piece { line(title, info, kit.keyEnd(action, engine, name: title), width: width, height: height) }

    // MARK: The accounts

    /// Those that sign in or run on this Mac, then those that take a key.
    private static let order: [AIProvider] = [.claudeCode, .codex, .ollama, .anthropicAPI, .openAI, .openAICompatible]

    /// What an account is: signed in, key set or ready when it can answer, else what it lacks.
    private func standing(_ route: AIProvider) -> (words: String, ready: Bool) {
        if settings.connecting(route) { return ("Signing in…", false) }
        switch route {
        case .claudeCode, .codex:
            switch settings.status(route) {
            case .checking: return ("Checking…", false)
            case .missing: return ("Not installed", false)
            case .signedOut: return (route.isPlan ? "Not connected" : "Signed out", false)
            case .signedIn: return ("Signed in", true)
            }
        case .anthropicAPI, .openAI: return settings.hasKey(route) ? ("Key set", true) : ("Not set up", false)
        case .ollama, .openAICompatible: return settings.ready(route) ? ("Ready", true) : ("Not set up", false)
        }
    }

    /// The one button of an account: what it still needs, else its own settings.
    private func button(_ route: AIProvider, ready: Bool) -> Piece {
        let kit = kit, state = state, settings = settings, name = AIPage.lineName(route)
        if settings.connecting(route) { return kit.button("Cancel", label: "Cancel signing in to \(name)") { settings.cancelConnect(route) } }
        switch (route, settings.status(route)) {
        case (.claudeCode, .signedOut(let path)): return kit.button("Sign in…", label: "Sign in to \(name)") { state.signIn(path) }
        case (.codex, .missing): return kit.button("Install…", label: "Install \(name)") { state.install(route) }
        case (.codex, .signedOut): return kit.button("Connect…", label: "Connect \(name)") { state.connect(route, settings) }
        default:
            let word = ready ? "Manage…" : route.key == .required ? "Add key…" : "Set up…"
            return kit.button(word, label: "\(word.dropLast()) \(name)") { state.popup = .account(route) }
        }
    }

    private func icon(_ route: AIProvider, _ side: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, image = AIPage.icon(route).flatMap(CatalogueIcons.image)
        if let image { return Piece(size: CGSize(width: side, height: side)) { $0.image(image, CGRect(origin: $1, size: CGSize(width: side, height: side))) } }
        return kit.symbol("point.3.connected.trianglepath.dotted", size: side * 0.42, colors.text2).boxed(width: side, height: side) {
            $0.fill($1.insetBy(dx: side * 0.08, dy: side * 0.08), side * 0.2, colors.raised)
        }
    }
    private func dot(_ ready: Bool) -> Piece {
        let colors = style.colors
        return Piece(size: CGSize(width: 7, height: 7)) { sheet, at in
            let box = CGRect(origin: at, size: CGSize(width: 7, height: 7))
            if ready { sheet.fill(box, 3.5, colors.good) } else { sheet.ring(box, 3.5, colors.text3, 1) }
        }
    }

    private func accountsCard(_ width: CGFloat) -> Piece {
        let style = style, kit = kit, colors = style.colors, across = across
        let left = across ? (width * 0.512).rounded() : width, right = across ? width - left : width
        let answering = answeringPart(left - 48), others = tilesPart(right - Self.side * 2, least: across ? answering.size.height + 34 - Self.side * 2 : 0)
        let height = across ? max(answering.size.height + 34, others.size.height + Self.side * 2) : answering.size.height + 34 + others.size.height + Self.side * 2
        return Piece(size: CGSize(width: width, height: height)) { sheet, at in
            let box = CGRect(origin: at, size: CGSize(width: width, height: height))
            kit.card(sheet, box, depth: style.depth.card, fill: colors.panel, radius: style.radii.card)
            answering.put(sheet, CGPoint(x: at.x + 24, y: at.y + 24))
            if across { sheet.fill(CGRect(x: at.x + left, y: at.y, width: 1, height: height), 0, colors.line) }
            others.put(sheet, CGPoint(x: at.x + (across ? left : 0) + Self.side, y: at.y + (across ? 0 : answering.size.height + 34) + Self.side))
        }
    }

    /// The account that answers: how it is, and its model, effort and fallback.
    private func answeringPart(_ width: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, state = state, settings = settings, route = settings.provider, (words, ready) = standing(route)
        var buttons = [kit.button("Test", label: "Test \(AIPage.lineName(route))", tip: "Asks one tiny question to check that it answers", enabled: state.test != .running) { state.ask(settings) }]
        if route != .claudeCode || !ready { buttons.insert(button(route, ready: ready), at: 0) }
        let tail = Piece.row(buttons, gap: 8), face = icon(route, 76), room = max(120, width - face.size.width - 18 - tail.size.width - 12)
        let name = Piece.row([kit.text(AIPage.lineName(route), \.pageTitle, colors.text, width: room - 24, heading: true), kit.info(route.detail)], gap: 10)
        let head = Piece.row([face, .column([kit.text("Answers now", \.eyebrow, colors.text3), name, said(route, words, ready, width: room)], gap: 4)], gap: 18)
        let models = settings.choices(for: route), model = settings.model(for: route)
        let refresh = kit.button("Refresh", label: "Refresh the models", enabled: state.listing != .running) { Task { await state.list(settings) } }
        let pick: Piece = models.isEmpty
            ? .row([kit.text(model?.title ?? "No model yet", \.body, colors.text2), kit.button("Change…", label: "Change the model") { state.popup = .account(route) }], gap: 10)
            : kit.popUp("Answers with", models.map(\.title), at: models.firstIndex { $0.id == model?.id } ?? -1) { settings.setModel(models[$0].id, for: route) }
        var rows = [line("Answers with", AISetupPage.Info.model, .row([pick, refresh], gap: 10), width: width, height: 64)]
        if settings.takesEffort(route) {
            rows.append(line("Effort", AISetupPage.Info.effort, kit.segments(AIEffort.allCases.map { effort in (effort.title, settings.effort(for: route) == effort, { settings.setEffort(effort, for: route) }) }), width: width, height: 64))
        }
        let choices = settings.fallbackChoices, at = settings.fallbackInUse.flatMap(choices.firstIndex).map { $0 + 1 } ?? 0
        rows.append(line("If it fails", AISetupPage.Info.fallback(route),
                         kit.popUp("If it fails", ["None"] + choices.map(\.title), at: at) { settings.fallback = $0 == 0 ? nil : choices[$0 - 1] }, width: width, height: 64))
        let list = Piece.column(rows.flatMap { [rule(width), $0] })
        return .column([.ends(head, .column([tail, .space(0, max(0, head.size.height - tail.size.height))]), width: width), .space(0, 18), list])
    }

    /// The state line: where the command is, or what Test, Refresh or a sign-in said.
    private func said(_ route: AIProvider, _ words: String, _ ready: Bool, width: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, name = route.name
        func line(_ text: String, good: Bool, _ paint: Paint) -> Piece { .row([dot(good), kit.text(text, \.caption, paint, width: width - 16)], gap: 8) }
        func failed(_ why: QuickAI.Failure) -> Piece { line(why.message, good: false, colors.problem) }
        switch (state.test, state.listing) {
        case (.running, _): return line("Asking…", good: ready, colors.text2)
        case (.passed, _): return line("It works: \(name) answered", good: true, colors.text2)
        case (.failed(let why), _): return failed(why)
        case (_, .running): return line("Asking \(name) for its models…", good: ready, colors.text2)
        case (_, .listed(let count)): return line("\(name) lists \(ExtensionsPageView.plural(count, "model"))", good: ready, colors.text2)
        case (_, .failed(let why)): return failed(why)
        default: break
        }
        if let why = state.problems[route] { return line(why, good: false, colors.problem) }
        let path: String? = switch settings.status(route) {
        case .signedIn(let path) where route.command != nil, .signedOut(let path) where route.command != nil: AppConfigs.tilde(path, home: NSHomeDirectory())
        default: nil
        }
        let state = Piece.row([dot(ready), kit.text(words, \.caption, ready ? colors.text2 : colors.text3)], gap: 8)
        guard let path else { return state }
        return .row([state, kit.text(path, \.mono, colors.text3, width: max(40, width - state.size.width - 10))], gap: 10)
    }

    /// The others, the first as wide as two; the rows share `least` where that is more.
    private func tilesPart(_ width: CGFloat, least: CGFloat) -> Piece {
        let style = style, kit = kit, colors = style.colors, state = state, settings = settings, gap = Self.between
        let others = Self.order.filter { $0 != settings.provider }, half = ((width - gap) / 2).rounded(.down), single = half < 264
        let faces: [(route: AIProvider, wide: CGFloat, piece: Piece)] = others.enumerated().map { i, route in
            let wide = single || (i == 0 && others.count % 2 == 1) ? width : half, (words, ready) = standing(route), name = AIPage.lineName(route)
            let buttons = (ready ? [kit.button("Use", label: "Use \(name)") { settings.provider = route }] : []) + [button(route, ready: ready)]
            // A name never breaks: the buttons stand one over the other first, then the ⓘ goes down to the state's line.
            let called = kit.text(name, \.strong, colors.text), info = kit.info(route.detail), beside = Piece.row(buttons, gap: 8), free = wide - 32 - 50 - 10
            let end = called.size.width <= free - beside.size.width ? beside : .column(buttons, gap: 6)
            // At the narrowest, the picture gives way too.
            let face: CGFloat = called.size.width <= free - end.size.width ? 38 : 28
            let fits = called.size.width + 8 + info.size.width <= free - end.size.width
            let title = Piece.row([called] + (fits ? [info] : []), gap: 8)
            let how = Piece.row([dot(ready), kit.text(words, \.caption, ready ? colors.text2 : colors.text3)] + (fits ? [] : [info]), gap: 7)
            let row = Piece.ends(.row([icon(route, face), .column([title, how], gap: 3)], gap: 12), end, width: wide - 32)
            let why = state.problems[route].map { [kit.text($0, \.caption, colors.problem, width: wide - 32)] } ?? []
            return (route, wide, .column([row] + why, gap: 8))
        }
        var lines: [[(route: AIProvider, wide: CGFloat, piece: Piece)]] = []
        for face in faces {
            if face.wide < width, let last = lines.last, last.count == 1, last[0].wide < width { lines[lines.count - 1].append(face) } else { lines.append([face]) }
        }
        let share = (least - gap * CGFloat(lines.count - 1)) / CGFloat(max(1, lines.count))
        return .column(lines.map { line in
            let height = max(72, share, (line.map(\.piece.size.height).max() ?? 0) + 24)
            return .row(line.map { face in
                face.piece.boxed(width: face.wide, height: height) { $0.ring($1, style.radii.control + 4, colors.line2) }
            }, gap: gap)
        }, gap: gap)
    }

    // MARK: Selected text

    private func selectedCard(_ width: CGFloat) -> Piece {
        let kit = kit, colors = style.colors, state = state, book = book, commands = book.commands, room = width - Self.side * 2
        let add = kit.button("Add command", symbol: "plus") { state.popup = .command(CustomAICommand(id: "", title: "", prompt: "", provider: nil, output: .replace)) }
        var rows: [Piece] = []
        if commands.isEmpty { rows.append(kit.text("No commands yet. Add one, like Make it friendlier, then select text to run it.", \.caption, colors.text3, width: room).boxed(height: Self.tall)) }
        for (i, command) in commands.enumerated() {
            let end = Piece.row([
                kit.text(AISetupPage.outputTitle(command.output), \.caption, colors.text3), kit.keyEnd(command.actionID, engine, name: command.title, room: false),
                .row([
                    kit.button("", kind: .ghost, symbol: "chevron.up", label: "Move \(command.title) up", enabled: i > 0) { _ = book.move(command.id, by: -1) },
                    kit.button("", kind: .ghost, symbol: "chevron.down", label: "Move \(command.title) down", enabled: i < commands.count - 1) { _ = book.move(command.id, by: 1) },
                    kit.button("", kind: .ghost, symbol: "trash", label: "Remove \(command.title)") { _ = book.remove(command.id) },
                ]),
            ], gap: 10)
            let free = max(80, room - end.size.width - 14)
            let words = Piece.ends(kit.titled(command.title, command.prompt, width: free), .space(0), width: free)
                .pressed(DrawnSpot(id: "command." + command.id, label: "\(command.title). \(command.prompt)", tip: "Change it", shrinks: true, act: { state.popup = .command(command) }))
            rows.append(.ends(words, end, width: room, height: Self.tall + 4))
        }
        rows += [keyLine("Fix selected text", AISetupPage.Info.fix, QuickAIActions.fixID, width: room), keyLine("Ask AI about selected text", AISetupPage.Info.about, QuickAIActions.selectionID, width: room),
                 keyLine("Selection tools", AISetupPage.Info.tools, SelectionTools.id, width: room)]
        // Hyper+drag selects text only while windows do not take it (MouseDragTap takes the drag).
        if let blocked = engine.settings.pillBlocked { rows.append(kit.text(blocked, \.caption, colors.text3, width: room).boxed(rise: 4)) }
        rows.append(skipRow(room))
        return card(width, "text.cursor", "Selected text", info: AISetupPage.commandNote, [add], [sample(room, commands), .space(0, 6), lined(rows, room)])
    }

    private func card(_ width: CGFloat, _ symbol: String, _ title: String, info: String? = nil, _ tail: [Piece] = [], _ rows: [Piece]) -> Piece {
        let side = Self.side, inside = Piece.column(rows), top = kit.head + 1 + side
        return kit.headed(CGSize(width: width, height: top + inside.size.height + 8), symbol, title, info: info, tail) { inside.put($0, CGPoint(x: side, y: top)) }
    }

    /// What Hyper+drag over text shows: the selection with the pill, as it stands now.
    private func sample(_ width: CGFloat, _ commands: [CustomAICommand]) -> Piece {
        let style = style, kit = kit, colors = style.colors, height: CGFloat = 176
        var items = [(BarParts.dropSymbol(.askAI), "Ask AI"), ("wand.and.stars", "Rewrite")]
        if !SmallToolSettings.shared.hidden.contains(.readAloud) { items.append(("speaker.wave.2", "Read aloud")) }
        items += [("doc.on.doc", "Copy"), ("character.bubble", "Translate")]
        if SelectionTools.shared.summarises() { items.append(("list.bullet", "Summarise")) }
        items += commands.prefix(3).map { ("sparkles", $0.title) }
        var parts: [Piece] = [], wide: CGFloat = 24
        for (i, item) in items.enumerated() {
            let paint = i == 0 ? colors.accentText : colors.text
            let piece = Piece.row([kit.symbol(item.0, size: 11, paint), kit.text(item.1, \.caption, paint)], gap: 6)
            guard wide + piece.size.width + 21 <= width - 24 else { break }
            if i > 0 { parts.append(Piece(size: CGSize(width: 1, height: 18)) { $0.fill(CGRect(origin: $1, size: CGSize(width: 1, height: 18)), 0, colors.line2) }) }
            parts.append(piece)
            wide += piece.size.width + 21
        }
        let pill = Piece.row(parts, gap: 10).boxed(side: 14, height: 34) { sheet, box in
            sheet.fill(box, 17, Paint(colors.canvas.rgb))
            sheet.fill(box, 17, colors.panel)
            sheet.ring(box, 17, colors.line3)
        }
        func words(_ text: String, _ paint: Paint) -> Piece { kit.text(text, \.body, paint, width: width - 48) }
        let before = words("The report is late again.", colors.text2), after = words("The numbers are in the shared folder.", colors.text2)
        let picked = words("Send it to me today, I need it before the meeting.", colors.text).boxed(side: 4, rise: 2) { $0.fill($1, 3, colors.accentSoft) }
        let sentence = Piece.row([before, picked, after], gap: 3)
        let inside = Piece.column(sentence.size.width <= width - 48 ? [sentence, .space(0, 12), pill] : [before, .space(0, 5), picked, .space(0, 9), pill, .space(0, 9), after], centred: true)
        return inside.boxed(width: width, height: height) { $0.fill($1, style.radii.control + 2, colors.sunken) }
        .said("Hyper+drag over text shows \(items.map(\.1).joined(separator: ", "))")
    }

    private func skipRow(_ width: CGFloat) -> Piece {
        let kit = kit, ids = skipped, row = AppSkipRow.pill, name = named(row.title, row.info)
        let add = kit.small("Add app", symbol: "plus", label: "Add an app without the pill", act: { [weak self] in
            // Held while the panel is open, whatever page shows then.
            guard let self, let id = row.choose(), !ids.contains(id) else { return }
            skip(ids + [id])
        })
        let chips = ids.map { id in kit.small(AppsModule.displayName(id), tip: id, act: {}, remove: { [weak self] in self?.skip(ids.filter { $0 != id }) }) }
        let list = Piece.flow(chips, width: max(160, width - name.size.width - add.size.width - 28), gap: 6, line: 6)
        return .ends(.row([name, list], gap: 14), add, width: width, height: max(Self.tall, list.size.height + 16))
    }

    // MARK: The chat

    /// As tall as the card beside it (`least`), its rows sharing what is over.
    private func chatCard(_ width: CGFloat, least: CGFloat) -> Piece {
        let kit = kit, settings = settings, calendar = CalendarAllow.shared, room = width - Self.side * 2, styles = AIChat.AnswerStyle.allCases
        let wide = ((room - Self.between * CGFloat(styles.count - 1)) / CGFloat(styles.count)).rounded(.down)
        let each = CGSize(width: wide, height: max(176, styles.map { answer($0, wide).size.height + 24 }.max() ?? 0))
        let answers = Piece.row(styles.map { style in
            kit.tile(style.title, settings.answerStyle == style, each, ground: self.style.colors.sunken, label: "Answer style: \(style.title)", picture: { [self] in answer(style, $1.width).put($0, CGPoint(x: $1.minX + 12, y: $1.minY + 12)) }) { settings.answerStyle = style }
        }, gap: Self.between)
        let resets = kit.segments(AIChat.Reset.allCases.map { reset in (reset.title, settings.chatReset == reset, { settings.chatReset = reset }) })
        let reset = named("Start a new chat after", AISetupPage.Info.reset)
        let fits = reset.size.width + resets.size.width + 14 <= room
        func whole(_ tall: CGFloat) -> Piece {
            card(width, "bubble.left.and.bubble.right", "Chat", [], [
                named("Answer style", AISetupPage.Info.style), .space(0, 12), answers, .space(0, 8), lined([
                    fits ? .ends(reset, resets, width: room, height: tall) : .column([reset, resets], gap: 8).boxed(rise: 10),
                    line("Read my calendar without asking", AISetupPage.Info.calendar,
                         kit.toggle("Read my calendar without asking", on: calendar.remembered) { Task { await calendar.switched(!calendar.remembered) } }, width: room, height: tall),
                    keyLine("Open AI chat", AISetupPage.Info.openChat, AIChatPanel.chatID, width: room, height: tall), keyLine("Ask AI", AISetupPage.Info.askAI, QuickAIActions.askID, width: room, height: tall),
                ], room),
            ])
        }
        let plain = whole(Self.tall), over = (least - plain.size.height) / (fits ? 4 : 3)
        return over > 0 ? whole(Self.tall + min(over, 40)) : plain
    }

    /// The same answer in each style.
    private func answer(_ style: AIChat.AnswerStyle, _ width: CGFloat) -> Piece {
        let kit = kit, colors = self.style.colors, width = width - 24
        func bold(_ text: String) -> Piece { kit.text(text, \.strong, colors.text, width: width) }
        func label(_ text: String) -> Piece { kit.text(text, \.caption, colors.accentText, width: width) }
        func small(_ text: String) -> Piece { kit.text(text, \.caption, colors.text2, width: width) }
        func bullet(_ text: String) -> Piece { 
            let dot = kit.text("•", \.caption, colors.text3), words = kit.text(text, \.caption, colors.text2, width: width - 14)
            return Piece(size: CGSize(width: 14 + words.size.width, height: words.size.height)) { dot.put($0, $1); words.put($0, CGPoint(x: $1.x + 14, y: $1.y)) }
        }
        let lines: [Piece] = switch style {
        case .blocks: [bold("Your bind is set."), label("Done"), bullet("Hyper T opens Terminal"), label("Next"), bullet("Press it to try")]
        case .plain: [small("Your bind is set."), bullet("Hyper T opens Terminal"), bullet("Press it to try")]
        case .detailed: [small("I set a new bind for you. Hyper T now opens Terminal from any app. It was free, so nothing else changed. You can move it on the Keys page, or ask me to.")]
        }
        return .column(lines, gap: 7)
    }
}
