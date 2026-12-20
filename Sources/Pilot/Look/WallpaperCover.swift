import AppKit
import ImageIO
import PilotCore

/// Pilot's own paint of a theme switch's new wallpapers (theme-wallpaper-speed, Sven Q580, 2026-12-11). macOS shows a
/// picture 0.9 to 3.3 s after Pilot sets it: its wallpaper helper first rebuilds System Settings' list, once per screen,
/// one after the other. The apps change in under a second. So at a press's pick (speed spec T6), or else at the commit,
/// each screen the switch gives a new picture gets a window at the wallpaper's own level, under the desktop's icons,
/// showing that picture where macOS will put it. Once the switch has set the pictures the window stays until macOS has
/// drawn its own, then fades; a switch that ends any other way takes it off at once. The picture is placed by the screen's fit
/// (`BarWallpapers.placement`, `WallpaperStrip.rect`): Fill Screen, Fit to Screen and Stretch match macOS. A Centre or
/// shrink-only screen gets no cover and waits for macOS, since its size depends on the picture's points.
/// Lean: nothing at launch and nothing kept between switches. A switch decodes each picture at its screen's size, off
/// the main thread, and the windows and their pictures go the moment the fade ends.
@MainActor
enum WallpaperCover {
    /// How long the cover stays once the switch has set its pictures: macOS's slowest stage measured on Sven's Mac was
    /// 3.26 s, for pictures it had never shown. macOS gives no signal once it has drawn, so the hold outlasts that.
    static let hold = Duration.milliseconds(4500)
    /// The longest a cover stays that nothing releases or takes off: a switch that never ends gives the screens back.
    static let cap = Duration.seconds(15)
    /// The fade onto macOS's own picture, the same one beneath it.
    static let fade = 0.4

    private static var windows: [NSWindow] = []
    /// Bumped by every show and end, so a decode or a hold from an earlier switch lets the newer one be.
    private static var generation = 0
    /// The screens' changes while a cover is up: one that moves or takes away a covered screen ends it.
    private static var screensWatch: Watch?
    /// The cover's one timer, `cap` from its show, then `hold` from its release; cancelled as the cover goes, so a sleeping
    /// timer keeps nothing of it.
    private static var timer: Task<Void, Never>?

    /// Covers each screen named by its display UUID with its new picture, once every picture is decoded, until the switch
    /// releases it or takes it off (`cap` at the most). A cover already up goes at once. Answers this cover's generation,
    /// which releases or ends it alone, never a newer one.
    static func show(_ pictures: [(display: String, path: String)]) -> Int {
        end(generation, fade: false)
        let mine = generation
        let screens = pictures.compactMap { pick -> (screen: NSScreen, url: URL, placement: WallpaperStrip.Placement)? in
            guard let screen = NSScreen.screens.first(where: { DisplayIdentity.uuid(of: $0) == pick.display }) else { return nil }
            let placement = BarWallpapers.placement(screen)
            return matches(placement) ? (screen, URL(fileURLWithPath: pick.path), placement) : nil
        }
        guard !screens.isEmpty else { return mine }
        // A screen added, removed or moved mid-switch: the cover would sit where it no longer matches, so it goes.
        let placed = screens.map { (display: DisplayIdentity.uuid(of: $0.screen), frame: $0.screen.frame) }
        screensWatch = Watch.observing(NSApplication.didChangeScreenParametersNotification) { _ in
            MainActor.assumeIsolated {
                let now = NSScreen.screens.map { (display: DisplayIdentity.uuid(of: $0), frame: $0.frame) }
                if !placed.allSatisfy({ cover in now.contains { $0.display == cover.display && $0.frame == cover.frame } }) { end(mine, fade: false) }
            }
        }
        let jobs = screens.map { (url: $0.url, size: $0.screen.frame.size, scale: $0.screen.backingScaleFactor, placement: $0.placement) }
        Task {
            // Each screen's picture decoded at once, off the main thread (87 to 228 ms each for a 4K HEIC).
            let images = await withTaskGroup(of: (Int, CGImage?).self) { group in
                for (index, job) in jobs.enumerated() {
                    group.addTask(priority: .userInitiated) { (index, picture(job.url, screen: job.size, scale: job.scale, placement: job.placement)) }
                }
                var images = [CGImage?](repeating: nil, count: jobs.count)
                for await (index, image) in group { images[index] = image }
                return images
            }
            guard mine == generation else { return }
            // Every screen at once, so they change together.
            windows = zip(screens, images).compactMap { item, image in image.map { window(on: item.screen, image: $0, placement: item.placement) } }
        }
        endAfter(cap, mine)
        return mine
    }

