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

    /// Starts every list the settings turn on; `done` once each is in or has failed, true when a list went in that
    /// was not there at launch (the pages loading then reload to take it).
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
            var any = false
            for list in lists {
                let record = read(list, in: folder)
                var fresh = false
                if let record, await addCompiled(list, record: record, store: store, into: content) {
                    any = true
                    fresh = Date().timeIntervalSince(record.fetched) < ContentBlocking.refreshAfter
                }
                if fresh, fixture == nil { continue }
                do {
                    try await refresh(list, from: fixture ?? list.url, replacing: record, store: store, folder: folder, into: content)
                    any = true
                } catch {
                    say("PILOT_BLOCK_FAILED \(list.id) \(error.localizedDescription)")
                }
            }
            say("PILOT_BLOCK rules=\(inUse.values.map(\.rules).reduce(0, +)) skipped=\(inUse.values.map(\.skipped).reduce(0, +))")
            done(any)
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

    /// Downloads the list, converts and compiles it, and only once every part compiled puts it in place of the old one.
    private static func refresh(_ list: ContentBlocking.List, from url: URL, replacing old: Record?, store: WKContentRuleListStore,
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
