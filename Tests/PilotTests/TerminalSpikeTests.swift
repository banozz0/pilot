import AppKit
import Darwin
import Foundation
import MachO
import Testing
@testable import Pilot

extension TerminalSuites {
    /// The engine checks of the bar drops spike (T1, branch spike/bar-drop-terminal), run on the libghostty T11 builds from
    /// source: a shell in a borderless window never ordered in, every check read off Ghostty's screen buffer, never pixels.
    /// `/bin/zsh -f` keeps Sven's rc files out, and Ghostty runs without his config unless PILOT_GHOSTTY_USER_CONFIG=1.
    @MainActor @Suite(.serialized) struct TerminalSpikeTests {
        nonisolated static let env = ProcessInfo.processInfo.environment

        static func until(_ seconds: Double, _ done: () -> Bool) -> Bool { TerminalDropTests.until(seconds, done) }

        /// A started shell at its prompt, in a window holding its view; without `login`, as NoLogin says.
        static func shell(_ command: String = "/bin/zsh -f", login: Bool = true) -> (NSWindow, TerminalSurface) {
            // PILOT_GHOSTTY_USER_CONFIG=1 runs every check under Sven's own Ghostty config, as the drop does.
            TerminalDropTests.useBuiltResources()
            TerminalDropTests.chooseConfig()
            let term = TerminalSurface(command: command)
            let window = NSWindow(contentRect: term.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = term
            window.makeFirstResponder(term)
            _ = GhosttyRuntime.app   // its config asks for the user too, and is to get him
            let back = login ? nil : NoLogin.begin()
            defer { back?() }
            term.start()
            #expect(until(15) { term.screenText().contains("%") }, "no prompt: \(term.screenText())")
            return (window, term)
        }

        static func key(_ chars: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], in window: NSWindow) -> NSEvent {
            TerminalDropTests.keyEvent(chars, code, flags, window: window)
        }

        @Test("A shell echoes a marker read off Ghostty's screen; hidden, it still answers")
        func marker() throws {
            let (window, term) = Self.shell(login: false)
            defer { term.terminate(); window.close() }
            term.type("echo SPIKE_$((6*7))\r")
            #expect(Self.until(10) { term.screenText().contains("SPIKE_42") }, "\(term.screenText())")
            window.contentView = nil
            term.type("echo HIDDEN_$((5*5))\r")
            #expect(Self.until(10) { term.screenText().contains("HIDDEN_25") })
        }

        @Test("Escape, Control+C and Shift+Return reach the shell through Ghostty's own key handling")
        func keys() throws {
            let (window, term) = Self.shell(login: false)
            defer { term.terminate(); window.close() }
            term.type("cat -v\r")
            #expect(Self.until(5) { term.screenText().contains("cat -v") })
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            term.keyDown(with: Self.key("\u{1b}", 53, in: window))
            term.keyDown(with: Self.key("\r", 36, in: window))
            // The tty echoes ESC as ^[, then cat prints the line back: two ^[ means the byte reached the pty.
            #expect(Self.until(5) { term.screenText().components(separatedBy: "^[").count - 1 >= 2 }, "\(term.screenText())")
            term.keyDown(with: Self.key("c", 8, .control, in: window))
            #expect(Self.until(5) { term.screenText().trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("%") })

            // As Claude Code asks for it: the kitty keyboard protocol on, Shift+Return arrives as its own sequence, not a bare CR.
            term.type("printf '\\e[>1u'; cat -v\r")
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            term.keyDown(with: Self.key("\r", 36, .shift, in: window))
            term.keyDown(with: Self.key("\r", 36, in: window))
            #expect(Self.until(5) { term.screenText().contains("^[[13;2u") }, "\(term.screenText())")
        }

        /// Claude Code in the terminal (PILOT_LIVE=1): draws its screen, Ctrl+C twice quits it. No prompt is sent, so no model call.
        @Test("Claude Code draws in Ghostty and quits on Ctrl+C twice", .enabled(if: env["PILOT_LIVE"] == "1"))
        func claudeCode() throws {
            let (window, term) = Self.shell()
            defer { term.terminate(); window.close() }
            term.type("cd; PATH=$HOME/.local/bin:/opt/homebrew/bin:$PATH claude --model haiku --effort low\r")
            #expect(Self.until(30) { let s = term.screenText(); return s.contains("╭") || s.contains("Claude Code") || s.contains("trust") })
            // Keys before Claude Code is up are dropped: wait for its footer. No key that could send a prompt: Return,
            // Shift+Return and bash mode ("!") each start a model turn.
            _ = Self.until(20) { term.screenText().contains("shift+tab") }
            term.keyDown(with: Self.key("\u{1b}", 53, in: window))
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            term.keyDown(with: Self.key("c", 8, .control, in: window))
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            term.keyDown(with: Self.key("c", 8, .control, in: window))
            #expect(Self.until(10) { term.screenText().trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("%") }, "\(term.screenText())")
        }

        /// Sven's ~/.config/ghostty as the drop reads it (PILOT_GHOSTTY_USER_CONFIG=1): it parses clean, the look comes with it.
        @Test("The user's Ghostty config loads clean", .enabled(if: env["PILOT_GHOSTTY_USER_CONFIG"] == "1"))
        func userConfig() throws {
            let report = GhosttyRuntime.userConfigReport()
            print("[ghostty] user config: font-size \(report.fontSize) · diagnostics \(report.diagnostics)")
            #expect(report.fontSize > 0 && report.diagnostics.isEmpty)
        }

