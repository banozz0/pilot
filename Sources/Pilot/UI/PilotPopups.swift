import PilotCore
import SwiftUI

/// The Pilot page's popups: each part's whole list, built while it is open.
struct PilotPopup: View {
    let popup: PilotPageState.Popup
    let state: PilotPageState

    var body: some View {
        switch popup {
        case .save: SaveSetupSheet()
        case .open: OpenSetupSheet()
        case .hidden: HiddenAppsSheet(store: state.hiddenApps).onDisappear { state.pickFew() }
        case .tools: HelpersList(state: state)
        case .folder: PilotFolderPopup()
        case .status: PilotStatusPopup(state: state)
        case .credits: AcknowledgementsPopup()
        case .uninstall: UninstallSheet()
        }
    }
}

/// A popup's card of rows, straight under its head.
private struct PopupCard<Content: View>: View {
    /// The card takes the room there is, its rows scrolling inside it.
    var scrolls = false
    @ViewBuilder var content: Content

    var body: some View {
        InstrumentBlock(fill: scrolls, staged: false, trailing: { EmptyView() }) {
            let rows = VStack(alignment: .leading, spacing: 0) { content }
            if scrolls { ScrollView { rows }.fadesAtEdges() } else { rows }
        }
    }
}

/// What Pilot uses, and whether its parts are alive.
private struct PilotStatusPopup: View {
    @Environment(Engine.self) private var engine
    @Environment(\.ink) private var ink
    let state: PilotPageState

    private static let info = "Pilot is everything that keeps running when this window is closed. This window has its own number because its memory is freed when you close it. It works hardest just after it opens and when you switch pages. Activity Monitor shows the same numbers with a row for each part. The percentages are of one processor core. Your web apps and anything you run in Terminal drop aren't included."

    var body: some View {
        SettingsPopup(title: "Status", detail: now, symbol: "waveform.path.ecg", size: CGSize(width: 560, height: 336)) {
            PopupCard {
                BlockRow(first: true) {
                    Text("Pilot's own use")
                    InfoMark(text: Self.info)
                    Spacer()
                    if let use = state.use {
                        HStack(spacing: 18) {
                            part("Pilot", use.pilot)
                            if let window = use.window { part("This window", window) }
                        }
                        .monospacedDigit().fixedSize()
                    } else {
                        Chip(text: "…")
                    }
                }
                row("Keyboard", info: "The part of Pilot that hears the Hyper key and runs your binds.", engine.bindsArmed ? "running" : "stopped")
                row("Password field lock", info: "Pilot can't see what you type in a password field, so your Hyper key doesn't work there.\n\nTwo things still work, because macOS passes them on: the ⌘ and ⌃ shortcuts of the launcher and the clipboard, and ⌃⌥⌘ with any key you bound to Hyper. Pilot doesn't log or count those.\n\nTo use the Hyper key itself and your other binds there, turn on Use Hyper in password fields in Clipboard › Password fields. Only Option with a letter, digit or sign still doesn't work, because macOS keeps those for typing.\n\nWhile the lock is on, you see the app that turned it on, if macOS says which one it is.", lock)
                row(engine.observers.tiler.tilerName, info: "The part of Pilot that places your windows and runs your workspaces.",
                    !engine.settings.tiling ? "off" : engine.observers.tiler.isAnswering ? "running" : "not running")
            }
        }
    }

    /// "Running · 1 permission to allow", as the page's own line.
    private var now: String {
        let missing = state.grants.missing(engine)
        return (engine.bindsArmed ? "Running" : "Not running") + (missing == 0 ? "" : " · \(ExtensionsPageView.plural(missing, "permission")) to allow")
    }

    private var lock: String {
        switch engine.secureInput.holder {
        case .app(let name)?: name
        case .quit?: "stuck"
        case .unknown?: "on"
        case nil: "off"
        }
    }

    private func row(_ title: String, info: String, _ now: String) -> some View {
        BlockRow {
            Text(title)
            InfoMark(text: info)
            Spacer()
            Chip(text: now)
        }
    }

