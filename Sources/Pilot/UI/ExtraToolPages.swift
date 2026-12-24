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

    private struct SwitchRow: View {
        let title: String
        let info: String
        let key: String
        @Binding var isOn: Bool
        var body: some View { BlockRow { Toggle(title, isOn: $isOn).toggleStyle(.pilotSwitchRow(info: info)) }.landingRing(key) }
    }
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

    /// A row's title and its line.
    private struct Told: View {
        let title: String
        let detail: String
        var body: some View { TitledText(title: title, detail: detail).padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading) }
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