        /// Ghostty's own terminfo and shell integration are found (build-ghosttykit.sh's, which Pilot.app carries): TERM is
        /// xterm-ghostty and the shell can read its entry there, not in a copy of the Mac's own (~/.terminfo), which infocmp falls back to.
        @Test("TERM is xterm-ghostty and its terminfo resolves")
        func terminfo() throws {
            let (window, term) = Self.shell(login: false)
            defer { term.terminate(); window.close() }
            term.type("echo TERM_IS_$TERM; infocmp -A \"$TERMINFO\" \"$TERM\" >/dev/null && echo TI_$((6*7))\r")
            #expect(Self.until(10) { term.screenText().contains("TERM_IS_xterm-ghostty") && term.screenText().contains("TI_42") }, "\(term.screenText())")
        }

        /// The idle cost the terminal adds (PILOT_SPIKE_IDLE=1): footprint and CPU of this test host, before Ghostty, shown,
        /// and hidden with the shell alive for 60 s. Deltas count; the host is not Pilot.
        @Test("Idle cost, shown and hidden", .enabled(if: env["PILOT_SPIKE_IDLE"] == "1"))
        func idle() throws {
            func footprintMB() -> Double {
                var info = rusage_info_v0()
                _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V0, $0) } }
                return Double(info.ri_phys_footprint) / 1_048_576
            }
            func cpuSeconds() -> Double {
                var usage = rusage()
                getrusage(RUSAGE_SELF, &usage)
                return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
            }
            func cpuPercent(over seconds: Double) -> Double {
                let start = cpuSeconds()
                RunLoop.main.run(until: Date().addingTimeInterval(seconds))
                return (cpuSeconds() - start) / seconds * 100
            }
            RunLoop.main.run(until: Date().addingTimeInterval(2))
            let before = footprintMB(), beforeCPU = cpuPercent(over: 10)
            let (window, term) = Self.shell()
            defer { term.terminate(); window.close() }
            let shownCPU = cpuPercent(over: 20), shown = footprintMB()
            window.contentView = nil
            let hiddenCPU = cpuPercent(over: 60), hidden = footprintMB()
            print(String(format: "[ghostty] idle: before %.1f MB %.2f%% · shown +%.1f MB %.2f%% · hidden 60 s +%.1f MB %.2f%%",
                         before, beforeCPU, shown - before, shownCPU, hidden - before, hiddenCPU))
        }
    }
}

/// Ghostty starts every shell under /usr/bin/login, which macOS refuses inside a sandbox, where agents run their tests. Told
/// there is no such user it starts /bin/sh itself (its own fallback, termio/Exec.zig's "empty passwd"), inside the same
/// sandbox. So the loaded pack's one import of getpwuid_r answers "no user" while a shell starts; the file, which the pin
/// guards, stays as it is. These tests say nothing about login: after a change to the terminal it is opened once by hand.
private enum NoLogin {
    typealias Lookup = @convention(c) (uid_t, UnsafeMutablePointer<passwd>?, UnsafeMutablePointer<CChar>?, Int,
                                       UnsafeMutablePointer<UnsafeMutablePointer<passwd>?>?) -> Int32
    static let nobody: Lookup = { _, _, _, _, found in
        found?.pointee = nil
        return 0
    }

    /// Starts answering "no user"; the closure puts the real lookup back.
    @MainActor static func begin() -> (() -> Void)? {
        guard let real = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "getpwuid_r"), let slot = slot(holding: real) else {
            Issue.record("the terminal pack no longer imports getpwuid_r where this looks for it")
            return nil
        }
        set(slot, unsafeBitCast(nobody, to: UnsafeMutableRawPointer.self))
        return { set(slot, real) }
    }

    /// Where the pack keeps the address of `function`, in its table of imports.
    @MainActor private static func slot(holding function: UnsafeMutableRawPointer) -> UnsafeMutablePointer<UnsafeMutableRawPointer?>? {
        var image = Dl_info(), size: UInt = 0
        guard let api = GhosttyRuntime.loaded?.api, dladdr(unsafeBitCast(api.surface_free, to: UnsafeRawPointer.self), &image) != 0,
              let header = image.dli_fbase?.assumingMemoryBound(to: mach_header_64.self),
              let table = getsectiondata(header, "__DATA_CONST", "__got", &size) else { return nil }
        let count = Int(size) / MemoryLayout<UnsafeMutableRawPointer?>.stride
        return table.withMemoryRebound(to: UnsafeMutableRawPointer?.self, capacity: count) { slots in
            (0..<count).first { slots[$0] == function }.map { slots + $0 }
        }
    }

    /// Writes one import; dyld leaves the table read-only.
    private static func set(_ slot: UnsafeMutablePointer<UnsafeMutableRawPointer?>, _ function: UnsafeMutableRawPointer) {
        let size = Int(getpagesize())
        let page = UnsafeMutableRawPointer(bitPattern: UInt(bitPattern: slot) & ~UInt(size - 1))
        guard mprotect(page, size, PROT_READ | PROT_WRITE) == 0 else {
            Issue.record("the pack's imports stay read-only: \(String(cString: strerror(errno)))")
            return
        }
        slot.pointee = function
        mprotect(page, size, PROT_READ)
    }
}
