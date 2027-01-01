import PilotCore
import SwiftUI

/// Mac › Update & Clean (Sven 2026-10-20, was the top of Activity › Reports; short since Sven, 2026-12-29, Q871): Update and
/// Clean side by side, the list Show list reads, then how many runs are kept, all of them in a popup (ReportsBlock), and
/// whether Update takes apps that update themselves. A run still in its terminal is read again every 2 s until it ends, so
/// its report follows it.
struct UpkeepPage: View {
    @Environment(\.ink) private var ink
    /// The running report's 2 s read stops while the page is kept hidden behind another (page-switch-3).
    @Environment(\.pageShown) private var shown
    var store = ReportStore.standard
    /// Mole is there for Clean to run (CleanModule.mole); a render says which.
    var mole = CleanModule.mole != nil
    /// Homebrew is there for Update to read and Mole to install through; a render says which.
    var homebrew = Helper.homebrew.path() != nil
    /// Nil until the first read, so the page never says "No run yet" while it reads.
    @State private var records: [RunRecord]?
    /// The run Reports opens, from its row or the menu's Reports; nil opens the newest.
    @Bindable private var pick = ReportPick.shared
    /// What the opened run printed.
    @State private var output = ""
    /// Bumped when a run begins, so the page follows it to its end.
    @State private var wake = 0
    /// What Clean would remove (W89): the kept preview's file list when there is one, else nil until Show list reads it.
    @State var cleanList: CleanList? = CleanModule.previewer.ready?.list

    /// Reports' popup is open.
    @State private var listed = false

    var body: some View {
        KitLanding {
            KitPage {
                KitBlock(fill: true) { update }
                KitBlock(fill: true) { clean }
                if let cleanList {
                    CleanListBlock(list: cleanList) { ids in
                        let outcome = await CleanModule.trash(ids, store: store)
                        self.cleanList = CleanModule.previewer.ready?.list
                        return outcome
                    }
                    .pageWide()
                }
                KitBlock(title: AppSection.reports.title, symbol: "clock.arrow.circlepath", trailing: {
                    HStack(spacing: 10) {
                        if let records { Text(records.count == 1 ? "1 run" : "\(records.count) runs") }
                        Button("Show all…") { listed = true }.buttonStyle(.pilot).disabled(records?.isEmpty != false).accessibilityLabel("Show all reports")
                    }
                }) { SelfUpdatingRow().id(AppSection.installLists) }
                .pageWide().id(AppSection.reports)
            }
        }
        .opensPopup($listed, place: .reports) {
            SettingsPopup(title: "Reports", size: CGSize(width: 960, height: 620)) {
                ScrollView { ReportsBlock(store: store, records: records, picked: $pick.id, output: output) }
            }
        }
        .onChange(of: pick.id) { readOutput() }
        .onChange(of: listed) { if listed { readOutput() } else { output = "" } }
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
    /// running, so a quiet 2 s read lays out nothing, and only while the popup shows it.
    private func reload() async {
        let store = store, known = records, picked = pick.id, listed = listed
        let (read, text) = await Task.detached {
            let read = store.list(), run = ReportsBlock.shown(read, picked: picked)
            return (read, listed && (read != known || run?.end == .running) ? run.map { store.output($0.id) } ?? "" : nil)
        }.value
        guard !Task.isCancelled else { return }
        if read != records { records = read }
        // Another run or the popup opened meanwhile: its own output.
        if picked != pick.id || listed != self.listed { return readOutput() }
        if let text, text != output { output = text }
    }

    /// While the popup shows it; assigned only when it changed.
    private func readOutput() {
        guard listed else { return }
        let text = ReportsBlock.shown(records, picked: pick.id).map { store.output($0.id) } ?? ""
        if text != output { output = text }
    }

    /// Update and Clean open their Hyper+Space branch, so the preview, the confirm and the run are the menu's own.
    private var update: some View {
        starter("Update", symbol: "arrow.triangle.2.circlepath", line: "Your apps, tools and macOS", running: running(.update)) {
            Button("Update…") { PilotMenu.shared.toggle(branch: .update) }.buttonStyle(.pilotPrimary)
                .help("Shows every upgrade first, then asks before it runs.")
        }
    }

    /// Clean without Mole installs it through Install's confirm step, as the menu's Install Mole row does, with Homebrew in
    /// the same run when that is missing too (Q557).
    @ViewBuilder private var clean: some View {
        if mole {
            let scanning = CleanModule.previewer.progress != nil
            starter("Clean", symbol: Self.wand, line: scanning ? CleanMenu.waiting(CleanModule.previewer.progress) : "Moves what you tick to the Trash", running: running(.clean)) {
                Button(cleanList == nil ? "Show list" : "Scan again") { scan() }.buttonStyle(.pilotPrimary).disabled(scanning)
                    .help("Lists what Clean would remove, part by part.")
                Button("Clean all…") { PilotMenu.shared.toggle(branch: .clean) }.buttonStyle(.pilot)
                    .help("Shows what goes first, then asks before it runs.")
            }
        } else {
            starter("Clean", symbol: Self.wand, line: homebrew ? "Clean runs through Mole, which is not installed." : "Clean runs through Mole, which installs through Homebrew. Neither is installed.") {
                Button(homebrew ? "Install Mole…" : "Install Homebrew and Mole…") { CleanModule.pick(.install) }.buttonStyle(.pilot)
            }
        }
    }

    private func running(_ kind: RunReport.Kind) -> Bool { records?.contains { $0.report.kind == kind && $0.end == .running } == true }

    private static let wand = "wand.and.sparkles"

    /// One of the two: its tile, its name and what it does, or that it runs now, over its buttons.
    private func starter(_ name: String, symbol: String, line: String, running: Bool = false, @ViewBuilder actions: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                KitTile(symbol: symbol, colour: .neutral, size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(ink.ui(13.5, .semibold)).foregroundStyle(ink.text).accessibilityAddTraits(.isHeader)
                    Text(running ? "Running in its terminal…" : line).font(ink.ui(12)).foregroundStyle(ink.text2).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) { actions() }
        }
        .padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Mole's preview, the kept one while fresh (Scan again drops it first), into the list block.
    private func scan() {
        if cleanList != nil { CleanModule.previewer.drop() }
        Task { cleanList = await CleanModule.previewer.preview(caller: "Update & Clean")?.list }
    }
}

/// The run Update & Clean's Reports popup opens on, kept past the popup (UpkeepPage.pick).
@MainActor @Observable final class ReportPick {
    static let shared = ReportPick()
    var id: String?
}

/// Whether Update takes the apps that update themselves (page map, Sven 2026-10-17), read once as the page opens: the setting
/// sits in Pilot's defaults, which nothing observes.
struct SelfUpdatingRow: View {
    @State private var on = Engine.shared?.settings.updateSelfUpdatingCasks ?? false

    /// The same words as `pilot set update.selfUpdatingCasks` says them.
    static let title = "Update apps that update themselves too"

    var body: some View {
        BlockRow(first: true) {
            Toggle(Self.title, isOn: Binding(get: { on }, set: { new in
                on = new
                Engine.shared?.settings.updateSelfUpdatingCasks = new
            }))
            .toggleStyle(.pilotSwitchRow)
        }
        .help("Apps such as Chrome and Zed update themselves. This lists them in Update as well.")
    }
}
