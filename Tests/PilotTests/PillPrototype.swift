// PROTOTYPE, never for main (branch pill-live-words): what one new word costs the main thread in today's words pill and in
// one that mounts only its last lines, as a take grows. Offscreen, no window ordered in.
// PILOT_PILL_COST=1 CFFIXED_USER_HOME=<tmp> swift test --filter PillCost
import AppKit
import SwiftUI
import Testing
@testable import Pilot
import PilotCore

/// Words with a line and a place each, kept once given; only the last three lines are mounted.
@Observable @MainActor
final class LinesModel {
    struct Word: Identifiable { let id: Int; var text: String; var x: CGFloat; var line: Int }
    static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    private(set) var words: [Word] = []
    @ObservationIgnored private var x: CGFloat = 0
    private var line = 0
    @ObservationIgnored private var all = 0
    let width: CGFloat = 272
    func add(_ text: String) {
        let w = (text as NSString).size(withAttributes: [.font: Self.font]).width
        if x > 0, x + w > width { x = 0; line += 1 }
        all += 1
        words.append(Word(id: all, text: text, x: x, line: line))
        x += w + 3.5
        words.removeAll { $0.line < line - 2 }
    }
    var last: Int { line }
}
struct LinesPill: View {
    let model: LinesModel
    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(model.words) { w in
                Text(w.text).fixedSize().offset(x: w.x, y: CGFloat(w.line - model.last + 1) * 16).transition(.opacity.combined(with: .offset(y: 5)))
            }
        }
        .font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
        .frame(width: model.width, height: 32, alignment: .topLeading).clipped()
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.25)], startPoint: .top, endPoint: .bottom))
        .frame(width: 380, height: 48).background(Capsule().fill(.black.opacity(0.88)))
    }
}

extension SharedLook {
@MainActor
@Suite("PillCost")
struct PillCost {
    @Test("One more word", .enabled(if: ProcessInfo.processInfo.environment["PILOT_PILL_COST"] != nil))
    func cost() {
        testApp()
        let text = (0..<40).flatMap { _ in "the quick brown fox jumps over a lazy dog again".split(separator: " ").map(String.init) }
        func host(_ v: some View) -> (NSWindow, NSHostingView<AnyView>) {
            let h = NSHostingView(rootView: AnyView(v)); h.frame = CGRect(x: 0, y: 0, width: 420, height: 80)
            let w = NSWindow(contentRect: h.frame, styleMask: [.borderless], backing: .buffered, defer: true); w.contentView = h
            h.layoutSubtreeIfNeeded(); return (w, h)
        }
        func settle(_ h: NSView, _ change: () -> Void) -> Double {
            let t = ContinuousClock.now
            change(); RunLoop.main.run(until: Date()); h.layoutSubtreeIfNeeded(); h.displayIfNeeded(); CATransaction.flush()
            let d = t.duration(to: .now).components
            return Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15
        }
        for n in [10, 25, 50, 100, 200] {
            let o = DictationOverlay(after: { _, _ in Watch {} }, shows: false)
            o.started(microphone: nil, words: true)
            o.words(text.prefix(n).joined(separator: " ")); o.writing(); 
            let (w1, h1) = host(DictationWordsPill(overlay: o).pilotTheme())
            var today: [Double] = []
            for k in 1...12 { today.append(settle(h1) { o.words(text.prefix(n + k).joined(separator: " ")) }) }
            // One word early in the take changes to two: every word after it is a new view (compared by place).
            let shift = settle(h1) { var t = Array(text.prefix(n + 12)); t.insert("uh", at: 2); o.words(t.joined(separator: " ")); o.writing() }
            let m = LinesModel(); for t in text.prefix(n) { m.add(t) }
            let (w2, h2) = host(LinesPill(model: m))
            var lines: [Double] = []
            for k in 1...12 { lines.append(settle(h2) { withAnimation(.easeOut(duration: 0.18)) { m.add(text[n + k]) } }) }
            print(String(format: "PILLCOST words %3d  today %.1f ms (worst %.1f), one early insert %.1f ms  |  last lines only %.1f ms (worst %.1f)", n,
                         today.sorted()[6], today.max()!, shift, lines.sorted()[6], lines.max()!))
            withExtendedLifetime((w1, w2)) {}
        }
    }
}
}
