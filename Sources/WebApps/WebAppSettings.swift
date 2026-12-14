import Foundation

/// One web app's own settings (spec pilot-web-apps): stamped into its Info.plist under WebAppKey.settings and read by the
/// template at launch, so an edit is a re-stamp in place. One schema for every part of the spec; a key missing from an
/// app stamped before it (or one that does not parse) reads as its default, so every older web app still opens as before.
/// Plist values only: no optionals, so each "not set" is a value of its own ("pilot", "", -1).
public struct WebAppSettings: Codable, Equatable, Sendable {
    /// The first window's size until it has a saved frame: standard (1100×800), phone, tablet, desktop, or "<w>x<h>".
    public var windowSize = "standard"
    /// "pilot" follows Install › Web apps' window top (Q355); a WindowTop raw value overrides it for this app.
    public var windowTop = "pilot"
    public var windowOnTop = false
    /// The window's own frame in dark appearance; never the page's.
    public var windowDark = false
    public var reopenLastPage = false
    /// File › New Window (⌘N).
    public var multipleWindows = false
    /// Empty: the template's own Safari application name.
    public var userAgent = ""
    /// window, or popover (a menu-bar item, no Dock icon).
    public var mode = "window"
    /// Minutes hidden before the app drops its pages; 0 never, -1 automatic: 30 unless the app may notify.
    public var sleepAfter = -1
    /// Pilot's own recipe for the site, when it has one.
    public var recipe = true
    public var css = ""
    public var js = ""
    public var blockAds = false
    public var blockTrackers = false
    public var blockCookies = false
    /// Extension catalogue ids.
    public var extensions: [String] = []

    public init() {}

    enum CodingKeys: String, CodingKey, CaseIterable {
        case windowSize = "window.size", windowTop = "window.top", windowOnTop = "window.onTop", windowDark = "window.dark"
        case reopenLastPage, multipleWindows, userAgent, mode
        case sleepAfter = "sleep.after"
        case recipe, css, js
        case blockAds = "block.ads", blockTrackers = "block.trackers", blockCookies = "block.cookies"
        case extensions
    }

    /// Every key, as `pilot webapp get|set` and the PILOT_SETTINGS line name them.
    public static let keys = CodingKeys.allCases.map(\.rawValue)

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ into: inout T) { if let v = try? c.decodeIfPresent(T.self, forKey: key) { into = v } }
        read(.windowSize, &windowSize); read(.windowTop, &windowTop); read(.windowOnTop, &windowOnTop); read(.windowDark, &windowDark)
        read(.reopenLastPage, &reopenLastPage); read(.multipleWindows, &multipleWindows); read(.userAgent, &userAgent); read(.mode, &mode)
        read(.sleepAfter, &sleepAfter)
        read(.recipe, &recipe); read(.css, &css); read(.js, &js)
        read(.blockAds, &blockAds); read(.blockTrackers, &blockTrackers); read(.blockCookies, &blockCookies)
        read(.extensions, &extensions)
    }

    /// From a stamped app's Info.plist: its WebAppKey.settings dictionary, defaults for whatever it lacks.
    public init(infoPlist plist: [String: Any]) {
        guard let dict = plist[WebAppKey.settings] as? [String: Any],
              let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0),
              let read = try? PropertyListDecoder().decode(Self.self, from: data) else { self.init(); return }
        self = read
    }

    /// The dictionary WebAppSpec.infoPlist stamps.
    public var plist: [String: Any] {
        guard let data = try? PropertyListEncoder().encode(self),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [:] }
        return dict
    }

    /// One line, keys sorted: the template's PILOT_SETTINGS hook.
    public var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
