import Foundation
import PilotCore
import WebApps

extension ControlVerbs {
    /// `pilot webapp account <name|bundle> <label>` (spec pilot-web-apps T7, lane B): the same site stamped again under
    /// an account label, with a data store and logins of its own, after Allow. A stub until lane B builds it.
    static func webAppAccount(_ args: ControlArguments, _ s: AppCollectionStores, peer: ControlPeer?) async throws(ControlError) -> JSONValue {
        throw ControlError(.badRequest, "webapp account is not built yet")
    }
}
