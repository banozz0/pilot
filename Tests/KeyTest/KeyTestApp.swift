import AppKit
import SwiftUI
import PilotCore
@testable import Pilot

@MainActor
final class KeyTestApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var test: KeyTest!
    private var window: NSWindow!
    private var panel: NSPanel?
    private let watcher = Process()

    func applicationDidFinishLaunching(_ note: Notification) {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").filter { $0 != .current }
        if let other = others.first { other.activate(); exit(0) }
        try? FileManager.default.createDirectory(at: KeyWatcher.folder, withIntermediateDirectories: true)
        // Both processes of an earlier test ended by force: what its note names is put back first.
        if let left = KeyWatcher.leftBy, !SecureInputMonitor.isAlive(left) { CapsLockRemap.takeBackControl(from: left, note: KeyWatcher.note) }
        test = KeyTest(letter: KeyTest.freeLetter())
        menu()
        window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Hyper Key Test"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: KeyTestView(test: test, start: { [unowned self] in start() }))
        window.setContentSize(window.contentView!.fittingSize)
        window.center()
        test.onPanel = { [unowned self] in show($0) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// No key is touched before the watcher says it watches.
    private func start() {
        guard !watcher.isRunning else { return test.begin() }
        let out = Pipe()
        watcher.executableURL = Bundle.main.executableURL
        watcher.arguments = ["--watch", String(getpid())]
        watcher.standardOutput = out
        // Gone, nothing would put the keys back after a crash: the test ends.
        watcher.terminationHandler = { _ in DispatchQueue.main.async { MainActor.assumeIsolated { NSApp.terminate(nil) } } }
        guard (try? watcher.run()) != nil, out.fileHandleForReading.availableData.starts(with: Data("ready".utf8)) else { return NSApp.terminate(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + KeyWatcher.limit) { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        test.begin()
    }

    func windowDidResignKey(_ note: Notification) { test.pause() }
    func windowDidBecomeKey(_ note: Notification) { test.resume() }
    func applicationDidResignActive(_ note: Notification) { test.pause() }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ note: Notification) { test?.putBack() }

    /// What a bind opens. It never takes the keyboard from the field.
    private func show(_ text: String) {
        panel?.close()
        let panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titlebarAppearsTransparent = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: Label(text, systemImage: "checkmark.circle.fill").font(.title2).foregroundStyle(.green).padding(28))
        panel.setContentSize(panel.contentView!.fittingSize)
        panel.setFrameOrigin(NSPoint(x: window.frame.midX - panel.frame.width / 2, y: window.frame.maxY + 12))
        panel.orderFrontRegardless()
        self.panel = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak panel] in panel?.close() }
    }

    private func menu() {
        let bar = NSMenu(), item = NSMenuItem(), menu = NSMenu()
        // No ⌘Q: Command is the key under test.
        menu.addItem(withTitle: "Quit Hyper Key Test", action: #selector(NSApplication.terminate), keyEquivalent: "")
        item.submenu = menu
        bar.addItem(item)
        NSApp.mainMenu = bar
    }
}

