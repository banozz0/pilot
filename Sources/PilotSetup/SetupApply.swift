import CryptoKit
import Foundation

/// What a press asked for.
public enum SetupHow: String, Codable, Sendable { case open, back, on }

/// What a change left to say at Pilot's next start.
public struct SetupResult: Codable, Equatable, Sendable {
    public enum End: String, Codable, Sendable {
        case done
        /// Nothing was changed, or all of it was put back: the setup is the one from before.
        case unchanged
        /// Not everything could be put back: the kept copy holds it.
        case partly
    }
    public var end: End
    public var how: SetupHow
    public var title: String
    public var why: String?
    public var kept: String?
    public var counts: [String: SetupPlan.Counts] = [:]
    public var after = SetupAfter()
    public var left: [String] = []
    /// Where what left is when the Trash would not take it.
    public var removed: String?
}

/// The change a press asked for, kept in Setups until Pilot has closed (`waiting.json`).
public struct SetupWaiting: Codable, Equatable, Sendable {
    /// The other Mac's file, copied into Setups and checked; nil when a kept copy is put back.
    public var file: String?
    public var back: String?
    /// What arrived off and is turned on, by name; empty is all of it.
    public var on: [String]?
    public var kinds: Set<SetupKind>
    /// The copy of this Mac's setup, written and read back before Pilot closed.
    public var kept: String
    public var title: String
    public var pilot: String
    var how: SetupHow { on != nil ? .on : back != nil ? .back : .open }
}

/// Makes a change step by step with Pilot shut, and undoes it when it cannot be finished. Each step is in the ledger before
/// the first one is taken, so a start after a crash goes on where it stopped.
public final class SetupApply {
    private struct Ledger: Codable {
        struct Step: Codable { var place: String, before: String?, after: String? }
        var kept: String, steps: [Step]
        var undoing = false
        var tries = 0
        var result: SetupResult
    }

    let store: SetupStore
    /// A test's stop: called before each thing that is written, by name.
    var halt: (String) throws -> Void = { _ in }

    /// Whether an app is on this Mac, by bundle id.
    private let hasApp: (String) -> Bool

    public init(_ store: SetupStore, hasApp: @escaping (String) -> Bool) { self.store = store; self.hasApp = hasApp }

    private var turnsOn = false
    private var now: URL { store.setups.appending(path: "Now", directoryHint: .isDirectory) }
    private var ledgerFile: URL { now.appending(path: "ledger.json") }
    private var nextFile: URL { now.appending(path: "next.\(SetupFile.fileExtension)") }
    private var waitingFile: URL { store.setups.appending(path: "waiting.json") }
    private var goFile: URL { store.setups.appending(path: "go") }
    private var resultFile: URL { store.setups.appending(path: "result.json") }
    private static let incoming = "Incoming.\(SetupFile.fileExtension)"

    public var isWaiting: Bool { exists(waitingFile) || exists(ledgerFile) }

    // MARK: Before Pilot closes

    /// The preview: what opening `file` would do. Nothing is written.
    public func preview(_ file: URL, kinds: Set<SetupKind>) throws -> (setup: Setup, plan: SetupPlan) {
        let setup = try SetupFile.read(file), here = try store.snapshot()
        return (setup, try SetupImport.make(store: store, here: here, file: setup, kinds: kinds, hasApp: hasApp))
    }

    public func preview(back name: String, kinds: Set<SetupKind>) throws -> (setup: Setup, plan: SetupPlan) {
        let kept = try store.kept(name)
        return (kept.setup, try SetupRestore.make(store: store, here: store.snapshot(), kept: kept.setup, kinds: kinds))
    }

    /// The press: this Mac's setup is copied and read back, the other Mac's file is kept beside it, and the change waits for
    /// Pilot to close. Pilot may close only once this returned.
    public func prepare(_ file: URL, kinds: Set<SetupKind>, pilot: String) throws -> SetupWaiting {
        try refuseWaiting()
        let setup = try SetupFile.read(file)
        guard setup.contents.kept == nil else { throw SetupError("This is a copy kept before a change. Put it back from Your setup on the Mac it is from.") }
        let title = setup.contents.mac
        let kept = try store.keep(before: title, pilot: pilot)
        try SetupFile.write(setup, to: store.setups.appending(path: Self.incoming))
        let waiting = SetupWaiting(file: Self.incoming, kinds: kinds, kept: kept.name, title: title, pilot: pilot)
        try write(waiting, to: waitingFile)
        return waiting
    }

