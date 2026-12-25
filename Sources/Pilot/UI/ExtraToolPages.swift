import AppKit
import PilotCore
import SwiftUI

/// The line an old place keeps for a tool that left for Extras (spec extras-page): it says so and opens the tool's page.
struct MovedToExtras: View {
    let tool: SmallTool

    var body: some View { KitBlock(title: tool.name, symbol: tool.symbol) { Row(tool: tool, first: true) } }

    /// The same line as a row of a block that stayed.
    struct Row: View {
        @Environment(\.ink) private var ink
        let tool: SmallTool
        var first = false

        var body: some View {
            BlockRow(first: first) {
                Text("\(tool.name) \(tool.isPlural ? "are" : "is") in Extras now").foregroundStyle(ink.text2)
                Spacer()
                Button("Open") { AppWindowController.shared.open(tool.place) }.buttonStyle(.pilot).accessibilityLabel("Open \(tool.name)")
            }
        }
    }
}

/// Extras › Cursor effects (Look › Cursor's last rows until spec extras-page): the trail, the three halos and their
/// colour. The keys stay `look.*`.
struct CursorEffectsPage: View {
    var look: Look = .shared
    var effects: CursorEffects = .shared

    enum Info {
        static let trail = "A fading line behind the pointer while it moves: Thread, Comet or Dots. It stays off while Reduce motion is on."
        static let ring = "A ring around the pointer that squeezes when you click. It hides once the pointer has been still for 3 seconds."
        static let ripple = "A ring that spreads out from each click. A right click uses the theme's second colour."
        static let spotlight = "Dims the screen around the pointer while you hold a key. It has no key until you set one."
        static let colour = "The colour of the trail, the ring and the ripple: the theme's, or one you pick."
    }

    var body: some View {
        @Bindable var effects = effects
        KitLanding {
            KitPage(intro: SmallTool.cursorEffects.what) {
                ExtraHead(tool: .cursorEffects)
                KitBlock(title: "Effects", symbol: SmallTool.cursorEffects.symbol) {
                    BlockRow(first: true) {
                        HStack(spacing: 6) { Text("Trail"); InfoMark(text: Info.trail) }.frame(maxWidth: .infinity, alignment: .leading)
                        Segments(selection: $effects.trail, options: CursorTrail.allCases.map { ($0, $0 == .off ? "No trail" : $0.title) }, label: "Cursor trail")
                    }
                    .landingRing("look.cursorTrail")
                    SwitchRow(title: "Ring", info: Info.ring, key: "look.cursorRing", isOn: $effects.ring)
                    SwitchRow(title: "Click ripple", info: Info.ripple, key: "look.cursorRipple", isOn: $effects.ripple)
                    SwitchRow(title: "Spotlight", info: Info.spotlight, key: "look.cursorSpotlight", isOn: $effects.spotlight)
                    if effects.spotlight {
                        BlockRow { Text("Spotlight's key").frame(maxWidth: .infinity, alignment: .leading); BindKey(action: CursorEffects.spotlightID) }
                    }
                    BlockRow {
                        HStack(spacing: 6) { Text("Colour"); InfoMark(text: Info.colour) }.frame(maxWidth: .infinity, alignment: .leading)
                        ColourChoicePicker(choice: $effects.colour, theme: ColourChoicePicker.effectTheme(look.themeID, resolved: look.packAppearance),
                                           label: "Effect colour")
                    }
                    .landingRing("look.cursorEffectColour")
                }
            }
        }
    }
}

/// A switch of a tool's page, ringed as a link or a search lands on its setting.
struct SwitchRow: View {
    let title: String
    let info: String
    let key: String
    @Binding var isOn: Bool
    var body: some View { BlockRow { Toggle(title, isOn: $isOn).toggleStyle(.pilotSwitchRow(info: info)) }.landingRing(key) }
}

/// Extras › Canvas: its two keys, a new one, and the folder they are kept in.
struct CanvasToolPage: View {
    @Environment(\.ink) private var ink
    @Environment(Engine.self) private var engine: Engine?
    /// Why New canvas did not open one.
    @State private var failure: String?

    var body: some View {
        KitPage(intro: SmallTool.canvas.what) {
            ExtraHead(tool: .canvas)
            KitBlock(title: "Your canvases", symbol: SmallTool.canvas.symbol) {
                BlockRow(first: true) {
                    Told(title: "New canvas", detail: failure ?? "Opens an endless page to draw on. It saves as you go.")
                    BindKey(action: CanvasLauncher.newID)
                    Button("New canvas") { Task { failure = await engine?.runFromPage(CanvasLauncher.newID) } }.buttonStyle(.pilot)
                }
                BlockRow {
                    Told(title: "Find a canvas", detail: "Lists your canvases in Hyper+Space, the pinned ones first.")
                    BindKey(action: CanvasLauncher.listID)
                }
                BlockRow {
                    Told(title: "Folder", detail: (CanvasStore.standardFolder.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)
                    // The folder is made with the first canvas: until then, Documents.
                    Button("Show in Finder") {
                        let folder = CanvasStore.standardFolder
                        NSWorkspace.shared.open(FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) ? folder : folder.deletingLastPathComponent())
                    }.buttonStyle(.pilot)
                }
            }
        }
    }
}

