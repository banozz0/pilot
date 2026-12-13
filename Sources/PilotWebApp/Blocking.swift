import Foundation
import WebKit
import WebApps

/// Blocking (spec pilot-web-apps T10): each list an app's switches turn on, compiled into WebKit content rules in the
/// app's own store and added to the shared content controller, so every page has them. A list is downloaded at its
/// first launch and again once it is a week old; a list that fails to download or compile leaves the last good one in
/// place. Headless runs print PILOT_BLOCK rules=N skipped=M once every list is in, and PILOT_BLOCK_LISTS (a file URL
/// there) stands in for every list's address and is fetched at each run, so a test never reaches the network.
@MainActor enum Blocking {
    /// What each list compiled to, kept beside its rules.
    struct Record: Codable {
        /// Its parts are named <list>-<generation>-<part>; a refresh compiles the other generation, so a failure
        /// leaves this one untouched.
        var generation: Int
        var parts: Int
        var rules: Int
        var skipped: Int
        var fetched: Date
    }

    private static var added: [String: [WKContentRuleList]] = [:]
    /// The record of each list now in the controller.
    private static var inUse: [String: Record] = [:]

    /// Starts every list the settings turn on; `done` once each compiled list is in and each list with none has been
    /// fetched or has failed, true when one went in (the pages that started loading reload to take it).
    static func start(into content: WKUserContentController, folder power: URL, done: @escaping @MainActor (Bool) -> Void) {
        let lists = ContentBlocking.enabled(settings)
        guard !lists.isEmpty else { return done(false) }
        let folder = ContentBlocking.folder(in: power)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let store = WKContentRuleListStore(url: folder.appending(path: "Rules", directoryHint: .isDirectory)) else {
            say("PILOT_BLOCK_FAILED store"); return done(false)
        }
        let fixture = headless ? env["PILOT_BLOCK_LISTS"].flatMap(URL.init(string:)) : nil
        Task {
            // The compiled lists first; then a list with none yet (its first download); `done` then, so the pages reload
            // at once. A week-old list refreshes after that and reaches the next load, never a reload mid-session.
            var any = false
            var missing: [(ContentBlocking.List, Record?)] = [], stale: [(ContentBlocking.List, Record)] = []
            for list in lists {
                let record = read(list, in: folder)
                if let record, await addCompiled(list, record: record, store: store, into: content) {
                    any = true
                    if fixture != nil || Date().timeIntervalSince(record.fetched) > ContentBlocking.refreshAfter { stale.append((list, record)) }
                } else {
                    missing.append((list, record))
                }
            }
            for (list, record) in missing {
                if await refresh(list, from: fixture ?? list.url, replacing: record, store: store, folder: folder, into: content) { any = true }
            }
            say("PILOT_BLOCK rules=\(inUse.values.map(\.rules).reduce(0, +)) skipped=\(inUse.values.map(\.skipped).reduce(0, +))")
            done(any)
            for (list, record) in stale {
                _ = await refresh(list, from: fixture ?? list.url, replacing: record, store: store, folder: folder, into: content)
            }
        }
    }

    private static func read(_ list: ContentBlocking.List, in folder: URL) -> Record? {
        (try? Data(contentsOf: folder.appending(path: "\(list.id).json"))).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
    }

    /// The rules compiled last time, looked up by name: true when every part was there.
    private static func addCompiled(_ list: ContentBlocking.List, record: Record, store: WKContentRuleListStore,
                                    into content: WKUserContentController) async -> Bool {
        var found: [WKContentRuleList] = []
        for part in 0..<record.parts {
            guard let compiled = try? await store.contentRuleList(forIdentifier: "\(list.id)-\(record.generation)-\(part)") else { return false }
            found.append(compiled)
        }
        swap(list.id, to: found, record: record, in: content)
        return true
    }

    /// Downloads the list, converts and compiles it, and only once every part compiled puts it in place of the old one:
    /// true when it went in. A failure keeps the old one and is said.
    private static func refresh(_ list: ContentBlocking.List, from url: URL, replacing old: Record?, store: WKContentRuleListStore,
                                folder: URL, into content: WKUserContentController) async -> Bool {
        do {
            try await compile(list, from: url, replacing: old, store: store, folder: folder, into: content)
            return true
        } catch {
            say("PILOT_BLOCK_FAILED \(list.id) \(error.localizedDescription)")
            return false
        }
    }

    private static func compile(_ list: ContentBlocking.List, from url: URL, replacing old: Record?, store: WKContentRuleListStore,
                                folder: URL, into content: WKUserContentController) async throws {
        let data = try await download(url, maxBytes: ContentBlocking.maxListBytes)
        let (converted, parts) = await Task.detached {
            let converted = ContentBlocking.convert(String(decoding: data, as: UTF8.self))
            return (converted, ContentBlocking.encoded(converted.rules))
        }.value
        guard !parts.isEmpty else { throw PowerError("no rule Pilot can use in the list") }
        let generation = old.map { 1 - $0.generation } ?? 0
        var compiled: [WKContentRuleList] = []
        for (part, json) in parts.enumerated() {
            guard let list = try await store.compileContentRuleList(forIdentifier: "\(list.id)-\(generation)-\(part)",
                                                                    encodedContentRuleList: json) else { throw PowerError("compile failed") }
            compiled.append(list)
        }
        let record = Record(generation: generation, parts: compiled.count, rules: converted.rules.count, skipped: converted.skipped, fetched: Date())
        swap(list.id, to: compiled, record: record, in: content)
        try JSONEncoder().encode(record).write(to: folder.appending(path: "\(list.id).json"), options: .atomic)
        for part in 0..<(old?.parts ?? 0) { try? await store.removeContentRuleList(forIdentifier: "\(list.id)-\(1 - generation)-\(part)") }
    }

    private static func swap(_ id: String, to lists: [WKContentRuleList], record: Record, in content: WKUserContentController) {
        added[id]?.forEach(content.remove)
        lists.forEach(content.add)
        added[id] = lists
        inUse[id] = record
    }
}
