import AppKit
import SwiftUI
import Testing
import CoreML
import Vision

/// Draws `view` into device RGB bytes at `scale` (2 is Retina, as Sven's screens draw), read back with no colour
/// conversion: the renders and the panel look test share it.
@MainActor
func snapshot(_ view: NSView, scale: Int = 1) -> NSBitmapImageRep? {
    let size = view.bounds.size
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = size
    drawingQoS()
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep
}

/// `view` drawn at its own size in a borderless window that is never shown, after a short sleep that leaves the main
/// actor to the other suites; nil when it cannot be drawn.
@MainActor
func snapshot(rendering view: some View, scale: Int = 2) async throws -> NSBitmapImageRep? {
    let w = hosted(view)
    defer { w.close() }
    try await Task.sleep(for: .milliseconds(30))
    return drawn(w, scale: scale)
}

/// `view` drawn as `snapshot(rendering:)` draws it but within one main-actor turn, so a test that changes shared state
/// such as Look's theme for its drawing has put it back before any other suite runs.
@MainActor
func snapshot(drawing view: some View, scale: Int = 2) -> NSBitmapImageRep? {
    let w = hosted(view)
    defer { w.close() }
    return drawn(w, scale: scale)
}

/// The test process's app, its scroll bars pinned to overlay: on "Show scroll bars: Automatic" a process starts on overlay
/// and moves to legacy ones once macOS sees the mouse, mid-test, and a legacy bar takes a page's width, so two draws of one
/// page differed. Registered, so only this process sees it and nothing is saved.
@MainActor
func testApp() {
    _ = NSApplication.shared
    _ = appDefaults
    drawingQoS()
}

/// The main thread at the QoS Pilot.app's own main thread draws at, user-interactive: a test's runs at default, and on a
/// Mac busy with builds a draw took 1.6 times as long there (card agent-bo-95423300). Dispatch puts it back after each
/// main-actor job, so each host, draw and pump asks again.
@MainActor
func drawingQoS() { pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0) }

/// Overlay scroll bars, and no window animations: with the display off none of those ends, each keeps a thread, and at 64 no
/// background work runs again, so a child process or an export waits for ever (2026-12-22).
private let appDefaults: Void = UserDefaults.standard.register(defaults: ["AppleShowScrollBars": "WhenScrolling", "NSAutomaticWindowAnimationsEnabled": false])

/// `view` at its own size in a borderless window that is never shown.
@MainActor
private func hosted(_ view: some View) -> NSWindow {
    testApp()
    let host = NSHostingView(rootView: view)
    host.frame.size = host.fittingSize
    let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.contentView = host
    return w
}

/// The hosted view laid out and drawn.
@MainActor
private func drawn(_ w: NSWindow, scale: Int) -> NSBitmapImageRep? {
    guard let host = w.contentView else { return nil }
    host.layoutSubtreeIfNeeded()
    return snapshot(host, scale: scale)
}

/// The size `view` draws at, hosted at its own size in a borderless window that is never shown: a picture test's
/// measure, so it checks a number rather than leaving a picture for eyes (setup-overhaul T37). Read by a GeometryReader
/// overlaid on it (behind it, a view built from a ForEach never reports and measures 0×0), the run loop pumped in short
/// steps until it lands. Nothing drawn, or the window put on screen, fails here: a 0×0 would pass any "narrower than".
@MainActor
func drawnSize(of view: some View) throws -> CGSize {
    let box = ExtensionDetailViewTests.Box()
    let w = hosted(ExtensionDetailViewTests.measured(view, box))
    defer { w.close() }
    w.contentView?.layoutSubtreeIfNeeded()
    _ = AliasesListTests.until { box.size.width > 0 && box.size.height > 0 }
    #expect(!w.isVisible, "the measuring window went on screen")
    try #require(box.size.width > 0 && box.size.height > 0, "drawn at \(box.size)")
    return box.size
}

/// `view` drawn as `snapshot(rendering:)` draws it, as its device RGB bytes: two draws of one picture are equal.
@MainActor
func pixels(rendering view: some View) async throws -> Data {
    let rep = try #require(try await snapshot(rendering: view))
    return Data(bytes: try #require(rep.bitmapData), count: rep.bytesPerRow * rep.pixelsHigh)
}

/// `view` drawn at its own size after `wait` seconds of the run loop, written to `url` as a 2x PNG: the opt-in renders.
@MainActor
func writeRender(_ view: some View, to url: URL, wait: Double = 0.6) throws {
    try #require(rendered(view, wait: wait).representation(using: .png, properties: [:])).write(to: url)
}

/// `view` drawn at its own size at 2x after `wait` seconds of the run loop, in a borderless window that is never shown.
@MainActor
func rendered(_ view: some View, wait: Double = 0.6) throws -> NSBitmapImageRep {
    let w = hosted(view)
    defer { w.close() }
    PanelTestSupport.pump(wait)
    return try #require(drawn(w, scale: 2))
}

/// The lines of text Vision reads in `rep` on the CPU, each with its box (0 to 1, origin bottom left), left to right.
func recognisedText(in rep: NSBitmapImageRep) throws -> [(text: String, box: CGRect)] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    // On the CPU: the Neural Engine stalls for a minute or fails (e5rt error 13) on a loaded Mac.
    for (stage, devices) in try request.supportedComputeStageDevices {
        if let cpu = devices.first(where: { if case .cpu = $0 { true } else { false } }) { request.setComputeDevice(cpu, for: stage) }
    }
    try VNImageRequestHandler(cgImage: try #require(rep.cgImage)).perform([request])
    return (request.results ?? []).sorted { $0.boundingBox.minX < $1.boundingBox.minX }
        .compactMap { result in result.topCandidates(1).first.map { ($0.string, result.boundingBox) } }
}

/// The text Vision's fast reader finds in `rep`, a line each. It compiles no model: `recognisedText`'s reader compiles its
/// own for each new home and process name, for the Neural Engine whatever device is asked for, and on macOS 27.2.1 some
/// compiles fail (e5rt error 13) or skip lines in every picture read with them (2026-12-25). Hand it a picture drawn at
/// 3x: at 2x it misreads some words.
func fastText(in rep: NSBitmapImageRep) throws -> String {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .fast
    try VNImageRequestHandler(cgImage: try #require(rep.cgImage)).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
}

/// The text of a settings page's picture, its left half read again on its own: over a whole page about 1000 points wide
/// Vision on macOS 27.2 skips the short row titles on the left, though the picture has them.
func pageText(in rep: NSBitmapImageRep) throws -> String {
    let whole = try #require(rep.cgImage)
    let left = try #require(whole.cropping(to: CGRect(x: 0, y: 0, width: whole.width / 2, height: whole.height)))
    return try [rep, NSBitmapImageRep(cgImage: left)].flatMap { try recognisedText(in: $0) }.map(\.text).joined(separator: "\n")
}

/// Whether OCR'd `text` holds `line`: exactly, ignoring case, or for a line of 12 characters or more with at most one
/// character read as another (Vision reads "~/Pictures/Every theme" as "Eveiy" in some runs). A line that is missing,
/// cut short or two characters off still fails.
func ocrReads(_ text: String, _ line: String) -> Bool {
    if text.localizedCaseInsensitiveContains(line) { return true }
    let want = Array(line.lowercased())
    guard want.count >= 12 else { return false }
    return text.lowercased().split(separator: "\n").contains { read in
        let got = Array(read)
        guard got.count >= want.count else { return false }
        return (0...(got.count - want.count)).contains { start in
            zip(got[start..<start + want.count], want).count { $0 != $1 } <= 1
        }
    }
}
