import PilotCore
import SwiftUI

/// Settings › Pilot › Status's first row (Sven's Q832, version A): the memory and processor time of everything Pilot runs,
/// added up. Read every 5 s, as Activity Monitor does, only while the page shows in the window in use: with the page or
/// the window closed nothing reads.
struct OwnUseRow: View {
    @Environment(\.pageShown) private var shown
    @Environment(AppWindowModel.self) private var window: AppWindowModel?
    @Environment(\.ink) private var ink
    @State private var use: OwnUse?

    static let info = "This is what Pilot and everything it runs use right now, added up. This Settings window is part of it, so the numbers drop when you close it. Activity Monitor shows the same numbers with a row for each part, and it also counts one processor core as 100 %. Your web apps and anything you run in Terminal drop aren't included."

    var body: some View {
        let reads = shown && window?.live == true
        BlockRow(first: true) {
            Text("Pilot's own use")
            InfoMark(text: Self.info)
            Spacer()
            if let use {
                HStack(spacing: 6) {
                    Text(use.memory).foregroundStyle(ink.text)
                    if let cpu = use.cpu { Text("· \(Activity.cpuText(cpu)) of a processor core").foregroundStyle(ink.muted) }
                }
                .monospacedDigit().fixedSize().accessibilityElement(children: .combine)
            } else {
                Chip(text: "…")
            }
        }
        .task(id: reads) {
            guard reads else { return }
            // The main app: this process's parent in the settings process.
            let app = SettingsRole.isOn ? getppid() : getpid()
            var last: OwnUse.Reading?
            while !Task.isCancelled {
                let now = await Task.detached(priority: .utility) { OwnUse.Reading.now(app: app) }.value
                guard !Task.isCancelled else { return }
                // The processor share needs two readings: until the second, the share shown last stays.
                let new = OwnUse(memory: SystemStats.memorySize(now.memory), cpu: last.map(now.cpu(since:)) ?? use?.cpu)
                if new != use { use = new }
                try? await Task.sleep(for: .seconds(last == nil ? 2 : 5), tolerance: .milliseconds(300))
                last = now
            }
        }
    }
}
