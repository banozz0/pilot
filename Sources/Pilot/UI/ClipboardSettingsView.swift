import AppKit
import Clipboard
import PilotCore
import SwiftUI
import UniformTypeIdentifiers

/// Clipboard (story 89; on the kit, card agent-bo-95422898, design round 4 section 7), one page again (Sven, 2026-11-23:
/// "the ones in more should be just in the normal clipboard page"): the newest copies,
/// small, with the app each came from; how long to keep, Save images and the panel's key; then the apps never recorded,
/// card numbers and keys that expire, what Return does and the sort, the tags, and Clear history.
struct ClipboardSettingsView: View {
    @Environment(\.ink) private var ink
    @Environment(Engine.self) private var engine
    let history: ClipboardHistory
    @State private var settings: ClipboardSettings
    @State private var tags: [ClipTag]
    @State private var confirmingClear = false

    private static let dayChoices: [Int?] = [1, 7, 30, 90, 365, nil]

    init(history: ClipboardHistory = .shared) {
        self.history = history
        _settings = State(initialValue: history.settings)
        _tags = State(initialValue: history.tags())
    }

    static let intro = "Pilot keeps what you copy here and leaves out anything an app marks as secret."
    static let introInfo = "Password managers can mark what you copy as secret, and Pilot never stores those copies. A password you copy from a note isn't marked, so Pilot can keep it."

    /// The newest copies Recent shows: one short row of them (Sven, pages round 4: "make the recent part in front small");
    /// three, as the 780 pt panel fits three cards to a row and a fourth went to a row of its own (pilot-ui-redesign T17).
    static let recentShown = 3

    var body: some View {
        page
        // A sort changed in the panel while this page is open: take it, so a later edit here does not undo it.
        .onChange(of: history.settings.order) { settings.order = history.settings.order }
        .onChange(of: settings) {
            if settings.keepCount < 1 { settings.keepCount = 1; return }
            let minutes = ClipboardSettings.secretMinuteRange
            if !minutes.contains(settings.secretMinutes) { settings.secretMinutes = min(max(settings.secretMinutes, minutes.lowerBound), minutes.upperBound); return }
            history.apply(settings)
        }
        // The settings process reads the main app's tags as the page shows (RemoteClipboard).
        .task { if PilotFolder.readOnly { await RemoteClipboard.shared.refresh(); tags = history.tags() } }
        .confirmationDialog("Clear clipboard history?", isPresented: $confirmingClear) {
            Button("Clear history", role: .destructive) { history.clear() }
        } message: {
            Text("This deletes everything except your pinned items.")
        }
    }

    /// The page: the newest copies and how long to keep them, then the apps never recorded, the secrets that expire, the
    /// panel's Return and sort, Hyper in password fields, the tags, and Clear history, each a place a link or the search scrolls to.
    private var page: some View {
        let kept = history.recent()
        return KitLanding {
            KitPage(intro: Self.intro, info: Self.introInfo) {
                KitBlock(title: "Recent", symbol: "clock") {
                    Text(kept.isEmpty ? "" : "\(kept.count) kept").font(ink.mono(11.5)).foregroundStyle(ink.muted)
                } content: { recent(kept.prefix(Self.recentShown)) }
                keepBlock
                neverBlock.id(AppSection.clipNever)
                KitBlock(title: AppSection.clipExpire.title, symbol: "creditcard") { expire }.id(AppSection.clipExpire)
                KitBlock(title: AppSection.clipPanel.title, symbol: "doc.on.clipboard") { panel }.id(AppSection.clipPanel)
                KitBlock(title: AppSection.passwordFields.title, symbol: "lock") { passwordFields }.id(AppSection.passwordFields)
                KitBlock(title: AppSection.clipTags.title, symbol: "tag") { tagRows }.id(AppSection.clipTags)
                clear.padding(.top, 16)
            }
        }
    }

    // MARK: Kept

    private var keepBlock: some View {
        KitBlock(title: "Keep", symbol: "clock.arrow.circlepath") { keep }
    }

    private var neverBlock: some View {
        KitBlock(title: "Never record from", symbol: "nosign", fill: true) {
            Text("\(settings.ignoredApps.count)").font(ink.mono(11)).foregroundStyle(ink.muted)
        } content: {
            never
        }
    }

    @ViewBuilder private var keep: some View {
        BlockRow(first: true) {
            Text("Keep the last")
            InfoMark(text: "When the history is full, or an item gets too old, the oldest items are deleted. Pinned items always stay and don't count towards the limit.")
            Spacer()
            TextField("Items", value: $settings.keepCount, format: .number).labelsHidden()
                .multilineTextAlignment(.trailing).font(ink.mono(12)).pilotField().frame(width: 70)
            Text("items, for").foregroundStyle(ink.muted)
            Picker("Days", selection: $settings.keepDays) {
                ForEach(Self.dayChoices, id: \.self) { Text(Self.label(days: $0)).tag($0) }
            }
            .labelsHidden().fixedSize()
        }
        .landingRing("clipboard.keepDays").landingRing("clipboard.keepCount")
        BlockRow { Toggle("Save images", isOn: $settings.saveImages).toggleStyle(.pilotSwitchRow(info: "Keeps copied images in your clipboard history. When this is off, images are left out and everything else is still kept.")) }
            .landingRing("clipboard.saveImages")
        // Changed on the Binds screen.
        BlockRow {
            Text("Open with")
            InfoMark(text: "This key opens the clipboard panel. You can change it on the Binds page.")
            Spacer()
            BindKey(action: "apps.clipboard")
        }
    }

