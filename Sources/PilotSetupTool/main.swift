import CoreServices
import Foundation
import PilotSetup

// pilot-setup (Contents/Helpers): one file with a whole Pilot setup, and the way back (spec setup-on-every-mac). Pilot hands
// it one JSON request on standard input and reads one JSON answer. It never talks to a running Pilot. "run" is the change
// itself, which Pilot asks for at its start, before it opens a store.

/// Where Pilot's setup is, as Pilot itself sees it: a sandbox's or the real one.
struct Places: Codable {
    /// The settings' name for macOS: a bundle id, or a sandbox's path.
    var domain: String
    var support: String, notes: String, canvases: String, marks: String, home: String, mac: String
    /// A sandbox's own Trash; nil is the Mac's.
    var trash: String?
    /// The folders a person picked, by root.
    var picked: Set<SetupRoot>?
}

struct Request: Codable {
    var verb: String
    var places: Places
    var pilot: String
    var facts: SetupFacts?
    var file: String?
    var back: String?
    var on: [String]?
    var kinds: Set<SetupKind>?
}

struct Answer: Codable {
    var problem: String?
    var size: Int?
    var amounts: [String: SetupAmount]?
    /// By name: for this Mac's own popup.
    var leftOut: [SetupLeftOut]?
    var result: SetupResult?
    var mac: String?, saved: Date?
    var leftThere: [SetupContents.Left]?
    var counts: [String: SetupPlan.Counts]?
    var after: SetupAfter?
    var left: [String]?
    var removed: [String]?
    /// How many of the counts are notes, canvases and pictures: going back leaves them.
    var notes: Int?
    /// The notes, canvases and pictures that came since the copy that is or was put back, by path: they stay. `astray`: how many
    /// more came that are no longer where they came in.
    var stayed: [String]?, astray: Int?
    var kept: [KeptListing]?
    var off: [SetupOff]?
}

func store(_ places: Places) throws -> SetupStore {
    func folder(_ path: String) -> URL { URL(filePath: path, directoryHint: .isDirectory) }
    return SetupStore(settings: PreferencesSettings(domain: places.domain), support: folder(places.support), notes: folder(places.notes), canvases: folder(places.canvases),
                      marks: try .read(URL(filePath: places.marks)), home: places.home, macName: places.mac, picked: places.picked ?? [], trash: { url in
        guard let trash = places.trash.map(folder) else { return try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: trash.appending(path: url.lastPathComponent))
    })
}

func hasApp(_ id: String) -> Bool { LSCopyApplicationURLsForBundleIdentifier(id as CFString, nil) != nil }

/// One change at a time: two Pilots that start together never take the same steps. Held until this program ends.
func lock(_ setups: URL) throws {
    try FileManager.default.createDirectory(at: setups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let file = open(setups.appending(path: ".lock").path(percentEncoded: false), O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard file >= 0, flock(file, LOCK_EX) == 0 else { throw SetupError("Setups could not be locked.") }
}

/// What changes this Mac's setup, or reads a file to change it with.
func change(_ request: Request, _ store: SetupStore) throws -> Answer {
    if ["open", "back", "on", "run", "notes", "forget", "settle"].contains(request.verb) { try lock(store.setups) }
    let apply = SetupApply(store, hasApp: hasApp), kinds = request.kinds ?? Set(SetupKind.allCases)
    var answer = Answer()
    switch request.verb {
    case "preview":
        let (setup, plan) = try request.back.map { try apply.preview(back: $0, kinds: kinds) } ?? apply.preview(URL(filePath: need(request.file)), kinds: kinds)
        (answer.mac, answer.saved, answer.after, answer.left) = (setup.contents.kept?.before ?? setup.contents.mac, setup.contents.saved, plan.after, plan.left)
        answer.leftThere = setup.contents.left
        answer.notes = plan.notes
        if let kept = setup.contents.kept { (answer.stayed, answer.astray) = store.stayed(since: kept.came) }
        answer.counts = Dictionary(uniqueKeysWithValues: plan.counts.map { ($0.key.rawValue, $0.value) })
        answer.removed = plan.changes.filter { $0.after == nil }.compactMap { change in if case .file(let root, let path) = change.place { "\(root.rawValue)/\(path)" } else { nil } }
    case "open": _ = try apply.prepare(URL(filePath: need(request.file)), kinds: kinds, pilot: request.pilot)
    case "back": _ = try apply.prepare(back: need(request.back), kinds: kinds, pilot: request.pilot)
    case "on": _ = try apply.prepare(on: request.on ?? [], pilot: request.pilot)
    case "run": answer.result = apply.run()
    case "notes": try apply.addNotes()
    case "forget": try apply.forget()
    case "settle": try store.settle()
    case "list":
        answer.kept = store.keptCopies()
        answer.result = apply.result()
        if let kept = answer.result?.kept, let came = store.came(after: kept) { answer.result?.left += came.left }
        if let since = answer.result?.since { (answer.stayed, answer.astray) = store.stayed(since: since) }
        answer.off = try store.waitingOff()
    default: throw SetupError("pilot-setup knows no \(request.verb)")
    }
    // A key that is on this Mac already need not be typed again.
    let keys = request.facts?.keys ?? []
    answer.after?.passwords.removeAll(where: keys.contains)
    answer.result?.after.passwords.removeAll(where: keys.contains)
    return answer
}

func need(_ text: String?) throws -> String { if let text { return text } else { throw SetupError("The request names nothing.") } }

func answer(_ request: Request) throws -> Answer {
    let store = try store(request.places)
    guard ["look", "save"].contains(request.verb) else { return try change(request, store) }
    let setup = try store.outgoing(request.facts ?? SetupFacts(pilot: request.pilot))
    var answer = Answer(leftOut: setup.left)
    if request.verb == "look" {
        answer.amounts = setup.amounts()
        answer.size = setup.values.values.reduce(0) { $0 + $1.size }
    } else {
        // Always a new file: taking the place of an older one is for the process the save panel was in.
        let url = URL(filePath: try need(request.file))
        try SetupFile.write(setup, to: url, new: true)
        answer.size = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? Int
    }
    return answer
}

var reply: Answer
do { reply = try answer(JSONDecoder().decode(Request.self, from: FileHandle.standardInput.readDataToEndOfFile())) } catch { reply = Answer(problem: error.localizedDescription) }
FileHandle.standardOutput.write((try? JSONEncoder().encode(reply)) ?? Data("{}".utf8))
exit(reply.problem == nil ? 0 : 1)
