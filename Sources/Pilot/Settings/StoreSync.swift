import Foundation
import OSLog
import PilotCore

private let storeLog = Logger(subsystem: "dev.banozz.pilot", category: "link")

/// The stores a page keeps in a file or a defaults blob reach the main app one way (settings-process T2): the settings
/// process never writes them. Its save hands the bytes over instead (PilotFolder.readOnlyWrite, or the forwarder for a
/// blob), and the main app's `store-write <name> <base64>` writes its own store's file, or sets the blob through the store,
/// and reloads it. Only the stores listed here go: what the child keeps of its own (frecency, counts, history) is dropped.
/// Both ways: each file the main app writes, its own edit or the child's, goes out as a `store` event, and the child reads
/// that file again, so a save from the child never starts from a stale copy. Bytes the child just read or sent are not
/// sent again, so a reload's own save never echoes back.
@MainActor
enum StoreSync {
    /// Each store by the name the child sends: its file's path in Pilot's folder (PilotFolder.relative),
    /// `defaults:<key>` for a blob, or `value:<key>` for one plain value its store's setter sends (`sendValue`). The write
    /// is the main app's.
    private static let targets: [String: @MainActor (Data) throws -> Void] = stores.merging(values) { a, _ in a }
    private static let stores: [String: @MainActor (Data) throws -> Void] = [
        "binds.json": { data in
            guard let binds = Engine.shared?.binds else { return }
            try write(data, to: binds.fileURL)
            binds.load()
            ControlWatch.shared.bumpBinds()
        },
        "rings.json": { data in
            guard let store = Engine.shared?.rings.store else { return }
            try write(data, to: store.fileURL)
            store.load()
        },
        "aliases.json": { data in try write(data, to: AliasesStore.standard.url); AliasBook.shared.reload() },
        // A book that saves itself takes the decoded list: one write, its own.
        "quicklinks.json": { data in QuicklinkBook.shared.links = try decoder.decode([Quicklink].self, from: data) },
        "snippets.json": { data in try SnippetLibrary.shared.adopt(decoder.decode([Snippet].self, from: data)) },
        "workspace-presets.json": { data in try write(data, to: WorkspacePresetStore.standard.url); Engine.shared?.presets.reload() },
        "widgets.json": { data in try write(data, to: WidgetStore.live.placementsFile); WidgetDesk.shared.reload() },
        // Voice › Words, which pilot-dictate reads beside the models.
        vocabulary: { data in try write(data, to: DictationVocabulary.shared.file); DictationVocabulary.shared.reload() },
        // AI › Setup's commands.
        "ai-commands.json": { data in try write(data, to: AICommandBook.shared.url); AICommandBook.shared.reload() },
        // What Install installed: read afresh at each use, so the write is all. Its record comes back as a pilot:// link,
        // which may reach the settings process.
        "installed.json": { data in try write(data, to: InstalledStore.standard.url) },
        // A blob goes through its store's own setter, which saves it and redraws what shows it.
        "defaults:\(BarItemsStore.key)": { data in
            let store = BarItemsStore.shared, before = store.settings.extensionItems
            store.take(try JSONDecoder().decode(BarSettings.self, from: data))
            // One just placed says something at once, as the page's own nudge asks where no process is between.
            if store.settings.extensionItems != before { ExtensionBar.shared.nudge() }
        },
        "defaults:\(DockController.settingsKey)": { data in
            guard let dock = Engine.shared?.dock else { return }
            dock.take(try JSONDecoder().decode(DockSettings.self, from: data))
        },
    ]

    /// Plain defaults no schema key holds: Open with's picks (the editor, and each role's app for its key), Your menu's
    /// order and hidden branches, the Binds editor's overlay picks, Look's theme favourites and the starred folder designs
    /// (MainApp.changeRoute).
    private static let values: [String: @MainActor (Data) throws -> Void] = {
        var values: [String: @MainActor (Data) throws -> Void] = [
            "value:\(EditorChoice.key)": { data in EditorChoice.shared.pick = try JSONDecoder().decode(String?.self, from: data) },
            "value:\(MenuRootSettings.placesKey)": { data in try MenuRootSettings.shared.adopt(data) },
            "value:\(PilotSettings.picksKey)": { data in try Engine.shared?.settings.adoptPicks(data) },
            "value:\(WallpaperSettings.themeFavouritesRoute)": { data in try WallpaperSettings.shared.adoptThemeFavourites(data) },
            "value:\(FolderStars.key)": { data in try FolderStars.shared.adopt(data) },
        ]
        for role in AppRolePicks.roles {
            values["value:\(AppRolePicks.key(role))"] = { data in AppRolePicks.shared.set(role, try JSONDecoder().decode(String?.self, from: data)) }
        }
        return values
    }()

