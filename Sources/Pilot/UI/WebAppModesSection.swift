import SwiftUI
import WebApps

/// A web app's page, Modes (spec pilot-web-apps T5–T7, lane B): window or menu-bar popover, sleep, another account.
/// The page (WebAppPage, lane A) owns the settings and their saving; this edits them through the binding. Empty until
/// lane B fills it.
struct WebAppModesSection: View {
    let app: InstalledWebApp
    @Binding var settings: WebAppSettings

    var body: some View { EmptyView() }
}
