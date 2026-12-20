import AppKit
import PilotCore
import SwiftUI

/// The canvas process (spec canvas T3, ADR 0022): the same binary in `--role=canvas --canvas <id>`, spawned by the main app
/// with posix_spawn, one per open canvas. It starts ahead of SwiftUI and the Engine (as the keys-back role does), so it
/// arms nothing, opens none of Pilot's stores and writes nothing in Pilot's folder (`PilotFolder.readOnly`); it writes its
/// own canvas file alone (One writer per canvas) and its small picture. It talks to the main app in JSON lines: requests
/// on stdin (`{"n":1,"do":"save"}`), answers and events on stdout (`{"n":1,"ok":true}`, `{"event":"closed"}`). It ends
/// when its window closes, after its last save, and when the main app ends or sends SIGTERM, after a save too.
@MainActor
enum CanvasRole {
    static let role = "--role=canvas"
    private static var controller: CanvasWindowController?
    private static var watches: [any DispatchSourceProtocol] = []

    /// First of all in `main`: in this role the process never reaches the app's scenes, its Engine or a store.
    static func runIfAsked(_ arguments: [String] = CommandLine.arguments) {
        guard arguments.contains(role) else { return }
        let words = ControlArguments(Array(arguments.dropFirst()), switches: ["offscreen"])
        // Offscreen is an agent's proof seam: a build users get never takes it.
        offscreen = words.has("offscreen")
        if offscreen, !(isTestRun || PilotStore.isDevBuild) { fail("--offscreen is taken only by a dev build") }
        guard let id = words.value("canvas") else { fail("--canvas <id> missing") }
        let store = CanvasStore()
        let entry: CanvasStore.Entry, file: CanvasFile
        do {
            entry = try store.find(id)
            file = try store.load(entry.url)
        } catch {
            fail("canvas \(id) does not open: \(error.localizedDescription)")
        }
        // Pilot's own look, as the main app wears it.
        let look = Look.shared
        if let word = words.value("style"), let style = PilotStyle(rawValue: word) { look.style = style }
        if let theme = words.value("theme"), !theme.isEmpty { look.themeID = theme }
        if let pack = words.value("pack") { look.adoptPack(pack) }
        let app = NSApplication.shared
        _ = app.setActivationPolicy(offscreen ? .prohibited : .regular)
        // The captures folder as the main app keeps it: this process's defaults are a throwaway suite.
        if let folder = words.value("captures") { captures = URL(filePath: folder, directoryHint: .isDirectory) }
        let launcherScreen = words.value("screen").flatMap(UInt32.init).flatMap(NSScreen.with(displayID:))
        let controller = CanvasWindowController(store: store, url: entry.url, file: file, screen: launcherScreen ?? NSScreen.main)
        app.mainMenu = menu(controller)
        let canvasID = file.id
        // Said first, so the main app has let the canvas go before it reads a close's answer; out once the code that
        // closed the window (a close request, Move to Trash) has said what it says.
        controller.onClosed = {
            say(["event": "closed", "id": canvasID])
            DispatchQueue.main.async { MainActor.assumeIsolated { end() } }
        }
        delegate = CanvasAppDelegate()
        app.delegate = delegate
        controller.onSaved = { say(["event": "saved", "id": canvasID, "path": $0.path(percentEncoded: false)]) }
        self.controller = controller
        watchParent()
        readRequests()
        controller.show(offscreen: offscreen)
        canvasLog.notice("canvas: open, \(file.marks.count) marks, footprint \(ProcessCost.now().megabytes, privacy: .public)")
        say(["event": "ready", "id": file.id, "path": entry.url.path(percentEncoded: false)])
        app.run()
        exit(0)
    }

    static func fail(_ line: String) -> Never {
        canvasLog.error("canvas: \(line, privacy: .public)")
        FileHandle.standardError.write(Data("canvas: \(line)\n".utf8))
        exit(2)
    }

    /// One JSON line to the main app.
    static func say(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        FileHandle.standardOutput.write(data + Data([0x0A]))
    }

    /// The captures folder, where Export image… starts: the main app's, named at spawn.
    static var capturesFolder: URL { captures ?? CaptureSettingsStore.shared.folder(.capture) }
    private static var captures: URL?
    /// An agent's proof: the window is never ordered front, a `front` request included.
    private static var offscreen = false

