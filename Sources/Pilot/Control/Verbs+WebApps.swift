import Foundation
import PilotCore
import WebApps

extension ControlVerbs {
    /// `webapp`: the rest of Install › Web apps (CLI W16) beside the webapps collection. Ideas lists the recommended
    /// sites with whether one is made; rebuild gives one or every web app Pilot's newest build, as Rebuild and Rebuild
    /// all do, after Allow, since it quits a running one and replaces its binary. Get reads a web app's page (spec
    /// pilot-web-apps T2) and set changes one thing on it, after Allow, as its Save does.
    func registerWebApps(_ s: AppCollectionStores) {
        let subcommands = ["ideas", "rebuild <name|bundle>", "rebuild all", "get <name|bundle>", "set <name|bundle> <key> <value>",
                           "account <name|bundle> <label>"]
        register(ControlVerb("webapp", help: "Install › Web apps: the recommended sites and whether each is made, Rebuild or Rebuild all, a web app's settings read or one changed, and another account of a web app, after Allow.",
                             usage: "pilot webapp ideas | webapp rebuild <name|bundle|all> | webapp get <name|bundle> | webapp set <name|bundle> <key> <value> | webapp account <name|bundle> <label>", flags: [],
                             schema: { .object(["subcommands": .array(subcommands.map(JSONValue.string))]) },
                             index: { .object(["subcommands": .array(subcommands.map(JSONValue.string))]) },
                             detail: { word in
                                 switch word {
                                 case "ideas": "pilot webapp ideas: the sites the page recommends, each with its link and whether a web app Pilot built opens it; pilot add webapps --url <link> makes one"
                                 case "rebuild": "pilot webapp rebuild <name|bundle|all>: asks Allow, quits each one that is running, then rebuilds it with Pilot's newest web app; answers each outcome and the web apps read back"
                                 case "get": "pilot webapp get <name|bundle>: the web app's name, address, bundle id, icon and every setting its page shows"
                                 case "set": "pilot webapp set <name|bundle> <key> <value>: asks Allow, quits the web app if it runs, then builds it again with the change, its logins kept; keys: \(WebAppEdit.keys.joined(separator: ", ")); icon takes site, none or an image file"
                                 case "account": "pilot webapp account <name|bundle> <label>: asks Allow, then makes the same site again as <name> (<label>), with its own logins"
                                 default: nil
                                 }
                             }) { call throws(ControlError) in
            let args = call.arguments()
            switch args.positional.first {
            case "ideas":
                let hosts = Set(WebAppDirectory.list(in: s.webApps).compactMap { $0.url.host() })
                return .array(WebAppIdea.all.map { idea in
                    .object(["id": .string(idea.id), "name": .string(idea.name), "link": .string(idea.link), "host": .string(idea.host),
                             "made": .bool(idea.isMade(hosts: hosts))])
                })
            case "rebuild": return try await Self.rebuild(try args.word(1, "web app's name or bundle id, or all"), s, peer: call.peer)
            case "get": return .object(Self.page(try Self.webApp(try args.word(1, "web app's name or bundle id"), s)))
            case "set": return try await Self.set(args, s, peer: call.peer)
            case "account": return try await Self.webAppAccount(args, s, peer: call.peer)
            case let other?: throw ControlError(.badValue, "no webapp \(other); there are ideas, rebuild, get, set and account")
            case nil: throw ControlError(.badRequest, "say ideas, rebuild, get, set or account")
            }
        })
    }

    private static func rebuild(_ word: String, _ s: AppCollectionStores, peer: ControlPeer?) async throws(ControlError) -> JSONValue {
        try Self.standInOnly(s)
        func targets() -> [InstalledWebApp] {
            let apps = WebAppDirectory.list(in: s.webApps)
            return word == "all" ? apps : apps.filter { $0.name == word || $0.bundleID == word }
        }
        let going = targets()
        guard !going.isEmpty else {
            let apps = WebAppDirectory.list(in: s.webApps)
            throw ControlError(.badValue, "no web app \(word); there are \(apps.isEmpty ? "none" : apps.map(\.name).joined(separator: ", "))")
        }
        // Read again once Allow is pressed: a web app added or gone meanwhile denies.
        return try await s.gate.allow(rebuildAsk(targets()), peer: peer) { () throws(ControlError) in
            let outcomes = await s.rebuild(going)
            return .object(["rebuilt": .array(outcomes.map { o in
                var row: [String: JSONValue] = ["name": .string(o.name), "rebuilt": .bool(o.failure == nil)]
                row["failure"] = o.failure.map(JSONValue.string)
                return .object(row)
            }), "webapps": .array(WebAppDirectory.list(in: s.webApps).map { .object(row($0)) })])
        }
    }

