import AppKit
import PilotCore
import SwiftUI

/// What AI › Setup asks for and shows on its own.
@MainActor @Observable
final class AISetupState {
    enum Popup: Identifiable {
        case account(AIProvider), command(CustomAICommand)
        var id: String {
            switch self {
            case .account(let route): "account." + route.rawValue
            case .command(let command): "command." + command.id
            }
        }
    }
    var popup: Popup?
    var test: AIPage.Test?
    private(set) var listing: AIPage.Listing?
    /// Why an account's sign-in did not work.
    private(set) var problems: [AIProvider: String] = [:]
    /// Sign in… or Install… opened a terminal: its account is asked again once Pilot is back in front.
    @ObservationIgnored private var signingIn: AIProvider?

    init(test: AIPage.Test? = nil) { self.test = test }

    /// Another account answers now.
    func changed() { (test, listing, problems) = (nil, nil, [:]) }

    func signIn(_ path: String) {
        signingIn = .claudeCode
        AIPage.signIn(path)
    }
    func install(_ route: AIProvider) {
        signingIn = route
        AIPage.install(route)
    }
    func connect(_ route: AIProvider, _ settings: AISettings) {
        problems[route] = nil
        Task {
            guard let why = await settings.connect(route), why != .cancelled else { return }
            problems[route] = why.message
        }
    }
    func cameBack(_ settings: AISettings) {
        guard let route = signingIn else { return }
        signingIn = nil
        Task { await settings.refreshCLI(route) }
    }

    func ask(_ settings: AISettings) {
        let route = settings.provider
        (test, listing) = (.running, nil)
        Task {
            let answer = await settings.test().map(AIPage.Test.failed) ?? .passed
            if settings.provider == route { test = answer }
        }
    }
    func list(_ settings: AISettings) async {
        let route = settings.provider
        (test, listing) = (nil, .running)
        let failed = await settings.refreshModels(for: route)
        if settings.provider == route { listing = failed.map(AIPage.Listing.failed) ?? .listed(settings.models(for: route).count) }
    }
    /// A command's models and the versions its aliases run, asked for once a launch, as soon as it is signed in; said only when asked for.
    func fill(_ settings: AISettings) async {
        let route = settings.provider
        if route.command != nil, settings.ready(route), !settings.asked.contains(route) { _ = await settings.refreshModels(for: route) }
    }
}

/// AI › Setup (page map, Sven 2026-10-17, Q210; the one that answers large since his pick of 2027-01-01, Q946): the account
/// that answers with its model, effort and fallback, the others beside it, then what it does with selected text, and how
/// the chat answers. A key, an address and a command are set in a popup. A new provider is a new AIProvider case: it lists itself here.
struct AISetupPage: View {
    @Environment(\.aiPageSources) private var sources
    @Environment(\.landingRing) private var ring
    let given: AISettings?
    private let book: AICommandBook
    @State private var state: AISetupState

    /// `settings`, `test` and `book` are the renders' seams; the app's page reads AISettings.shared.
    init(settings: AISettings? = nil, test: AIPage.Test? = nil, book: AICommandBook = .shared) {
        (given, self.book) = (settings, book)
        _state = State(initialValue: AISetupState(test: test))
    }

    /// What each row does, the ⓘ's words.
    enum Info {
        static let model = "The model that answers. Refresh asks which models there are."
        static let effort = "How long the model thinks before it answers. Low is the fastest, and high thinks the longest."
        static let askAI = "Opens the AI chat. You can also type ask and your question in Hyper+Space, and the answer shows in the menu."
        static let openChat = "Opens or closes the chat under the top bar, just as you left it."
        static let fix = "Rewrites the text you selected, in place. You can also pick Fix with Pilot in the right-click menu."
        static let about = "Opens a chat bubble on the text you selected. You can also pick Ask Pilot AI in the right-click menu."
        static let tools = "Hyper+drag over text shows Ask AI, Rewrite, Read aloud, Copy and Translate, plus Summarise if you have that extension. This key shows them at your pointer. Fix grammar, Make concise and the others under Rewrite change the text in place, and you can press Undo in the tip."
        static let reset = "If you don't use the chat for this long, it opens empty."
        static let style = "Blocks gives you the outcome in bold, then short blocks with labels. Plain short gives you one line and a few bullets. Detailed explains more. A change starts with your next new chat."
        static let calendar = "This turns on the first time you let the AI chat read your calendar, so it won't ask again. Turn it off to be asked every time. Other programs always have to ask."
        static func fallback(_ provider: AIProvider) -> String {
            "If \(provider.name) \(AIFallback.when), this AI answers that one request with its own model, and tells you so. Any other problem shows as an error."
        }
    }

    /// The account whose popup holds a setting, by its `pilot` name (`ai.model.codex`); nil for one on the page.
    static func account(of key: String) -> AIProvider? { key.hasPrefix("ai.") ? key.split(separator: ".").last.flatMap { AIProvider(rawValue: String($0)) } : nil }

    var body: some View {
        let settings = given ?? sources.settings()
        DrawnAISetupHost(settings: settings, book: book, state: state)
            .sheet(item: $state.popup) { popup in
                Group {
                    switch popup {
                    case .account(let route): AIAccountPopup(route: route, settings: settings, state: state)
                    case .command(let command): AICommandPopup(book: book, draft: command)
                    }
                }
                // Kept with its page, so what is half typed is there on the way back from another page. A search for another
                // account opens that one in its place, and a key half typed goes; a command stays (below).
                .holdsPage().pilotSheet()
            }
            .task(id: settings.provider) {
                await AIPage.refresh(settings)
                await state.fill(settings)
            }
            .onChange(of: settings.provider) { state.changed() }
            .onChange(of: ring, initial: true) {
                // Never in place of a command being written.
                if case .command = state.popup { return }
                if let route = ring.flatMap(Self.account) { state.popup = .account(route) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in state.cameBack(settings) }
            .onDisappear { state.popup = nil }
    }
}

/// One account's sign-in, key, address and model, and the button that makes it answer.
struct AIAccountPopup: View {
    @Environment(\.ink) private var ink
    let route: AIProvider
    let settings: AISettings, state: AISetupState

    var body: some View {
        SettingsPopup(title: AIPage.lineName(route), detail: route.detail, icon: AIPage.picture(route), size: CGSize(width: 600, height: 430)) { EmptyView() } content: {
            PopupCard(scrolls: true) { AIProviderSetup(route: route, settings: settings, state: state) }
        } foot: {
            if route == settings.provider { Text("\(AIPage.lineName(route)) answers now.").foregroundStyle(ink.muted) } else {
                Text("AI uses \(AIPage.lineName(settings.provider)).").foregroundStyle(ink.muted)
                Button("Use \(AIPage.lineName(route))") { settings.provider = route }.buttonStyle(.pilot)
            }
        }
    }
}
