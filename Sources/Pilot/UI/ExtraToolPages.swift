import AppKit
import PilotCore
import SwiftUI

/// A switch of a tool's page, ringed as a link or a search lands on its setting.
struct SwitchRow: View {
    let title: String
    let info: String
    let key: String
    @Binding var isOn: Bool
    var body: some View { BlockRow { Toggle(title, isOn: $isOn).toggleStyle(.pilotSwitchRow(info: info)) }.landingRing(key) }
}

/// Extras › Read aloud (Voice's until Sven, 2026-12-27): its key, speed, voices and pause media.
struct ReadAloudPage: View {
    var speech: ReadAloudSettings = .shared
    /// The voices it lists (SpeechVoice.shown) by language, read when the page first shows, never at launch, and again
    /// when a download lands.
    @State private var sections: (mine: [SpeechVoice.Section], rest: [SpeechVoice.Section]) = ([], [])

    var body: some View {
        KitPage {
            ExtraHead(tool: .readAloud)
            ReadAloudBlock(speech: speech, mine: sections.mine, rest: sections.rest)
        }
        .task(id: "\(speech.personal) \(speech.revision)") {
            let preferred = Locale.preferredLanguages
            sections = SpeechVoice.sections(SpeechVoice.listed(SpeechVoice.shown(speech.voices), preferred: preferred), preferred: preferred)
        }
    }
}

/// Extras › Canvas: its two keys, a new one, and the folder they are kept in.
struct CanvasToolPage: View {
    @Environment(\.ink) private var ink
    @Environment(Engine.self) private var engine: Engine?
    /// Why New canvas did not open one.
    @State private var failure: String?

    var body: some View {
        KitPage {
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

/// Extras › Terminal drop: its key, and the terminal's download or Remove (General › Data's until spec extras-page).
struct TerminalDropPage: View {
    var body: some View {
        KitPage {
            ExtraHead(tool: .terminalDrop)
            KitBlock {
                BlockRow(first: true) {
                    Text("Show or hide the terminal").frame(maxWidth: .infinity, alignment: .leading)
                    BindKey(action: TerminalDrop.actionID)
                }
                TerminalPackRow()
            }
        }
    }
}

/// Extras › DMG auto install: when it acts (Install's DMG install until spec extras-page).
struct DiskImagesPage: View {
    var body: some View {
        KitPage {
            ExtraHead(tool: .diskImages, info: DMGInstallBlock.info)
            DMGInstallBlock()
        }
    }
}

/// Extras › Finder cut and paste (a card on Files until Sven, 2027-01-01): how it works; its switch is the page's head.
struct FinderCutPage: View {
    var body: some View {
        KitPage {
            ExtraHead(tool: .finderCut)
            KitBlock {
                BlockRow(first: true) {
                    Told(title: "⌘X then ⌘V moves files", detail: "Select files in Finder and press ⌘X. Open another folder and press ⌘V to move them there. When you rename a file or type in the search field, both keys still edit text.")
                }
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
        KitPage {
            ExtraHead(tool: .zoomBox)
            if let engine { block(engine.settings) }
        }
    }

    private func block(_ settings: PilotSettings) -> some View {
        @Bindable var settings = settings
        return KitBlock(note: settings.zoomModifier == .off ? nil : Self.note) {
            BlockRow(first: true) {
                MouseDragSection.keyRow($settings.zoomModifier, MouseDragSection.zoomLabel, tip: MouseDragSection.zoomTip,
                                        other: settings.dragModifier, zoom: true)
            }
            .landingRing(ZoomBoxKey.modifierKey)
            if settings.zoomModifier != .off { AppSkipRow.zoom(settings).landingRing(ZoomBoxKey.skipKey) }
        }
    }
}

/// DMG auto install's own setting (spec dmg-install T5): when it acts; its switch is the page's head. Both are the settings
/// `pilot set` takes; in the settings process SettingsForwarder sends the change to the main app as that `set`.
struct DMGInstallBlock: View {
    static let info = "If a disk image holds one signed app, Pilot installs it by itself. The app goes into Applications, the image is ejected and goes to the Bin, and a tip offers to open the app. Pilot asks you first if there is a .pkg, more than one app, a licence or a password. It also asks if the app is running, comes from another developer, is an older version or fails a check."
    static let whenInfo = "With Once downloaded, Pilot watches your Downloads folder, and macOS asks you once to allow that. With Once opened, Pilot starts when you double-click a disk image."

    var body: some View {
        @Bindable var disk = DMGInstallSwitch.shared
        KitBlock {
            BlockRow(first: true) {
                HStack(spacing: 6) { Text("Install"); InfoMark(text: Self.whenInfo) }.frame(maxWidth: .infinity, alignment: .leading)
                Segments(selection: $disk.when, options: [(.download, "Once downloaded"), (.open, "Once opened")], label: "When Pilot installs a disk image")
            }
            .disabled(!disk.isOn).landingRing(DMGInstallSwitch.whenKey)
        }
    }
}

/// Terminal drop's download in Extras (T76; General › Data's until spec extras-page): Ghostty's pack on this Mac or not, with the model rows' Download, progress and
/// Cancel, or Remove.
struct TerminalPackRow: View {
    @State private var installed = false
    @State private var failure: String?

    var body: some View {
        let downloads = ExtrasDownloads.shared
        let state = downloads.terminal.flatMap { $0 == .ready ? nil : $0 } ?? (installed ? .ready : .absent)
        BlockRow {
            TitledText(title: "Terminal", detail: failure.map { "Not removed: \($0)" }
                ?? (installed ? "On this Mac. Hyper+T opens it" : "Pilot downloads Ghostty the first time you press Hyper+T")).padding(.vertical, 4)
            InfoMark(text: "Remove closes the terminal and deletes the download. Pilot gives its memory back when it quits.")
            Spacer()
            ModelStateControls(state: state, name: "the terminal", size: "\(TerminalPack.pin.megabytes) MB",
                               download: downloads.fetchTerminal, cancel: downloads.cancelTerminal) {
                Button("Remove") {
                    do { try TerminalDrop.shared.removePack(); failure = nil } catch { failure = error.localizedDescription }
                    installed = TerminalPack.isInstalled()
                }.buttonStyle(.pilot)
            }
        }
        .task { installed = TerminalPack.isInstalled() }
        .onChange(of: downloads.terminal) { _, now in if now == .ready || now == nil { installed = TerminalPack.isInstalled() } }
        ModelFailureRow(state: state)
    }
}
