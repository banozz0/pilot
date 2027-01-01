import PilotCore
import SwiftUI
import UniformTypeIdentifiers

/// Open a setup: a file from another Mac, or a copy kept here before a change; after one, what it came to and what waits.
struct OpenSetupSheet: View {
    @Environment(\.ink) private var ink
    @Environment(\.dismiss) private var dismiss
    /// pilot-setup's `list`: the kept copies, what is off, the last change.
    @State private var list: [String: JSONValue]
    @State private var picked: SetupChoice?
    @State private var problem: String?
    @State private var busy = false

    /// A render passes its own.
    init(list: [String: JSONValue] = [:], picked: SetupChoice? = nil) {
        _list = State(initialValue: list)
        _picked = State(initialValue: picked)
    }

    var body: some View {
        if let picked { SetupPreview(choice: picked) { self.picked = nil } } else { start }
    }

    private var start: some View {
        let kept = list["kept"]?.items ?? [], off = list["off"]?.items ?? [], result = list["result"]?.fields ?? [:]
        return SettingsPopup(title: "Open a setup", size: CGSize(width: 620, height: 620)) {} content: {
            ScrollView {
                VStack(spacing: 0) {
                    if !result.isEmpty { last(result) }
                    KitBlock {
                        BlockRow(first: true) {
                            SetupLine(symbol: "folder", title: "From a file", detail: "One you saved on another Mac")
                            Spacer()
                            Button("Choose…") {
                                Self.choose(binds: { dismiss(); BindImport.shared.read(file: $0); AppWindowController.shared.open(.exportImport) }) { picked = $0 } failed: { problem = $0 }
                            }.buttonStyle(.pilot)
                        }
                        if !off.isEmpty {
                            BlockRow {
                                SetupLine(symbol: "terminal", title: "\(off.count) from your other Mac \(off.count == 1 ? "is" : "are") off", detail: off.map(name).joined(separator: ", ")).lineLimit(2)
                                Spacer()
                                Button("Turn on…") { picked = .on(off.map(name)) }.buttonStyle(.pilot)
                            }
                        }
                    }
                    if !kept.isEmpty {
                        KitBlock(title: "Kept on this Mac", symbol: "clock.arrow.circlepath") {
                            ForEach(Array(kept.enumerated()), id: \.offset) { i, copy in
                                BlockRow(first: i == 0) {
                                    TitledText(title: Text(SetupWords.before(copy.fields["before"]?.string ?? "")), detail: SetupWords.day(copy.fields["saved"])).padding(.vertical, 4)
                                    Spacer()
                                    Button("Put it back") { picked = .back(copy.fields["name"]?.string ?? "") }.buttonStyle(.pilot)
                                }
                            }
                        }
                    }
                }
            }
        } foot: {
            Text(problem ?? "Going back keeps today's setup too.").foregroundStyle(problem == nil ? ink.muted : ink.red)
        }
        .task { await read(["list"]) }
    }

    /// The last change, and what of it waits.
    private func last(_ result: [String: JSONValue]) -> some View {
        let after = result["after"]?.fields ?? [:], done = result["end"]?.string == "done"
        let missing = Int((list["install"]?.fields.values ?? [:].values).compactMap(\.number).reduce(0, +))
        return KitBlock(title: SetupWords.came(result), symbol: done ? "checkmark" : "exclamationmark.triangle") {
            SetupRows(rows: (result["why"]?.string).map { [("info.circle", $0, "")] } ?? SetupWords.waits(after, left: result["left"], off: 0))
            if missing > 0 {
                BlockRow {
                    SetupLine(symbol: "puzzlepiece.extension", title: "\(missing) not installed yet", detail: "Extensions, widgets and web apps")
                    Spacer()
                    Button(busy ? "Trying…" : "Try again") { Task { busy = true; await read(["again"]); busy = false } }.buttonStyle(.pilot).disabled(busy)
                }
            }
        }
    }

    /// What is off as a person knows it: a script's or extension's title, an action's label.
    private func name(_ off: JSONValue) -> String {
        let id = off.fields["name"]?.string ?? ""
        let title = off.fields["title"]?.string ?? Engine.shared?.action(id)?.label ?? id
        return off.fields["replaces"] == .bool(true) ? "\(title), in place of your own" : title
    }

