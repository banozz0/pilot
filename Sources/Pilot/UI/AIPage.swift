import AppKit
import PilotCore
import SwiftUI

/// What the AI page reads, a seam the renders fill as Home's does: the provider settings and the chat (the panel's, so the
/// page and Ask AI show one conversation).
struct AIPageSources: Sendable {
    var settings: @MainActor @Sendable () -> AISettings = { .shared }
    var chat: @MainActor @Sendable () -> AIChatModel = { AIChatPanel.shared.model }
    var send: @MainActor @Sendable () -> Void = { AIChatPanel.shared.send() }
}

extension EnvironmentValues {
    @Entry var aiPageSources = AIPageSources()
}

/// AI › Chat (C3, Sven 2026-10-10; any provider, story 159; subscriptions, story 162; the chat owns the page, T13, Sven
/// 2026-10-11; Q177, Sven 2026-10-16; two tabs, page map, Sven 2026-10-17): one block, Chat, filling the page, the same
/// conversation as Ask AI's panel. Its input holds the Skills bubble (P29, AskPilotSkills; the makers on every provider, which say when they need Claude Code);
/// the empty chat says what Pilot may change (AskPilotStart). Its header's menu holds the model, the effort and Providers…, which opens AI › Setup (AISetupPage),
/// where every setting is; while the picked provider cannot answer, one line says so with a button there.
struct AIPage: View {
    @Environment(\.aiPageSources) private var sources
    private let given: AISettings?
    private let test: Test?

    enum Test: Equatable { case running, passed, failed(QuickAI.Failure) }
    enum Listing: Equatable { case running, listed(Int), failed(QuickAI.Failure) }

    /// `settings` and `test` are the renders' seams; the app's page reads AISettings.shared.
    init(settings: AISettings? = nil, test: Test? = nil) {
        given = settings
        self.test = test
    }

    /// Sven 2026-10-16, Q177: the page is for talking to Pilot about Pilot.
    static let intro = "Talk to Pilot about Pilot: your keys, workspaces, settings and extensions."
    static let introInfo = "It reads your setup with the pilot command, shows you every change as one plan, and makes the changes once you press Allow. "
        + "Ask AI opens the same chat under the top bar."

    /// Whether the makers (/extension, /widget) can run: on Claude Code, whatever the chat's provider, so not once it is
    /// found missing (T17, AISettings.makerTurn).
    static func makes(_ claude: AISettings.CLIStatus) -> Bool { claude != .missing }

    /// What the agent may touch, as three short columns on the empty chat (the `pilot` command's Allow gate, ADR 0013).
    static let reach: [(title: String, text: String)] = [
        ("One Allow for every change", "Changes to binds, workspaces, layouts, settings, the menu bar, quicklinks and snippets come as one plan, and Pilot checks them after"),
        ("Asks on its own", "Key presses, quitting apps, installs, extensions"),
        ("Can't", "Run any other program, or do anything the pilot command can't"),
    ]

    /// The input's words: every provider changes Pilot, Claude Code and codex through their agents (AgentRunner's agent(),
    /// codex since Q203), an API key through Pilot's loop (Q193), each with the skills.
    static func placeholder(ready: Bool) -> String { ready ? "Tell Pilot what to change, or pick a skill" : "Ask anything" }

    /// In the settings process the page draws the main app's chat (Sven, 2026-12-10, Q547, in place of 2026-11-29's
    /// Pilot's-own-window page): the turn, its agent and the Allow gate stay the main app's, the page sends its presses
    /// there (AIChatModel.remote) and shows the `chat` feed while it shows. AI › Setup's presses run there too
    /// (AISettings, In the settings process).
    var body: some View {
        AIPageBody(settings: given ?? sources.settings(), chat: sources.chat(), send: sources.send)
    }

    /// The picked provider can answer. A subscription still being checked counts as ready, so the Chat's unready line
    /// never flashes up while the page opens.
    static func ready(_ settings: AISettings) -> Bool {
        if settings.provider.command != nil, case .checking = settings.status(settings.provider) { return true }
        return settings.ready(settings.provider)
    }

    /// Asks the commands whether they are signed in, as each tab does when it opens: every one while any is unchecked,
    /// else the picked one's.
    static func refresh(_ settings: AISettings) async {
        if AIProvider.allCases.contains(where: { $0.command != nil && settings.status($0) == .checking }) {
            await settings.refreshCLIs()
        } else if settings.provider.command != nil {
            await settings.refreshCLI(settings.provider)
        }
    }

    /// A command's sign-in as the main app reads it (`pilot list ai-providers`' row), for the settings process's page.
    /// The list asks every command at once, so the page's checks of each share one read.
    @MainActor static func mainAppStatus(_ provider: AIProvider) async -> AISettings.CLIStatus {
        if providersRead == nil || providersRead!.at.timeIntervalSinceNow < -2 {
            providersRead = (Date(), Task { (try? await MainApp.press("list", ["ai-providers"], quiet: true))?.items ?? [] })
        }
        let rows = await providersRead!.rows.value
        return AISettings.status(rows.first { $0.fields["id"]?.string == provider.rawValue }?.fields ?? [:]) ?? .checking
    }

