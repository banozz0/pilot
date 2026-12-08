import Foundation
import PilotCore
import Testing

/// The dock's saved settings across releases: a 1.4.5 blob (no dividers) loads with its pins, and one with dividers
/// keeps the keys a 1.4.5 Pilot reads in their old shapes.
struct DockSettingsDecodeTests {
    static let old = #"{"size":"medium","widgets":["clock"],"kept":[{"bundleID":"com.apple.mail","url":"file:///System/Applications/Mail.app/","name":"Mail"}],"removed":["com.apple.Safari"],"order":["com.apple.finder","com.apple.mail"]}"#

    @Test func oldSettingsLoadWithTheirPinsAndNoDividers() throws {
        let settings = try JSONDecoder().decode(DockSettings.self, from: Data(Self.old.utf8))
        #expect(settings.kept.map(\.key) == ["com.apple.mail"])
        #expect(settings.removed == ["com.apple.Safari"])
        #expect(settings.dividers.isEmpty)

        var withDivider = settings
        let finder = DockApp(bundleID: DockPins.finder.bundleID, url: DockPins.finder.url, name: "Finder", pinned: true, pid: nil, windows: 0, front: false)
        let key = withDivider.addDivider(after: nil, among: withDivider.arranged([finder]))
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(withDivider)) as? [String: Any]
        #expect((json?["kept"] as? [[String: Any]])?.first?["url"] as? String == "file:///System/Applications/Mail.app/")
        #expect(json?["removed"] as? [String] == ["com.apple.Safari"])
        #expect(try JSONDecoder().decode(DockSettings.self, from: JSONEncoder().encode(withDivider)).arranged([finder]).map(\.key) == ["com.apple.finder", key])
    }
}
