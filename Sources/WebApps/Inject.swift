import Foundation

/// The page scripts a web app adds to every page it shows (spec pilot-web-apps T8): Pilot's recipe for the site, then
/// Sven's own CSS and JS, so his wins over the recipe's. CSS goes in at document start, before the page paints; JS at
/// document end, once the page's own markup is there. The template adds them to the main frame only, and never logs them.
public enum Inject {
    public struct Script: Equatable, Sendable {
        public enum Time: Sendable { case documentStart, documentEnd }
        public let source: String
        public let time: Time
    }

    /// In the order they go in: the recipe's CSS, the app's own CSS, the recipe's JS, the app's own JS. A blank one is left out.
    public static func scripts(host: String, settings: WebAppSettings) -> [Script] {
        let recipe = settings.recipe ? Recipes.for(host: host) : nil
        func present(_ text: String?) -> String? {
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return text
        }
        let css = [recipe?.css, settings.css].compactMap(present).map { Script(source: style($0), time: .documentStart) }
        let js = [recipe?.js, settings.js].compactMap(present).map { Script(source: $0, time: .documentEnd) }
        return css + js
    }

    /// The script that puts CSS in the page: a constructed style sheet adopted by the document, which a site's
    /// Content-Security-Policy does not block, where an added `<style>` breaks on `style-src 'self'` (GitHub, X). The CSS
    /// goes in as a JSON string, so nothing in it can end the script.
    public static func style(_ css: String) -> String {
        let literal = (try? JSONEncoder().encode(css)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        return "(() => { const sheet = new CSSStyleSheet(); sheet.replaceSync(\(literal)); "
            + "document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet]; })();"
    }
}