    /// The main app's end, a crash included, or its SIGTERM (Pilot's quit): saved, then out.
    private static func watchParent() {
        let parent = getppid()
        let ended = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
        ended.setEventHandler { MainActor.assumeIsolated { saveAndExit("the main app ended") } }
        ended.resume()
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { MainActor.assumeIsolated { saveAndExit("asked to end") } }
        term.resume()
        watches = [ended, term]
        if parent <= 1 { saveAndExit("no main app") }
    }

    /// Every end but the window's own close (Dock › Quit and log out through the delegate, the main app gone, stdin's
    /// end, SIGTERM): saved, or kept aside as a new canvas; when neither writes, the window stays with Not saved.
    static func saveAndExit(_ why: String) {
        guard let controller else { exit(0) }
        guard controller.saveForEnd() else {
            controller.chrome.state = .failed
            canvasLog.error("canvas: \(why, privacy: .public), but nothing could be written; staying open")
            return
        }
        canvasLog.notice("canvas: \(why, privacy: .public), saved and ending")
        end()
    }

    /// Out, every write landed first, with the throwaway defaults suite gone as the settings process's goes.
    private static func end() -> Never {
        controller?.finish()
        SettingsRole.end(0)
    }

    private static var delegate: CanvasAppDelegate?

    /// The main app's requests, a JSON line each, read off the main thread and answered on it; stdin's end is the main
    /// app letting go: saved, then out.
    private static func readRequests() {
        Thread.detachNewThread {
            var buffer = Data()
            while true {
                let chunk = FileHandle.standardInput.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let end = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex..<end]
                    buffer = Data(buffer[buffer.index(after: end)...])
                    guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                    let request = Unchecked(object)
                    DispatchQueue.main.async { MainActor.assumeIsolated { answer(request.value) } }
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { saveAndExit("the main app let go") } }
        }
    }

    /// One request done; its answer carries its `n`.
    private static func answer(_ request: [String: Any]) {
        guard let controller else { return }
        var reply: [String: Any] = ["ok": true]
        if let n = request["n"] { reply["n"] = n }
        switch request["do"] as? String {
        case "save":
            reply["ok"] = controller.save()
        case "close":
            // Answered after the closed event; a window that did not save stays and says so.
            controller.window.performClose(nil)
            reply["ok"] = controller.closed
            if !controller.closed { reply["error"] = "not saved, so its window stays open" }
        case "front":
            if !offscreen {
                NSApp.activate()
                controller.window.makeKeyAndOrderFront(nil)
            }
            if request["rename"] as? Bool == true { controller.chrome.renaming = true }
        case "rename":
            reply["ok"] = controller.rename(to: request["title"] as? String ?? "")
        case "view":
            if request["fit"] as? Bool == true {
                controller.canvas.fit()
            } else {
                var v = controller.canvas.viewport
                if let z = request["zoom"] as? Double { v.zoom(to: z, about: CGPoint(x: controller.canvas.bounds.midX, y: controller.canvas.bounds.midY)) }
                if let x = request["x"] as? Double, let y = request["y"] as? Double { v.offset = CGPoint(x: x, y: y) }
                controller.canvas.viewport = v
            }
            reply["view"] = ["x": controller.canvas.viewport.offset.x, "y": controller.canvas.viewport.offset.y, "zoom": controller.canvas.viewport.zoom]
        case "add":
            var request = request
            do { try CanvasMarks.keepPicture(&request) } catch {
                reply["ok"] = false
                reply["error"] = error.localizedDescription
                break
            }
            guard let mark = CanvasMarks.mark(request, colour: controller.canvas.style.ink) else {
                reply["ok"] = false
                reply["error"] = "no such mark"
                break
            }
            controller.canvas.model.place(mark)
            controller.canvas.needsDisplay = true
            reply["marks"] = controller.canvas.model.marks.count
        case "style":
            guard let style = CanvasMarks.style(request, from: controller.canvas.style) else {
                reply["ok"] = false
                reply["error"] = "no such style"
                break
            }
            controller.setStyle(style)
        case "export":
            guard let path = request["path"] as? String else { reply["ok"] = false; break }
            controller.export(to: URL(filePath: path))
        default:
            reply["ok"] = false
            reply["error"] = "no request \(request["do"] as? String ?? "")"
        }
        say(reply)
    }

    /// The app menu, Edit (for the title and a text being typed: ⌘C, ⌘V, ⌘A reach the field) and View (full screen).
    private static func menu(_ controller: CanvasWindowController) -> NSMenu {
        let bar = NSMenu()
        func item(_ title: String, _ action: Selector?, _ key: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            return item
        }
        let app = NSMenu(title: "Pilot")
        app.addItem(item("Close Canvas", #selector(NSWindow.performClose(_:)), "q"))
        let canvas = CanvasActions.menu(for: controller)
        let edit = NSMenu(title: "Edit")
        // The fields' own undo; on the canvas ⌘Z and ⇧⌘Z are its marks' (CanvasView), which it takes first.
        edit.addItem(item("Undo", Selector(("undo:")), "z"))
        edit.addItem(item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        edit.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        edit.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        edit.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))
        let view = NSMenu(title: "View")
        view.addItem(item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))
        for (title, menu) in [("Pilot", app), ("Canvas", canvas), ("Edit", edit), ("View", view)] {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = menu
            bar.addItem(top)
        }
        return bar
    }
}

