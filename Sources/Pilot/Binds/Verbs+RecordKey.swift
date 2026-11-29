import Foundation
import PilotCore

extension ControlVerbs {
    /// `pilot record-key` (settings-process T2): Record for the settings process, which has no tap. The main app's tap
    /// takes the next Hyper key, or plain combo, instead of running it, and answers it (its label and its fields), or null
    /// once `--timeout` passes; `--stop` ends a recording early, so a key typed after Esc runs as usual. It asks Allow: the
    /// next key typed would otherwise reach any program that asks. The settings process's own press is its confirmation
    /// (ControlPeer.trusted).
    func registerRecordKey() {
        register(ControlVerb("record-key", help: "Takes the next key pressed under Hyper, or a plain combo, instead of running it, and answers it; null when none came in time.",
                             usage: "pilot record-key [--timeout <seconds>] [--hyper-only] [--turn <n>] | pilot record-key --stop [--turn <n>]",
                             flags: [.init("timeout", help: "seconds to wait, 1 to 60; 10 by default"),
                                     .init("hyper-only", help: "only a Hyper key; every other key types as usual (Rings' Record key)", takesValue: false),
                                     .init("stop", help: "end the recording that is waiting; it answers null", takesValue: false),
                                     .init("turn", help: "the caller's own count: a stop with one ends only the recording started with it")]) { call throws(ControlError) in
            let args = call.arguments()
            if args.has("stop") {
                // A late stop never ends the recording after it.
                guard args.value("turn") == nil || args.value("turn") == RecordKeyVerb.turn else { return .object(["stopped": .bool(false)]) }
                RecordKeyVerb.finish?(nil)
                return .object(["stopped": .bool(true)])
            }
            let timeout = try args.value("timeout").map { word throws(ControlError) in
                guard let seconds = Double(word), (1...60).contains(seconds) else { throw ControlError(.outOfRange, "--timeout takes 1 to 60 seconds") }
                return seconds
            } ?? 10
            guard let engine = Engine.shared else { throw ControlError(.notReady, "Pilot's key engine is not running") }
            return try await AllowPrompt.gate.allow(ControlGate.Ask("Record the next key", "for \(Int(timeout)) s"), peer: call.peer) { () async -> JSONValue in
                RecordKeyVerb.finish?(nil)
                let recorded: Key? = await withCheckedContinuation { done in
                    var timer: Task<Void, Never>?
                    let finish: (Key?) -> Void = { key in
                        guard RecordKeyVerb.finish != nil else { return }
                        RecordKeyVerb.finish = nil
                        timer?.cancel()
                        engine.recordKey(nil)
                        done.resume(returning: key)
                    }
                    RecordKeyVerb.finish = finish
                    RecordKeyVerb.turn = args.value("turn")
                    engine.recordKey(onlyHyper: args.has("hyper-only"), finish)
                    timer = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(timeout))
                        if !Task.isCancelled { finish(nil) }
                    }
                }
                guard let recorded else { return .object(["recorded": .null]) }
                return .object(["recorded": .string(recorded.label), "keyCode": .number(Double(recorded.keyCode)),
                                "modifiers": .number(Double(recorded.modifiers.rawValue)), "hyper": .bool(recorded.hyper)])
            }
        })
    }
}

/// The one recording `record-key` holds; nil while none waits.
@MainActor
enum RecordKeyVerb {
    static var finish: ((Key?) -> Void)?
    static var turn: String?
}

/// Record in the settings process (settings-process T2): `record-key` in the main app, whose tap takes the key; a stop
/// (`recordKey(nil)`, Esc, the editor closing) ends the main app's wait at once, so the key after it runs as usual.
@MainActor
enum RemoteRecord {
    /// Which recording is current: a stop or a new one moves it on, and an older answer is dropped.
    private static var turn = 0

    static func record(onlyHyper: Bool, _ done: ((Key) -> Void)?) {
        turn += 1
        let mine = turn
        guard let done else {
            Task { _ = await SettingsMirror.shared.send(ControlRequest(verb: "record-key", args: ["--stop", "--turn", String(mine - 1)])) }
            return
        }
        Task {
            let answer = await SettingsMirror.shared.send(ControlRequest(verb: "record-key", args: ["--timeout", "60", "--turn", String(mine)]
                                                                         + (onlyHyper ? ["--hyper-only"] : [])))
            guard mine == turn, case .object(let fields)? = answer.result, case .number(let code)? = fields["keyCode"],
                  case .number(let modifiers)? = fields["modifiers"], case .bool(let hyper)? = fields["hyper"] else { return }
            done(Key(keyCode: Int64(code), modifiers: Modifiers(rawValue: UInt8(modifiers)), hyper: hyper))
        }
    }
}