    /// The switch has set cover `mine`'s pictures: it stays `hold` more, for macOS to draw its own, then fades onto it.
    static func release(_ mine: Int) {
        guard mine == generation else { return }
        endAfter(hold, mine)
    }

    private static func endAfter(_ wait: Duration, _ mine: Int) {
        timer?.cancel()
        timer = Task {
            try? await Task.sleep(for: wait)
            if !Task.isCancelled { end(mine) }
        }
    }

    /// Takes the cover off, faded onto macOS's picture (the hold's end, or a failed switch that kept or put back the old
    /// picture), or at once before another switch's cover. `mine`: that cover only; a newer one stays.
    static func end(_ mine: Int, fade: Bool = true) {
        guard mine == generation else { return }
        generation += 1
        timer?.cancel(); timer = nil
        screensWatch?.cancel(); screensWatch = nil
        let going = windows
        windows = []
        guard !going.isEmpty else { return }
        guard fade else { return going.forEach(free) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fade
            for window in going { window.animator().alphaValue = 0 }
        } completionHandler: {
            MainActor.assumeIsolated { going.forEach(free) }
        }
    }

    private static func free(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
    }

    /// Whether the cover can place the picture exactly as macOS does: Fill Screen, Fit to Screen or Stretch, which
    /// depend only on the picture's shape. Centre (2) and shrink-only (0) depend on its size in points.
    static func matches(_ placement: WallpaperStrip.Placement) -> Bool { [1, 3].contains(placement.scaling) }

    /// The picture at `url`, decoded no larger than its screen shows it: a 3840-pixel picture on a 3440-point screen
    /// is decoded at 3440, never at full size. Nil when it does not read.
    nonisolated static func picture(_ url: URL, screen: CGSize, scale: CGFloat, placement: WallpaperStrip.Placement) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              var height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, width > 0, height > 0 else { return nil }
        // Orientations 5 to 8 turn the picture a quarter: macOS places it turned.
        if ((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5 { swap(&width, &height) }
        let shown = WallpaperStrip.rect(image: CGSize(width: width, height: height), screen: screen, placement: placement)
        let side = min(max(width, height), (max(shown.width / width, shown.height / height) * max(width, height) * scale).rounded(.up))
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary)
    }

    /// The cover's content: the screen's fill colour, with the picture where macOS puts it.
    static func layer(_ image: CGImage, screen: CGSize, placement: WallpaperStrip.Placement, scale: CGFloat) -> CALayer {
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: screen)
        root.contentsScale = scale
        let fill = placement.fill.map { $0 / 255 } + [0, 0, 0]
        root.backgroundColor = CGColor(srgbRed: fill[0], green: fill[1], blue: fill[2], alpha: 1)
        let picture = CALayer()
        // A centred rect: the same from the top as from the bottom, so the layer's flipped origin changes nothing.
        picture.frame = WallpaperStrip.rect(image: CGSize(width: image.width, height: image.height), screen: screen, placement: placement)
        picture.contents = image
        picture.contentsGravity = .resize
        picture.contentsScale = scale
        root.addSublayer(picture)
        return root
    }

    /// A window over `screen` at the wallpaper's level plus one: above macOS's picture, below the desktop's icons and
    /// every widget; on every Space, out of Cmd+Tab and Mission Control's shuffle; the mouse passes through to the desktop.
    private static func window(on screen: NSScreen, image: CGImage, placement: WallpaperStrip.Placement) -> NSWindow {
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.ignoresMouseEvents = true
        window.isOpaque = true
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        let view = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.layer = layer(image, screen: screen.frame.size, placement: placement, scale: screen.backingScaleFactor)
        view.wantsLayer = true
        window.contentView = view
        window.setFrame(screen.frame, display: false)
        window.orderFrontRegardless()
        return window
    }
}
