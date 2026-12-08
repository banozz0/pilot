import AppKit
import PilotCore
import SwiftUI

/// Pilot's own Allow prompt for the control gate (ADR 0013): a HUD naming the asking program and the exact thing, whole,
/// Deny first and the default, Escape denying. It never takes focus from Sven's window, so no key he is typing can allow.
/// One shows at a time; a second ask waits its turn, and the gate's clock runs while it waits. While the AI chat shows a
/// turn running a `pilot` command, the question goes on that command's row instead (T16), the same words and answers.
@MainActor
enum AllowPrompt {
    /// The gate every verb family asks through.
    static let gate = ControlGate { ask, peer in await decide(ask, peer: peer) }
    /// Where else the question may go first, given who asks: Allow or Deny, or nil when it is not shown there. The AI chat
    /// signs its own up (AIChatPanel.shared); none, and the HUD asks.
    static var inline: (@MainActor (ControlGate.Ask, String) async -> Bool?)?
    private static var turn: Task<Bool, Never>?
    private static var open: (panel: NSPanel, answer: CheckedContinuation<Bool, Never>, title: String)?
    /// Which showing the panel is, so a late cancel closes its own and never the next one's.
    private static var showing = 0
    private static let denyUnasked = isTestRun && ProcessInfo.processInfo.environment["PILOT_SANDBOX_DENY"] == "1"

    /// An Allow line for Pilot's log, and on stdout in a sandbox run, where its checks read it.
    static func trace(_ line: String) {
        log.notice("\(line, privacy: .public)")
        if denyUnasked || isSandboxHost {
            print(line)
            fflush(stdout)
        }
    }

    /// Shows the question once every earlier one is answered; cancelled (the gate's clock ran out), it closes or never shows.
    static func decide(_ ask: ControlGate.Ask, peer: ControlPeer?) async -> Bool {
        // PILOT_SANDBOX_DENY=1 (test runs only, settings-process T2): denied at once, nothing drawn, so a sandbox check of
        // the gate never puts a panel on Sven's screen.
        if denyUnasked {
            trace("ALLOW denied (sandbox): \(ask.text)")
            return false
        }
        let before = turn
        let mine = Task {
            _ = await before?.value
            if !Task.isCancelled, let answer = await inline?(ask, program(peer)) { return answer }
            return Task.isCancelled ? false : await show(ask, peer: peer)
        }
        turn = mine
        return await withTaskCancellationHandler { await mine.value } onCancel: { mine.cancel() }
    }

    private static func show(_ ask: ControlGate.Ask, peer: ControlPeer?) async -> Bool {
        showing += 1
        let mine = showing
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let p = HUD.makePanel(AllowPromptView(program: program(peer), ask: ask) { close(allowing: $0, $0 ? "Allow" : "Deny") }
                    .onGeometryChange(for: CGSize.self, of: \.size) { refit($0, mine) })
                p.escape = { close(allowing: false, "Deny (Escape)") }
                p.orderFrontRegardless()
                open = (p, continuation, ask.title)
                log.notice("ALLOW asked on the HUD: \(ask.title, privacy: .public): \(ask.detail, privacy: .private)")
            }
        } onCancel: {
            // Only the gate's clock cancels a question (ControlGate.decide): the HUD went unanswered.
            Task { @MainActor in if showing == mine { close(allowing: false, "unanswered in time") } }
        }
    }

    /// The panel fitted about its centre to the prompt's new size, as Show details opens or closes; nothing once another
    /// showing replaced it.
    private static func refit(_ face: CGSize, _ mine: Int) {
        guard showing == mine, let panel = open?.panel as? KeyPanel else { return }
        let size = PopSurface.window(face, panel.margins)
        guard abs(panel.frame.width - size.width) >= 1 || abs(panel.frame.height - size.height) >= 1 else { return }
        panel.setFrame(CGRect(x: panel.frame.midX - size.width / 2, y: panel.frame.midY - size.height / 2,
                              width: size.width, height: size.height), display: true)
    }

    /// Ends the HUD's question; `how` goes in the log beside the question asked (Sven, 2026-12-06: a missed card left no line).
    private static func close(allowing allowed: Bool, _ how: String) {
        guard let (panel, answer, title) = open else { return }
        open = nil
        log.notice("ALLOW on the HUD \(how, privacy: .public): \(title, privacy: .public)")
        panel.orderOut(nil)
        answer.resume(returning: allowed)
    }

    /// The program behind the request: the peer is the pilot command, so its first ancestor that is not a shell, as
    /// "pilot, from claude"; the peer's own name when none is found. Each name is the one the process gave itself.
    static func program(_ peer: ControlPeer?) -> String {
        guard let peer, let own = process(peer.pid) else { return "a program" }
        var parent = own.parent
        for _ in 0..<4 {
            guard parent > 1, let p = process(parent) else { break }
            if !shells.contains(p.name) { return "\(own.name), from \(p.name)" }
            parent = p.parent
        }
        return own.name
    }

    private static let shells: Set<String> = ["sh", "bash", "zsh", "fish", "dash", "login", "-zsh", "-bash"]

    /// A process's short name and parent, from the kernel's process table.
    private static func process(_ pid: pid_t) -> (name: String, parent: pid_t)? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (name, info.kp_eproc.e_ppid)
    }
}