    private func read(_ words: [String]) async {
        do { list = try await YourSetup.press(words).fields } catch { problem = error.localizedDescription }
    }

    /// `binds` takes a file with keys alone, which Keys › Export and import reads.
    static func choose(binds: ((URL) -> Void)? = nil, _ picked: @escaping (SetupChoice) -> Void, failed: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: YourSetup.fileExtension) ?? .data] + (binds == nil ? [] : [.json])
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            if let binds, url.pathExtension.lowercased() != YourSetup.fileExtension { return binds(url) }
            // A copy this process makes: macOS let it read the file, not Pilot itself.
            let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(YourSetup.fileExtension)")
            do { try FileManager.default.copyItem(at: url, to: copy); picked(.file(copy)) } catch { failed(error.localizedDescription) }
        }
    }
}

/// Welcome's first foot, with the way in for someone who set Pilot up on another Mac.
struct WelcomeSetup<Foot: View>: View {
    @Environment(\.style) private var style
    @ViewBuilder let foot: Foot
    @State private var picked: SetupChoice?
    @State private var problem: String?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            foot
            HStack(spacing: 12) {
                Button { OpenSetupSheet.choose { picked = $0 } failed: { problem = $0 } } label: { Label("I have a setup already", systemImage: "folder") }
                    .buttonStyle(InstrumentButtonStyle(kind: .raised))
                if let problem = problem ?? SetupChange.failure { Text(problem).styleText(\.caption).foregroundStyle(style.color(\.text3)).lineLimit(2) }
            }
            .padding(.trailing, 130)
        }
        .sheet(isPresented: Binding { picked != nil } set: { if !$0 { picked = nil } }) {
            if let picked { SetupPreview(choice: picked) { self.picked = nil } }
        }
    }
}

/// What a press would use.
enum SetupChoice: Equatable {
    case file(URL), back(String), on([String])
}

/// What using it changes here, part by part, and what waits afterwards. Nothing is written before its button.
struct SetupPreview: View {
    @Environment(\.ink) private var ink
    let choice: SetupChoice
    let cancel: () -> Void
    @State private var kinds: Set<String>
    @State private var look: [String: JSONValue]
    @State private var problem: String?
    /// What it waits for, or that it closes.
    @State private var going: String?
    @State private var press: Task<Void, Never>?

    /// A render passes its own look.
    init(choice: SetupChoice, kinds: Set<String>? = nil, look: [String: JSONValue] = [:], cancel: @escaping () -> Void) {
        (self.choice, self.cancel) = (choice, cancel)
        _kinds = State(initialValue: kinds ?? Set(SaveSetupSheet.kinds.map(\.id)))
        _look = State(initialValue: look)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(ink.ui(15, .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if look["saved"] != nil { Text("Saved \(SetupWords.day(look["saved"]))").foregroundStyle(ink.muted) }
            }
            if case .on(let names) = choice {
                KitBlock(title: "They run commands on this Mac", symbol: "terminal") { SetupRows(rows: names.map { ("", $0, "") }) }
                if names.contains(where: { $0.hasPrefix("Add-ons of ") }) { FinePrint(text: "A web app that is open closes to take in its add-ons. Open it again afterwards.") }
            } else {
                HStack(alignment: .top, spacing: 14) { changes; waits }
            }
            KitBlock {
                BlockRow(first: true) {
                    Image(systemName: "clock.arrow.circlepath").frame(width: 18).accessibilityHidden(true)
                    Text("This Mac's setup is kept first")
                    Spacer()
                    Text("Put it back any time").foregroundStyle(ink.muted)
                }
            }
            HStack(spacing: 8) {
                Text(problem ?? going ?? "Pilot closes for a moment and comes back.").foregroundStyle(problem == nil ? ink.muted : ink.red).lineLimit(2)
                Spacer()
                Button("Cancel") { press?.cancel(); cancel() }.buttonStyle(.pilot).keyboardShortcut(.cancelAction)
                Button(button) { press = Task { await use() } }.buttonStyle(.pilotPrimary).keyboardShortcut(.defaultAction)
                    .disabled(going != nil || (!isOn && (look.isEmpty || kinds.isEmpty)))
            }
            .font(ink.ui(12)).frame(minHeight: 34)
        }
        .padding(18).frame(width: 760)
        .task(id: kinds) { await read() }
        .onDisappear(perform: removeCopy)
    }

