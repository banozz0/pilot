// Pilot: where windows are laid on a screen, for Pilot's own panels to open inside (the capture editor, Sven 2026-12-08).
import AppKit

public enum TilerArea {
    /// The part of `screen` the tiler lays windows in, in AppKit's coordinates: its visible frame less the outer gaps,
    /// which hold Pilot's top bar and dock. Nil while the tiler is off or knows no such screen.
    @MainActor
    public static func usable(on screen: NSScreen) -> CGRect? {
        guard isTilerEnabled else { return nil }
        let rect = screen.frame.monitorFrameNormalized()
        return monitorInfos.first { $0.rect == rect }?.visibleRectPaddedByOuterGaps.appKitFrame
    }
}