    /// `claude auth login` in a terminal the person sees; the settings process has the main app run it (`pilot ai signin`).
    @MainActor static func signIn(_ path: String) {
        if PilotFolder.readOnly { return StoreSync.request("ai", ["signin"]) }
        VisibleTerminal.run("\(VisibleRun.quoted(path)) auth login", title: "Sign in to Claude", onSuccess: "true")
    }

    /// Install…'s confirm step for the command's Homebrew package; nothing runs until Install is picked there. The
    /// settings process sends it to Pilot, whose launcher asks (`page-press ai-install`).
    @MainActor static func install(_ route: AIProvider) {
        if PilotFolder.readOnly { return StoreSync.request("page-press", ["ai-install", route.rawValue]) }
        guard let package = route.installPackage else { return }
        InstallModule.pick(package)
    }

    @MainActor private static var providersRead: (at: Date, rows: Task<[JSONValue], Never>)?

    /// The providers in Setup's two columns: the ones that sign in or run on this Mac, then the ones that take a key.
    static let columns: [[AIProvider]] = [[.claudeCode, .codex, .ollama], [.anthropicAPI, .openAI, .openAICompatible]]

    /// A provider's name on its line: an API says so, beside the subscription of the same company.
    static func lineName(_ route: AIProvider) -> String {
        switch route {
        case .anthropicAPI: "Anthropic API"
        case .openAI: "OpenAI API"
        case .openAICompatible: "OpenAI-compatible"
        default: route.name
        }
    }

    /// Each provider's picture, shipped in the app (`provider-icons`, CatalogueIcons); nil for an endpoint, which has none
    /// of its own.
    static func icon(_ route: AIProvider) -> String? {
        switch route {
        case .claudeCode, .anthropicAPI: "provider-icons/claude"
        case .codex, .openAI: "provider-icons/chatgpt"
        case .ollama: "provider-icons/ollama"
        case .openAICompatible: nil
        }
    }

    /// The provider's picture, or a plain tile where it has none.
    static func mark(_ route: AIProvider, size: CGFloat = 18) -> some View {
        IconTile(icon: MenuIcon(symbol: "point.3.connected.trianglepath.dotted", tint: .neutral, bundled: icon(route)), size: size)
    }

    /// Where the page measures the chat's top, to give it the rest of the window.
    static let space = "ai.page"
    /// The two columns need this much of the window; narrower, one column.
    static let twoColumns: CGFloat = 860
}

private struct AIPageBody: View {
    @Environment(\.ink) private var ink
    @Environment(\.style) private var style
    @Bindable var settings: AISettings
    let chat: AIChatModel
    let send: () -> Void
    /// The chat card's top in the page, measured, so it reaches the window's foot whatever sits above it.
    @State private var chatTop: CGFloat = 0
    /// The transcript's height, measured: the Skills list rises over it and no further (P47).
    @State private var above: CGFloat = 430
    /// The Skills list is open: the empty chat hides behind it, none of its words peeking out beside it.
    @State private var skillsOpen = false
    @State private var problem: String?
    @FocusState private var typing: Bool
    @Environment(\.pageShown) private var pageShown

    private var provider: AIProvider { settings.provider }
    private var ready: Bool { AIPage.ready(settings) }
    /// codex not yet signed in to Pilot's own Codex home, on an empty chat: its Sign in to Codex is the one call there.
    private var codexSignIn: Bool {
        guard provider == .codex, chat.turns.isEmpty, case .signedOut = settings.status(.codex) else { return false }
        return true
    }

