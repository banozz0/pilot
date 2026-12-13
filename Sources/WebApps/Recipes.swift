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
///
/// Room for the window buttons (T9): under Buttons on hover the page fills the window and the buttons fade in over its
/// top-left corner, where most sites keep a logo, a menu button or a sidebar toggle. Every recipe runs `corner`, which
/// marks the bar or rail holding something clickable under the buttons, and its CSS moves that bar's content right or
/// the rail's down by the two insets. A site whose corner sits outside any header, nav or aside gets a rule of its own.
/// Nothing here sets a colour, so each site's own light and dark look stays; nothing reads the page's text, fetches or
/// touches storage.
public enum Recipes {
    /// The custom properties the recipes clear the window buttons by. The template sets them per window top through
    /// `insetScript`; until it does, each rule falls back to the hover clearance, since Buttons on hover is the default.
    public static let insetLeft = "--pilot-inset-left", insetTop = "--pilot-inset-top"
    /// Width and height of the buttons' corner: the three buttons end near 68 pt and the title bar is 28 pt tall.
    static let clearLeft = 78, clearTop = 28
    static let left = "var(\(insetLeft), \(clearLeft)px)", top = "var(\(insetTop), \(clearTop)px)"

    /// The insets for a window top: room only under Buttons on hover. Nothing on top shows no buttons, and Slim strip
    /// and Standard keep the page below the title bar. The script keeps one adopted sheet and rewrites it, so the
    /// template can run it again whenever the top changes (and at document start, before the page paints).
    public static func insetScript(_ windowTop: WindowTop) -> String {
        let on = windowTop == .hover
        let css = ":root{\(insetLeft):\(on ? clearLeft : 0)px;\(insetTop):\(on ? clearTop : 0)px}"
        return "(() => { const d = document; let s = d.__pilotInsets; if (!s) { s = d.__pilotInsets = new CSSStyleSheet(); "
            + "d.adoptedStyleSheets = [...d.adoptedStyleSheets, s]; } s.replaceSync('\(css)'); })();"
    }

    /// Marks the header, nav or aside at the window's top-left corner when something clickable in it sits under the
    /// buttons: `bar` for a wide one (its content moves right), `rail` for a sidebar or icon rail (its content moves
    /// down). It reads only boxes, never text. It looks again on resize, on focus and a few times while the app's shell loads, and
    /// marks at most one element.
    static let corner = #"""
    (() => {
      const zone = { right: \#(clearLeft), bottom: \#(clearTop) };
      const clickable = 'a[href],button,input,select,textarea,[role=button],[role=link],[role=tab],[tabindex="0"]';
      const landmark = 'header,nav,aside,[role=banner],[role=navigation],[role=complementary],[role=toolbar]';
      const under = (r) => r.width > 0 && r.height > 0 && r.left < zone.right && r.top < zone.bottom && r.right > 0 && r.bottom > 0;
      const mark = () => {
        if (document.querySelector('[data-pilot-corner]')) return;
        for (const x of [14, 36, 58]) {
          const bar = document.elementFromPoint(x, 14)?.closest(landmark);
          if (!bar) continue;
          const box = bar.getBoundingClientRect();
          if (box.left > 4 || box.top > 4) continue;
          if (![...bar.querySelectorAll(clickable)].some((e) => under(e.getBoundingClientRect()))) continue;
          bar.setAttribute('data-pilot-corner', box.width <= 360 ? 'rail' : 'bar');
          return;
        }
      };
      let queued = 0;
      const soon = () => { clearTimeout(queued); queued = setTimeout(mark, 50); };
      addEventListener('resize', soon);
      addEventListener('focus', soon);
      [0, 1000, 3000, 8000, 20000].forEach((t) => setTimeout(soon, t));
    })();
    """#

    static let cornerCSS = """
    [data-pilot-corner=bar]{padding-left:\(left)!important;box-sizing:border-box!important}
    [data-pilot-corner=rail]{padding-top:\(top)!important;box-sizing:border-box!important}
    """

    /// A recipe: the corner rule, then the site's own CSS.
    static func recipe(_ css: String = "") -> Recipe {
        Recipe(css: cornerCSS + (css.isEmpty ? "" : "\n" + css), js: corner)
    }

    /// Host to recipe, one entry per recommended site (Install › Web apps' ideas). Checked logged out only; see each note.
    public static let table: [String: Recipe] = [
        // Gmail, Calendar and Drive: Google's bar (a role=banner header) holds the menu button and logo; the corner rule moves it.
        "mail.google.com": recipe(),
        "calendar.google.com": recipe(),
        "drive.google.com": recipe(),
        // WhatsApp, Slack, Notion, Linear, Figma: the corner rule alone; their signed-in shells were not seen.
        "web.whatsapp.com": recipe(),
        "app.slack.com": recipe(),
        "notion.so": recipe(),
        "linear.app": recipe(),
        "figma.com": recipe(),
        // Discord: the server list's Download Apps button.
        "discord.com": recipe("""
        [class*=listItem]:has(> * > [data-list-item-id="guildsnav___app-download-button"]),
        [data-list-item-id="guildsnav___app-download-button"]{display:none!important}
        """),
        // X: the nav column is no landmark, so it moves down itself.
        "x.com": recipe("""
        [data-app-frame-nav]{padding-top:\(top)!important}
        """),
        // YouTube: the masthead moves by the corner rule; the promo bar along the bottom goes.
        "youtube.com": recipe("""
        ytd-popup-container tp-yt-paper-dialog:has(ytd-mealbar-promo-renderer){display:none!important}
        """),
        // Spotify: the top bar is no landmark, so it moves itself; Install App and the cookie bar go.
        "open.spotify.com": recipe("""
        [data-testid=global-nav-bar]{padding-left:\(left)!important;box-sizing:border-box!important}
        [data-testid=global-nav-bar] a[href="/download"],#onetrust-banner-sdk{display:none!important}
        """),
        // ChatGPT: the sidebar's top row (wordmark and its hidden open button) moves right; with the sidebar closed, its rail moves down. The cookie card goes.
        "chatgpt.com": recipe("""
        :root:has(#ds-sidebar:not([inert])) [data-slot=sidebar-rail] > :first-child{translate:\(left) 0}
        :root:has(#ds-sidebar[inert]) [data-slot=sidebar-rail]{padding-top:\(top)!important}
        dialog#cookie-consent:not(:modal){display:none!important}
        """),
        // Claude: the corner rule; the cookie card goes.
        "claude.ai": recipe("""
        [data-testid=consent-banner]{display:none!important}
        """),
        // GitHub: the header moves by the corner rule.
        "github.com": recipe(),
    ]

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
