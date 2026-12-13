import Foundation

/// One site's recipe: Pilot's own CSS and JS for it (spec pilot-web-apps T8, T9), written fresh for Pilot and never
/// taken from Pake (GPL-3.0). Small on purpose: content clear of the window buttons and clutter the site has no setting
/// for, since every selector breaks when the site changes.
public struct Recipe: Equatable, Sendable {
    public var css: String
    public var js: String

    public init(css: String = "", js: String = "") {
        self.css = css
        self.js = js
    }
}

/// Pilot's recipes, compiled into the web app template and keyed by host (`www.` dropped). A web app takes its site's
/// recipe while its `recipe` setting is on (the default); Sven's own CSS and JS go in after it (Inject).
public enum Recipes {
    /// Host to recipe. T9 fills it, one entry per recommended site.
    public static let table: [String: Recipe] = [:]

    /// The recipe for the host, else for the nearest parent domain in the table: mail.google.com's own before google.com's.
    public static func `for`(host: String) -> Recipe? {
        var labels = SameSite.normalized(host).split(separator: ".")
        while labels.count >= 2 {
            if let recipe = table[labels.joined(separator: ".")] { return recipe }
            labels.removeFirst()
        }
        return nil
    }
}
