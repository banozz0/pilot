import AppKit
import SwiftUI
import Testing
@testable import Pilot

/// PressButton against SwiftUI's Button, side by side: what it draws, when it fires and what VoiceOver is told.
@MainActor @Suite("Press button", .serialized)
struct PressButtonTests {
    final class Count { var fired = 0 }

    struct Face: View {
        var body: some View {
            HStack(spacing: 0) {
                Color.red.frame(width: 20, height: 40)
                Image(systemName: "bolt").font(.system(size: 24)).foregroundStyle(.white).frame(width: 40, height: 40)
                Text("Mx").font(.system(size: 24)).frame(width: 60, height: 40)
            }
            .contentShape(.rect)
        }
    }

    /// Everything seen of one button: its pictures at rest, pressed, dragged off and back, how often it fired by then, and its
    /// accessibility element.
    struct Seen: Equatable { var pictures: [Data] = [], fired: [Int] = [], element: [String] = [] }

    static func seen(_ button: some View, _ count: Count) throws -> Seen {
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: 0, width: 160, height: 60), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let host = NSHostingView(rootView: button.frame(width: 160, height: 60).background(.black).environment(\.colorScheme, .dark))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        // SwiftUI builds its accessibility tree only for an assistive client; this says one is here.
        let assistive = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        NSApp.accessibilitySetValue(true, forAttribute: assistive)
        defer { NSApp.accessibilitySetValue(false, forAttribute: assistive) }
        CPUProbe.pump(0.3)
        var seen = Seen()
        func look() throws {
            CPUProbe.pump(0.25)   // past the press's 120 ms
            let picture = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: picture)
            seen.pictures.append(try #require(picture.representation(using: .png, properties: [:])))
            seen.fired.append(count.fired)
        }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat = 30) throws {
            window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                             windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        try look()
        try mouse(.leftMouseDown, 40); try look()
        try mouse(.leftMouseUp, 40); try look()
        try mouse(.leftMouseDown, 40); try mouse(.leftMouseDragged, 40, 400); try look()
        try mouse(.leftMouseDragged, 40, 30); try look()
        try mouse(.leftMouseDragged, 40, 400); try mouse(.leftMouseUp, 40, 400); try look()
        func buttons(_ root: AnyObject) -> [AnyObject] {
            (root.accessibilityRole?() == .button ? [root] : []) + (root.accessibilityChildren?() ?? []).flatMap { buttons($0 as AnyObject) }
        }
        for element in buttons(host) {
            seen.element.append("\(element.accessibilityLabel?() ?? "none"), enabled \(element.isAccessibilityEnabled?() ?? false), children \(element.accessibilityChildren?()?.count ?? 0)")
            _ = element.accessibilityPerformPress?()
        }
        try look()
        return seen
    }

    @Test("Draws, fires and speaks as Button does", arguments: [PressButton<Face>.Look.plain, .kit], [true, false])
    func asButton(look: PressButton<Face>.Look, enabled: Bool) throws {
        testApp()
        let theirs = Count(), ours = Count()
        let button = Button { theirs.fired += 1 } label: { Face() }
        let expected = try look == .plain ? Self.seen(button.buttonStyle(.plain).disabled(!enabled), theirs) : Self.seen(button.buttonStyle(.kitPress).disabled(!enabled), theirs)
        let got = try Self.seen(PressButton(look: look, action: { ours.fired += 1 }) { Face() }.disabled(!enabled), ours)
        #expect(got.fired == expected.fired)
        #expect(got.element == expected.element)
        #expect(expected.element.count == 1)
        #expect(expected.fired == (enabled ? [0, 0, 1, 1, 1, 1, 2] : Array(repeating: 0, count: 7)))
        for (i, (a, b)) in zip(got.pictures, expected.pictures).enumerated() { #expect(a == b, "picture \(i)") }
        #expect(!enabled || expected.pictures[0] != expected.pictures[1])   // a press shows at all
    }
}