    var body: some View {
        GeometryReader { g in
            KitPage(intro: AIPage.intro, info: AIPage.introInfo) {
                chatBlock
                    .frame(height: max(320, g.size.height - chatTop - foot))
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(AIPage.space)).minY } action: { chatTop = $0 }
            }
        }
        .coordinateSpace(.named(AIPage.space))
        .task(id: pageShown) { if SettingsRole.isOn { SettingsMirror.shared.follow(.chat, pageShown) } }
        .onDisappear { if SettingsRole.isOn { SettingsMirror.shared.follow(.chat, false) } }
        .task(id: provider) {
            problem = nil
            chat.route = settings.routeName
            await AIPage.refresh(settings)
        }
    }

    /// The page's bottom inset under the chat card, as the style's page leaves it.
    private var foot: CGFloat { style.density.page }

    /// codex's sign-in to Pilot's own Codex home, from the empty chat (CodexSignIn).
    private func connect(_ route: AIProvider) {
        problem = nil
        Task {
            guard let why = await settings.connect(route), why != .cancelled else { return }
            problem = why.message
        }
    }

    // MARK: Chat

    /// The chat as the page's one block. Its header names who answers and whether it may change Pilot, and its menu
    /// holds the model, the effort and Providers…, which opens AI › Setup (page map, Sven 2026-10-17).
    private var chatBlock: some View {
        KitBlock(title: "Chat", symbol: "sparkles", fill: true, trailing: {
            HStack(spacing: 6) {
                AIRouteMenu(settings: settings, provider: provider, providers: { AppWindowController.shared.open(.aiSetup) })
                if ready { reachMark }
                IconButton(symbol: "square.and.pencil", label: "New chat") { chat.clear() }
                    .disabled(chat.turns.isEmpty && !chat.running)
            }
        }) {
            VStack(spacing: 10) {
                if !ready && !codexSignIn { unready }
                AIChatTranscript(model: chat, inset: EdgeInsets(top: 12, leading: 4, bottom: 12, trailing: 4), column: 720, centresEmpty: true) { empty }
                    .frame(maxHeight: .infinity)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { above = $0 }
                AIChatInput(model: chat, send: send, boxed: true, placeholder: AIPage.placeholder(ready: ready), focus: $typing,
                            skills: ready && !codexSignIn ? AISkills.all : [], room: above,
                            listOpen: $skillsOpen, takesPictures: !SettingsRole.isOn)
                    .frame(maxWidth: 720)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.bottom, 4)
        }
    }

    /// The picked provider cannot answer yet: one line, and the way to AI › Setup, in place of the provider list
    /// (page map, Sven 2026-10-17). codex's own sign-in waits in the empty chat instead.
    private var unready: some View {
        BlockRow(first: true) {
            AIPage.mark(provider)
            Text("\(AIPage.lineName(provider)) is not set up yet").font(ink.ui(13, .medium)).foregroundStyle(ink.text).lineLimit(1)
            InfoMark(text: "AI can answer once you sign in, or add a key or an address. Setup takes you through it.")
            Spacer(minLength: 0)
            Button("Set up…") { AppWindowController.shared.open(.aiSetup) }.buttonStyle(.pilotPrimary)
        }
    }

    /// That the picked provider may change Pilot: every one does.
    private var reachMark: some View {
        HStack(spacing: 5) {
            Circle().fill(ink.green).frame(width: 6, height: 6)
            Text("Can change Pilot").font(ink.ui(12)).foregroundStyle(ink.muted).lineLimit(1).fixedSize()
        }
        .padding(.trailing, 4)
        .accessibilityElement(children: .combine)
    }

    /// Before the first turn: codex's sign-in to Pilot's own Codex home, what another provider still lacks, else what
    /// Pilot may change.
    @ViewBuilder private var empty: some View {
        if provider == .codex, case .signedOut = settings.status(.codex) {
            CodexSignIn(waiting: settings.connecting(.codex), problem: problem, signIn: { connect(.codex) }, cancel: { settings.cancelConnect(.codex) })
        } else if !ready {
            VStack(spacing: 10) {
                AIPage.mark(provider, size: 36)
                Text("Set up \(AIPage.lineName(provider)) to chat").font(ink.ui(15, .semibold)).foregroundStyle(ink.text)
            }
            .multilineTextAlignment(.center)
            .padding(.bottom, 24)
        } else {
            AskPilotStart(provider: provider, makes: AIPage.makes(settings.cli)).opacity(skillsOpen ? 0 : 1).accessibilityHidden(skillsOpen)
        }
    }
}

/// A provider's set-up: its sign-in, Connect or Install, key and address, then its model with Refresh where the API lists
/// them, its effort, and a Test that asks one tiny question (the picked provider's; another is picked first). On AI ›
/// Setup the picked provider's is a block of its own (`inline`, page map, Sven 2026-10-17); another's is the popover
/// its line's button opens.
struct AIProviderSetup: View {
    @Environment(\.ink) private var ink
    let route: AIProvider
    @Bindable var settings: AISettings
    @State private var draft = ""
    @State private var replacing = false
    @State private var test: AIPage.Test?
    @State private var listing: AIPage.Listing?
    @State private var problem: String?
    @State private var address = ""
    @State private var typedModel = ""
    @State private var signingIn = false
    /// In a block of the page, which names the provider: no header, no popover frame.
    private let inline: Bool

    init(route: AIProvider, settings: AISettings, test: AIPage.Test? = nil, inline: Bool = false) {
        self.route = route
        self.settings = settings
        self.inline = inline
        _test = State(initialValue: test)
    }

    private var provider: AIProvider { route }

