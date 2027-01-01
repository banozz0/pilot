import Foundation
import PilotCore

extension SettingsSchema {
    /// The Themes page's keys, on the Look the page binds to: a theme is picked as the page picks it (Ghostty follows). The
    /// focused window's border and Defocus are on Tiling's Focused window block (page map, Sven 2026-10-17), so their keys
    /// say page tiling, named as before. A theme Ghostty did not take answers bad-value with the line the page shows (the
    /// theme itself changed).
    func registerLook(_ look: Look) {
        let cursors = CursorSets.of(look), effects = CursorEffects.of(look)
        register([
            .choice("look.theme", "Theme", note: "Only takes themes made for the style you use now. To list them, run pilot theme colours.", page: "look", PilotTheme.designed.map(\.id), standard: PilotTheme.defaultID,
                    read: { look.themeID }, write: { id throws(ControlError) in
                        guard PilotTheme.named(id) != nil, look.shows(id), ThemeNativePalette.stock(id).compatible(with: look.style.rawValue) else { throw ControlError(.badValue, "unknown or incompatible stock theme; pilot theme colours lists current choices") }
                        look.pick(id)
                        if let error = look.lastError { throw ControlError(.badValue, error) }
                    }),
            .bool("look.glass", "Glass", page: "look", standard: false, read: { look.glass }, write: { look.glass = $0 }),
            .int("look.transparency", "Transparency", note: "In percent.", page: "look", range: 0...100, standard: 33,
                 read: { look.transparency }, write: { look.transparency = $0 }),
            .choice("look.glassBlur", "Glass blur", page: "look", GlassBlur.allCases, standard: .full,
                    read: { look.glassBlur }, write: { look.glassBlur = $0 }),
            .bool("look.windowBorder", "Border around the focused window", page: "tiling", standard: false,
                  read: { look.windowBorder }, write: { look.windowBorder = $0 }),
            .int("look.windowBorderWidth", "Border width", note: "In points.", page: "tiling", range: WindowBorder.widths,
                 standard: WindowBorder.defaultWidth, read: { look.windowBorderWidth }, write: { look.windowBorderWidth = $0 }),
            .colour("look.windowBorderColour", "Border colour", page: "tiling",
                    read: { look.windowBorderColour }, write: { look.windowBorderColour = $0 }),
            .int("look.defocusStrength", "Blur other windows", note: "How strong the blur is. 0 is off.", page: "focusedDim", range: Defocus.strengths, standard: Defocus.defaultStrength,
                 read: { look.defocusStrength }, write: { look.defocusStrength = $0 }),
            .int("look.defocusDim", "Darken other windows", note: "In percent. 0 is off.", page: "focusedDim", range: Defocus.dims, standard: Defocus.defaultDim,
                 read: { look.defocusDim }, write: { look.defocusDim = $0 }),
            // The Focused window block's two presets (T15, Open question 10): read from the rows above each time, never
            // stored; a pick writes those rows, and custom is only read.
            .choice("look.windowBorderPreset", "Border preset", note: "Sets the border's rows. soft is 2 pt and strong is 4 pt, both in the theme colour. It reads custom when the rows match none of them.",
                    page: "tiling", FocusPreset.allCases, standard: .off,
                    read: { Self.border(of: look).preset }, write: { preset throws(ControlError) in
                        guard let picked = BorderLook.picked(preset, from: Self.border(of: look)) else { throw ControlError(.badValue, FocusPreset.customRefusal) }
                        look.windowBorder = picked.on; look.windowBorderWidth = picked.width; look.windowBorderColour = picked.colour
                    }),
            .choice("look.defocusPreset", "Dim other windows preset", note: "Sets the blur and the darkening. off has neither, soft is blur 3 and 18 %, and strong is blur 5 and 40 %. It reads custom when they match none of them.",
                    page: "focusedDim", FocusPreset.allCases, standard: .soft,
                    read: { DimLook(blur: look.defocusStrength, dim: look.defocusDim).preset }, write: { preset throws(ControlError) in
                        guard let picked = DimLook.picked(preset) else { throw ControlError(.badValue, FocusPreset.customRefusal) }
                        look.defocusStrength = picked.blur; look.defocusDim = picked.dim
                    }),
            .bool("look.defocusShake", "Shake to dim", note: "Shake the mouse to dim the other windows, and again to bring them back.", page: "focusedDim", standard: false,
                  read: { look.defocusShake }, write: { look.defocusShake = $0 }),
            .int("look.defocusShakeSwings", "Swings a shake needs", page: "focusedDim", range: ShakeDetector.swingsRange,
                 standard: ShakeDetector.defaultSwings, read: { look.defocusShakeSwings }, write: { look.defocusShakeSwings = $0 }),
            .number("look.defocusShakeWithin", "Seconds the swings fall within", page: "focusedDim", range: ShakeDetector.withinRange,
                    standard: ShakeDetector.defaultWithin, read: { look.defocusShakeWithin }, write: { look.defocusShakeWithin = $0 }),
            .choice("look.appsShowAs", "Apps show as", page: "menu", AppsShowAs.allCases, standard: .standard,
                    read: { look.appsShowAs }, write: { look.appsShowAs = $0 }),
            // The Launcher page's look (Sven 2026-12-11): an empty store reads column; Pilot's first launch on a store
            // saves hub on a new install and column on one from before, and rewrites an earlier build's wide or line.
            .choice(LauncherLook.key, "Hyper+Space look", note: "hub has favourites, suggestions and every app under a big search box, with an action bar. A new install starts on it. column is Pilot's own look, which older installs keep.",
                    page: "menu", LauncherLook.allCases, standard: LauncherLook.standard, read: { look.launcherLook }, write: { look.launcherLook = $0 }),
            // Pilot drawing the cursor, its shape, size, colours or custom fill and outline change the system cursor
            // everywhere, so `pilot set` waits on Allow (P84). The page's offer to turn Accessibility's pointer colours off
            // first is the page's alone. Q112 split the old `look.cursor` (a set, or macOS) into the switch and Shape.
            .bool("look.cursorDrawn", "Pilot's own cursor", note: "Pilot draws the cursor in its shape. When it's off, you get the macOS cursor back. Setting it here skips the page's check of the pointer colours in Accessibility.",
                  page: "cursor", standard: false, confirms: true, read: { cursors.drawn }, write: { cursors.drawn = $0 }),
            .choice("look.cursorShape", "Cursor shape", note: "Pilot remembers it while it doesn't draw the cursor.", page: "cursor",
                    CursorSetID.shapes, standard: .quiet, confirms: true, read: { cursors.shape }, write: { cursors.shape = $0 }),
            .choice("look.cursorSize", "Cursor size", note: "small is the 32 pt of macOS, medium 1.5x, large 2x and huge 2.5x. classic only takes whole steps, so there medium is 2x and huge 3x.",
                    page: "cursor", CursorSize.allCases, standard: .small, confirms: true, read: { cursors.size }, write: { cursors.size = $0 }),
            .choice("look.cursorColours", "Cursor colours", note: "The theme's, or your own fill and outline with custom.", page: "cursor",
                    CursorColours.allCases, standard: .theme, confirms: true, read: { cursors.colours }, write: { cursors.colours = $0 }),
            // theme = the theme's own fill or outline for the set, until a colour is picked.
            .colour("look.cursorFill", "Cursor fill", note: "Used when the cursor colours are custom.", page: "cursor", confirms: true,
                    read: { cursors.fill }, write: { cursors.fill = $0 }),
            .colour("look.cursorOutline", "Cursor outline", note: "Used when the cursor colours are custom.", page: "cursor", confirms: true,
                    read: { cursors.outline }, write: { cursors.outline = $0 }),
            .choice("look.cursorTrail", "Cursor trail", page: "cursorEffects", CursorTrail.allCases, standard: .off,
                    read: { effects.trail }, write: { effects.trail = $0 }),
            .bool("look.cursorRing", "Cursor ring", note: "Part of the cursor halo. The ring grows with the cursor's size, and hides when the pointer hasn't moved for 3 seconds.", page: "cursorEffects", standard: false,
                  read: { effects.ring }, write: { effects.ring = $0 }),
            .bool("look.cursorRipple", "Cursor ripple", note: "Part of the cursor halo. Each click makes a ripple.", page: "cursorEffects", standard: false,
                  read: { effects.ripple }, write: { effects.ripple = $0 }),
            .colour("look.cursorEffectColour", "Cursor effect colour", note: "Colours the trail, the ring and the ripple. The ripple of a right click keeps the theme's second colour.", page: "cursorEffects",
                    read: { effects.colour }, write: { effects.colour = $0 }),
            .bool("look.cursorSpotlight", "Cursor spotlight", note: "Part of the cursor halo. Dims the screen around the pointer while you hold the key of cursor.spotlight.", page: "cursorEffects", standard: false,
                  read: { effects.spotlight }, write: { effects.spotlight = $0 }),
        ])
    }

    /// The focused window's border as its three rows hold it now, for its preset.
    @MainActor private static func border(of look: Look) -> BorderLook {
        BorderLook(on: look.windowBorder, width: look.windowBorderWidth, colour: look.windowBorderColour)
    }

    /// Look's Material (W77): glass, solid or clear sets the top bar's Background, the dock's style and Look's Glass and Blur at once;
    /// custom is read once one of them was changed on its own, and refuses as a value. It needs the bar and the dock, so it is
    /// registered with the engine's keys.
    func registerMaterial(_ material: LookMaterialStores) {
        register([
            .choice("look.material", "Material", note: "Sets the top bar, its dropdowns, the dock, Pilot's windows and panels and the desktop widgets at once. glass is regular glass, with look.glassBlur on full. clear is clear glass, with look.glassBlur on light, and the bar's dropdowns and drops stay glass. It reads custom once you change one of them on its own.",
                    page: "look", LookMaterial.allCases, standard: .custom,
                    read: { material.material }, write: { value throws(ControlError) in try material.pick(value) }),
        ])
    }
}
