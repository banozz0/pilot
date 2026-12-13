import Foundation
import PilotCore
import WebApps

extension ControlVerbs {
    /// `pilot webapp account <name|bundle> <label>` (spec pilot-web-apps T7): the same site stamped again as
    /// "<Name> (<label>)", with a bundle id, data store and logins of its own, after Allow. A label whose bundle id another
    /// web app has, or whose file is already there, is refused, before the question and again after it.
    static func webAppAccount(_ args: ControlArguments, _ s: AppCollectionStores, peer: ControlPeer?) async throws(ControlError) -> JSONValue {
        let word = try args.word(1, "web app's name or bundle id")
        let label = try args.word(2, "account label, e.g. Work")
        func copy() throws(ControlError) -> WebAppSpec {
            let apps = WebAppDirectory.list(in: s.webApps)
            guard let app = apps.first(where: { $0.name == word || $0.bundleID == word }) else {
                throw ControlError(.badValue, "no web app \(word); there are \(apps.isEmpty ? "none" : apps.map(\.name).joined(separator: ", "))")
            }
            let spec: WebAppSpec
            do { spec = try Accounts.spec(copying: app, label: label) } catch { throw ControlError(.badValue, error.description) }
            if let refusal = Accounts.refusal(spec, apps: apps, folder: s.webApps) { throw ControlError(.badValue, refusal.description) }
            return spec
        }
        let spec = try copy()
        let ask = ControlGate.Ask("Add another account", "\(spec.name), \(spec.url.absoluteString), with logins of its own (\(spec.bundleID))")
        return try await s.gate.allow(ask, peer: peer) { () throws(ControlError) in
            // Read again once Allow is pressed: an app made meanwhile with that id or name refuses.
            let spec = try copy()
            let app: URL
            do { app = try await s.stamp(spec, s.webApps) } catch { throw ControlError(.badValue, "\(spec.name) was not built: \(error)") }
            guard let built = WebAppDirectory.read(app) else { throw ControlError(.badValue, "\(spec.name) was built at \(app.path) but does not read back") }
            var row = Self.row(built)
            row["account"] = built.spec.account.map(JSONValue.string) ?? .null
            // The store the stamped Info.plist names, which the app opens.
            let store = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?[WebAppKey.dataStoreID] as? String
            row["dataStore"] = store.map(JSONValue.string) ?? .null
            return .object(row)
        }
    }
}
