import Foundation
import WebKit
import WebApps

/// Blocking (spec pilot-web-apps T10): each list an app's switches turn on, compiled into WebKit content rules in the
/// app's own store and added to the shared content controller, so every page has them. A list is downloaded at its
/// first launch and again once it is a week old; a list that fails to download or compile leaves the last good one in
/// place. Headless runs print PILOT_BLOCK rules=N skipped=M once every list is in, and PILOT_BLOCK_LISTS (a file URL
/// there) stands in for every list's address, so a test never reaches the network.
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
    private static var counts: [String: (rules: Int, skipped: Int)] = [:]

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
        Task {
            var any = false
            for list in lists {
                let source = headless ? env["PILOT_BLOCK_LISTS"].flatMap(URL.init(string:)) ?? list.url : list.url
                let record = read(list, in: folder)
                if let record, await addCompiled(list, record: record, store: store, into: content) { any = true }
                if record == nil || headless || Date().timeIntervalSince(record!.fetched) > ContentBlocking.refreshAfter {
                    do {
                        try await refresh(list, from: source, replacing: record, store: store, folder: folder, into: content)
                        if record == nil { any = true }
                    } catch {
                        say("PILOT_BLOCK_FAILED \(list.id) \(error.localizedDescription)")
                    }
                }
            }
            let total = counts.values.reduce((0, 0)) { ($0.0 + $1.rules, $0.1 + $1.skipped) }
            say("PILOT_BLOCK rules=\(total.0) skipped=\(total.1)")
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
        swap(list.id, to: found, in: content)
        counts[list.id] = (record.rules, record.skipped)
        return true
    }

    /// Downloads the list, converts and compiles it, and only once every part compiled puts it in place of the old one.
    private static func refresh(_ list: ContentBlocking.List, from url: URL, replacing old: Record?, store: WKContentRuleListStore,
                                folder: URL, into content: WKUserContentController) async throws {
        let text = try await download(url)
        let converted = await Task.detached { ContentBlocking.convert(text) }.value
        guard !converted.rules.isEmpty else { throw BlockingError("no rule Pilot can use in the list") }
        let generation = old.map { 1 - $0.generation } ?? 0
        var compiled: [WKContentRuleList] = []
        for (part, json) in ContentBlocking.encoded(converted.rules).enumerated() {
            compiled.append(try await compile(store, id: "\(list.id)-\(generation)-\(part)", json: json))
        }
        swap(list.id, to: compiled, in: content)
        counts[list.id] = (converted.rules.count, converted.skipped)
        let record = Record(generation: generation, parts: compiled.count, rules: converted.rules.count, skipped: converted.skipped, fetched: Date())
        try JSONEncoder().encode(record).write(to: folder.appending(path: "\(list.id).json"), options: .atomic)
        for part in 0..<(old?.parts ?? 0) { try? await remove(store, id: "\(list.id)-\(1 - generation)-\(part)") }
    }

    private static func swap(_ id: String, to lists: [WKContentRuleList], in content: WKUserContentController) {
        added[id]?.forEach(content.remove)
        lists.forEach(content.add)
        added[id] = lists
    }

    /// HTTPS only; a headless run's file URL is the one exception.
    private static func download(_ url: URL) async throws -> String {
        let data: Data
        switch url.scheme {
        case "https":
            let (body, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw BlockingError("\(url.host() ?? "") did not send the list") }
            data = body
        case "file" where headless:
            data = try Data(contentsOf: url)
        default:
            throw BlockingError("not an HTTPS address")
        }
        guard data.count <= ContentBlocking.maxListBytes else { throw BlockingError("the list is over 16 MB") }
        return String(decoding: data, as: UTF8.self)
    }

    private static func compile(_ store: WKContentRuleListStore, id: String, json: String) async throws -> WKContentRuleList {
        try await withCheckedThrowingContinuation { done in
            store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) { list, error in
                if let list { done.resume(returning: list) } else { done.resume(throwing: error ?? BlockingError("compile failed")) }
            }
        }
    }

    private static func remove(_ store: WKContentRuleListStore, id: String) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            store.removeContentRuleList(forIdentifier: id) { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
    }

    /// Headless runs only; a list's rules and addresses are never logged.
    private static func say(_ line: String) {
        if headless { print(line); fflush(stdout) }
    }
}

struct BlockingError: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}
