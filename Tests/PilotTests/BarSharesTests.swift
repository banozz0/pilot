#if DEBUG
import AppKit
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

extension SharedLook {
/// Each island's window draws its own side alone (W14), and draws there exactly what a window drawing the whole row does:
/// its slots' places, its island's rectangle and its pixels, with room to spare, short of it, and as a piece crosses.
@MainActor
@Suite("Bar shares")
struct BarSharesTests {
    @MainActor final class Row {
        var rects: [TopBarSide: CGRect] = [:]
        let frames = BarFrames()
        var clips: [TopBarSide: TopBarIslandClip] = [:]
        var windows: [NSWindow] = []

        /// One window a side, each drawing `own` alone or the whole row, never on screen.
        init(_ bar: TopBarView, width: CGFloat, own: Bool, drag: BarDrag) {
            let shares = BarShares(), canvas = CGRect(x: 0, y: 0, width: width, height: 36)
            for side in TopBarSide.allCases {
                var bar = bar
                (bar.own, bar.shares, bar.frames, bar.drag) = (own ? side : nil, shares, frames, drag)
                bar.reportIsland = { [weak self] reported, rect in if reported == side { self?.rects[side] = rect } }
                let host = NSHostingView(rootView: bar)
                host.sizingOptions = []
                let clip = TopBarIslandClip(host)
                clip.canvas = canvas
                clip.crop = canvas
                let window = NSWindow(contentRect: canvas, styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = clip
                (clips[side], windows) = (clip, windows + [window])
            }
            for _ in 0..<4 {
                windows.forEach { $0.contentView?.layoutSubtreeIfNeeded() }
                PanelTestSupport.pump(0.01)
            }
        }

        func anchors(_ side: TopBarSide) -> Int {
            func count(_ view: NSView) -> Int { view.subviews.reduce(view is ScreenAnchor.AnchorView ? 1 : 0) { $0 + count($1) } }
            return clips[side].map(count) ?? 0
        }

        /// The island cut out of its window, as its bytes.
        func picture(_ side: TopBarSide) throws -> Data {
            let clip = try #require(clips[side]), rect = try #require(rects[side])
            clip.crop = rect
            clip.frame.size = rect.size
            clip.layoutSubtreeIfNeeded()
            let rep = try #require(snapshot(clip, scale: 2))
            return Data(bytes: try #require(rep.bitmapData), count: rep.bytesPerRow * rep.pixelsHigh)
        }

        func close() { windows.forEach { $0.close() } }
    }

    @Test("An island draws its own side alone, just as the whole row drew it", arguments: [1600.0, 520, 380])
    func ownSide(width: CGFloat) async throws {
        testApp()
        let bar = try await TopBarFixesRenders.bar(MenuApps(reader: MenuAppsTests.FakeExtras(), ownPid: 13))
        try bar.store.choosePreset("threeIslands")
        try compare(bar, width: width)
    }

    @Test("Dictation shows on the left with Pilot's mark there, or in a group on another side", arguments: [TopBarSide.left, .centre, .right])
    func dictation(mark: TopBarSide) async throws {
        testApp()
        var bar = try await TopBarFixesRenders.bar(MenuApps(reader: MenuAppsTests.FakeExtras(), ownPid: 13))
        try bar.store.choosePreset("threeIslands")
        if mark != .left {
            bar.store.settings.set(.group, on: true)
            bar.store.settings.place(.group, on: mark, at: 0)
            let joined = bar.store.settings.place(.kind(.pilot), inGroup: 1, at: 0)
            #expect(joined)
        }
        let sides = bar.store.settings.preview(.topBar).top ?? [:]
        #expect(sides[mark, default: []].contains { $0.kinds.contains(.pilot) })
        bar.dictation = DictationOverlayRenders.barTake(.left)
        #expect(bar.dictation.inBar)
        try compare(bar, width: 1600)
    }

    func compare(_ bar: TopBarView, width: CGFloat) throws {
        let still = BarDrag()
        let whole = Row(bar, width: width, own: false, drag: still), own = Row(bar, width: width, own: true, drag: still)
        defer { whole.close(); own.close() }
        #expect(!own.frames.frames.isEmpty)
        #expect(own.frames.frames == whole.frames.frames)
        #expect(own.rects == whole.rects)
        for side in TopBarSide.allCases where whole.rects[side].map({ $0.width > 0 }) == true {
            #expect(try own.picture(side) == whole.picture(side), "\(side) at \(width)")
        }
        #expect(TopBarSide.allCases.map(own.anchors).reduce(0, +) * 2 < TopBarSide.allCases.map(whole.anchors).reduce(0, +))

        // The right side's first piece dragged over the centre's island: drawn there too.
        let key = BarFrames.SlotKey(screen: bar.screen, side: .right, index: 0)
        guard let rest = whole.frames.frames[key], rest.minX > 0, rest.width > 0, let centre = whole.rects[.centre], centre.width > 0,
              let item = bar.store.settings.preview(.topBar).top?[.right]?.first?.item else { return }
        let drag = BarDrag(rendering: .init(screen: bar.screen, items: [item], side: .right, slot: 0, group: nil, member: nil, frame: rest, room: rest.width + 8),
                           dx: centre.midX - rest.midX, target: .side(.centre, 1))
        let wholeDrag = Row(bar, width: width, own: false, drag: drag), ownDrag = Row(bar, width: width, own: true, drag: drag)
        defer { wholeDrag.close(); ownDrag.close() }
        #expect(try ownDrag.picture(.centre) == wholeDrag.picture(.centre), "a piece over the centre at \(width)")
        #expect(try ownDrag.picture(.centre) != own.picture(.centre), "nothing crossed")
    }

    /// The same on a real bar's settings: PILOT_CPUPROBE, as CPUProbe takes it.
    @Test("On a saved bar", .enabled(if: CPUProbe.file != nil), arguments: [3416.0, 1896, 1200, 700])
    func savedBar(width: CGFloat) async throws {
        testApp()
        let rig = try CPUProbe.Rig(file: #require(CPUProbe.file))
        await rig.menus.refresh().value
        try compare(TopBarView(screen: "probe", sources: rig.sources, store: rig.store), width: width)
    }
}
}
#endif