    /// Turns on what arrived off, all of it when `names` is empty: a change as any other, with its own copy kept first.
    public func prepare(on names: [String], pilot: String) throws -> SetupWaiting {
        try refuseWaiting()
        let waiting = SetupWaiting(on: names, kinds: [], kept: try store.keep(before: "turning on commands", pilot: pilot).name, title: "", pilot: pilot)
        try write(waiting, to: waitingFile)
        return waiting
    }

    public func prepare(back name: String, kinds: Set<SetupKind>, pilot: String) throws -> SetupWaiting {
        try refuseWaiting()
        let old = try store.kept(name)
        let kept = try store.keep(before: "going back", pilot: pilot)
        let waiting = SetupWaiting(back: name, kinds: kinds, kept: kept.name, title: old.setup.contents.kept?.before ?? "", pilot: pilot)
        try write(waiting, to: waitingFile)
        return waiting
    }

    private func refuseWaiting() throws {
        if exists(ledgerFile) { throw SetupError("The last change is not finished. Make room on this Mac and start Pilot again.") }
        if exists(waitingFile), exists(goFile) { throw SetupError("A setup is already waiting for Pilot to start again.") }
        // A press that was cancelled left its own behind: this one takes its place.
        try forget()
    }

    /// Pilot closes for the change now. Without this the next start drops it: a press that was cancelled, or a Pilot that
    /// ended for another reason, changes nothing. Pilot itself writes this file, as the last thing before it closes.
    public func arm() throws {
        guard exists(waitingFile) else { throw SetupError("No setup is waiting.") }
        try Data().write(to: goFile)
    }

    /// Pilot did not close after all: nothing was changed, and nothing waits.
    public func forget() throws {
        guard !exists(ledgerFile) else { throw SetupError("The change has begun.") }
        for url in [goFile, waitingFile, store.setups.appending(path: Self.incoming)] where exists(url) { try FileManager.default.removeItem(at: url) }
    }

    // MARK: While Pilot is shut

    /// Makes the waiting change, or finishes or undoes one that stopped; nil when none waits. It never throws: whatever
    /// happens, Pilot starts after it, and the result says what is there.
    @discardableResult
    public func run() -> SetupResult? {
        if exists(ledgerFile) { return resume() }
        guard exists(waitingFile), exists(goFile) else { try? forget(); return nil }
        let waiting: SetupWaiting
        do { waiting = try read(SetupWaiting.self, waitingFile) } catch { return stop(.init(end: .unchanged, how: .open, title: "", why: "The waiting setup does not read.")) }
        do { return try begin(waiting) } catch is SetupHalt { return .init(end: .unchanged, how: waiting.how, title: waiting.title) } catch {
            if exists(ledgerFile) { return resume() }
            return stop(.init(end: .unchanged, how: waiting.how, title: waiting.title, why: error.localizedDescription, kept: waiting.kept))
        }
    }