    /// The lists the window changes one entry at a time (MainApp.changeRoute), each whole as this process holds it and how the
    /// window takes it: the main app tells every change there, the window's own too, so what it shows ends as the main app has it.
    static let lists: [String: (read: @MainActor () -> [[String]]?, take: @MainActor ([[String]]) -> Void)] = [
        "value:\(FolderStars.key)": ({ [FolderStars.shared.ids] }, { FolderStars.shared.take($0[0]) }),
        "value:\(WallpaperSettings.themeFavouritesRoute)": ({ [WallpaperSettings.shared.themeFavourites] }, { WallpaperSettings.shared.takeThemeFavourites($0[0]) }),
        "value:\(MenuRootSettings.placesKey)": ({ [MenuRootSettings.shared.root.order, MenuRootSettings.shared.root.hidden.sorted()] },
                                                { MenuRootSettings.shared.take(order: $0[0], hidden: $0[1]) }),
        "value:\(PilotSettings.picksKey)": ({ (Engine.shared?.settings.overlayPicks.sorted()).map { [$0] } }, { Engine.shared?.settings.overlayPicks = Set($0[0]) }),
    ]

    /// Each list's bytes as this process holds it, by the name its changes go under.
    static func listsNow() -> [String: JSONValue] {
        lists.compactMapValues { list in list.read().flatMap { try? JSONEncoder().encode($0) }.map { .string($0.base64EncodedString()) } }
    }

    /// The window's changes to each list the main app has not answered yet, and the newest list it told meanwhile.
    private static var changing: [String: Int] = [:]
    private static var told: [String: Data] = [:]

    /// The child's: a list as the main app holds it now. One told while a change made here is on its way may be from before
    /// it, so it waits for the answer.
    private static func adoptList(_ name: String, _ data: Data) {
        guard changing[name] == nil else { told[name] = data; return }
        guard let list = lists[name], let now = try? JSONDecoder().decode([[String]].self, from: data), let held = list.read(), held.count == now.count, held != now else { return }
        list.take(now)
        storeLog.notice("store: \(name, privacy: .public) taken, the main app changed it")
    }

    /// The window changed the list `name`; its send (`each`) follows.
    static func changes(_ name: String) { changing[name, default: 0] += 1 }

    private static func answered(_ name: String) {
        changing[name] = changing[name].flatMap { $0 > 1 ? $0 - 1 : nil }
        if changing[name] == nil, let data = told.removeValue(forKey: name) { adoptList(name, data) }
    }