    /// "Pilot 83 MB · 0.4 %".
    private func part(_ name: String, _ part: OwnUse.Part) -> some View {
        HStack(spacing: 6) {
            Text(name).foregroundStyle(ink.muted)
            Text(part.memory).foregroundStyle(ink.text)
            if let cpu = part.cpu { Text("· \(Activity.cpuText(cpu))").foregroundStyle(ink.muted) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Pilot's folder, the pilot command's link and More pages; export and import of the binds is Keys' (page map, Sven 2026-10-17).
private struct PilotFolderPopup: View {
    @Environment(Engine.self) private var engine

    var body: some View {
        @Bindable var settings = engine.settings
        SettingsPopup(title: "Pilot's folder", detail: "Your binds, settings and history", symbol: "folder", size: CGSize(width: 560, height: CommandLineRow.says ? 364 : 312)) {
            PopupCard {
                BlockRow(first: true) {
                    TitledText(title: "Pilot's folder", detail: "In Application Support").padding(.vertical, 8)
                    InfoMark(text: "Opens the folder where Pilot keeps your things, like binds.json.")
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.open(PilotFolder.support) }.buttonStyle(.pilot)
                }
                CommandLineRow()
                BlockRow {
                    Toggle(isOn: $settings.morePages) {
                        TitledText(title: "More pages", detail: "Adds System: sound, Bluetooth, Wi-Fi and displays").padding(.vertical, 8)
                    }
                    .toggleStyle(.pilotSwitchRow(info: MorePages.help))
                }
            }
        }
    }
}

/// The command-line tools other features run (Sven 2026-10-12), a row each: what it unlocks, how it installs in its ⓘ, then
/// installed, or Install through Install's confirm step; a formula waits for Homebrew, which installs first. Its foot says
/// where any other app or tool installs from.
struct HelpersList: View {
    @Environment(\.ink) private var ink
    let state: PilotPageState

    /// "2 of 5 installed"; nil until they are read.
    static func count(_ installed: Set<String>?) -> String? {
        installed.map { installed in "\(Helper.all.filter { installed.contains($0.id) }.count) of \(Helper.all.count) installed" }
    }

    var body: some View {
        SettingsPopup(title: "Command-line tools",
                      detail: (Self.count(state.tools).map { $0 + ". " } ?? "") + "Each one installs in a terminal window after you confirm it.",
                      symbol: "shippingbox", size: CGSize(width: 640, height: 444), trailing: { EmptyView() }) {
            PopupCard(scrolls: true) { ForEach(Array(Helper.all.enumerated()), id: \.element.id) { i, helper in BlockRow(first: i == 0) { row(helper) } } }
        } foot: {
            Text("To install any other app, tool or font, press Hyper+Space and pick Install.").foregroundStyle(ink.muted)
        }
    }

    private func row(_ helper: Helper) -> some View {
        HStack(alignment: .center, spacing: 11) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(helper.name).font(ink.ui(13, .semibold)).foregroundStyle(ink.text).lineLimit(1)
                    InfoMark(text: "How it installs: \(helper.how).")
                }
                Text(helper.unlocks).font(ink.ui(11.5)).foregroundStyle(ink.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            switch state.tools.map({ helper.step(installed: $0) }) {
            case .installed?: Chip(text: "installed")
            case .needsHomebrew?: Chip(text: "needs Homebrew")
            case .formula?, .installer?:
                Button("Install") { InstallModule.install(helper, installed: state.tools ?? []) }.buttonStyle(.pilot).help(helper.how)
            case nil: Chip(text: "…")
            }
        }
        .padding(.vertical, 6)
    }
}

/// Every third-party piece Pilot bundles or downloads (SH10), each opening its licence's full text.
private struct AcknowledgementsPopup: View {
    @Environment(\.ink) private var ink
    @State private var licence: Acknowledgement?
    @State private var list = Acknowledgement.list(in: Acknowledgement.directory)

    var body: some View {
        SettingsPopup(title: "Acknowledgements", detail: "The software Pilot includes or downloads, each with its own licence",
                      symbol: "square.on.square", size: CGSize(width: 640, height: 508), trailing: { EmptyView() }) {
            PopupCard(scrolls: true) { ForEach(list) { entry in BlockRow(first: entry.id == list.first?.id) { row(entry) } } }
        } foot: {
            Text("\(list.count) in all. Press one for its licence.").foregroundStyle(ink.muted)
        }
        .sheet(item: $licence) { LicenceSheet(entry: $0).pilotSheet() }
    }

    private func row(_ entry: Acknowledgement) -> some View {
        Button { licence = entry } label: {
            HStack(spacing: 10) {
                Text(entry.name)
                Spacer()
                Text("\(entry.what) · \(entry.licence)").font(ink.ui(12)).foregroundStyle(ink.muted).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(ink.muted).opacity(entry.files.isEmpty ? 0 : 1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(entry.files.isEmpty)
    }
}

/// The pilot command (ADR 0013): link it into ~/.local/bin, and say when that folder is not on the shell's PATH.
struct CommandLineRow: View {
    @Environment(\.ink) private var ink
    /// A line under the row says what is wrong.
    static var says: Bool {
        let link = CommandLineLink.shared
        return link.problem != nil || link.state == .taken || (link.onPath == false && link.state != .noCommand)
    }
    private let link = CommandLineLink.shared

    var body: some View {
        BlockRow {
            TitledText(title: "pilot command", detail: "Read and change Pilot from a terminal or an AI").padding(.vertical, 8)
            InfoMark(text: "Puts a link to the pilot command in ~/.local/bin, so you or an AI can read and change Pilot's settings from a terminal.")
            Spacer()
            switch link.state {
            case .linked: Chip(text: "in ~/.local/bin")
            case .notLinked: Button("Link to ~/.local/bin") { link.makeLink() }.buttonStyle(.pilot)
            case .taken: Chip(text: "~/.local/bin/pilot is taken")
            case .noCommand: Chip(text: "only in Pilot.app")
            }
        }
        .onFirstShown {
            link.refresh()
            // Once a launch: the shell's PATH rarely changes while Pilot runs, and only these two states show the hint.
            if link.onPath == nil, link.state == .linked || link.state == .notLinked { Task { await link.readPath() } }
        }
        if let problem = link.problem {
            BlockRow { FinePrint(text: problem, color: ink.red) }
        } else if link.state == .taken {
            BlockRow { FinePrint(text: "There is already another program at ~/.local/bin/pilot, so Pilot leaves it alone. Pilot's own command is here: \(link.command.path(percentEncoded: false))") }
        } else if link.onPath == false, link.state != .noCommand {
            BlockRow { FinePrint(text: #"Your terminal doesn't look in ~/.local/bin yet. Add export PATH="$HOME/.local/bin:$PATH" to ~/.zshrc"#, color: ink.yellow) }
        }
    }
}
