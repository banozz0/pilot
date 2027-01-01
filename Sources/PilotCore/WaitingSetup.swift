import Foundation

/// A change of the whole setup that waits in Pilot's Setups folder until Pilot closes for it (spec setup-on-every-mac): its
/// files and who may drop it, one rule for Pilot and for pilot-setup.
public struct WaitingSetup: Sendable {
    /// What was asked for, and the other Mac's file beside it.
    public let file: URL, incoming: URL
    /// There once Pilot closes for the change. Without it the next start drops what waits: a press that was cancelled, or a
    /// Pilot that ended for another reason, changes nothing.
    public let go: URL
    /// The steps of a change that has begun: it is finished or undone, never dropped.
    public let ledger: URL
    /// The other Mac's file once the change is made: its notes and canvases come when Pilot runs again.
    public let notes: URL

    public init(in setups: URL) {
        (file, go) = (setups.appending(path: "waiting.json"), setups.appending(path: "go"))
        (incoming, ledger) = (setups.appending(path: "Incoming.pilotsetup"), setups.appending(path: "Now/ledger.json"))
        notes = setups.appending(path: "Notes.pilotsetup")
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }
    public var isBegun: Bool { exists(ledger) }
    public var isLetGo: Bool { exists(file) && exists(go) }
    public var isThere: Bool { exists(file) || isBegun }
    public var hasNotes: Bool { exists(notes) }

    /// Pilot closes for it now: the last thing before it does.
    public func letGo() throws {
        guard exists(file) else { throw CocoaError(.fileNoSuchFile) }
        try Data().write(to: go)
    }

    /// Nothing waits any more, and nothing was changed.
    public func drop() throws {
        for url in [go, file, incoming] where exists(url) { try FileManager.default.removeItem(at: url) }
    }
}
