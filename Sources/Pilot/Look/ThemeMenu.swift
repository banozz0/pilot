import Foundation
import PilotCore

/// Themes by name in Hyper+Space (ThemeSearch, spec launcher-themes-send-to T1): the themes `pilot theme list` lists, read
/// off the main thread as the menu opens, and what each row runs, which is Look's own Apply press.
@MainActor
enum ThemeMenu {
    /// What the open menu searches on each keystroke: the themes and Undo as it last read them (MenuPanel).
    static var shelf = ThemeSearch.Shelf()

    /// The theme on before the last theme press, "" for the default look; kept in Pilot's defaults, so Undo outlives a
    /// restart. ThemeCoordinator.press writes it, whoever pressed: Look, the catalogue or the menu.
    static let undoKey = "look.themeUndo"
    private static let defaults = UserDefaults.pilot()

    /// The themes `theme list` lists (the style's, none removed in Look) and what Undo would put back; empty when the
    /// theme system can't be read. Manifests alone, no picture header, and a pack that does not read is left out.
    static func read() async -> ThemeSearch.Shelf {
        guard let owner = try? ThemeCoordinator.production() else { return .init() }
        let store = owner.store, style = owner.style(), look = Look.shared
        // Off the main thread, which runs the key tap.
        let packs = await Task.detached(priority: .userInitiated) { ((try? store.ids()) ?? []).compactMap { try? store.pack($0) } }.value
        let themes = packs.filter { $0.compatible(with: style) && look.shows($0.id) }.map { ThemeSearch.Theme(id: $0.id, title: $0.title) }
        let undo: ThemeSearch.Undo? = defaults.string(forKey: undoKey).map { id in
            id.isEmpty ? .restore : .theme(packs.first { $0.id == id }?.title ?? PilotTheme.named(id)?.name ?? id)
        }
        return .init(themes: themes, undo: undo)
    }

    /// After a press changed the theme: `previous` is what Undo puts back, nil for the default look.
    static func remember(previous: String?) { defaults.set(previous ?? "", forKey: undoKey) }

    /// The rows' actions: `theme.apply:<id>` and `theme.undo`; nil for another id.
    static func dynamic(_ id: String) -> Action? {
        if id == ThemeSearch.undoAction {
            return Action(id: id, label: "Undo theme", module: .engine) { undo() }
        }
        guard let theme = ThemeSearch.theme(inAction: id) else { return nil }
        let title = shelf.themes.first { $0.id == theme }?.title ?? theme
        return Action(id: id, label: "Apply theme \(title)", module: .engine) { press { theme } }
    }

    /// Undo theme: the theme from before the last press, or Restore default; a tip when there is none.
    private static func undo() {
        guard defaults.string(forKey: undoKey) != nil else { return HUD.tip("No theme change to undo") }
        press { defaults.string(forKey: undoKey).flatMap { $0.isEmpty ? nil : $0 } }
    }

    /// Look's one press (plan and apply, no Allow, since you pressed it), its outcome in a tip as the catalogue's Apply
    /// shows it. A press while another runs goes after it, the newest alone (ThemeCoordinator.takeTurn).
    private static func press(_ pick: @escaping @MainActor () -> String?) {
        let look = Look.shared
        look.themePresses += 1
        Task {
            defer { look.themePresses -= 1 }
            do {
                var id: String?
                let result = try await ThemeCoordinator.production().press { id = pick(); return id }
                look.endTrial()
                tip(themeOutcomeText(result, steps: true), result) { [id] in press { id } }
            } catch where error as? ControlError == ThemeCoordinator.passedOver {
            } catch { HUD.tip("The theme was not applied: \(error)") }
        }
    }

    /// A press's outcome in a tip; one Ghostex did not take stays longer, with a button to press it again.
    static func tip(_ said: String, _ result: JSONValue, again: @escaping @MainActor () -> Void) {
        guard result.fields["ghostexLine"] != nil else { return HUD.tip(said) }
        HUD.tip(said, seconds: 8, action: .init(title: "Try again", run: again))
    }
}