extension ControlGate.Ask {
    /// The question running action `id` asks, its quicklink or extension command read from the live stores.
    @MainActor static func running(_ id: String) -> Self? {
        run(id, quicklinks: QuicklinkBook.shared.links, extensions: Extension.find().extensions)
    }
}

/// The prompt's face: the extension alert in Sven's style, naming who asks, then the exact thing whole with every hidden
/// character written out (ControlGate.Ask.visible; the gate denies one too long to show whole), then Deny, primary, and
/// Allow. An ask with a summary leads with its headline and short lines instead, the whole behind Show details, which
/// answers nothing.
struct AllowPromptView: View {
    @Environment(\.style) private var style
    let program: String
    let ask: ControlGate.Ask
    @State var details = false
    let answer: (Bool) -> Void

    var body: some View {
        // The kinds never run: a press answers by its index, and the first button, Deny, is the primary one.
        let buttons = [Extension.Item.Action(kind: .hud("Deny"), title: "Deny"), Extension.Item.Action(kind: .hud("Allow"), title: "Allow")]
        let toggle = ask.summary.map { _ in
            AnyView(Button(details ? "Hide details" : "Show details") { details.toggle() }
                .buttonStyle(.plain).styleText(\.caption).foregroundStyle(style.color(\.text2)).padding(.trailing, 6))
        }
        // The words the request sends on (a pull request's title and body), whole, in a scroll under the buttons.
        let sent = ask.message.map { message in
            AnyView(ScrollView {
                Text(verbatim: Self.message(message)).font(.system(size: 11, design: .monospaced)).foregroundStyle(style.color(\.text))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            .frame(height: 260)
            .background(RoundedRectangle(cornerRadius: 6).fill(style.color(\.text).opacity(0.05)))
            .padding(.top, 10))
        }
        ExtensionAlertView(alert: Extension.AlertSpec(text: Self.heading(ask, program), note: Self.note(ask, program, details: details),
                                                      actions: buttons), extra: toggle, below: sent) {
            answer($0 == 1)
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    // The words both faces say, the HUD and the chat's row (T16).

    /// "Allow pilot, from claude?"
    static func question(_ program: String) -> String { "Allow \(ControlGate.Ask.visible(program))?" }

    /// The summary's headline, else who asks.
    static func heading(_ ask: ControlGate.Ask, _ program: String) -> String {
        ask.summary.map { line($0.headline) } ?? question(program)
    }

    static func points(_ summary: ControlGate.Ask.Summary) -> String { summary.points.map(line).joined(separator: "\n") }

    /// `text` escaped as the thing is, but a line break inside it only marked ⏎, so a path or a name in a summary can
    /// never start a line of its own that reads as Pilot's.
    static func line(_ text: String) -> String { ControlGate.Ask.visible(text).replacingOccurrences(of: "⏎\n", with: "⏎", options: .literal) }

    /// Under the heading: the summary's lines, or with `details` the thing whole, then who asks and the warning; an ask
    /// with no summary shows the thing whole and the warning, as it always has.
    static func note(_ ask: ControlGate.Ask, _ program: String, details: Bool) -> String {
        guard let summary = ask.summary else { return thing(ask, joiner: ":\n") + "\n\n" + warning }
        let asked = "Asked by \(ControlGate.Ask.visible(program))."
        if details { return thing(ask, joiner: ":\n") + "\n\n" + asked + " " + warning }
        return points(summary) + "\n\n" + asked + " " + deadline
    }

    /// "Run shell: brew upgrade", every hidden character written out; a plan's rows a line each, a line break inside one
    /// written out; an ask's own lines a line each, a line break inside one only marked ⏎ (`line`).
    static func thing(_ ask: ControlGate.Ask, joiner: String = ": ") -> String {
        let detail = !ask.rows.isEmpty ? ask.rows.map { ControlGate.Ask.visible($0.line) }.joined(separator: "\n")
            : ask.lines.map { $0.map(line).joined(separator: "\n") } ?? ControlGate.Ask.visible(ask.detail)
        return ControlGate.Ask.visible(ask.title) + joiner + detail
    }

    /// A message as it is sent, a line each: every hidden character written out, as `visible` does, its backslashes
    /// left single (the message is Markdown, and runs nothing).
    static func message(_ text: String) -> String {
        text.components(separatedBy: "\n").map { ControlGate.Ask.visible($0).replacingOccurrences(of: "\\\\", with: "\\") }
            .joined(separator: "\n")
    }

    static let warning = "Program names are what each process calls itself. Nothing runs unless you press Allow; no answer in "
        + "\(ControlGate.wait.components.seconds) s denies."
    static let deadline = "No answer in \(ControlGate.wait.components.seconds) s denies."
}
