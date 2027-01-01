import Foundation

/// A copy of this Mac's setup that is on disk and was read back: the only thing that lets a change begin. Nothing else can
/// make one, so no path writes to a setup before its copy is whole.
public struct KeptCopy {
    public let name: String
    /// What the copy holds of each place, by identity: a change whose place holds anything else is refused.
    let held: [SetupPlace: String]
    /// Every place the copy speaks for.
    let covers: [String]
    private let unread: Set<String>
    let setup: Setup
    fileprivate init(name: String, setup: Setup) {
        self.name = name; self.setup = setup
        held = setup.values.mapValues(\.identity)
        covers = setup.contents.kept?.covers ?? []
        unread = Set(setup.contents.kept?.unread ?? [])
    }

    /// Whether `place` may change from what it holds now.
    func speaks(for place: SetupPlace, holding now: SetupValue?) -> Bool { SetupMarks.covered(place, by: covers) && !SetupStore.Snapshot.isUnread(place, in: unread) && held[place] == now?.identity }
}

public struct KeptListing: Codable, Equatable, Sendable {
    public var name: String, before: String, saved: Date, size: Int
}

extension SetupStore {
    /// Kept copies stay this many, and none goes before it is this old.
    static let keptMost = 10, keptDays = 30.0

    /// Writes everything of this Mac's setup into Setups, as it is to the byte, reads the copy back and compares it with what
    /// was read here. Throws, with nothing changed, when any of that fails.
    public func keep(before: String, pilot: String) throws -> KeptCopy {
        try FileManager.default.createDirectory(at: setups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let here = try snapshot()
        var contents = SetupContents(pilot: pilot, mac: macName, saved: now(), list: marks.version)
        contents.kept = .init(covers: marks.covers, roots: Dictionary(uniqueKeysWithValues: roots.filter { !here.missing.contains($0.key) }.map { ($0.key.rawValue, $0.value.path(percentEncoded: false)) }), before: before, unread: here.unread.sorted())
        var setup = Setup(contents: contents)
        setup.values = here.values
        let stamp = now().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))
        var name = "\(stamp).\(SetupFile.fileExtension)", n = 2
        while FileManager.default.fileExists(atPath: setups.appending(path: name).path(percentEncoded: false)) { name = "\(stamp) \(n).\(SetupFile.fileExtension)"; n += 1 }
        try SetupFile.write(setup, to: setups.appending(path: name))
        let kept = try self.kept(name)
        try SetupFile.same(setup, kept.setup)
        guard kept.held == here.values.mapValues(\.identity) else { throw SetupError("the copy of this Mac's setup did not read back") }
        return kept
    }

    /// A kept copy by its name, read and checked whole.
    public func kept(_ name: String) throws -> KeptCopy {
        guard SetupPlace.isPlain(name), !name.contains("/"), !name.hasPrefix(".") else { throw SetupError("There is no kept copy of that name.") }
        let setup = try SetupFile.read(setups.appending(path: name))
        guard setup.contents.kept != nil else { throw SetupError("This is not a copy kept on this Mac.") }
        return KeptCopy(name: name, setup: setup)
    }

    public func keptCopies() -> [KeptListing] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: setups.path(percentEncoded: false))) ?? []
        return names.filter { $0.hasSuffix("." + SetupFile.fileExtension) && !$0.hasPrefix(".") }.compactMap { name in
            let url = setups.appending(path: name)
            guard let zip = try? ZipReader(url), let json = try? zip.checked(SetupFile.contentsName, limit: SetupFile.contentsLimit),
                  let contents = try? JSONDecoder().decode(SetupContents.self, from: json), let kept = contents.kept else { return nil }
            return KeptListing(name: name, before: kept.before, saved: contents.saved, size: (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? Int) ?? 0)
        }.sorted { ($0.saved, $0.name) > ($1.saved, $1.name) }
    }

    /// Copies past the newest ten that are older than 30 days go to the Trash.
    func tidyKept() {
        for old in keptCopies().dropFirst(Self.keptMost) where now().timeIntervalSince(old.saved) > Self.keptDays * 86_400 { try? trash(setups.appending(path: old.name)) }
    }
}
