import AppKit
import PilotCore

/// The main screen's wallpaper for the pages' pictures: read off the main thread once a page shows one, and kept for the next.
@MainActor @Observable
final class DrawnDeskPicture {
    static let shared = DrawnDeskPicture()
    private(set) var image: NSImage?
    /// The wallpaper may be another than the one read: each desk in a window asks for it.
    private(set) var old = true
    @ObservationIgnored private var url: URL?

    private init() {
        NotificationCenter.default.addObserver(forName: WallpaperSwitch.changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if !Self.shared.old { Self.shared.old = true } }
        }
    }

    func read() {
        guard old, let screen = NSScreen.main else { return }
        old = false
        guard let url = WallpaperSwitch.current(on: screen), url != self.url else { return }
        self.url = url
        Task {
            let made = await Task.detached { WallpaperScreen.thumbnail(url, size: 1600) }.value
            if url == self.url { image = made }
        }
    }
}

/// The wallpaper behind a drawn panel's picture, filling its frame: the panel lies over it with a hole in its card there
/// (`DrawnParts.card(hole:)`). The screen's compositor scales it, so a panel written again never paints it.
@MainActor
final class DrawnDesk: NSView {
    /// A render's picture; nil shows the main screen's.
    var still: NSImage? { didSet { if still !== oldValue { follow() } } }
    /// What shows until the picture is read.
    var ground: Paint? { didSet { layer?.backgroundColor = ground?.cg } }
    private let reads = DrawnReads()

    init(radius: CGFloat = 9) {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.contentsGravity = .resizeAspectFill
        layer?.masksToBounds = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        follow()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not from a nib") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        follow()
    }

    private func follow() {
        let (picture, old) = reads.during({ still.map { ($0, false) } ?? (DrawnDeskPicture.shared.image, DrawnDeskPicture.shared.old) }, changed: { [weak self] in self?.follow() })
        layer?.contents = picture?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        if old, window != nil { AfterCommit.observe(repeats: false) { DrawnDeskPicture.shared.read() } }
    }
}