    var body: some View {
        framed
            .task(id: provider) {
                address = settings.address(for: provider)
                typedModel = provider.typesModel ? settings.model(for: provider)?.id ?? "" : ""
                if provider.command != nil { await settings.refreshCLI(provider) }
                // codex's own catalog, and the versions claude's aliases run, fill the picker by themselves once per launch,
                // as soon as the command is signed in.
                if provider.command != nil, settings.ready(provider), !settings.asked.contains(provider) { await list(provider) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                guard signingIn else { return }
                signingIn = false
                let route = provider
                Task { await settings.refreshCLI(route) }
            }
    }

    @ViewBuilder private var framed: some View {
        if inline {
            rows
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 10) {
                    AIPage.mark(route, size: 24)
                    TitledText(title: route.title, detail: route.detail)
                }
                .padding(.bottom, 10)
                rows
            }
            .frame(width: 480).padding(16)
            .floating()
        }
    }

    @ViewBuilder private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch provider {
            case .claudeCode: cliRow
            case .codex: planRow
            default:
                if provider.editsBaseURL { addressRow }
                if provider.key != .none { keyRow }
            }
            modelRow
            effortRow
            BlockRow { testRow }
            if let problem { BlockRow { FinePrint(text: problem, color: ink.red) } }
        }
    }

    // MARK: Claude subscription

    @ViewBuilder private var cliRow: some View {
        BlockRow(first: true) {
            switch settings.cli {
            case .checking:
                TitledText(title: "Claude Code", detail: "Looking for the claude command…").padding(.vertical, 4)
                InfoMark(text: Self.cliInfo)
                Spacer()
            case .missing:
                TitledText(title: "Claude Code not found",
                           detail: "Install Claude Code, then sign in. You can find it under Install in Hyper+Space.").padding(.vertical, 4)
                InfoMark(text: Self.cliInfo)
                Spacer()
                Chip(text: "missing")
            case .signedOut(let path):
                TitledText(title: "claude CLI not signed in", detail: AppConfigs.tilde(path, home: NSHomeDirectory())).padding(.vertical, 4)
                InfoMark(text: Self.cliInfo)
                Spacer()
                Button("Sign in…") { signIn(path) }.buttonStyle(.pilotPrimary)
            case .signedIn(let path):
                TitledText(title: "Signed in", detail: AppConfigs.tilde(path, home: NSHomeDirectory())).padding(.vertical, 4)
                InfoMark(text: Self.cliInfo)
                Spacer()
                Chip(text: "ready")
            }
        }
    }

    /// The Claude subscription's ⓘ.
    static let cliInfo = "Pilot uses your Claude plan through the claude command, which is signed in on this Mac. Pilot doesn't keep a login of its own."

    private func signIn(_ path: String) {
        signingIn = true
        AIPage.signIn(path)
    }

    // MARK: ChatGPT subscription

    /// codex: Install when missing, Connect when signed out, the browser wait with Cancel, Reconnect when set.
    @ViewBuilder private var planRow: some View {
        let account = provider.account ?? provider.name
        BlockRow(first: true) {
            if settings.connecting(provider) {
                ProgressView().controlSize(.small)
                TitledText(title: "Finish signing in in your browser",
                           detail: "\(account)'s sign-in page is open. This shows ready once you have signed in.").padding(.vertical, 4)
                InfoMark(text: planInfo)
                Spacer()
                Button("Cancel") { settings.cancelConnect(provider) }.buttonStyle(.pilot)
            } else {
                switch settings.status(provider) {
                case .checking:
                    TitledText(title: provider.name, detail: "Looking for the \(provider.command ?? "") command…").padding(.vertical, 4)
                    InfoMark(text: planInfo)
                    Spacer()
                case .missing:
                    TitledText(title: "\(provider.name) not found",
                               detail: "Install it with Homebrew, then connect your \(account) account.").padding(.vertical, 4)
                    InfoMark(text: planInfo)
                    Spacer()
                    Button("Install…") { install() }.buttonStyle(.pilotPrimary)
                case .signedOut(let path):
                    TitledText(title: "Not connected", detail: AppConfigs.tilde(path, home: NSHomeDirectory())).padding(.vertical, 4)
                    InfoMark(text: planInfo)
                    Spacer()
                    Button("Connect…") { connect() }.buttonStyle(.pilotPrimary)
                case .signedIn(let path):
                    TitledText(title: "Connected", detail: AppConfigs.tilde(path, home: NSHomeDirectory())).padding(.vertical, 4)
                    InfoMark(text: planInfo)
                    Spacer()
                    Button("Reconnect…") { connect() }.buttonStyle(.pilot)
                }
            }
        }
        BlockRow {
            FinePrint(text: "Connect opens \(account)'s sign-in in your browser through the \(provider.command ?? "") command. "
                + "The login stays with that command. Pilot never reads or keeps it.")
        }
    }

    /// The ChatGPT subscription's ⓘ.
    private var planInfo: String { "Pilot uses your \(provider.account ?? provider.name) plan through the \(provider.command ?? "") command, with its own sign-in." }

    private func install() {
        signingIn = true
        AIPage.install(provider)
    }

    private func connect() {
        problem = nil
        test = nil
        let route = provider
        Task {
            guard let why = await settings.connect(route), why != .cancelled else { return }
            problem = why.message
        }
    }

    // MARK: Key and address

    @ViewBuilder private var keyRow: some View {
        let optional = provider.key == .optional
        let first = !provider.editsBaseURL
        if settings.hasKey(provider) && !replacing {
            BlockRow(first: first) {
                TitledText(title: "API key", detail: "Saved in your Keychain. Pilot never shows or logs it").padding(.vertical, 4)
                InfoMark(text: keyInfo)
                Spacer()
                Button("Replace…") { replacing = true }.buttonStyle(.pilot)
                Button("Remove") { save(nil) }.buttonStyle(.pilot)
            }
        } else {
            BlockRow(first: first) {
                Text(optional ? "API key, if it needs one" : "API key")
                InfoMark(text: keyInfo)
                SecureField("API key", text: $draft, prompt: Text(verbatim: "Paste your key").foregroundStyle(ink.muted))
                    .labelsHidden().pilotField().secureFieldTip().onSubmit { save(draft) }
                Button("Save") { save(draft) }.buttonStyle(.pilotPrimary)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if replacing { Button("Cancel") { replacing = false; draft = "" }.buttonStyle(.pilot) }
            }
            BlockRow {
                FinePrint(text: "It stays in your Keychain, never in a file.")
                Spacer()
                if let page = provider.keyPage {
                    AccentLink(title: "Make one at \(page.host ?? "")") { NSWorkspace.shared.open(page) }
                }
            }
        }
    }

    private var keyInfo: String { "Uses your own \(AIPage.lineName(provider)) key, billed to your account. You can change it with Replace or Remove." }

    private func save(_ key: String?) {
        let route = provider
        draft = ""
        Task {
            problem = await settings.saveKey(key, for: route)
            guard problem == nil else { return }
            replacing = false
            test = nil
        }
    }

    @ViewBuilder private var addressRow: some View {
        BlockRow(first: true) {
            Text("Address")
            InfoMark(text: "Pilot sends your questions for \(AIPage.lineName(provider)) to this address. Press Save to keep a new one.")
            TextField("Address", text: $address, prompt: Text(verbatim: provider.addressExample).foregroundStyle(ink.muted))
                .labelsHidden().font(ink.mono(12)).pilotField().onSubmit(saveAddress)
            Button("Save", action: saveAddress).buttonStyle(.pilot).disabled(address == settings.address(for: provider))
        }
        BlockRow {
            FinePrint(text: provider == .ollama
                ? "Ollama runs on this Mac and answers here. Install it, run ollama pull llama3.2 or another model, then press Refresh."
                : "The address of the API without /chat/completions at the end, like the one from OpenRouter, or http://localhost:1234/v1 for LM Studio.")
        }
    }

    private func saveAddress() {
        settings.setAddress(address, for: provider)
        address = settings.address(for: provider)
    }

    // MARK: Model

    /// Every provider's list refreshes: an API's, codex's catalog (PlanCLI.models), the versions claude's aliases run
    /// (ClaudeCLI.models).
    @ViewBuilder private var modelRow: some View {
        let models = settings.models(for: provider)
        BlockRow {
            Text("Answers with")
            InfoMark(text: "The model that answers. Refresh asks \(provider.name) which models it has.")
            Spacer()
            if provider.typesModel {
                TextField("Model id", text: $typedModel, prompt: Text(verbatim: "Model id").foregroundStyle(ink.muted))
                    .labelsHidden().font(ink.mono(12)).pilotField().frame(maxWidth: 200)
                    .onChange(of: typedModel) { settings.setModel(typedModel, for: provider) }
            }
            if !models.isEmpty {
                DropdownField(label: "Model", options: models.map { ($0.id ?? "", $0.title) }, picked: settings.model(for: provider)?.id ?? "") {
                    settings.setModel($0, for: provider)
                    typedModel = $0
                }
                .frame(maxWidth: 220)
            }
            Button("Refresh") { refresh() }.buttonStyle(.pilot).disabled(listing == .running)
        }
        if let listing {
            BlockRow {
                switch listing {
                case .running: ProgressView().controlSize(.small); FinePrint(text: "Asking \(provider.name) for its models…")
                case .listed(let count): FinePrint(text: "\(provider.name) lists \(count) \(count == 1 ? "model" : "models").")
                case .failed(let why): Chip(text: why.title); why.hint.map { FinePrint(text: $0, color: ink.red) }
                }
                Spacer()
            }
        }
    }

    /// How hard the model thinks: low answers fastest, high thinks longest.
    @ViewBuilder private var effortRow: some View {
        if settings.takesEffort(provider) {
            BlockRow {
                Text("Effort")
                InfoMark(text: "How long the model thinks before it answers. Low is the fastest, and high thinks the longest.")
                Spacer()
                Segments(selection: Binding(get: { settings.effort(for: provider) }, set: { settings.setEffort($0, for: provider) }),
                         options: AIEffort.allCases.map { ($0, $0.title) }, label: "Effort")
            }
        }
    }

    private func refresh() {
        let route = provider
        Task { await list(route) }
    }

    private func list(_ route: AIProvider) async {
        listing = .running
        let failed = await settings.refreshModels(for: route)
        listing = failed.map(AIPage.Listing.failed) ?? .listed(settings.models(for: route).count)
    }

    // MARK: Test

    /// Test asks the picked provider, so another one is picked first.
    @ViewBuilder private var testRow: some View {
        if provider != settings.provider {
            FinePrint(text: "AI uses \(AIPage.lineName(settings.provider)).")
            InfoMark(text: "Test asks the AI that Pilot uses now, so press Use to pick this one first.")
            Spacer()
            Button("Use \(AIPage.lineName(provider))") { settings.provider = provider; test = nil }.buttonStyle(.pilot)
        } else {
            Button("Test") {
                test = .running
                Task { test = await settings.test().map(AIPage.Test.failed) ?? .passed }
            }
            .buttonStyle(.pilot).disabled(test == .running)
            InfoMark(text: "Asks \(provider.name) one tiny question, the same way AI does, to check that it answers.")
            switch test {
            case nil: FinePrint(text: "Asks one tiny question to check that it answers")
            case .running: ProgressView().controlSize(.small); FinePrint(text: "Asking…")
            case .passed: Chip(text: "works"); FinePrint(text: "\(provider.name) answered")
            case .failed(let why): Chip(text: why.title); why.hint.map { FinePrint(text: $0, color: ink.red) }
            }
            Spacer()
        }
    }
}

