import Foundation
import PilotCore

extension ControlVerbs {
    /// `pilot record-key` (settings-process T2): the Binds editor's Record for the settings process, which has no tap. The
    /// main app's tap takes the next Hyper key, or plain combo, instead of running it, and answers it, or null once
    /// `--timeout` passes. It asks Allow: the next key typed would otherwise reach any program that asks. The settings
    /// process's own press is its confirmation (ControlPeer.trusted).
    func registerRecordKey() {
        register(ControlVerb("record-key", help: "Takes the next key pressed under Hyper, or a plain combo, instead of running it, and answers it; null when none came in time.",
                             usage: "pilot record-key [--timeout <seconds>] [--hyper-only]",
                             flags: [.init("timeout", help: "seconds to wait, 1 to 60; 10 by default"),
                                     .init("hyper-only", help: "only a Hyper key; every other key types as usual (Rings' Record key)", takesValue: false)]) { call throws(ControlError) in
            let args = call.arguments()
            let timeout = try args.value("timeout").map { word throws(ControlError) in
                guard let seconds = Double(word), (1...60).contains(seconds) else { throw ControlError(.outOfRange, "--timeout takes 1 to 60 seconds") }
                return seconds
            } ?? 10
            guard let engine = Engine.shared else { throw ControlError(.notReady, "Pilot's key engine is not running") }
            return try await AllowPrompt.gate.allow(ControlGate.Ask("Record the next key", "for \(Int(timeout)) s"), peer: call.peer) { () async -> JSONValue in
                let recorded: Key? = await withCheckedContinuation { done in
                    var timer: Task<Void, Never>?
                    var answered = false
                    let finish: (Key?) -> Void = { key in
                        guard !answered else { return }
                        answered = true
                        timer?.cancel()
                        engine.recordKey(nil)
                        done.resume(returning: key)
                    }
                    engine.recordKey(onlyHyper: args.has("hyper-only"), finish)
                    timer = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(timeout))
                        if !Task.isCancelled { finish(nil) }
                    }
                }
                return .object(["recorded": recorded.map { .string($0.label) } ?? .null])
            }
        })
    }
}