    private func removeCopy() { if case .file(let copy) = choice { try? FileManager.default.removeItem(at: copy) } }

    private var isOn: Bool { if case .on = choice { true } else { false } }
    private var isFile: Bool { if case .file = choice { true } else { false } }
    private var button: String { isOn ? "Turn them on" : isFile ? "Use this setup" : "Put it back" }
    private var title: String {
        switch choice {
        case .on: "Turn on what came from your other Mac?"
        case .back: "Put back this Mac's setup?"
        case .file: look["mac"]?.string.map { "Use the setup from \($0)?" } ?? "Use this setup?"
        }
    }

    private var changes: some View {
        KitBlock(title: "What changes here") {
            ForEach(SaveSetupSheet.kinds, id: \.id) { kind in
                BlockRow(first: kind.id == "settings") {
                    // One child, so a long count wraps in its own column and never moves the tick box.
                    HStack(spacing: 8) {
                        Toggle(kind.title, isOn: Binding { kinds.contains(kind.id) } set: { on in if on { kinds.insert(kind.id) } else { kinds.remove(kind.id) } }).toggleStyle(.checkbox).lineLimit(1).fixedSize()
                        Spacer(minLength: 0)
                        Text(kinds.contains(kind.id) ? SetupWords.change(look, kind.id) : "Stays as it is").foregroundStyle(ink.muted).monospacedDigit().multilineTextAlignment(.trailing)
                    }
                }
            }
        }
    }

    private var waits: some View {
        let after = look["after"]?.fields ?? [:], removed = look["removed"]?.items.compactMap(\.string) ?? [], there = look["leftThere"]?.items ?? []
        var rows = SetupWords.waits(after, left: look["left"], off: after["off"]?.items.count ?? 0)
        if !removed.isEmpty { rows.insert(("trash", "\(removed.count) \(removed.count == 1 ? "file goes" : "files go") to the Trash", SetupWords.few(removed.map { ($0 as NSString).lastPathComponent })), at: 0) }
        let stayed = Int(there.compactMap { $0.fields["count"]?.number }.reduce(0, +))
        if isFile, stayed > 0 { rows.append(("laptopcomputer", "\(stayed) \(stayed == 1 ? "thing" : "things") stayed on the other Mac", SaveSetupSheet.reasons(there))) }
        if !isFile, look["install"]?.fields["webAppsHere"] == .bool(true) { rows.append(("globe", "Web apps stay as they are", "Remove one on its own page")) }
        if isFile { rows.append(("lock.shield", "macOS permissions", "One by one, as Pilot needs them")) }
        return KitBlock(title: isFile ? "Waits for you afterwards" : "Good to know") {
            SetupRows(rows: rows.isEmpty ? [("checkmark", "Nothing else", "")] : rows)
        }
    }

    private func words(_ file: String, _ back: String) -> [String] {
        switch choice {
        case .file(let copy): [file, copy.path(percentEncoded: false), "--kinds", kinds.sorted().joined(separator: ",")]
        case .back(let name): [back, name, "--kinds", kinds.sorted().joined(separator: ",")]
        case .on: ["on"]
        }
    }