    /// Every name while the question fits; else how many.
    private static func rebuildAsk(_ apps: [InstalledWebApp]) -> ControlGate.Ask {
        let what = "quits each one running, then rebuilds it with Pilot's newest web app"
        let named = ControlGate.Ask("Rebuild web app", "\(apps.map(\.name).joined(separator: ", ")): \(what)")
        return named.text.count <= ControlGate.Ask.longest ? named : ControlGate.Ask("Rebuild web app", "all \(apps.count) web apps: \(what)")
    }

    /// A test run changes only web apps in a folder of its own, never the Mac's ~/Applications, where it would quit and
    /// stamp again Sven's own.
    private static func standInOnly(_ s: AppCollectionStores) throws(ControlError) {
        if isTestRun, s.webApps.standardizedFileURL == WebAppStamper.applicationsFolder.standardizedFileURL {
            throw ControlError(.notReady, "a test run changes no web app in ~/Applications; give it a folder of its own")
        }
    }

    /// The web app a word names, by name or bundle id.
    static func webApp(_ word: String, _ s: AppCollectionStores) throws(ControlError) -> InstalledWebApp {
        let apps = WebAppDirectory.list(in: s.webApps)
        guard let app = apps.first(where: { $0.name == word || $0.bundleID == word }) else {
            throw ControlError(.badValue, "no web app \(word); there are \(apps.isEmpty ? "none" : apps.map(\.name).joined(separator: ", "))")
        }
        return app
    }

    /// What the web app's page shows: the webapps row, its account, whether it has an icon, and every setting.
    static func page(_ app: InstalledWebApp) -> [String: JSONValue] {
        var row = Self.row(app)
        row["account"] = app.spec.account.map(JSONValue.string)
        row["icon"] = .bool(WebAppStamper.icon(of: app) != nil)
        row["settings"] = .object(app.spec.settings.plist.mapValues { value in
            if CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() { return .bool(value as! Bool) }
            if let number = value as? Int { return .number(Double(number)) }
            if let list = value as? [String] { return .array(list.map(JSONValue.string)) }
            return .string(value as? String ?? "")
        })
        return row
    }

    /// `webapp set <app> <key> <value>`: checked before Allow, saved after it as the page's Save does.
    private static func set(_ args: ControlArguments, _ s: AppCollectionStores, peer: ControlPeer?) async throws(ControlError) -> JSONValue {
        try Self.standInOnly(s)
        let app = try webApp(try args.word(1, "web app's name or bundle id"), s)
        let key = try args.word(2, "key: one of \(WebAppEdit.keys.joined(separator: ", "))")
        let text = try args.word(3, "value")
        var spec = app.spec, icon = WebAppEdit.Icon.keep
        do {
            if key == "icon" {
                switch text {
                case "site": icon = .site
                case "none": icon = .none
                default:
                    let file = URL(filePath: (text as NSString).expandingTildeInPath)
                    guard let data = try SiteIcon.icns(fromFile: file) else { throw WebAppEdit.Refused("icon: \(text) is not an image") }
                    icon = .image(data)
                }
            } else {
                spec = try WebAppEdit.set(key, text, in: app.spec)
            }
        } catch let refused as WebAppEdit.Refused {
            throw ControlError(.badValue, refused.message)
        } catch {
            throw ControlError(.badValue, "icon: \(text) does not read: \(error.localizedDescription)")
        }
        let what = "quits it if it runs, then builds it again with its logins kept"
        // Own CSS and JS run in the site's pages with its cookies: the words go in whole, in a scroll.
        var ask = ControlGate.Ask("Change web app", "\(app.name): \(key) to \(["css", "js"].contains(key) ? "the words below" : text); \(what)")
        if ["css", "js"].contains(key) { ask = ask.sending(text) }
        return try await s.gate.allow(ask, peer: peer) { () throws(ControlError) in
            // Read again once Allow is pressed: the app must still be the one asked about.
            guard let now = WebAppDirectory.read(app.location), now.bundleID == app.bundleID else {
                throw ControlError(.badValue, "\(app.name) changed while Allow was up; nothing was changed")
            }
            do {
                // The sandbox host's own template, signed ad hoc, with nothing of the Mac's asked to quit.
                let saved = if let standIn = AppCollectionStores.webAppsStandIn {
                    try await WebAppEdit.save(now, as: spec, icon: icon, running: StandInRunning(), template: standIn.template, identity: { "-" })
                } else {
                    try await WebAppEdit.save(now, as: spec, icon: icon)
                }
                return .object(page(saved))
            } catch let refused as WebAppEdit.Refused {
                throw ControlError(.badValue, refused.message)
            } catch let still as WebAppRebuild.StillRunning {
                throw ControlError(.badValue, still.message)
            } catch {
                throw ControlError(.badValue, "\(app.name) was not changed: \(error)")
            }
        }
    }
}

/// The sandbox host's running web apps: none, so an edit never quits one of Sven's that shares a bundle id.
private struct StandInRunning: RunningWebApps {
    func isRunning(_ bundleID: String) -> Bool { false }
    func quit(_ bundleID: String) {}
}
