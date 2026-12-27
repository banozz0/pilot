import AppKit
import PilotCore
import SwiftUI

/// Pilot › Command-line tools (the Apps area's until it went, Sven 2026-12-27): the command-line tools other features run (Sven 2026-10-12), a row each: what
/// it unlocks, how it installs in its ⓘ, then installed, or Install through Install's confirm step; a formula waits for
/// Homebrew, which installs first. Its foot says where any other app or tool installs from.
struct HelpersBlock: View {
    @Environment(\.ink) private var ink
    /// The helpers installed, read when the block shows and when Pilot comes back to the front, as it does after an
    /// install's terminal window; nil until the first read. A render passes its own.
    @State private var installed: Set<String>?
    private let reads: Bool

    init(installed: Set<String>? = nil) {
        _installed = State(initialValue: installed)
        reads = installed == nil
    }

    static let note = "The command-line tools other Pilot features run. Each installs in a terminal window after you confirm the command."

    static let elsewhere = "To install any other app, tool or font, press Hyper+Space and pick Install."

    var body: some View {
        KitBlock(title: "Command-line tools", symbol: "shippingbox", note: Self.note) {
            Text(count).font(ink.mono(11.5))
        } content: {
            ForEach(Array(Helper.all.enumerated()), id: \.element.id) { i, helper in BlockRow(first: i == 0) { row(helper) } }
            FinePrint(text: Self.elsewhere).padding(.vertical, 8)
        }
        .task { if reads { installed = Helper.installed() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if reads { installed = Helper.installed() }
        }
    }

    /// "2 of 5 installed".
    private var count: String {
        guard let installed else { return "" }
        return "\(Helper.all.filter { installed.contains($0.id) }.count) of \(Helper.all.count) installed"
    }

    /// A helper's name and what it unlocks, how it installs in the ⓘ, and installed or Install.
    private func row(_ helper: Helper) -> some View {
        HStack(alignment: .center, spacing: 11) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(helper.name).font(ink.ui(13, .semibold)).foregroundStyle(ink.text).lineLimit(1)
                    InfoMark(text: "How it installs: \(helper.how).")
                }
                Text(helper.unlocks).font(ink.ui(11.5)).foregroundStyle(ink.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            switch installed.map({ helper.step(installed: $0) }) {
            case .installed?: Chip(text: "installed")
            case .needsHomebrew?: Chip(text: "needs Homebrew")
            case .formula?, .installer?:
                Button("Install") { InstallModule.install(helper, installed: installed ?? []) }.buttonStyle(.pilot).help(helper.how)
            case nil: Chip(text: "…")
            }
        }
        .padding(.vertical, 6)
    }
}