struct KeyTestView: View {
    let test: KeyTest
    let start: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch test.phase {
            case .start: intro
            case .permission: permission
            case .done: done
            case .preparing, .waiting, .paused: steps
            }
        }
        .padding(24)
        .frame(width: 520, height: 400, alignment: .topLeading)
    }

    private var intro: some View {
        Group {
            Text("Seven presses, about a minute").font(.title2.bold())
            Text("This window makes Command, then Option, then Control a Hyper key, only in its own password field. Your own Hyper key and your Pilot settings are not changed.")
            Text("Leave Pilot running. Use the keys on the left of the keyboard unless a step says right. Every key goes back when you close this window, switch to another app, or after 10 minutes.")
            Text("It saves pass or fail for each step, never what you type.").foregroundStyle(.secondary)
            Spacer()
            Button("Start", action: start).controlSize(.large).buttonStyle(.borderedProminent)
        }
    }

    private var permission: some View {
        Group {
            Text("One permission first").font(.title2.bold())
            Text("The test listens to the keyboard the way Pilot does, so macOS asks you to allow it. Press the button, then switch on Hyper Key Test in the list. The test goes on by itself.")
            Text("You can remove it from the list when you are done.").foregroundStyle(.secondary)
            Spacer()
            Button("Open Accessibility settings") { test.askPermission() }.controlSize(.large).buttonStyle(.borderedProminent)
        }
    }

    private var steps: some View {
        Group {
            let number = (KeyTest.Step.allCases.firstIndex(of: test.step) ?? 0) + 1
            Text("Step \(number) of \(KeyTest.Step.allCases.count)").foregroundStyle(.secondary)
            Text(test.step.title(test.letter)).font(.title2.bold())
            Text(test.step.expected)
            PasswordField(test: test).frame(height: 28)
            HStack(spacing: 8) {
                switch test.phase {
                case .paused: Text("Paused. Every key is itself. Click this window to go on.")
                case .waiting: Image(systemName: "keyboard"); Text("Press it now.")
                default:
                    if test.said.isEmpty { ProgressView().controlSize(.small); Text("Getting ready. Let go of every key.") }
                    else { Image(systemName: test.results[test.step] == .pass ? "checkmark.circle.fill" : "xmark.circle.fill"); Text(test.said) }
                }
            }
            .foregroundStyle(test.results[test.step] == .pass ? AnyShapeStyle(.green) : AnyShapeStyle(.primary))
            Spacer()
            HStack {
                Button("Nothing happened") { test.didNothing() }
                Button("Skip") { test.skip() }
            }
            .disabled(test.phase != .waiting)
        }
    }

    private var done: some View {
        Group {
            Text("Done").font(.title2.bold())
            VStack(alignment: .leading, spacing: 8) {
                ForEach(KeyTest.Step.allCases, id: \.self) { step in row(step.name(test.letter), test.results[step] ?? .skipped) }
                row("Every key is itself again", test.keysBack == true ? .pass : .fail)
            }
            if test.results.values.contains(.fail) {
                Text("A step failed? Quit Pilot, open this test again and repeat it. If it passes then, the two got in each other's way, and the fix itself works.")
            } else {
                Text("This proves the new key code on this Mac. It does not prove the next Pilot build itself.").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Close") { NSApp.terminate(nil) }.controlSize(.large).buttonStyle(.borderedProminent)
        }
    }

    private func row(_ name: String, _ result: KeyTest.Result) -> some View {
        HStack {
            Image(systemName: result == .pass ? "checkmark.circle.fill" : result == .fail ? "xmark.circle.fill" : "minus.circle")
                .foregroundStyle(result == .pass ? .green : result == .fail ? .red : .secondary)
            Text(name)
            Spacer()
            Text(result == .pass ? "Pass" : result == .fail ? "Fail" : "Skipped").foregroundStyle(.secondary)
        }
    }
}

/// A password field as any app has one: macOS's own, which turns secure input on itself.
private struct PasswordField: NSViewRepresentable {
    let test: KeyTest

    func makeNSView(context: Context) -> NSSecureTextField {
        let field = NSSecureTextField()
        field.placeholderString = "Password"
        test.clearField = { [weak field] in field?.stringValue = "" }
        test.focusField = { [weak field] in DispatchQueue.main.async { field?.window?.makeFirstResponder(field) } }
        test.focusField()
        return field
    }
    func updateNSView(_ field: NSSecureTextField, context: Context) { }
}

/// `--render <folder>`: each screen to a picture, with no window, no key taken and nothing saved.
enum KeyTestRenders {
    @MainActor static func run() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let folder = URL(filePath: CommandLine.arguments.dropFirst(2).first ?? NSTemporaryDirectory())
        let passed = Dictionary(uniqueKeysWithValues: KeyTest.Step.allCases.map { ($0, KeyTest.Result.pass) })
        let screens: [(KeyTest.Phase, KeyTest.Step, [KeyTest.Step: KeyTest.Result], String, Bool?)] = [
            (.start, .bug, [:], "", nil), (.permission, .bug, [:], "", nil), (.waiting, .bug, [:], "", nil),
            (.preparing, .command, [.command: .pass], "It worked.", nil), (.done, .control, passed, "", true), (.done, .control, passed.merging([.command: .fail]) { $1 }, "", true),
        ]
        for (i, screen) in screens.enumerated() {
            let test = KeyTest(letter: KeyTest.freeLetter())
            test.seed(screen.0, screen.1, results: screen.2, said: screen.3, keysBack: screen.4)
            let view = NSHostingView(rootView: KeyTestView(test: test, start: { }).background(Color(nsColor: .windowBackgroundColor)))
            view.frame = NSRect(origin: .zero, size: view.fittingSize)
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: .now + 0.2)
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "screen-\(i + 1).png"))
        }
        exit(0)
    }
}