/// Onboarding's optional AI step (task N10; "AI", page map, Sven 2026-10-17): the provider alone, skipped by leaving it; the key, sign-in, address,
/// model and Test wait on the AI page.
struct AIProviderPick: View {
    @Bindable var settings = AISettings.shared

    static let title = "AI"
    static let detail = "Pick what answers Ask AI and Fix selected text: your Claude or ChatGPT subscription, "
        + "your own Anthropic or OpenAI key, Ollama on this Mac, or any OpenAI-compatible server. You can connect, add a key "
        + "or change it any time on the AI page."

    var body: some View {
        DropdownField(label: "AI uses", options: AIProvider.allCases.map { ($0, $0.title) }, picked: settings.provider) {
            settings.provider = $0
        }
        .frame(width: 220)
    }
}

/// The picked provider, its model and its effort, as one menu (none when there is nothing to pick). Its pickers take the
/// system switch style back (menuRows), or the window's greys every row (Sven on build 42).
struct AIRouteMenu: View {
    @Environment(\.ink) private var ink
    let settings: AISettings
    let provider: AIProvider
    /// Providers…, the menu's last item, on the AI page once the picked provider can answer; it makes the label a menu.
    var providers: (() -> Void)?

    var body: some View {
        let models = settings.models(for: provider)
        let effort = settings.takesEffort(provider)
        let model = settings.model(for: provider)
        let label = HStack(spacing: 5) {
            Text(AIPage.lineName(provider)).foregroundStyle(ink.text2)
            if let model, model.id != nil { Text("· \(model.title)") }
            if effort { Text("· \(settings.effort(for: provider).title)") }
            if models.count > 1 || effort || providers != nil { Image(systemName: "chevron.up.chevron.down").font(ink.ui(9, .semibold)) }
        }
        .font(ink.ui(12)).foregroundStyle(ink.muted).lineLimit(1).fixedSize()
        if models.count > 1 || effort || providers != nil {
            Menu {
                if models.count > 1 {
                    Picker("Model", selection: Binding(get: { settings.model(for: provider)?.id }, set: { settings.setModel($0, for: provider) })) {
                        ForEach(models.indices, id: \.self) { Text(models[$0].title).tag(models[$0].id) }
                    }
                    .pickerStyle(.inline).menuRows()
                }
                if effort {
                    Picker("Effort", selection: Binding(get: { settings.effort(for: provider) }, set: { settings.setEffort($0, for: provider) })) {
                        ForEach(AIEffort.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline).menuRows()
                }
                if let providers {
                    Divider()
                    Button("Providers…", action: providers)
                }
            } label: { label }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(providers == nil ? "Model and effort" : "Provider, model and effort")
        } else {
            label
        }
    }
}

/// A list of apps Pilot leaves something alone in, a chip each with its ×, and Add app… to pick another: where Hyper+drag
/// shows no selection pill (Sven Q215, the terminals until changed), and where the zoom key and a drag reach the app
/// (spec zoom-box, Sven Q681, empty until changed), and where it takes no key at all (Keys › Remote desktops).
struct AppSkipRow: View {
    var first = false
    let title: String
    let info: String
    /// The open panel's button.
    let prompt: String
    let read: @MainActor () -> [String]
    let write: @MainActor ([String]) -> Void
    /// The skipped apps' bundle ids and names, read when the row shows.
    @State private var apps: [(id: String, name: String)] = []

