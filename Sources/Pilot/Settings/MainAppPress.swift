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
    static func press(_ verb: String, _ args: [String]) async throws(Failure) -> JSONValue {
        let answer = await SettingsMirror.shared.send(ControlRequest(verb: verb, args: args))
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
        guard answer.ok else { throw Failure(message: answer.error?.message ?? "Pilot did not answer") }
        return answer.result ?? .null
    }
}

extension JSONValue {
    /// An answer's fields, none for any other value.
    var fields: [String: JSONValue] { if case .object(let fields) = self { fields } else { [:] } }
    /// An answer's array, none for any other value.
    var items: [JSONValue] { if case .array(let items) = self { items } else { [] } }
}

/// Voice's model rows in the settings process: Download, Cancel and Remove are `pilot model` in the main app, which runs
/// the download, and the rows take its state (`pilot model`'s rows), read again each second while one is busy.
@MainActor
enum RemoteModels {
    private static var following: Task<Void, Never>?

    static func press(_ sub: String, _ id: String) {
        Task { @MainActor in
            do { adopt(try await MainApp.press("model", [sub, id])) } catch { adopt(id, .failed(error.localizedDescription)); return }
            follow()
        }
    }

    /// Every row read until none is downloading or preparing.
    private static func follow() {
        guard following == nil else { return }
        following = Task { @MainActor in
            defer { following = nil }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard case .array(let rows)? = try? await MainApp.press("model", []) else { return }
                let states = rows.compactMap(adopt)
                guard states.contains(where: { if case .downloading = $0 { true } else { $0 == .preparing } }) else { return }
            }
        }
    }

    @discardableResult
    private static func adopt(_ row: JSONValue) -> SpeechModel.State? {
        guard case .object(let fields) = row, let id = fields["id"]?.string, let state = state(fields) else { return nil }
        adopt(id, state)
        return state
    }

    private static func adopt(_ id: String, _ state: SpeechModel.State) {
        if id == "kokoro" { return KokoroModel.shared.adopt(state) }
        SpeechModels.shared.all.first { $0.choice.rawValue == id }?.adopt(state)
    }

    /// A row's state as the row draws it.
    private static func state(_ fields: [String: JSONValue]) -> SpeechModel.State? {
        switch fields["state"]?.string {
        case "absent": .absent
        case "downloading": if case .number(let percent)? = fields["percent"] { .downloading(percent / 100) } else { .downloading(0) }
        case "preparing": .preparing
        case "ready": .ready
        case "failed": .failed(fields["problem"]?.string ?? "The download stopped. Try again.")
        default: nil
        }
    }
}
