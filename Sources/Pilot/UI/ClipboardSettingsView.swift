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

    static let intro = "What you copy is kept here; passwords never are."
    static let introInfo = "Anything an app marks as secret is never stored."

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
            Text("Every item goes except the pinned ones.")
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
            InfoMark(text: "Older items are deleted; pinned ones stay and never count.")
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
        BlockRow { Toggle("Save images", isOn: $settings.saveImages).toggleStyle(.pilotSwitchRow(info: "Off, a copied picture is left out of the history; text and files are still kept.")) }
            .landingRing("clipboard.saveImages")
        // Changed on the Binds screen.
        BlockRow {
            Text("Open with")
            InfoMark(text: "The key that opens the clipboard panel; change it on Binds.")
            Spacer()
            BindKey(action: "apps.clipboard")
        }
    }

    /// Card numbers and keys (P65): a copied one leaves the history on its own.
    @ViewBuilder private var expire: some View {
        BlockRow(first: true) {
            Toggle("Expire card numbers and keys", isOn: $settings.expireSecrets)
                .toggleStyle(.pilotSwitchRow(info: "A copied card number or API key leaves the history after the minutes below; a pinned one stays. Off, they are kept like any other copy."))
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
            InfoMark(text: "What you copy in an app on this list is never kept, as for a password manager.")
            Button("Add app…", action: addApps).buttonStyle(.pilot)
        }
    }

    @ViewBuilder private var panel: some View {
        BlockRow(first: true) {
            Text("Return")
            InfoMark(text: "What Return does in the panel; ⌘C does the other.")
            Spacer()
            Segments(selection: $settings.returnAction, options: [(.paste, "Paste"), (.copy, "Copy only")], label: "Return in the panel")
        }
        .landingRing("clipboard.returnAction")
        // Card agent-bo-95422783: ⌘S and ⇧⌘S in the panel change it too.
        BlockRow {
            Text("Sort by")
            InfoMark(text: "The order the panel lists items in; ⌘S and ⇧⌘S change it there too.")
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
                       detail: control.map { "Your binds keep working there, but not Option with a letter, digit or sign. A \($0.side == .leftControl ? "left" : "right") Control key acts as Hyper too." }
                           ?? "Hyper waits there while both Control keys are Hyper: one has to stay Control.").padding(.vertical, 4)
            InfoMark(text: Self.passwordFieldsInfo)
            Spacer()
            Toggle("Use Hyper in password fields", isOn: $settings.hyperInFields).toggleStyle(.pilotSwitch).disabled(control == nil)
        }
        .landingRing(PilotSettings.hyperInFieldsKey)
    }

    private static let passwordFieldsInfo = "macOS hides typing from Pilot in a password field, so Hyper waits there. On, Pilot sends every Hyper key you picked as right Control for that time (as left Control when that is a Hyper key) and asks macOS for every shortcut with Control, so a Hyper bind can run. Every other bind with Command or Control runs there too. One with Option alone, or Option and Shift, on a letter, digit or sign does not: macOS keeps those for typing, so Option+V types √ there. Use Hyper or Command for it. Keys that type on their own or with Shift always go to the field. Where macOS has a Control shortcut of its own, such as Control+Left Arrow, it may take that key with Hyper first. A quick tap of Hyper is Escape there too, if you switched that on: at once with the launcher or the clipboard open, else up to about half a second later, and not right after a key you typed. Pilot still sees nothing you type. Rarely, a key pressed with Hyper can still reach the app as a real Control shortcut. The other Control stays itself, though its first fast shortcut may do nothing: press it again. A Command, Option or Shift you already hold as the field opens is Hyper there once you let it go. A tool that types Control shortcuts for you loses them there. If Pilot crashes in a field, a small helper it started for that field puts the key back; if the key ever stays Control, open Pilot again. A Hyper key another tool remaps, or makes from another key, waits there."

    // Card agent-bo-95422782: made in the panel with ⌘T, renamed, recoloured and deleted here.
    @ViewBuilder private var tagRows: some View {
        if tags.isEmpty {
            BlockRow(first: true) { Text("No tags yet. In the panel, ⌘T tags the item.").foregroundStyle(ink.muted) }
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
            Text("Nothing copied yet: what you copy shows here, newest first.").font(ink.ui(12)).foregroundStyle(ink.muted)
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
            InfoMark(text: "Deletes every item but the pinned ones, after asking.")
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