    private func begin(_ waiting: SetupWaiting) throws -> SetupResult {
        // Pilot may have saved something between the press and its end: then the copy is made again before anything moves.
        var kept = try store.kept(waiting.kept)
        let here = try store.snapshot()
        if kept.held != here.values.mapValues(\.identity) { kept = try store.keep(before: kept.setup.contents.kept?.before ?? waiting.title, pilot: waiting.pilot) }
        var plan: SetupPlan
        if let back = waiting.back {
            plan = try SetupRestore.make(store: store, here: here, kept: store.kept(back).setup, kinds: waiting.kinds)
        } else if let file = waiting.file, SetupPlace.isPlain(file), !file.contains("/") {
            plan = try SetupImport.make(store: store, here: here, file: SetupFile.read(store.setups.appending(path: file)), kinds: waiting.kinds, hasApp: hasApp)
        } else if let on = waiting.on {
            plan = try SetupTurnOn.make(store: store, here: here, names: on.isEmpty ? nil : Set(on))
        } else { throw SetupError("The waiting setup does not read.") }
        for change in plan.changes where !kept.speaks(for: change.place, holding: change.before) { throw SetupError("\(SetupFile.name(change.place)) is not in the copy of this Mac's setup") }

        // What left Pilot the last time and is still in here is nobody's to delete.
        _ = try sweep()
        if exists(now) { try FileManager.default.removeItem(at: now) }
        try FileManager.default.createDirectory(at: now, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var next = Setup(contents: SetupContents(pilot: waiting.pilot, mac: store.macName, saved: store.now(), list: store.marks.version))
        for change in plan.changes { next.values[change.place] = change.after }
        try SetupFile.write(next, to: nextFile)
        let result = SetupResult(end: .done, how: waiting.how, title: waiting.title, kept: kept.name,
                                 counts: Dictionary(uniqueKeysWithValues: plan.counts.map { ($0.key.rawValue, $0.value) }), after: plan.after, left: plan.left)
        try write(Ledger(kept: kept.name, steps: plan.changes.map { .init(place: $0.place.description, before: $0.before?.identity, after: $0.after?.identity) }, result: result), to: ledgerFile, fully: true)
        return resume()
    }

    /// Takes every step that is not taken yet; after two starts that did not get through, or at the first step that will not
    /// go, puts back what was taken. Going back needs nothing written but the files themselves: on a full disk the list of
    /// steps may not be written again, so it stays until every step is known to be there or back.
    private func resume() -> SetupResult {
        guard let data = try? Data(contentsOf: ledgerFile) else {
            return .init(end: .partly, how: .open, title: "", why: "The list of steps could not be read now. Pilot tries again when it starts.")
        }
        guard var ledger = try? JSONDecoder().decode(Ledger.self, from: data) else {
            return stop(.init(end: .partly, how: .open, title: "", why: "The list of steps does not read. The kept copy in Setups holds this Mac's setup."))
        }
        ledger.tries += 1
        turnsOn = ledger.result.how == .on
        do {
            // A try nobody can count could be made for ever.
            do { try write(ledger, to: ledgerFile) } catch let error where !(error is SetupHalt) {
                ledger.undoing = true
                ledger.result.why = error.localizedDescription
            }
            clearParts(ledger.steps)
            if !ledger.undoing, ledger.tries <= 2 {
                do {
                    try take(ledger.steps, kept: store.kept(ledger.kept))
                    return stop(ledger.result)
                } catch let error where !(error is SetupHalt) { ledger.result.why = error.localizedDescription }
            }
            ledger.undoing = true
            for url in [nextFile, store.setups.appending(path: Self.incoming)] { try? FileManager.default.removeItem(at: url) }
            clearParts(ledger.steps)
            do { try write(ledger, to: ledgerFile) } catch let error where !(error is SetupHalt) {}
            do { return try undo(ledger, store.kept(ledger.kept)) } catch let error where !(error is SetupHalt) { return hold(ledger, error) }
        } catch { return ledger.result }  // A test's crash: everything stays as the stop left it.
    }

    /// Something is not back yet: the list of steps stays, and the next start goes on with it. A start that could count itself
    /// eight times had room to write, so what is in the way then is not the disk: the rest is in the kept copy.
    private func hold(_ ledger: Ledger, _ error: any Error) -> SetupResult {
        var result = ledger.result
        result.end = .partly
        (result.after, result.counts, result.left) = (SetupAfter(), [:], [])
        guard ledger.tries < 8 else {
            result.why = error.localizedDescription
            return stop(result)
        }
        result.why = "Not all of your setup is back yet: \(error.localizedDescription) Make room on this Mac and start Pilot again."
        try? say(result)
        return result
    }

    private func take(_ steps: [Ledger.Step], kept: KeptCopy) throws {
        // Read at the first step that needs it: a stop while clearing leaves the list without it, and then nothing does.
        var read: Setup?
        for step in steps {
            guard let place = SetupPlace(step.place) else { throw SetupError("a step does not read") }
            let current = try store.current(place)
            if current?.identity == step.after { continue }
            guard current?.identity == step.before, kept.speaks(for: place, holding: current) else { throw SetupError("\(SetupFile.name(place)) was changed by something else") }
            let next = try read ?? SetupFile.read(nextFile)
            read = next
            let value = next.values[place]
            guard value?.identity == step.after else { throw SetupError("\(SetupFile.name(place)) is missing from the setup") }
            try halt("take \(step.place)")
            try put(value, at: place)
        }
        try store.settings.flush()
        for step in steps {
            guard let place = SetupPlace(step.place), try store.current(place)?.identity == step.after else { throw SetupError("\(step.place) did not stay as it was written") }
        }
        try settle(steps)
        try halt("taken")
    }

    private func undo(_ ledger: Ledger, _ kept: KeptCopy) throws -> SetupResult {
        var changed: [String] = [], failed: (any Error)?
        for step in ledger.steps.reversed() {
            guard let place = SetupPlace(step.place) else { continue }
            do {
                let current = try store.current(place)
                if current?.identity == step.before { continue }
                // Neither: something else wrote it since, and that is not ours to throw away.
                guard current?.identity == step.after else { changed.append(SetupFile.name(place)); continue }
                try halt("undo \(step.place)")
                try put(kept.setup.values[place], at: place)
                guard try store.current(place)?.identity == step.before else { throw SetupError("\(SetupFile.name(place)) did not stay as it was written.") }
            } catch let error where !(error is SetupHalt) { failed = failed ?? error }
        }
        try store.settings.flush()
        try settle(ledger.steps)
        if let failed { throw failed }
        var result = ledger.result
        (result.after, result.counts) = (SetupAfter(), [:])
        result.end = changed.isEmpty ? .unchanged : .partly
        result.left = changed.map { "\($0) is not as it was: the kept copy holds it" }
        return stop(result)
    }

    /// Everything that was written is on the disk itself before the list of steps goes: after a power cut there is the list, or
    /// the whole change. One full sync a disk is enough, for it takes along what was handed to that disk before.
    private func settle(_ steps: [Ledger.Step]) throws {
        try halt("settle")
        var disks: [dev_t: Int32] = [:], seen: Set<String> = []
        defer { for file in disks.values { close(file) } }
        func sync(_ url: URL) throws {
            var url = url
            while !exists(url), url.pathComponents.count > 1 { url = url.deletingLastPathComponent() }
            guard seen.insert(url.path(percentEncoded: false)).inserted else { return }
            let file = open(url.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
            guard file >= 0 else { return }
            var info = stat()
            let isSynced = fsync(file) == 0 || [EINVAL, ENOTSUP].contains(errno)
            if fstat(file, &info) == 0, disks[info.st_dev] == nil { disks[info.st_dev] = file } else { close(file) }
            if !isSynced { throw SetupError("\(url.lastPathComponent) could not be written to the disk.") }
        }
        try sync(ledgerFile)
        for case let (root, path)? in steps.map({ SetupPlace($0.place)?.path }) { try sync(store.url(root, path).deletingLastPathComponent()) }
        for file in disks.values where fcntl(file, F_FULLFSYNC) != 0 && fsync(file) != 0 && ![EINVAL, ENOTSUP].contains(errno) { throw SetupError("The disk did not take what was written.") }
    }

    /// Says what happened, then clears what waited. What left goes to the Trash as one folder. The list of steps goes last, so
    /// a stop in between finishes again and never begins anew.
    private func stop(_ result: SetupResult) -> SetupResult {
        var result = result
        let gone = now.appending(path: "Removed", directoryHint: .isDirectory)
        do { result.removed = try sweep() } catch { result.removed = gone.path(percentEncoded: false) }
        for url in [goFile, waitingFile, nextFile, store.setups.appending(path: Self.incoming)] { try? FileManager.default.removeItem(at: url) }
        do { try say(result); try halt("clear") } catch is SetupHalt { return result } catch {}
        try? FileManager.default.removeItem(at: ledgerFile)
        if !exists(gone) { try? FileManager.default.removeItem(at: now) }
        store.tidyKept()
        return result
    }

    private static let left = "Left Pilot "

    /// What left Pilot, out of the change's own folder and to the Trash, with what the Trash did not take before. Where the
    /// first of it is when it does not take it now; throws when it could not even be moved out.
    private func sweep() throws -> String? {
        let gone = now.appending(path: "Removed", directoryHint: .isDirectory)
        if exists(gone) {
            let name = Self.left + store.now().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))
            var spot = store.setups.appending(path: name, directoryHint: .isDirectory)
            if exists(spot) { spot = store.setups.appending(path: "\(name) \(UUID().uuidString.prefix(4))", directoryHint: .isDirectory) }
            try FileManager.default.moveItem(at: gone, to: spot)
        }
        var refused: String?
        for name in try FileManager.default.contentsOfDirectory(atPath: store.setups.path(percentEncoded: false)).sorted() where name.hasPrefix(Self.left) {
            let spot = store.setups.appending(path: name, directoryHint: .isDirectory)
            do { try store.trash(spot) } catch { refused = refused ?? spot.path(percentEncoded: false) }
        }
        return refused
    }