/// Dock › Quit and log out reach the canvas here: saved (or kept aside) first, else the quit is cancelled.
final class CanvasAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { CanvasRole.saveAndExit("asked to quit") }
        return .terminateCancel
    }
}

extension CanvasMarks {
    /// A mark from a `pilot canvas add` request: rectangle, ellipse, diamond (x, y, width, height, filled), line, arrow
    /// (x, y, x2, y2), text (x, y, text).
    static func mark(_ r: [String: Any], colour: UInt32) -> Mark? {
        func n(_ key: String) -> CGFloat? { (r[key] as? Double).map { CGFloat($0) } }
        let colour = (r["colour"] as? String).flatMap(ColourAnswer.value) ?? colour
        let size = (r["size"] as? Int) ?? 3, filled = r["filled"] as? Bool ?? false
        let box = n("x").flatMap { x in n("y").map { y in CGRect(x: x, y: y, width: n("width") ?? 100, height: n("height") ?? 60) } }
        let ends = n("x").flatMap { x in n("y").map { y in (CGPoint(x: x, y: y), CGPoint(x: n("x2") ?? x + 100, y: n("y2") ?? y)) } }
        let kind: Mark.Kind? = switch r["kind"] as? String {
        case "rectangle", "rect": box.map { .rect($0, filled: filled) }
        case "ellipse": box.map { .ellipse($0, filled: filled) }
        case "diamond": box.map { .diamond($0, filled: filled) }
        case "line": ends.map { .line(from: $0.0, to: $0.1) }
        case "arrow": ends.map { .arrow(from: $0.0, to: $0.1, curved: false) }
        case "text": (r["text"] as? String).flatMap { t in box.map { .text(t, at: $0.origin, pill: false) } }
        // Kept first by `keepPicture`, which names it and sizes it.
        case "picture": (r["picture"] as? String).flatMap { name in box.map { .picture(name, in: $0) } }
        default: nil
        }
        return kind.map { Mark(id: 0, kind: $0, colour: colour, size: size, face: TextFace(points: 24)) }
    }

    /// A `pilot canvas add --kind picture --file <path>`: the picture kept in pictures/ and named in the request, its
    /// size the picture's own (at most 480 points) unless one is given.
    static func keepPicture(_ r: inout [String: Any]) throws {
        guard r["kind"] as? String == "picture" else { return }
        guard let path = r["file"] as? String else { throw CanvasStore.Problem("a picture needs --file <path>") }
        let kept = try CanvasPictures.keep(try Data(contentsOf: URL(filePath: path)))
        r["picture"] = kept.name
        if r["width"] == nil { r["width"] = Double(kept.size.width) }
        if r["height"] == nil { r["height"] = Double(kept.size.height) }
    }

    /// A style from a `pilot canvas style` request: look, then ground, pattern, sketchy over it.
    static func style(_ r: [String: Any], from now: CanvasStyle) -> CanvasStyle? {
        var style = now
        if let word = r["look"] as? String {
            guard let look = CanvasStyle.Look(rawValue: word) else { return nil }
            style = .preset(look)
        }
        if let word = r["ground"] as? String {
            guard let rgb = ColourAnswer.value(word) else { return nil }
            style.ground = rgb
            style.look = .custom
        }
        if let word = r["pattern"] as? String {
            guard let pattern = CanvasStyle.Pattern(rawValue: word) else { return nil }
            style.pattern = pattern
        }
        if let sketchy = r["sketchy"] as? Bool { style.sketchy = sketchy }
        return style
    }
}