    /// Card numbers and keys (P65): a copied one leaves the history on its own.
    @ViewBuilder private var expire: some View {
        BlockRow(first: true) {
            Toggle("Expire card numbers and keys", isOn: $settings.expireSecrets)
                .toggleStyle(.pilotSwitchRow(info: "When you copy a card number or an API key, Pilot deletes it from the history after the time you set below. Pinned ones stay. When this is off, they're kept like anything else you copy."))
        }
        .landingRing("clipboard.expireSecrets")
        if settings.expireSecrets {
            BlockRow {
                Text("Expire them after")
                Spacer()
                TextField("Minutes", value: $settings.secretMinutes, format: .number).labelsHidden()
                    .multilineTextAlignment(.trailing).font(ink.mono(12)).pilotField().frame(width: 50)
                Text("minutes").foregroundStyle(ink.muted)
            }
            .landingRing("clipboard.secretMinutes")
        }
    }

    @ViewBuilder private var never: some View {
        LongRows(count: settings.ignoredApps.count) { ForEach(Array(settings.ignoredApps.enumerated()), id: \.element) { i, id in
            let name = AppsModule.appName(id) ?? id
            BlockRow(first: i == 0) {
                AppLabel(name: name, bundle: id, size: 18).lineLimit(1)
                Spacer()
                Button { settings.ignoredApps.removeAll { $0 == id } } label: { Image(systemName: "xmark").font(ink.ui(10, .bold)) }
                    .buttonStyle(.plain).foregroundStyle(ink.muted).accessibilityLabel("Remove \(name)")
            }
        } }
        BlockRow(first: settings.ignoredApps.isEmpty) {
            if settings.ignoredApps.isEmpty { Text("Every app is recorded").foregroundStyle(ink.muted) }
            Spacer()
            InfoMark(text: "Pilot never keeps what you copy in the apps on this list. It's a good place for apps like password managers.")
            Button("Add app…", action: addApps).buttonStyle(.pilot)
        }
    }