    private func read() async {
        guard !isOn, !kinds.isEmpty, going == nil else { return }
        // A few boxes in a row are one look at the whole setup.
        if !look.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
        guard !Task.isCancelled else { return }
        do {
            let new = try await YourSetup.press(words("preview", "preview-back")).fields
            if !Task.isCancelled { look = new; problem = nil }
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    /// Waits while closing Pilot would lose something, then leaves the change to Pilot's next start and closes it.
    private func use() async {
        problem = nil
        going = "Keeping this Mac's setup…"
        do {
            while let busy = try await YourSetup.press(["busy"]).fields["busy"]?.string {
                going = "Waits for \(busy) to end…"
                try await Task.sleep(for: .seconds(1))
            }
            try Task.checkCancellation()
            going = "Keeping this Mac's setup…"
            _ = try await YourSetup.press(words("open", "back"))
            // Cancelled while it was kept: Pilot does not close, so nothing changes.
            try Task.checkCancellation()
            removeCopy()
            SetupChange.close()
        } catch {
            going = nil
            if !(error is CancellationError) { problem = error.localizedDescription }
        }
    }
}

/// Rows of a picture, a title and a line under it.
struct SetupRows: View {
    let rows: [(symbol: String, title: String, detail: String)]
    var body: some View {
        ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
            BlockRow(first: i == 0) {
                // One view, and the words take all that is left: a detail of two lines makes its row higher.
                HStack(spacing: 10) {
                    if !row.symbol.isEmpty { Image(systemName: row.symbol).frame(width: 18).accessibilityHidden(true) }
                    TitledText(title: Text(row.title), detail: row.detail.isEmpty ? nil : row.detail).padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            // Whole, also where the sheet offers its two cards less height than they need.
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// pilot-setup's answers in words.
enum SetupWords {
    static func before(_ title: String) -> String {
        ["going back": "Before going back", "turning on commands": "Before turning on commands"][title] ?? "Before \(title)'s setup"
    }

    static func day(_ saved: JSONValue?) -> String {
        guard let seconds = saved?.number else { return "" }
        let date = Date(timeIntervalSinceReferenceDate: seconds), time = date.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(date) ? "today, \(time)" : "\(date.formatted(.dateTime.day().month(.wide))), \(time)"
    }

    /// The last change as a headline.
    static func came(_ result: [String: JSONValue]) -> String {
        switch (result["end"]?.string, result["how"]?.string) {
        case ("done", "open"): "The setup from \(result["title"]?.string ?? "your other Mac") is in"
        case ("done", "on"): "They are on"
        case ("done", _): "Your setup is back"
        case ("unchanged", _): "Nothing changed: your setup is as it was"
        default: "Not everything could be put back"
        }
    }

    /// "37 new, 2 replaced"; what Pilot installs itself is "15 to install".
    static func change(_ look: [String: JSONValue], _ kind: String) -> String {
        let counts = look["counts"]?.fields[kind]?.fields ?? [:], install = Int(look["install"]?.fields[kind]?.number ?? 0)
        var parts = [("added", "new"), ("replaced", kind == "settings" ? "changed" : "replaced"), ("removed", "removed"), ("twice", "kept twice")].compactMap { key, word in
            counts[key]?.number.flatMap { $0 > 0 ? "\(Int($0)) \(word)" : nil }
        }
        if install > 0 { parts.append("\(install) to install") }
        return look.isEmpty ? "" : parts.isEmpty ? "No change" : parts.joined(separator: ", ")
    }

    static func few(_ names: [String]) -> String { names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " and \(names.count - 3) more" : "") }

    /// What a setup leaves for the person to do.
    static func waits(_ after: [String: JSONValue], left: JSONValue?, off: Int) -> [(symbol: String, title: String, detail: String)] {
        var rows: [(symbol: String, title: String, detail: String)] = []
        let passwords = after["passwords"]?.items.compactMap(\.string) ?? [], apps = after["apps"]?.items.count ?? 0
        let stays = left?.items.compactMap(\.string) ?? []
        if !passwords.isEmpty { rows.append(("key", "\(passwords.count) password\(passwords.count == 1 ? "" : "s") to type again", few(passwords))) }
        if off > 0 { rows.append(("terminal", "\(off) that run\(off == 1 ? "s" : "") commands", "Off until you turn \(off == 1 ? "it" : "them") on")) }
        if apps > 0 { rows.append(("macwindow", "\(apps) app\(apps == 1 ? "" : "s") not on this Mac", apps == 1 ? "Its keys start working once it is" : "Their keys start working once they are")) }
        if let theme = after["theme"]?.fields { rows.append(("paintpalette", "The theme \(theme["title"]?.string ?? theme["id"]?.string ?? "")", "Choose Apply on the Themes page to use it")) }
        if !stays.isEmpty { rows.append(("info.circle", stays.count == 1 ? "1 thing stays as on this Mac" : "\(stays.count) things stay as on this Mac", few(stays))) }
        return rows
    }
}
