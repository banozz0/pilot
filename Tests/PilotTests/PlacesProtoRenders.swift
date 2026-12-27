#if DEBUG
import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

extension SharedLook {
@MainActor
@Suite("Places proto renders")
struct PlacesProtoRenders {
    @Test("Places", .enabled(if: ExtrasPageRenders.opted))
    func render() throws {
        let (_, base) = try LookRenders.setUp()
        defer { LookRenders.resetShared() }
        let dir = base.deletingLastPathComponent().appendingPathComponent("places")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let engine = try SharedLook.HomeRenders.engine()
        engine.settings.morePages = true
        Look.shared.themeID = "tokyo-night"
        let first = AppWindowController.size, least = AppWindowController.minSize, tall = CGSize(width: 1296, height: 1500)
        /// Each batch in a window of its own, as the deck keeps the pages it drew.
        func batch(_ shots: [(String, AppPlace, CGSize)]) throws {
            let model = AppWindowModel(defaults: try #require(UserDefaults(suiteName: testSuite())))
            let window = AppWindowController.makeWindow(content: NSHostingView(rootView: AppWindowView(model: model).environment(engine)))
            defer { window.close() }
            let frame = try #require(window.contentView?.superview)
            AppWindowController.applyLook(.shared, to: window)
            for (name, place, size) in shots {
                window.setContentSize(size)
                model.go(place)
                RunLoop.main.run(until: Date().addingTimeInterval(0.8))
                frame.layoutSubtreeIfNeeded()
                try #require(snapshot(frame, scale: 2)?.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name).png"))
            }
        }
        for (style, name) in [(ExtrasPage.Style.rows, "rows"), (.tiles, "tiles"), (.detail, "detail")] {
            ExtrasPage.look = style
            try batch([("extras-\(name)", AppPlace(.extras), first), ("extras-\(name)-least", AppPlace(.extras), least)])
        }
        try batch([("rows-open", AppPlace(.canvas), first)])
        try batch([SmallTool.canvas, .desktopWidgets, .webApps, .terminalDrop, .lazygit, .diskImages].map { ("detail-\($0.id)", AppPlace($0.place), first) }
                  + [SmallTool.desktopWidgets, .webApps].map { ("detail-\($0.id)-least", AppPlace($0.place), least) })
        try batch([("voice", AppPlace(.voice), tall), ("look", AppPlace(.look), CGSize(width: 1296, height: 1740)), ("keep-awake", AppPlace(.keepAwake as AppPage), first),
                   ("folders", AppPlace(.folders), first), ("open-with", AppPlace(.opensWith), first), ("captures", AppPlace(.captures), tall)])
        try batch([("keys", AppPlace(.binds), CGSize(width: 1296, height: 1900)), ("rings", AppPlace(.rings), first), ("tiling", AppPlace(.tiling), tall), ("pilot", AppPlace(.general), CGSize(width: 1296, height: 1760)), ("upkeep", AppPlace(.upkeep), first)])
        SmallTool.protoZoom = true
        try batch([("zoom-in-extras", AppPlace(.zoomBox), first)])
        SmallTool.protoZoom = false
        AppArea.protoCanvas = true
        try batch([("canvas-own", AppPlace(.canvas as AppPage), first)])
        AppArea.protoCanvas = false
        let order = AppArea.tabOrder
        AppArea.tabOrder.insert(.apps, at: order.count - 2)
        try batch([("apps-stay", AppPlace(.openWith), first), ("apps-install", AppPlace(.install), first)])
        AppArea.tabOrder = order
    }
}
}
#endif