    /// The child's: a plain value its store just set goes to the main app, as a file store's save does.
    static func sendValue(_ key: String, _ value: String?) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        send("value:\(key)", data)
    }

    /// The blobs the child's forwarder watches in its defaults suite.
    static let blobKeys = targets.keys.filter { $0.hasPrefix("defaults:") }.map { String($0.dropFirst("defaults:".count)) }

    /// Each file store's file here (the child reads the main app's folder) and how the child reads it again.
    private static let reloads: [String: (url: @MainActor () -> URL?, reload: @MainActor () -> Void)] = [
        "binds.json": ({ Engine.shared?.binds.fileURL }, { Engine.shared?.binds.load() }),
        "rings.json": ({ Engine.shared?.rings.store.fileURL }, { Engine.shared?.rings.store.load() }),
        "aliases.json": ({ AliasesStore.standard.url }, { AliasBook.shared.reload() }),
        // The page changes these by command, one row at a time, so they are only read again here (FavouriteBook).
        "favourites.json": ({ FavouritesStore.standard.url }, { FavouriteBook.shared.reload() }),
        "favourites-order.json": ({ FavouritesStore.standard.orderURL }, { FavouriteBook.shared.reload() }),
        "quicklinks.json": ({ QuicklinksStore.standard.url }, {
            if let read = try? QuicklinksStore.standard.load(), read != QuicklinkBook.shared.links { QuicklinkBook.shared.links = read }
        }),
        "snippets.json": ({ SnippetStore.standard.url }, {
            SnippetLibrary.shared.reload()
        }),
        "workspace-presets.json": ({ WorkspacePresetStore.standard.url }, { Engine.shared?.presets.reload() }),
        // The Widgets page reads the placements afresh at each change.
        "widgets.json": ({ WidgetStore.live.placementsFile }, {}),
        vocabulary: ({ DictationVocabulary.shared.file }, { DictationVocabulary.shared.reload() }),
        "ai-commands.json": ({ AICommandBook.shared.url }, { AICommandBook.shared.reload() }),
    ]

    private static let vocabulary = "Speech/" + DictationWords.fileName

    /// Bytes the child last read from the main app's file or sent to it, by store.
    private static var known: [String: Data] = [:]

    /// The main app's: a listed store's file written here, from any edit, goes out as a `store` event.
    static func written(_ url: URL) {
        // By the store's own file, so a file of the same name elsewhere (an extension's) is never taken for it.
        let path = url.standardizedFileURL.path
        guard let name = reloads.first(where: { $0.value.url()?.standardizedFileURL.path == path })?.key else { return }
        ControlWatch.shared.emit(.store, ["name": .string(name)])
        // The spare read the old file at its start: it goes, and a fresh one reads the new file (speed spec T15).
        SettingsProcess.shared.changed("\(name) written")
    }

    /// The main app's: a blob changed here, so the settings window takes it before its next edit, which goes back whole.
    /// `itsOwn`: the change came from that window, which holds it already.
    static func changed(_ key: String, _ data: Data, itsOwn: Bool) {
        if !itsOwn { ControlWatch.shared.emit(.store, fields(key, data)) }
        // The spare copied the old one at its start, as with a file. A test run has none to start.
        if !isTestRun { SettingsProcess.shared.changed("\(key) changed") }
    }

    static func fields(_ key: String, _ data: Data) -> [String: JSONValue] { ["name": .string("defaults:\(key)"), "data": .string(data.base64EncodedString())] }

    /// The child's: a blob as the main app holds it now. An edit here wins until the main app has answered it, as it is the
    /// newer one: a size changed with it arrives first, and the main app tells the dock from before the edit.
    static func adopt(_ name: String, _ data: Data) {
        if lists[name] != nil { return adoptList(name, data) }
        let key = String(name.dropFirst("defaults:".count))
        guard let suite = UserDefaults.runStore, let adopt = adopts[key], waiting[name] == nil, unanswered != name, !SettingsForwarder.isUnsent(key),
              let take = adopt(data) else { return }
        SettingsForwarder.taking(key, take)
        known[name] = suite.data(forKey: key)
        storeLog.notice("store: \(name, privacy: .public) taken, the main app changed it")
    }

    /// How the child takes each blob; nil where it holds that already, or cannot take it.
    private static let adopts: [String: @MainActor (Data) -> (() -> Void)?] = [
        BarItemsStore.key: { data in (try? JSONDecoder().decode(BarSettings.self, from: data)).flatMap(BarItemsStore.shared.adopt) },
        DockController.settingsKey: { data in
            guard let dock = Engine.shared?.dock, let held = try? JSONDecoder().decode(DockSettings.self, from: data), held.saved != dock.stored else { return nil }
            return { dock.adopt(held) }
        },
    ]

    /// The child's: the main app wrote `name`, so its store reads the file again.
    static func reload(_ name: String) {
        guard let file = reloads[name] else { return }
        if let url = file.url() { known[name] = try? Data(contentsOf: url) }
        file.reload()
        storeLog.notice("store: \(name, privacy: .public) read again, the main app wrote it")
    }

    private static func write(_ data: Data, to url: URL) throws { try PilotFolder.write(data, to: url) }

    /// The stores' own decoding (JSONFile's dates).
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// The main app's half: answers only the settings process Pilot spawned.
    static func registerVerb(_ verbs: ControlVerbs) {
        PilotFolder.didWrite = { url in Task { @MainActor in written(url) } }
        verbs.register(ControlVerb("store-write", help: "The settings process's edit to a store kept in a file or a blob; answers only the settings process Pilot spawned.",
                                   usage: "pilot store-write <store> <base64>", flags: []) { call throws(ControlError) in
            guard call.peer?.trusted == true else { throw ControlError(.denied, "store-write answers only the settings process Pilot spawned") }
            let args = call.arguments()
            let name = try args.word(0, "store"), text = try args.word(1, "base64 bytes")
            guard let apply = target(name) else { throw ControlError(.badValue, "no store \(name); stores: \(targets.keys.sorted().joined(separator: ", ")), ExtensionData/<id>/preferences.json") }
            guard let data = Data(base64Encoded: text) else { throw ControlError(.badValue, "not base64") }
            do { try apply(data) } catch { throw ControlError(.badValue, "\(name) not written: \((error as? ControlError)?.message ?? error.localizedDescription)") }
            storeLog.notice("store: \(name, privacy: .public) written from the settings process, \(data.count) bytes")
            return .object(["written": .string(name), "bytes": .number(Double(data.count))])
        })
    }

    /// A listed store, or an extension's settings (`ExtensionData/<id>/preferences.json`, which ExtensionStorage reads afresh
    /// at each run): taken only as a settings object, then its bar item asked again, as a save in the main app asks it
    /// (live bug, Sven 2026-12-13: every extension setting changed in the settings window was dropped).
    private static func target(_ name: String) -> (@MainActor (Data) throws -> Void)? {
        if let listed = targets[name] { return listed }
        guard let id = extensionID(name) else { return nil }
        return { data in
            _ = try JSONDecoder().decode([String: JSONValue].self, from: data)
            try write(data, to: ExtensionStorage.preferences(id))
            ExtensionBar.shared.ask(id)
        }
    }

    /// The extension whose settings file `name` is, `ExtensionData/<id>/preferences.json`; nil for any other name.
    private static func extensionID(_ name: String) -> String? {
        guard name.hasPrefix("ExtensionData/"), name.hasSuffix("/preferences.json") else { return nil }
        let id = String(name.dropFirst("ExtensionData/".count).dropLast("/preferences.json".count))
        return Extension.isName(id) ? id : nil
    }

    /// The child's half, set once at the role's start: a listed store's save goes to the main app, in order; any other
    /// save is dropped with a line in the log, as the read-only role always dropped it.
    static func install() {
        PilotFolder.readOnlyWrite = { url, data in
            let name = PilotFolder.relative(url) ?? url.path(percentEncoded: false)
            Task { @MainActor in send(name, data) }
        }
    }

    private static var chain: Task<Void, Never>?
    /// Each store's newest bytes not sent yet: a burst of saves goes as its last, a list's changes each.
    private static var waiting: [String: Data] = [:]
    /// The store sent last, until the main app has answered it.
    private static var unanswered: String?

    /// Every send made before this has its answer. A save's or a verb's own turn on the main actor (install,
    /// MainApp.forward) comes before the one taken here, so it is in the chain by then.
    static func drain() async {
        await Task { @MainActor in }.value
        await chain?.value
    }

    /// Page verbs not sent yet, by their place in the queue: a try-on's is one place, so a newer one replaces it.
    private static var verbs: [String: ControlRequest] = [:]

    /// A page's verb the settings process sends without waiting on it (Look's try-on, the chat panel, the Clipboard
    /// page's), in order with the stores' writes, so the drain at the end covers both.
    static func request(_ verb: String, _ args: [String]) {
        let place = verb == "theme" ? "theme" : UUID().uuidString
        guard verbs.updateValue(ControlRequest(verb: verb, args: args), forKey: place) == nil else { return }
        let before = chain
        chain = Task { @MainActor in
            await before?.value
            guard let request = verbs.removeValue(forKey: place) else { return }
            _ = await sender(request)
        }
    }

    /// Where a queued verb goes; a test records it.
    static var sender: @MainActor (ControlRequest) async -> ControlAnswer = { await SettingsMirror.shared.send($0) }

    /// Where a store's bytes go; a test records it.
    static var writer: @MainActor (ControlRequest) async -> ControlAnswer? = { await SettingsLink()?.send($0) }

    /// One store's bytes to the main app, after the ones before it. `each`: a change to a list, not the list, so every one
    /// goes, in order.
    static func send(_ name: String, _ data: Data, each: Bool = false) {
        guard targets[name] != nil || extensionID(name) != nil else { return storeLog.notice("store: \(name, privacy: .public) not written: the settings process writes nothing in Pilot's folder, and no verb takes it") }
        // A blob only once the stores started as the main app's; never bytes the main app already holds.
        guard SettingsSeed.seeded || !name.hasPrefix("defaults:"), each || known[name] != data else { return }
        known[name] = data
        let place = each ? UUID().uuidString : name
        guard waiting.updateValue(data, forKey: place) == nil else { return }
        let before = chain
        chain = Task { @MainActor in
            await before?.value
            guard let data = waiting.removeValue(forKey: place) else { return }
            unanswered = name
            defer {
                unanswered = nil
                if each { answered(name) }
            }
            guard let answer = await writer(ControlRequest(verb: "store-write", args: [name, data.base64EncodedString()])) else { return }
            storeLog.notice("store: \(name, privacy: .public) sent, \(data.count) bytes, answered \(SettingsMirror.said(answer), privacy: .public)")
        }
    }
}