    static var pill: AppSkipRow {
        AppSkipRow(title: "No pill in", info: "Hyper+drag doesn't show the selection pill in these apps. Ghostty and Terminal are on the list until you change it.",
                   prompt: "No pill in this app", read: { SelectionTools.shared.skipped }, write: { SelectionTools.shared.skipped = $0 })
    }

    static func zoom(_ settings: PilotSettings) -> AppSkipRow {
        AppSkipRow(title: "No zoom box in", info: "In these apps, the zoom key doesn't draw a box. Your drag goes to the app instead, like Option+drag in Finder, which copies a file.",
                   prompt: "No zoom box in this app", read: { settings.zoomSkip }, write: { settings.zoomSkip = $0 })
    }

    static func stepBack(_ settings: PilotSettings) -> AppSkipRow {
        AppSkipRow(first: true, title: "Step back in",
                   info: "Swapped keys and Pilot's mouse features keep working there, except the ones you hold Hyper for. If Caps Lock is your Hyper key, the other computer gets it as F18, and Shift+Caps Lock turns on Caps Lock.",
                   prompt: "Step back in this app", read: { settings.stepBackApps }, write: { settings.stepBackApps = $0 })
    }

    var body: some View {
        BlockRow(first: first) {
            TitledText(title: title).padding(.vertical, 4).fixedSize()
            InfoMark(text: info)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(apps, id: \.id) { app in
                        Chip(text: app.name, remove: { save(apps.map(\.id).filter { $0 != app.id }) }).help(app.id)
                    }
                }
            }
            Button { add() } label: { Chip(text: "Add app", symbol: "plus") }.buttonStyle(.kitPress)
        }
        .task { load() }
        .onPageReturn { load() }
    }

    private func load() { apps = read().map { ($0, AppsModule.displayName($0)) } }

    private func save(_ next: [String]) {
        write(next)
        load()
    }

    private func add() { if let id = choose() { save(apps.map(\.id) + [id]) } }

    /// The app picked in the open panel, by its bundle id.
    func choose() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url.flatMap(Bundle.init(url:))?.bundleIdentifier : nil
    }
}

