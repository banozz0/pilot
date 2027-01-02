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

    /// A page's edit to a store the settings process holds only a copy of (its defaults are a throwaway suite), sent as
    /// the `pilot add|remove <collection>` that makes the same edit in the main app, as the Clipboard page's Never record
    /// from goes (live bug, Sven 2026-12-08: a Monitor pick stayed in the settings process). Nil in the main app. It goes
    /// after the saves queued before it (a preset's file, StoreSync), its answer unread.
    typealias Send = @MainActor (_ verb: String, _ args: [String]) -> Void
    static let route: Send? = PilotFolder.readOnly ? forward : nil
    static func forward(_ verb: String, _ args: [String]) { Task { StoreSync.request(verb, args) } }

    /// The same for a value no verb sets as the page does: its bytes whole, as StoreSync's `value:<key>`, which the main
    /// app's store takes (StoreSync.values). Nil in the main app; in order with the verbs.
    typealias SendValue = @MainActor (_ key: String, _ data: Data) -> Void
    static let valueRoute: SendValue? = PilotFolder.readOnly ? forward : nil
    private static func forward(_ key: String, _ data: Data) { Task { StoreSync.send("value:\(key)", data) } }

    /// The same for one change to a list the main app changes too: it goes alone and is made to the main app's own list, so
    /// what changed there while the window was open stays. None is merged with the next.
    static let changeRoute: SendValue? = PilotFolder.readOnly ? change : nil
    static func change(_ key: String, _ data: Data) { Task { StoreSync.send("value:\(key)", data, each: true) } }

    /// A list's edit as its collection's verbs: a remove for each entry gone, then an add for each new one.
    static func send(_ send: Send, from old: some Sequence<String>, to new: some Sequence<String>,
                     remove: (String) -> [String], add: (String) -> [String]) {
        let old = Array(old), new = Array(new)
        for gone in old where !new.contains(gone) { send("remove", remove(gone)) }
        for added in new where !old.contains(added) { send("add", add(added)) }
    }

    /// `pilot <verb> <args>` in the main app, its result, or its error as a Failure. A secret rides the request's own field,
    /// never its words, which the log line carries.
    @discardableResult
    static func press(_ verb: String, _ args: [String], secret: String? = nil, quiet: Bool = false) async throws(Failure) -> JSONValue {
        let answer = await SettingsMirror.shared.send(ControlRequest(verb: verb, args: args, secret: secret), logged: !quiet)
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