    @ViewBuilder private var panel: some View {
        BlockRow(first: true) {
            Text("Return")
            InfoMark(text: "Choose what the Return key does with the item you select in the panel. ⌘C does the other one.")
            Spacer()
            Segments(selection: $settings.returnAction, options: [(.paste, "Paste"), (.copy, "Copy only")], label: "Return in the panel")
        }
        .landingRing("clipboard.returnAction")
        // Card agent-bo-95422783: ⌘S and ⇧⌘S in the panel change it too.
        BlockRow {
            Text("Sort by")
            InfoMark(text: "Choose the order of the items in the panel. You can also change it there: ⌘S picks the next order and ⇧⌘S reverses it.")
            Spacer()
            Picker("Sort by", selection: $settings.order.sort) {
                ForEach(ClipSort.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden().fixedSize()
            Text("Reversed").foregroundStyle(ink.text2)
            Toggle("Reversed", isOn: $settings.order.reversed).toggleStyle(.pilotSwitch)
        }
        .landingRing("clipboard.sortReversed").landingRing("clipboard.sort")
    }

    /// The Hyper key itself in a password field (Sven, 2026-12-16: "should be in clipboard settings though not in general");
    /// the engine's setting, so it works with the clipboard off too.
    private var passwordFields: some View {
        @Bindable var settings = engine.settings
        // Every Hyper key runs there but both Controls at once: the switch dims then and its line says so.
        let control = HyperAsControl(layerKeys: settings.layerKeys)
        return BlockRow(first: true) {
            TitledText(title: "Use Hyper in password fields",
                       detail: control.map { "Keeps your binds working while you're in a password field, except Option with a letter, digit or sign. The \($0.side == .leftControl ? "left" : "right") Control key works as Hyper there too." }
                           ?? "This doesn't work while both Control keys are set as Hyper. One of them has to stay a normal Control key.").padding(.vertical, 4)
            InfoMark(text: Self.passwordFieldsInfo, width: 440)
            Spacer()
            Toggle("Use Hyper in password fields", isOn: $settings.hyperInFields).toggleStyle(.pilotSwitch).disabled(control == nil)
        }
        .landingRing(PilotSettings.hyperInFieldsKey)
    }

    private static let passwordFieldsInfo = "Pilot can't see what you type in a password field, so your Hyper key doesn't work there.\n\nWhen this is on, your Hyper key acts as right Control while you're in the field, and macOS passes every Control shortcut to Pilot so your binds can run. If left Control is one of your Hyper keys, Pilot uses that instead. Your other binds with Command or Control work there too. Pilot still can't see anything you type.\n\nGood to know:\n• A bind with only Option, or Option and Shift, on a letter, digit or sign doesn't work there. macOS keeps those for typing, so Option+V types √. Use Hyper or Command instead.\n• Keys that type on their own or with Shift always go to the field.\n• If macOS has its own Control shortcut, like Control+Left Arrow, it may take that key before your Hyper bind.\n• A quick tap of Hyper is Escape there too, if you turned that on. It is instant while the launcher or the clipboard is open. Otherwise it takes up to about half a second, and it doesn't work right after a key you typed.\n• Now and then, a key you press with Hyper may reach the app as a normal Control shortcut.\n• Your other Control key works as usual. If its first shortcut does nothing, press it again.\n• If your Hyper key is Command, Option or Shift and you're holding it when the field opens, let go and press it again.\n• Tools that type Control shortcuts for you can't do that there.\n• Hyper won't work there if another tool changes your Hyper key or makes another key act as it.\n\nIf Pilot crashes in a password field, a small helper puts your keys back. If a key stays stuck as Control, open Pilot again."

    // Card agent-bo-95422782: made in the panel with ⌘T, renamed, recoloured and deleted here.
    @ViewBuilder private var tagRows: some View {
        if tags.isEmpty {
            BlockRow(first: true) { Text("You don't have any tags yet. To add one, select an item in the panel and press ⌘T.").foregroundStyle(ink.muted) }
        }
        ForEach($tags, id: \.id) { $tag in
            BlockRow(first: tag.id == tags.first?.id) {
                Menu {
                    ForEach(0..<ClipTag.colours, id: \.self) { index in
                        Button { tag.colour = index; history.editTag(tag) } label: {
                            Label("Colour \(index + 1)", systemImage: "circle.fill").foregroundStyle(ink.tag(index))
                        }
                    }
                } label: { Circle().fill(ink.tag(tag.colour)).frame(width: 12, height: 12) }
                .menuStyle(.button).buttonStyle(.plain).fixedSize()
                .accessibilityLabel("Colour of \(tag.name)")
                TextField("Name", text: $tag.name).labelsHidden().pilotField()
                    .onChange(of: tag.name) { if !ClipTag.name(tag.name).isEmpty { history.editTag(tag) } }
                    // Return shows the name as stored (spaces as dashes).
                    .onSubmit { tags = history.tags() }
                Button("Delete") {
                    history.deleteTag(tag.id)
                    tags = history.tags()
                }
                .buttonStyle(.pilot)
            }
        }
    }

    // MARK: Recent

    /// The newest copies as small cards, one row while they fit: the app each came from (its own icon), what it is, and
    /// when; the panel holds the rest.
    @ViewBuilder private func recent(_ clips: ArraySlice<StoredClip>) -> some View {
        if clips.isEmpty {
            Text("Nothing here yet. While Clipboard is on, the things you copy show up here, newest first.").font(ink.ui(12)).foregroundStyle(ink.muted)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
        } else {
            CardGrid(minimum: 150, spacing: 8, most: Self.recentShown, stretch: true) {
                ForEach(clips, id: \.id) { clip in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            AppGlyph(bundles: clip.sourceApp.map { [$0] } ?? [], symbol: clip.kind.symbol, colour: .neutral, size: 16)
                            Text(clip.sourceApp.flatMap(AppsModule.appName) ?? clip.kind.label).foregroundStyle(ink.text2).lineLimit(1)
                            Image(systemName: clip.kind.symbol).font(ink.ui(10)).help(clip.kind.label)
                            if clip.pinned { Image(systemName: "pin.fill").font(ink.ui(9)).foregroundStyle(ink.mark(ink.accentInk)) }
                            Spacer(minLength: 4)
                            Text(Self.ago(clip.copiedAt)).lineLimit(1)
                        }
                        .font(ink.ui(11)).foregroundStyle(ink.muted)
                        Text(clip.title.trimmingCharacters(in: .whitespacesAndNewlines)).font(ink.ui(12)).foregroundStyle(ink.text)
                            .lineLimit(1).truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .innerCard()
                }
            }
            .padding(.vertical, 8)
        }
    }

    private static let agoFormat: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    private static func ago(_ date: Date) -> String { agoFormat.localizedString(for: date, relativeTo: Date()) }

    private var clear: some View {
        HStack {
            Spacer()
            InfoMark(text: "Deletes everything except your pinned items. Pilot asks you to confirm first.")
            Button("Clear history…") { confirmingClear = true }.buttonStyle(.pilotDestructive)
        }
    }

    private func addApps() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for id in panel.urls.compactMap({ Bundle(url: $0)?.bundleIdentifier }) where !settings.ignoredApps.contains(id) {
            settings.ignoredApps.append(id)
        }
    }

    private static func label(days: Int?) -> String {
        switch days {
        case nil: "ever"
        case 1: "1 day"
        case 365: "1 year"
        case let n?: "\(n) days"
        }
    }
}
