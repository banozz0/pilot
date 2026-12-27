import PilotCore
import SwiftUI

/// Settings › Pilot › Status's first row (Sven's Q832, version A): the memory and processor time of everything Pilot runs,
/// and of this window apart, which is most of it while it is open. Read every 5 s, as Activity Monitor does, only while the
/// page shows in the window in use: with the page or the window closed nothing reads.
struct OwnUseRow: View {
    @Environment(\.pageShown) private var shown
    @Environment(AppWindowModel.self) private var window: AppWindowModel?
    @Environment(\.ink) private var ink
    @State private var use: OwnUse?

    static let info = "Pilot is everything that keeps running when this window is closed. This window has its own number because its memory is freed when you close it. It works hardest just after it opens and when you switch pages. Activity Monitor shows the same numbers with a row for each part. The percentages are of one processor core. Your web apps and anything you run in Terminal drop aren't included."

    var body: some View {
        let reads = shown && window?.live == true
        BlockRow(first: true) {
            Text("Pilot's own use")
            InfoMark(text: Self.info)
            Spacer()
            if let use {
                HStack(spacing: 18) {
                    part("Pilot", use.pilot)
                    if let window = use.window { part("This window", window) }
                }
                .monospacedDigit().fixedSize()
            } else {
                Chip(text: "…")
            }
        }
        .task(id: reads) {
            guard reads else { return }
            // The main app: this process's parent in the settings process.
            let app = SettingsRole.isOn ? getppid() : getpid(), window = SettingsRole.isOn ? getpid() : nil
            var last: OwnUse.Reading?
            while !Task.isCancelled {
                let now = await Task.detached(priority: .utility) { OwnUse.Reading.now(app: app) }.value
                guard !Task.isCancelled else { return }
                let new = OwnUse(now, since: last, window: window, before: use)
                if new != use { use = new }
                try? await Task.sleep(for: .seconds(last == nil ? 2 : 5), tolerance: .milliseconds(300))
                last = now
            }
        }
    }

    /// "Pilot 83 MB · 0.4 %".
    private func part(_ name: String, _ part: OwnUse.Part) -> some View {
        HStack(spacing: 6) {
            Text(name).foregroundStyle(ink.muted)
            Text(part.memory).foregroundStyle(ink.text)
            if let cpu = part.cpu { Text("· \(Activity.cpuText(cpu))").foregroundStyle(ink.muted) }
        }
        .accessibilityElement(children: .combine)
    }
}