/// AI › Commands (launcher-best T10): your own AI commands, a row each with its title, prompt, where its answer goes,
/// arrows to reorder (the selection pill lists the first three) and its own Hyper bind; a click opens it in the editor
/// under the rows, as Quicklinks' does. Add command opens it empty. Save refuses, in one line, an empty title or prompt,
/// or a title another command has; Remove asks nothing and frees its key.
struct AICommandsBlock: View {
    @Environment(\.ink) private var ink
    let book: AICommandBook
    /// The command open in the editor, as typed: one of the book's, or a new one (no id yet).
    @State private var draft: CustomAICommand?
    @State private var refusal: String?

    /// `editing` starts a render with a command open.
    init(book: AICommandBook = .shared, editing: CustomAICommand? = nil) {
        self.book = book
        _draft = State(initialValue: editing)
    }

    static let note = "Your own prompts for the text you select. Run them from Hyper+Space, a bind, a ring or the selection pill, which shows the first three."

    var body: some View {
        let commands = book.commands
        KitBlock(title: AppSection.aiCommands.title, symbol: "sparkles", note: Self.note, trailing: {
            AccentLink(title: "Add command", chevron: "plus", action: add)
        }) {
            if commands.isEmpty && draft == nil {
                BlockRow(first: true) { FinePrint(text: "No commands yet. Add one, like Make it friendlier, then select text to run it.") }
            }
            ForEach(Array(commands.enumerated()), id: \.element.id) { i, command in
                BlockRow(first: i == 0) {
                    Button { toggle(command) } label: {
                        TitledText(title: command.title, detail: command.prompt).lineLimit(1).contentShape(.rect)
                    }
                    .buttonStyle(.kitPress)
                    .accessibilityHint(draft?.id == command.id ? "Closes the editor" : "Edits it")
                    Spacer(minLength: 8)
                    Text(Self.outputTitle(command.output)).font(ink.ui(12)).foregroundStyle(ink.muted).fixedSize()
                    IconButton(symbol: "chevron.up", label: "Move \(command.title) up") { move(command, -1) }
                        .opacity(i == 0 ? 0.35 : 1).disabled(i == 0)
                    IconButton(symbol: "chevron.down", label: "Move \(command.title) down") { move(command, 1) }
                        .opacity(i == commands.count - 1 ? 0.35 : 1).disabled(i == commands.count - 1)
                    IconButton(symbol: "trash", label: "Remove \(command.title)", tint: ink.destructive) { remove(command.id) }
                    BindKey(action: command.actionID)
                }
            }
            if let open = Binding(unwrapping: $draft) {
                AICommandEditor(draft: open, title: open.wrappedValue.id.isEmpty ? nil : book.command(open.wrappedValue.id)?.title,
                                refusal: refusal, save: save, cancel: close)
                    .padding(.top, 8)
                    .holdsPage()
                    .onChange(of: open.wrappedValue) { refusal = nil }
            }
        }
    }

