#if DEBUG
import AppKit
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

extension SharedLook {
/// Story 154: Look's Apps show as is saved and every list's app row follows it.
@MainActor
@Suite("Apps show as renders")
struct AppsShowAsRenders {
    @Test("Apps show as is saved and read back, Icon and title on a fresh install")
    func saved() {
        let defaults = LookTests.defaults()
        let look = Look(themes: LookTests.themes, ghostty: LookTests.FakeGhostty(), defaults: defaults)
        #expect(look.appsShowAs == .both)
        look.appsShowAs = .icon
        #expect(Look(themes: LookTests.themes, ghostty: LookTests.FakeGhostty(), defaults: defaults).appsShowAs == .icon)
        defaults.set("bogus", forKey: "look.appsShowAs")
        #expect(Look(themes: LookTests.themes, ghostty: LookTests.FakeGhostty(), defaults: defaults).appsShowAs == .both)
    }

    @Test("An app's label is its icon alone, its name alone or both, as the setting says")
    func label() {
        testApp()
        let saved = Look.shared.appsShowAs
        defer { Look.shared.appsShowAs = saved }
        func width(_ mode: AppsShowAs) -> CGFloat {
            Look.shared.appsShowAs = mode
            return NSHostingView(rootView: AppLabel(name: "A long app name", bundle: "com.apple.finder", size: 18).fixedSize()).fittingSize.width
        }
        let icon = width(.icon), title = width(.title), both = width(.both)
        #expect(icon == 18, "Icon only is the icon alone")
        #expect(title > 60 && both == title + 18 + 8, "Icon and title is the icon, the gap and the name: \(title) \(both)")
    }

}
}
#endif
