import Foundation
import PilotCore

extension SettingsSchema {
    /// Workspaces › Tiling's keys. The gaps and the glide live in the Pilot block, so each writes through its store as the
    /// page's controls do and answers once the tiler took it; a refused change is taken back and answers bad-value. The
    /// mouse's drag modifier, the zoom box's key and skip list and the swipe are the engine's PilotSettings, which re-arm
    /// their taps at once. Of the scrolling layout's settings only the centre mode (T9) has a key, its row on Workspaces
    /// (2026-10-20), while Tiling's block stays hidden (Q43; page map, Sven 2026-10-17); the block still keeps the other four.
    func registerTiling(block: PilotBlockStore, settings: PilotSettings, pictures: ShelfPictures) {
        register([
            // Off for a new install (Sven, 2026-11-18): the tiler starts only once this is on, and stops when it goes off.
            .bool("tiling.on", "Tiling", note: "Pilot arranges your windows side by side, in layouts and workspaces.", page: "tiling",
                  standard: false, read: { settings.tiling }, write: { settings.tiling = $0 }),
            .bool("tiling.gaps.on", "Gaps on", page: "tiling", standard: true,
                  read: { block.block.gapsOn }, write: { on throws(ControlError) in try await block.written { $0.gapsOn = on } }),
            .int("tiling.gaps.inner", "Inner gap", note: "In points.", page: "tiling", range: 0...100, standard: 0,
                 read: { block.block.gaps.inner }, write: { n throws(ControlError) in try await block.written { $0.gaps.inner = n } }),
            .int("tiling.gaps.outer", "Outer gap", note: "In points.", page: "tiling", range: 0...100, standard: 0,
                 read: { block.block.gaps.outer }, write: { n throws(ControlError) in try await block.written { $0.gaps.outer = n } }),
            .bool("tiling.glide", "Tiled windows glide to a new place", page: "tiling", standard: true,
                  read: { block.block.glide }, write: { on throws(ControlError) in try await block.written { $0.glide = on } }),
            .choice("tiling.scrolling.centre", "Centre the focused column on a scrolling strip", page: "workspaces",
                    PilotBlock.CentreMode.allCases, standard: .never, read: { block.block.scrolling.centre },
                    write: { mode throws(ControlError) in try await block.written { $0.scrolling.centre = mode } }),
            // Settings' three Scrolling pictures (layouts round 1): thirds, centred or halves sets the columns a screen
            // holds and the centring together.
            .choice("tiling.scrolling.look", "Scrolling look", note: "Three columns on screen, one in the middle, or two on screen.", page: "workspaces",
                    PilotBlock.StripLook.allCases, standard: .halves, read: { block.block.scrolling.look },
                    write: { look throws(ControlError) in try await block.written { $0.scrolling.look = look } }),
            // Off unless switched on (Sven, 2026-11-20, after combined-5); it acts only while Tiling is on, the tiler focusing.
            .bool(PilotSettings.focusFollowsMouseKey, "Focus follows mouse", note: "The window under the pointer gets the focus without a click, while Tiling is on.",
                  page: "tiling", standard: false, read: { settings.focusFollowsMouse }, write: { settings.focusFollowsMouse = $0 }),
            // The drag key and the zoom box's never match (spec zoom-box): a write of the other's key is refused with the
            // line naming it, here for every writer (the page, `pilot set`, onboarding's Set up).
            .choice("windows.dragModifier", "Hold to move or resize with the mouse", page: "tiling", DragModifier.allCases,
                    standard: .off, read: { settings.dragModifier }, write: { key throws(ControlError) in try settings.pick(key, zoom: false) }),
            // The zoom box's two are on its page in Extras (Q821), kept here beside the drag key their rule names. Hyper is
            // no zoom key (Sven, 2026-12-23): a set to it answers with the keys it takes.
            .choice(ZoomBoxKey.modifierKey, "Zoom box key", note: "Hold it and drag to zoom into the box you draw. It can't be the key you hold to move windows.", page: "zoomBox",
                    ZoomBoxKey.choices, standard: .off, read: { settings.zoomModifier },
                    write: { key throws(ControlError) in try settings.pick(key, zoom: true) }),
            .text(ZoomBoxKey.skipKey, "Apps without the zoom box", note: "The zoom key and a drag go to the app there. Separate bundle ids with commas.", page: "zoomBox",
                  standard: "", read: { settings.zoomSkip.joined(separator: ",") },
                  write: { settings.zoomSkip = $0.split(separator: ",").map(String.init) }),
            .choice("shelf.pictures", "Window pictures", note: "On the Window shelf. Stills and Live ask for Screen Recording.", page: "workspaces",
                    ShelfPictureMode.allCases, standard: .off, confirms: true, read: { pictures.mode }, write: { pictures.set($0) }),
            .bool("windows.swipeWorkspaces", "A three-finger swipe changes workspace", page: "workspaces", standard: false,
                  read: { settings.swipeWorkspaces }, write: { settings.swipeWorkspaces = $0 }),
        ])
    }
}

extension PilotBlockStore {
    /// One change as the page makes it, returning once the tiler took it; a refused one is taken back and throws.
    func written(_ change: @escaping @MainActor (inout PilotBlock) -> Void) async throws(ControlError) {
        let written = await withCheckedContinuation { done in edit(change) { done.resume(returning: $0) } }
        if !written { throw ControlError(.badValue, "not applied: \(lastError ?? "the tiler refused it")") }
    }
}