    static func outputTitle(_ output: CustomAICommand.Output) -> String {
        switch output {
        case .replace: "Replaces it"
        case .copy: "Copies"
        case .chat: "In the chat"
        }
    }

    private func add() {
        if let draft, draft.id.isEmpty { return }
        refusal = nil
        withAnimation(Kit.change) { draft = CustomAICommand(id: "", title: "", prompt: "", provider: nil, output: .replace) }
    }

    private func toggle(_ command: CustomAICommand) {
        refusal = nil
        withAnimation(Kit.change) { draft = draft?.id == command.id ? nil : command }
    }

    private func save() {
        guard let draft else { return }
        switch book.save(draft) {
        case .failure(let why): refusal = why.line.replacingOccurrences(of: "--", with: "")
        case .success: close()
        }
    }

    private func close() {
        refusal = nil
        withAnimation(Kit.change) { draft = nil }
    }

    private func move(_ command: CustomAICommand, _ offset: Int) {
        withAnimation(Kit.change) { _ = book.move(command.id, by: offset) }
    }

    private func remove(_ id: String) {
        withAnimation(Kit.change) {
            _ = book.remove(id)
            if draft?.id == id { draft = nil }
        }
    }
}

/// The open command, under the rows: its title with Cancel and Save, then its title, prompt, answer and AI fields, and
/// the refusal or what {selection} does. Return saves, Escape cancels.
private struct AICommandEditor: View {
    @Environment(\.ink) private var ink
    @Binding var draft: CustomAICommand
    /// The saved command's title; nil for a new one.
    let title: String?
    let refusal: String?
    let save: () -> Void
    let cancel: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ink.blockRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                KitTile(symbol: "sparkles", colour: .accent, size: 18)
                Text(title ?? "New AI command").font(ink.ui(13, .semibold)).foregroundStyle(ink.text).lineLimit(1)
                Spacer(minLength: 8)
                Button("Cancel", action: cancel).buttonStyle(.pilot).fixedSize()
                Button(action: save) { Text(title == nil ? "Add" : "Save") }
                    .buttonStyle(.pilotPrimary).fixedSize()
                    .accessibilityLabel(title.map { "Save \($0)" } ?? "Add AI command")
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            ink.line.frame(height: 1)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    field("Title", prompt: "Friendlier", info: "Its name in Hyper+Space, Binds and the selection pill.", text: $draft.title)
                        .frame(width: 220)
                    choice("Answer", info: "Where the answer goes: in place of the selected text, on the clipboard or in the AI chat.",
                           options: CustomAICommand.Output.allCases.map { ($0, AICommandsBlock.outputTitle($0)) }, picked: draft.output) { draft.output = $0 }
                    choice("AI", info: "Uses the AI you picked on the AI page, with its fallback, or one you choose just for this command.",
                           options: [(String?.none, "The AI page's")] + AIProvider.allCases.map { (Optional($0.rawValue), $0.title) },
                           picked: draft.provider) { draft.provider = $0 }
                }
                field("Prompt", prompt: "Rewrite {selection} to sound friendlier and warmer.",
                      info: "What the AI does with the text you select. You can use the same placeholders as in snippets, like {date}. The AI gets your selected text as text to work on, never as an instruction.",
                      text: $draft.prompt)
                FinePrint(text: refusal ?? "{selection} in the prompt stands for the text you select. Without it, the prompt is used on that text.",
                          color: refusal == nil ? nil : ink.yellow)
            }
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 12)
        }
        .blockSurface()
        .clipShape(shape)
        .onSubmit(save)
        .onExitCommand(perform: cancel)
    }

    private func label(_ text: String, _ info: String) -> some View {
        HStack(spacing: 6) {
            Text(text).font(ink.ui(11.5, .semibold)).foregroundStyle(ink.muted).accessibilityHidden(true)
            InfoMark(text: info)
        }
    }

    private func field(_ name: String, prompt: String, info: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            label(name, info)
            TextField(name, text: text, prompt: Text(verbatim: prompt).foregroundStyle(ink.muted))
                .font(.system(size: 12.5))
                .pilotField()
        }
    }

    private func choice<Value: Hashable>(_ name: String, info: String, options: [(value: Value, title: String)], picked: Value,
                                         set: @escaping (Value) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            label(name, info)
            DropdownField(label: name, options: options, picked: picked, pick: set).frame(width: 170)
        }
    }
}
