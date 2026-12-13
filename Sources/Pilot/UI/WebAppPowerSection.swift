import SwiftUI
import WebApps

/// A web app's page, Power (spec pilot-web-apps T8–T12, lane C): Pilot's recipe, own CSS and JS, blocking, extensions.
/// The page (WebAppPage, lane A) owns the settings and their saving; this edits them through the binding. Empty until
/// lane C fills it.
struct WebAppPowerSection: View {
    let app: InstalledWebApp
    @Binding var settings: WebAppSettings

    var body: some View { EmptyView() }
}
