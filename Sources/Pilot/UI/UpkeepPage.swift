import PilotCore
import SwiftUI

/// Mac › Update & Clean (Sven 2026-10-20, was the top of Activity › Reports): Update and Clean themselves, each with its
/// last run and an Open report link to that run, then their Reports (ReportsBlock), where Open report goes (pages-fill,
/// Sven 2026-11-25). A run still in its terminal is read again every 2 s until it ends, so its last run and its report
/// follow it.
struct UpkeepPage: View {
    @Environment(\.ink) private var ink
    /// The running report's 2 s read stops while the page is kept hidden behind another (page-switch-3).
    @Environment(\.pageShown) private var shown
    var store = ReportStore.standard
    /// Mole is there for Clean to run (CleanModule.mole); a render says which.
    var mole = CleanModule.mole != nil
    /// Homebrew is there for Update to read and Mole to install through; a render says which.
    var homebrew = Helper.homebrew.path() != nil
    /// Opens a place in the window: Open report goes to `AppSection.reports`, which scrolls the page there.
    var go: (AppPlace) -> Void = { _ in }
    /// Nil until the first read, so the page never says "No run yet" while it reads.
    @State private var records: [RunRecord]?
    /// The run Reports opens, from its row or Open report; nil opens the newest.
    @Bindable private var pick = ReportPick.shared
    /// What the opened run printed.
    @State private var output = ""
    /// Bumped when a run begins, so the page follows it to its end.
    @State private var wake = 0
    /// What Clean would remove (W89): the kept preview's file list when there is one, else nil until Show list reads it.
    @State var cleanList: CleanList? = CleanModule.previewer.ready?.list

    static let intro = "Update previews upgrades and Clean what it would remove; each asks first."
    static let introInfo = "Clean lists what Mole would remove and moves only what you tick to the Trash; Clean all runs Mole's whole clean. Each run is kept under Reports with what it printed; the last \(ReportStore.keep) are kept."

    var body: some View {
        // Reports under Update and Clean and Clean's list, a place Open report lands on (pages-fill, Sven 2026-11-25: as
        // it is about the page).
        KitLanding {
            KitPage(intro: Self.intro, info: Self.introInfo) {
                start
                InstallListsBlock().id(AppSection.installLists)
                if let cleanList {
                    CleanListBlock(list: cleanList) { ids in
                        let outcome = await CleanModule.trash(ids, store: store)
                        self.cleanList = CleanModule.previewer.ready?.list
                        return outcome
                    }
                    .pageWide()
                }
                ReportsBlock(store: store, records: records, picked: $pick.id, output: output)
            }
        }
        .onChange(of: pick.id) { readOutput() }
        .task(id: shown ? wake : nil) {
            guard shown else { return }
            await reload()
            while records?.contains(where: { $0.end == .running }) == true {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                await reload()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ReportStore.began)) { _ in wake += 1 }
    }

    /// The runs and the opened one's output, read off the main thread (on it they held the page's first frame while a run's
    /// raw capture was cleaned up) and shown together. The output is read again only when the runs changed or it is still
    /// running, so a quiet 2 s read lays out nothing.
    private func reload() async {
        let store = store, known = records, picked = pick.id
        let (read, text) = await Task.detached {
            let read = store.list(), run = ReportsBlock.shown(read, picked: picked)
            return (read, read != known || run?.end == .running ? run.map { store.output($0.id) } ?? "" : nil)
        }.value
        guard !Task.isCancelled else { return }
        if read != records { records = read }
        // Another run opened meanwhile: its own output.
        if picked != pick.id { return readOutput() }
        if let text, text != output { output = text }
    }

    /// Assigned only when it changed.
    private func readOutput() {
        let text = ReportsBlock.shown(records, picked: pick.id).map { store.output($0.id) } ?? ""
        if text != output { output = text }
    }