    /// For Pilot's next start. One that cannot be written leaves none: an older one must not speak for this change.
    private func say(_ result: SetupResult) throws {
        do { try write(result, to: resultFile) } catch let error where !(error is SetupHalt) { try? FileManager.default.removeItem(at: resultFile) }
    }

    /// The last change's result, once: Pilot reads it at its start.
    public func result() -> SetupResult? { try? read(SetupResult.self, resultFile) }

    // MARK: Writing

    private func put(_ value: SetupValue?, at place: SetupPlace) throws {
        switch place {
        case .setting(let key): store.settings.set(try value?.setting(), key)
        case .field(let root, let path, let name):
            let there = try store.reachable(root, path) == .file, url = store.url(root, path)
            guard case .object(var fields) = there ? try SetupJSON.read(Data(contentsOf: url)) : .object([:]) else { throw SetupError("\(path) does not read") }
            fields[name] = try value.map { try SetupJSON.read($0.data()) }
            if fields.isEmpty, there { return try remove(root, path) }
            try write(SetupJSON.file(.object(fields)), root, path)
        case .file(let root, let path):
            guard let value else { return try remove(root, path) }
            try write(value.data(), root, path, as: value)
        }
    }

    /// Whole or not at all, its dates with it: a stop never leaves a file that is neither the old one nor the new. One that
    /// takes the place of another keeps its mode and its Finder tags. Each folder on the way is made, and none of them is a link.
    private func write(_ data: Data, _ root: SetupRoot, _ path: String, as value: SetupValue? = nil) throws {
        let there = try store.reachable(root, path) == .file
        let url = store.url(root, path), file = url.path(percentEncoded: false), part = Self.part(url), half = part.path(percentEncoded: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: part)
        try data.write(to: part, options: .withoutOverwriting)
        var mode = 0o644
        if there {
            mode = try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int ?? mode
            _ = copyfile(file, half, nil, copyfile_flags_t(COPYFILE_XATTR))
        }
        // Who may read it may run it, or nobody.
        if let value { mode = value.executable ? mode | (mode & 0o444) >> 2 : mode & ~0o111 }
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: half)
        // A note keeps its day: the list is sorted by it.
        var dates: [FileAttributeKey: Any] = [:]
        dates[.creationDate] = value?.created
        dates[.modificationDate] = value?.modified
        if !dates.isEmpty { try? FileManager.default.setAttributes(dates, ofItemAtPath: half) }
        try halt("part \(root.rawValue)/\(path)")
        // Its bytes reach the disk before its name does.
        let open = Darwin.open(half, O_RDONLY | O_CLOEXEC)
        let isSynced = open >= 0 && (fcntl(open, F_BARRIERFSYNC) == 0 || fsync(open) == 0)
        if open >= 0 { close(open) }
        guard isSynced, rename(half, file) == 0 else { throw SetupError("\(path) could not be written.") }
    }

    /// What a write has made so far, beside its file; one a stop left is cleared at the next start.
    private static func part(_ url: URL) -> URL {
        let name = SHA256.hash(data: Data(url.lastPathComponent.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return url.deletingLastPathComponent().appending(path: ".pilot-part-\(name)")
    }

    private func clearParts(_ steps: [Ledger.Step]) {
        for step in steps {
            guard let (root, path) = SetupPlace(step.place)?.path, store.isFolder(root, (path as NSString).deletingLastPathComponent) else { continue }
            let part = Self.part(store.url(root, path))
            if exists(part) { try? FileManager.default.removeItem(at: part) }
            tidy(root, path)
        }
    }

    /// Out of its folder and into one that goes to the Trash at the end; folders it leaves empty go with it.
    private func remove(_ root: SetupRoot, _ path: String) throws {
        // Turned on, it is where it runs: what waited is no loss.
        if turnsOn, path.hasPrefix(SetupStore.offFolder) {
            try FileManager.default.removeItem(at: store.url(root, path))
            return tidy(root, path)
        }
        let gone = now.appending(path: "Removed/\(root.rawValue)/\(path)")
        try FileManager.default.createDirectory(at: gone.deletingLastPathComponent(), withIntermediateDirectories: true)
        if exists(gone) { try FileManager.default.removeItem(at: gone) }
        try FileManager.default.moveItem(at: store.url(root, path), to: gone)
        tidy(root, path)
    }

    private func tidy(_ root: SetupRoot, _ path: String) {
        var folder = (path as NSString).deletingLastPathComponent
        while !folder.isEmpty, rmdir(store.url(root, folder).path(percentEncoded: false)) == 0 { folder = (folder as NSString).deletingLastPathComponent }
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    /// `fully`: nothing after it may reach the disk before it.
    private func write(_ value: some Encodable, to url: URL, fully: Bool = false) throws {
        try halt("save \(url.lastPathComponent)")
        try SetupJSON.line(value).write(to: url, options: .atomic)
        let file = open(url.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { return }
        defer { close(file) }
        if !fully || fcntl(file, F_FULLFSYNC) != 0 { fsync(file) }
    }

    private func read<T: Decodable>(_ type: T.Type, _ url: URL) throws -> T { try JSONDecoder().decode(type, from: Data(contentsOf: url)) }
}

/// A test's stop in the middle of a change, as a crash or a power cut leaves it.
struct SetupHalt: Error {}