/// A row's title and its line.
struct Told: View {
    let title: String
    let detail: String
    var body: some View { TitledText(title: title, detail: detail).padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading) }
}

/// What a tool's actions do, a row each with its key.
private struct ActionRows: View {
    let rows: [(id: String, title: String)]

    var body: some View {
        ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
            BlockRow(first: i == 0) {
                Told(title: row.title, detail: Abilities.what(row.id, label: row.title))
                BindKey(action: row.id)
            }
        }
    }
}

/// Extras › Terminal drop: its key, and the terminal's download or Remove (General › Data's until spec extras-page).
struct TerminalDropPage: View {
    var body: some View {
        KitPage(intro: SmallTool.terminalDrop.what) {
            ExtraHead(tool: .terminalDrop)
            KitBlock(title: "Terminal drop", symbol: SmallTool.terminalDrop.symbol) {
                BlockRow(first: true) {
                    Text("Show or hide the terminal").frame(maxWidth: .infinity, alignment: .leading)
                    BindKey(action: TerminalDrop.actionID)
                }
                TerminalPackRow()
            }
        }
    }
}

/// Extras › Disk images: when it acts (Install's DMG install until spec extras-page).
struct DiskImagesPage: View {
    var body: some View {
        KitLanding {
            KitPage(intro: SmallTool.diskImages.what, info: DMGInstallBlock.info) {
                ExtraHead(tool: .diskImages)
                DMGInstallBlock()
            }
        }
    }
}

/// Extras › Zoom box (Captures' block until Q821): its key, and while it has one, what a zoom does and the apps where the
/// key and a drag reach the app. The drag key of Tiling › Mouse and motion is greyed among its choices.
struct ZoomBoxPage: View {
    @Environment(Engine.self) private var engine: Engine?

    /// What a zoom does once it is up (spec zoom-box-2 T5), shown while the zoom key is set.
    static let note = "While you're zoomed in, scroll to zoom in or out. Press Space to freeze the picture, then draw on it, add text, or press ⌘C to copy it or ⌘S to save it. On a frozen picture, press W or K for a white or black board."

    var body: some View {
        KitLanding {
            KitPage(intro: SmallTool.zoomBox.what) {
                ExtraHead(tool: .zoomBox)
                if let engine { block(engine.settings) }
            }
        }
    }

    private func block(_ settings: PilotSettings) -> some View {
        @Bindable var settings = settings
        return KitBlock(title: "Zoom box", symbol: SmallTool.zoomBox.symbol, note: settings.zoomModifier == .off ? nil : Self.note) {
            BlockRow(first: true) {
                MouseDragSection.keyRow($settings.zoomModifier, MouseDragSection.zoomLabel, tip: MouseDragSection.zoomTip,
                                        other: settings.dragModifier, zoom: true)
            }
            .landingRing(ZoomBoxKey.modifierKey)
            if settings.zoomModifier != .off { AppSkipRow.zoom(settings).landingRing(ZoomBoxKey.skipKey) }
        }
    }
}

/// Extras › Bitwarden (rows of Launcher › Abilities until Q821): what each action does with its key, then the passwords it makes.
struct BitwardenPage: View {
    private static let actions = [("apps.bitwardenFill", "Fill a login"), ("apps.bitwardenSearch", "Search your vault"),
                                  ("apps.generatePassword", "Generate a password"), ("apps.bitwardenGenerator", "Open the password generator"),
                                  ("apps.bitwardenLock", "Lock your vaults"), ("apps.bitwardenForget", "Forget the fill session")]

    var body: some View {
        KitLanding {
            KitPage(intro: SmallTool.bitwarden.what) {
                ExtraHead(tool: .bitwarden)
                KitBlock(title: "Bitwarden", symbol: SmallTool.bitwarden.symbol, note: missing) { ActionRows(rows: Self.actions) }
                KitBlock(title: "Generated passwords", symbol: "textformat.abc") { PasswordsBlock() }
            }
        }
    }

    private var missing: String? {
        AbilitySettings.shared.has(.bundle(Bitwarden.bundle)) ? nil : "The Bitwarden app isn't on this Mac. These work once you install it."
    }
}

/// Extras › lazygit (a row of Launcher › Abilities until Q821): its key and the folder it finds your repos in.
struct LazygitPage: View {
    var body: some View {
        KitLanding {
            KitPage(intro: SmallTool.lazygit.what) {
                ExtraHead(tool: .lazygit)
                KitBlock(title: "lazygit", symbol: SmallTool.lazygit.symbol, note: missing) {
                    ActionRows(rows: [("apps.lazygit", "Pick a repo")])
                    FoldersBlock(.repos)
                }
            }
        }
    }

    private var missing: String? {
        AbilitySettings.shared.has(.command("lazygit")) ? nil : "lazygit isn't on this Mac. This works once you install it."
    }
}