    /// Update and Clean open their Hyper+Space branch, so the preview, the confirm and the run are the menu's own; Clean
    /// without Mole installs it through Install's confirm step, as the menu's Install Mole row does, with Homebrew in the
    /// same run when that is missing too (Q557).
    private var start: some View {
        // Its two rows as the block's own, so in a wide window Update and Clean stand side by side (wide-pages).
        KitBlock(title: "Update and Clean", symbol: "arrow.triangle.2.circlepath") {
            BlockRow(first: true) {
                starter(.update, line: "Previews every upgrade, version to version, then asks before it runs.") {
                    Button("Update…") { PilotMenu.shared.toggle(branch: .update) }.buttonStyle(.pilotPrimary)
                }
            }
            BlockRow {
                if mole {
                    let scanning = CleanModule.previewer.progress != nil
                    starter(.clean, line: scanning ? CleanMenu.waiting(CleanModule.previewer.progress)
                                : "Lists what Mole would remove, part by part; moves only what you tick to the Trash.") {
                        HStack(spacing: 6) {
                            Button("Clean all…") { PilotMenu.shared.toggle(branch: .clean) }.buttonStyle(.pilot)
                            Button(cleanList == nil ? "Show list" : "Scan again") { scan() }.buttonStyle(.pilotPrimary).disabled(scanning)
                        }
                    }
                } else {
                    starter(.clean, line: homebrew ? "Clean runs through Mole, which is not installed." : "Clean runs through Mole, which installs through Homebrew; neither is installed.") {
                        Button(homebrew ? "Install Mole…" : "Install Homebrew and Mole…") { CleanModule.pick(.install) }.buttonStyle(.pilot)
                    }
                }
            }
        }
    }

    /// Mole's preview, the kept one while fresh (Scan again drops it first), into the list block.
    private func scan() {
        if cleanList != nil { CleanModule.previewer.drop() }
        Task { cleanList = await CleanModule.previewer.preview(caller: "Update & Clean")?.list }
    }

    /// One of the two: its icon, name and what it does, its last run with a link to that report, and its button.
    private func starter<Action: View>(_ kind: RunReport.Kind, line: String, @ViewBuilder action: () -> Action) -> some View {
        let last = records?.first { $0.report.kind == kind }
        return HStack(spacing: 12) {
            IconTile(icon: ReportsBlock.icon(kind), size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind == .update ? "Update" : "Clean").font(ink.ui(13, .semibold)).foregroundStyle(ink.text)
                Text(line).font(ink.ui(11.5)).foregroundStyle(ink.muted).lineLimit(2)
                if let last {
                    HStack(spacing: 6) {
                        Text("Last run \(ReportsBlock.when(last.report.started)) · \(last.summary)").font(ink.ui(11.5)).foregroundStyle(ink.text2)
                        ReportsBlock.chip(last.end, ink: ink)
                        Button("Open report") { pick.id = last.id; go(AppPlace(.reports)) }.buttonStyle(.link).font(ink.ui(11.5))
                    }
                } else if records != nil {
                    Text("No run yet").font(ink.ui(11.5)).foregroundStyle(ink.text2)
                }
            }
            Spacer(minLength: 8)
            action()
        }
        .padding(.vertical, 8)
    }
}

/// The run Update & Clean's Reports opens, shared by the page's front and More (UpkeepPage.pick).
@MainActor @Observable final class ReportPick {
    static let shared = ReportPick()
    var id: String?
}

/// What Pilot lists, on Update & Clean (Install's front until the Apps area went): Update's self-updating casks (the Update
/// branch's).
struct InstallListsBlock: View {
    /// Update's self-updating casks switch (page map, Sven 2026-10-17), read once as the page opens: the setting sits in
    /// Pilot's defaults, which nothing observes.
    @State private var selfUpdating = Engine.shared?.settings.updateSelfUpdatingCasks ?? false

    /// The self-updating casks switch's words, the same as `pilot set update.selfUpdatingCasks` says them.
    static let selfUpdatingTitle = "Update lists casks that update themselves"

    var body: some View {
        KitBlock(title: AppSection.installLists.title, symbol: "list.star") {
            BlockRow(first: true) {
                Toggle(Self.selfUpdatingTitle, isOn: Binding(get: { selfUpdating }, set: { on in
                    selfUpdating = on
                    Engine.shared?.settings.updateSelfUpdatingCasks = on
                }))
                .toggleStyle(.pilotSwitchRow(info: "Apps such as Chrome or Zed update themselves; on, Hyper+Space › Update lists them too and updates them with Homebrew."))
            }
        }
    }
}
