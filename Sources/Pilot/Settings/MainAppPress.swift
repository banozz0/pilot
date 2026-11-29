import Foundation
import PilotCore

/// A page's control that only the main app runs (it changes the Mac, other apps' files or Pilot's folder): in the settings
/// process the control sends its verb over the link and shows the answer, as Record sends `record-key` (the dead-buttons
/// fix of settings-process). Each verb a control sends here is on the child's page-verb list (ControlPeer.pageRequest), so
/// the press in its window is the confirmation and nothing asks Allow again; a confirm the control shows stays before it.
@MainActor
enum MainApp {
    /// The verb's failure as the page shows it: the main app's own words.
    struct Failure: LocalizedError, CustomStringConvertible {
        let message: String
        var description: String { message }
        var errorDescription: String? { message }
    }

    /// `pilot <verb> <args>` in the main app, its result, or its error as a Failure.
    @discardableResult
    static func press(_ verb: String, _ args: [String], quiet: Bool = false) async throws(Failure) -> JSONValue {
        let answer = await SettingsMirror.shared.send(ControlRequest(verb: verb, args: args), logged: !quiet)
        return try result(answer)
    }

    /// A download's row read again each second while `read` says it is still busy (a model's, the terminal's).
    static func followWhileBusy(_ read: @escaping @MainActor () async -> Bool) -> Task<Void, Never> {
        Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard await read() else { return }
            }
        }
    }

    private static func result(_ answer: ControlAnswer) throws(Failure) -> JSONValue {
        guard answer.ok else { throw Failure(message: answer.error?.message ?? "Pilot did not answer") }
        return answer.result ?? .null
    }

    /// The same, answered before it returns, for a store's save that its caller makes in one go (a widget's trust or
    /// setting): the main app answers these at once, so the wait is the socket's round trip.
    @discardableResult
    static func pressNow(_ verb: String, _ args: [String]) throws(Failure) -> JSONValue {
        guard let link = SettingsLink() else { throw Failure(message: "no link to Pilot") }
        let answer = SettingsLink.exchange(link.path, ControlRequest(verb: verb, args: args))
        linkLog.notice("link: \(verb, privacy: .public) answered \(SettingsMirror.said(answer), privacy: .public)")
        return try result(answer)
    }
}

/// Voice's model rows in the settings process: Download, Cancel and Remove are `pilot model` in the main app, which runs
/// the download, and the rows take its state (`pilot model`'s rows), read again each second while one is busy.
@MainActor
enum RemoteModels {
    private static var following: Task<Void, Never>?

    static func press(_ sub: String, _ id: String) {
        Task { @MainActor in
            do { adopt(try await MainApp.press("model", [sub, id])) } catch { adopt(id, .failed(error.localizedDescription)); return }
            guard following == nil else { return }
            following = MainApp.followWhileBusy {
                let busy = ((try? await MainApp.press("model", [], quiet: true)) ?? .null).items.compactMap(adopt).contains(where: \.isBusy)
                if !busy { following = nil }
                return busy
            }
        }
    }

    @discardableResult
    private static func adopt(_ row: JSONValue) -> SpeechModel.State? {
        guard let id = row.fields["id"]?.string, let state = SpeechModel.State(fields: row.fields) else { return nil }
        adopt(id, state)
        return state
    }

    private static func adopt(_ id: String, _ state: SpeechModel.State) {
        if id == "kokoro" { return KokoroModel.shared.adopt(state) }
        SpeechModels.shared.all.first { $0.choice.rawValue == id }?.adopt(state)
    }
}
