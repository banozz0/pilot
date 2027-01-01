import AppKit
import Carbon
import Observation
import PilotCore
import PilotTiler
import SwiftUI

/// The look (design round 4, card agent-bo-95422890): the style, the theme every Pilot surface draws with (dark or light
/// as the theme is), and Glass for the window and the panels. A pick restyles Ghostty from the theme's
/// Omarchy palette and leaves the wallpaper alone (pick 8). Every setting is a stored property saved as it changes, so
/// the window follows at once.
@Observable @MainActor
final class Look {
    static let shared = Look()

    /// Instrument, Pilot's one style (story 137, ADR 0008): a saved Current or Toybox loads as Instrument, and Calm is
    /// the one layout.
    var style: PilotStyle
    /// The designed theme picked last (Lagoon by default); `pick` is how the Themes page sets it.
    var themeID: String {
        didSet {
            defaults.set(themeID, forKey: Key.theme)
            // A removed theme is never worn hidden: Restore default, a style's fallback or a pick brings it back (Sven's
            // coordinator, after build 2445).
            if hiddenThemes.contains(themeID) { hiddenThemes.remove(themeID) }
            if pack == nil { defaults.set(try? ThemeDigest.encoded(ThemeNativePalette.stock(themeID)), forKey: "look.appliedPalette") }
            resolve()
        }
    }
    /// Pilot's own themes the person removed (Sven on build 2445: "i should be able to remove even pre installed themes"):
    /// left out of Look's cards, the desktop menu and `pilot theme colours|list`; Themes › Catalogue's Get brings one back.
    /// The pack itself stays in the app, so nothing is deleted. ThemeCoordinator.delete and restore are the way in.
    var hiddenThemes: Set<String> { didSet { defaults.set(hiddenThemes.sorted(), forKey: Key.hiddenThemes) } }

    /// Whether the designed theme `id` shows: not one the person removed.
    func shows(_ id: String) -> Bool { !hiddenThemes.contains(id) }

    /// The designed themes `style` can wear, every style's when nil, less the ones removed.
    func shownThemes(for style: String? = nil) -> [PilotTheme] {
        (style.map(PilotTheme.designed(for:)) ?? PilotTheme.designed).filter { shows($0.id) }
    }

    /// Glass behind the window and every panel, popover and HUD, else Solid (Sven, 2026-10-09: off on a fresh install).
    var glass: Bool { didSet { defaults.set(glass, forKey: Key.glass) } }
    /// From 0 % (solid) to 100 % (33 by default): how see-through the window's surfaces are over Glass (Layers).
    var transparency: Int {
        didSet {
            if transparency != Self.clamped(transparency) { transparency = Self.clamped(transparency) }
            defaults.set(transparency, forKey: Key.transparency)
        }
    }
    /// How much the glass blurs the desktop behind it (Full by default, today's look): the window's, the panels', a Glass
    /// top bar's and the widgets'.
    var glassBlur: GlassBlur { didSet { defaults.set(glassBlur.rawValue, forKey: Key.glassBlur) } }
    /// A line in the accent around the focused window (card agent-bo-95422950: on, 2 points, from 1 to 8).
    var windowBorder: Bool { didSet { defaults.set(windowBorder, forKey: Key.windowBorder) } }
    var windowBorderWidth: Int {
        didSet {
            if windowBorderWidth != WindowBorder.clamped(windowBorderWidth) { windowBorderWidth = WindowBorder.clamped(windowBorderWidth) }
            defaults.set(windowBorderWidth, forKey: Key.windowBorderWidth)
        }
    }
    /// The border's colour: the theme's accent until another is picked (Sven, 2026-10-10).
    var windowBorderColour: ColourChoice { didSet { defaults.set(windowBorderColour.rawValue, forKey: Key.windowBorderColour) } }
    /// Defocus's blur, Off (0) or 1 to 5 (card agent-bo-95423220: 3).
    var defocusStrength: Int {
        didSet {
            if defocusStrength != Defocus.clamped(defocusStrength) { defocusStrength = Defocus.clamped(defocusStrength) }
            defaults.set(defocusStrength, forKey: Key.defocusStrength)
        }
    }
    /// Defocus's dim, a percent of black from Off (0) to 80 (Sven, 2026-10-16): until moved, the dim the saved strength gave.
    var defocusDim: Int {
        didSet {
            if defocusDim != Defocus.clamped(dim: defocusDim) { defocusDim = Defocus.clamped(dim: defocusDim) }
            defaults.set(defocusDim, forKey: Key.defocusDim)
        }
    }
    /// Whether a mouse shake toggles Defocus (card agent-bo-95423220: on).
    var defocusShake: Bool { didSet { defaults.set(defocusShake, forKey: Key.defocusShake) } }
    /// The swings a shake takes, from 3 to 8, and the seconds they must fall within, 0.4 to 1.5 (C2, 2026-10-09: 5 and 0.7).
    var defocusShakeSwings: Int {
        didSet {
            if defocusShakeSwings != ShakeDetector.clamped(swings: defocusShakeSwings) {
                defocusShakeSwings = ShakeDetector.clamped(swings: defocusShakeSwings)
            }
            defaults.set(defocusShakeSwings, forKey: Key.defocusShakeSwings)
        }
    }
    var defocusShakeWithin: Double {
        didSet {
            if defocusShakeWithin != ShakeDetector.clamped(within: defocusShakeWithin) {
                defocusShakeWithin = ShakeDetector.clamped(within: defocusShakeWithin)
            }
            defaults.set(defocusShakeWithin, forKey: Key.defocusShakeWithin)
        }
    }
    /// How every list shows an app: icon, title or both (story 154: both).
    var appsShowAs: AppsShowAs { didSet { defaults.set(appsShowAs.rawValue, forKey: Key.appsShowAs) } }
    /// Hyper+Space's look (`launcher.look`): saved once at the first launch by DefaultsSnapshot, Hub for a new install and
    /// Column for one from before; a store holding none reads Column. The menu takes it as it opens.
    var launcherLook: LauncherLook { didSet { defaults.set(launcherLook.rawValue, forKey: LauncherLook.key) } }
    /// macOS's Reduce transparency and Increase contrast, followed live (followSystem).
    private(set) var reduceTransparency = false
    private(set) var increaseContrast = false
    /// The wallpaper's brightest spot, the floor's yardstick; the theme's own wallpaper stands in until it is read.
    private(set) var wallpaperSpot: [Double]?

    /// The theme drawn now, the picked one. Its colours are made once per theme; Theme reads them, so every surface
    /// redraws (the app window controller restyles the windows themselves).
    private(set) var theme = PilotTheme.standard { didSet { colors = ThemeColors(theme); paletteRevision += 1 } }
    private(set) var paletteRevision = 0
    var packAppearance: PilotTheme? { pack == nil ? nil : theme }
    private var pack: ThemePack?
    private(set) var colors = ThemeColors(PilotTheme.standard)

    /// Glass while it is on, Solid whenever macOS asks for less transparency, and at Transparency 0 %: the panels', and
    /// the app window's unless its style keeps it solid (windowMaterial).
    var effectiveMaterial: WindowMaterial { material(glass: glass) }
    /// The app window's own, as effectiveMaterial.
    var windowMaterial: WindowMaterial { material(on: .window) }
    /// `surface`'s material where it follows Glass (the app window, the AI chat). The bar's dropdowns and drops follow the
    /// top bar's Background instead (barGlass, W77).
    func material(on surface: StyleSurface) -> WindowMaterial {
        // Quick notes set to Solid (NotesLook) take no glass.
        if surface == .notes, NotesLook.current == .solid { return .solid }
        return material(glass: surface == .barPopovers || surface == .barDrop ? barGlass : glass)
    }
    private func material(glass: Bool) -> WindowMaterial { glass && !reduceTransparency && transparency > 0 ? .glass : .solid }
    /// The glass's tint: `ground` at the Transparency's strength, or at `alpha` percent.
    func glassTint(_ ground: Color, alpha: Int? = nil) -> NSColor {
        NSColor(ground).withAlphaComponent(CGFloat(alpha ?? materialValues.windowAlpha) / 100)
    }
    /// What the material means for this theme and wallpaper outside the app window: a panel's ground over the glass,
    /// and a block's surface strength (Theme.cardFill).
    var materialValues: MaterialValues {
        let material = effectiveMaterial, strength = Layers.strength(transparency: transparency)
        let key = ValuesKey(theme: theme.id, material: material, strength: strength, spot: wallpaperSpot, increaseContrast: increaseContrast)
        if let made = madeValues[key] { return made }
        if madeValues.count > 64 { madeValues = [:] }
        let made = MaterialValues(theme: theme, material: material, strength: strength, spot: wallpaperSpot, increaseContrast: increaseContrast)
        madeValues[key] = made
        return made
    }

    /// The app window's layers (round 15): solid while its material is (windowMaterial), else Transparency's table with
    /// the contrast floor on the window's style's card.
    var layers: Layers {
        let key = LayersKey(style: style, theme: theme.id, material: windowMaterial,
                            transparency: transparency, spot: wallpaperSpot, increaseContrast: increaseContrast)
        if let made = madeLayers[key] { return made }
        if madeLayers.count > 64 { madeLayers = [:] }
        let c = StyleTokens.of(style, theme: theme).colors
        let made = Layers(transparency: key.material == .solid ? 0 : transparency, text: c.text2.rgb, card: c.panel.rgb, ground: c.canvas.rgb,
                          spot: wallpaperSpot ?? theme.wallpaper.colour, increaseContrast: increaseContrast)
        madeLayers[key] = made
        return made
    }

    /// Every tile and card reads these as it draws, so the floor's maths runs once per change, not once per read.
    @ObservationIgnored private var madeValues: [ValuesKey: MaterialValues] = [:]
    @ObservationIgnored private var madeLayers: [LayersKey: Layers] = [:]
    /// What the window's layers are made from; hashed, not formatted, as every layered fill reads them as it draws.
    private struct LayersKey: Hashable {
        let style: PilotStyle, theme: String, material: WindowMaterial, transparency: Int
        let spot: [Double]?, increaseContrast: Bool
    }
    /// What a material's values are made from, hashed as LayersKey is (Theme.cardFill reads them as it draws).
    private struct ValuesKey: Hashable {
        let theme: String, material: WindowMaterial, strength: Int, spot: [Double]?, increaseContrast: Bool
    }

    /// Pilot's monospace faces by size and weight, made once.
    @ObservationIgnored private var monoFonts: [String: NSFont] = [:]
    /// The last failure (Ghostty's colours not written), shown on the Themes page.
    private(set) var lastError: String?
    /// The last keyboard layout failure, shown on Setup apart from the look's own.
    private(set) var layoutError: String?
    /// macOS's enabled keyboard layouts (story 111), read once Setup or the top bar asks and again whenever the current or the
    /// enabled ones change, in Pilot or outside it.
    private(set) var layouts: [InputSource] = []

    @ObservationIgnored private let given: [OmarchyTheme]?
    @ObservationIgnored private let ghostty: any GhosttyWriting
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keyboard: KeyboardLayouts
    @ObservationIgnored private var followingLayouts: [NSObjectProtocol] = []
    @ObservationIgnored private var followingSystem: NSObjectProtocol?

    private enum Key {
        static let layout = "look.layout", windowLayout = "look.windowLayout", style = "look.style", theme = "look.theme",
                   glass = "look.glass", transparency = "look.transparency", glassBlur = "look.glassBlur", hiddenThemes = "look.hiddenThemes"
        /// The Strength slider's and the material's (Solid, Tinted or Glass), read only to carry them over to Transparency
        /// and Glass; left in place, so an older Pilot still reads them.
        static let strength = "look.strength", material = "look.material"
        static let windowBorder = "look.windowBorder", windowBorderWidth = "look.windowBorderWidth", windowBorderColour = "look.windowBorderColour",
                   defocusStrength = "look.defocusStrength", defocusDim = "look.defocusDim",
                   defocusShake = "look.defocusShake", defocusShakeSwings = "look.defocusShakeSwings",
                   defocusShakeWithin = "look.defocusShakeWithin", appsShowAs = "look.appsShowAs"
    }

    init(themes: [OmarchyTheme]? = nil, ghostty: any GhosttyWriting = GhosttyBridge.Writer(),
         inputSources: any InputSourceSystem = TextInputSources(), defaults: UserDefaults = .pilot()) {
        given = themes
        self.ghostty = ghostty
        self.defaults = defaults
        keyboard = KeyboardLayouts(system: inputSources)
        // Instrument is the one style: a saved style pick (Current, Toybox or Instrument) and the removed layout and window
        // layout picks are dropped; every other pref stands.
        style = .instrument
        defaults.removeObject(forKey: Key.style)
        defaults.removeObject(forKey: Key.layout)
        defaults.removeObject(forKey: Key.windowLayout)
        let saved = defaults.string(forKey: Key.theme)
        let worn = PilotTheme.current(saved)
        themeID = worn
        hiddenThemes = Set(defaults.stringArray(forKey: Key.hiddenThemes) ?? []).subtracting([worn])
        // A saved Strength (80 where only a material was picked) is carried over once, under Transparency's own key, as
        // the Transparency whose ground draws what it drew.
        let material = defaults.string(forKey: Key.material)
        let strength = defaults.object(forKey: Key.strength) as? Int
        if defaults.object(forKey: Key.transparency) == nil, strength != nil || material != nil {
            defaults.set(Layers.transparency(strength: strength ?? 80), forKey: Key.transparency)
        }
        var transparency = defaults.object(forKey: Key.transparency) == nil ? 33 : Self.clamped(defaults.integer(forKey: Key.transparency))
        // The material is carried over once as Glass (Sven, 2026-10-09): Tinted and Glass on, Solid and Transparency 0 %
        // off, the slider then back at 33 % for the day Glass is turned on.
        if defaults.object(forKey: Key.glass) == nil, let material {
            defaults.set(material != "solid" && transparency > 0, forKey: Key.glass)
            if transparency == 0 { transparency = 33; defaults.set(33, forKey: Key.transparency) }
        }
        glass = defaults.bool(forKey: Key.glass)
        self.transparency = transparency
        glassBlur = defaults.string(forKey: Key.glassBlur).flatMap(GlassBlur.init(rawValue:)) ?? .full
        windowBorder = defaults.object(forKey: Key.windowBorder) as? Bool ?? false
        windowBorderWidth = defaults.object(forKey: Key.windowBorderWidth) == nil
            ? WindowBorder.defaultWidth : WindowBorder.clamped(defaults.integer(forKey: Key.windowBorderWidth))
        windowBorderColour = defaults.string(forKey: Key.windowBorderColour).flatMap(ColourChoice.init(rawValue:)) ?? .theme
        let defocusStrength = defaults.object(forKey: Key.defocusStrength) == nil ? Defocus.defaultStrength
            : Defocus.clamped(defaults.integer(forKey: Key.defocusStrength))
        self.defocusStrength = defocusStrength
        // The dim the saved strength gave is saved once as the dim, so moving the blur later leaves it where it was.
        if defaults.object(forKey: Key.defocusDim) == nil { defaults.set(Defocus.dim(strength: defocusStrength), forKey: Key.defocusDim) }
        defocusDim = Defocus.clamped(dim: defaults.integer(forKey: Key.defocusDim))
        defocusShake = defaults.object(forKey: Key.defocusShake) as? Bool ?? false
        defocusShakeSwings = (defaults.object(forKey: Key.defocusShakeSwings) as? Int).map(ShakeDetector.clamped(swings:))
            ?? ShakeDetector.defaultSwings
        defocusShakeWithin = (defaults.object(forKey: Key.defocusShakeWithin) as? Double).map(ShakeDetector.clamped(within:))
            ?? ShakeDetector.defaultWithin
        appsShowAs = defaults.string(forKey: Key.appsShowAs).flatMap(AppsShowAs.init(rawValue:)) ?? .standard
        launcherLook = LauncherLook.saved(defaults.string(forKey: LauncherLook.key))
        if themes == nil {
            let applied = defaults.data(forKey: "look.appliedPalette")
                .flatMap { try? JSONDecoder().decode(ThemeNativePalette.self, from: $0).current }
                .flatMap { (try? $0.validate()) != nil && $0.compatible(with: style.rawValue) ? $0 : nil }
            // A pack Pilot no longer ships, as Matte Black's (Q387), is worn as its successor.
            switch (applied ?? (try? ThemeCoordinator.persistedPack())?.map(ThemeNativePalette.pack)).map(ThemeCoordinator.successor) {
            case .stock(let id)?: themeID = id
            case .pack(let value)?: pack = value
            case nil: break
            }
        }
        resolve()
        colors = ThemeColors(theme)
        // A theme retired in round 15 starts as its successor, saved, and Ghostty follows as on a pick unless Pilot's look
        // was taken out of it; after this init, so a failure's tip never reads Look.shared while it is being made.
        if let saved, saved != themeID {
            defaults.set(themeID, forKey: Key.theme)
            looklog.notice("theme \(saved, privacy: .public) retired: \(self.themeID, privacy: .public)")
            if ghostty.isApplied { Task { self.restyleGhostty() } }
        }
    }

    private static func clamped(_ transparency: Int) -> Int { min(100, max(0, transparency)) }

    /// Omarchy's themes, read from the bundle the first time a pick needs them.
    var themes: [OmarchyTheme] { given ?? GhosttyBridge.themes }
    var usesThemePacks: Bool { given == nil && ghostty is GhosttyBridge.Writer }

    /// The main screen's wallpaper as macOS names it, whether or not its file is still there; a fake in the tests.
    @ObservationIgnored var desktopPicture: () -> URL? = { NSScreen.main.flatMap(NSWorkspace.shared.desktopImageURL) }
    /// The wallpaper the main screen shows now; nil when its file is gone.
    var currentWallpaper: URL? { desktopPicture().flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } }

    /// Picks a designed theme, even the one picked already: the theme follows, and Ghostty takes its Omarchy palette
    /// (pick 8); the wallpaper stays.
    func pick(_ id: String) {
        if given == nil, !ThemeCoordinator.legacyAllowed() {
            lastError = "Restore the active theme pack before choosing a legacy colour theme"
            return
        }
        themeID = id
        restyleGhostty()
        looklog.notice("theme: \(self.theme.id, privacy: .public)")
    }

    /// Ghostty takes the theme's Omarchy palette: a pick, and Ghostty: use Pilot's look.
    func restyleGhostty() {
        // Ghostty's colours change from Pilot itself: the settings process's pick reaches it as a setting.
        guard !PilotFolder.mainAppOnly("Ghostty's colours"), !usesThemePacks || ThemeCoordinator.ghosttyFollows() else { return }
        do {
            try ghostty.apply(GhosttyLook(theme: themes.named(theme.source)))
            if lastError != nil { lastError = nil }
        } catch {
            let message = "Ghostty's colours not changed: \(error)"
            lastError = message
            looklog.error("\(message, privacy: .public)")
            HUD.tip(message)
        }
    }

    /// The picked theme, else the default.
    private func resolve() {
        let shown = (trial ?? (trialID == nil ? pack : nil)).flatMap { $0.compatible(with: style.rawValue) ? $0 : nil }
        // A designed theme keeps its own face and shape; any other pack takes the current theme's.
        let base = (trialID ?? shown?.id).flatMap(PilotTheme.named) ?? PilotTheme.named(themeID) ?? .standard
        let next = shown?.appearance(keeping: base) ?? base
        if next != theme { madeValues.removeAll(); madeLayers.removeAll(); theme = next }
    }

    /// Pack selection is persisted by the ownership engine; the legacy theme ID remains the pre-pack baseline.
    func packChanged(_ pack: ThemePack?) {
        madeValues.removeAll(); madeLayers.removeAll()
        self.pack = pack; resolve()
    }

    /// The colours of the theme pack on now, by its palette's names; nil for Pilot's own look.
    var packPalette: [String: String]? { pack?.palette }
    var packTitle: String? { pack?.title }

    /// The pack the window shows: the one the last Apply left (nil for the default look).
    var packID: String? { pack?.id }

    /// The settings process's: the pack the main app applied (its `look` event), so leaving Look keeps it here too.
    func adoptPack(_ id: String?) {
        guard PilotFolder.readOnly, id != pack?.id else { return }
        packChanged(id.flatMap { try? ThemeCoordinator.production().store.pack($0) })
    }

    /// Themes's last answer (a refusal's reason, what Apply changed) and its fold. Held here, not in the page, so it
    /// stays until the next Apply or Restore or a page change (Sven, 2026-11-30: the reason went the moment he took a
    /// screenshot).
    private(set) var themeAnswer = ""
    private(set) var themeAnswerDetails = ""
    /// Every write to it: a line and its fold together; "" clears both.
    func showTheme(_ line: String, details: String = "") { themeAnswer = line; themeAnswerDetails = details }
    /// A press's answer as Themes shows it: what changed, or why nothing did.
    func themeAnswered(_ result: JSONValue) { showTheme(themeOutcomeText(result), details: themeOutcomeDetails(result)) }
    func themeRefused(_ error: Error) { if !ThemeCoordinator.isPassedOver(error) { showTheme(String(describing: error)) } }

    /// Tried on from Themes: shown at once and written nowhere. What a plan reads stays `pack` and `themeID`.
    private(set) var trial: ThemePack?
    private(set) var trialID: String?
    /// When the newest try was made or the last one ended, on the uptime clock both processes share (speed spec T3). The
    /// settings process's tries wait in its queue (StoreSync), which an Apply or a Restore (MainApp.press) overtakes, and a
    /// window's close ends the trial here: a try or an end made before the mark is stale and changes nothing.
    @ObservationIgnored private var trialMark: UInt64 = 0
    /// Moves the mark to `made`; false when `made` is not newer, so stale. One made here (nil) is never stale.
    private func mark(_ made: UInt64?) -> Bool {
        guard let made else { trialMark = max(trialMark, DispatchTime.now().uptimeNanoseconds); return true }
        guard made > trialMark else { return false }
        trialMark = made; return true
    }

    /// `made`: when the settings process made this try (the `theme try` verb's stamp); nil for one made here. False, and
    /// nothing tried on, when it is stale.
    @discardableResult func tryOn(id: String, pack: ThemePack?, made: UInt64? = nil) -> Bool {
        guard mark(made) else { return false }
        trialID = id; trial = pack; resolve()
        // The settings process restyles its own window and, through the verb, the main app's surfaces (settings-process T2).
        if PilotFolder.readOnly { StoreSync.request("theme", ["try", id, String(trialMark)]) }
        return true
    }
    /// Leaving the page, or an Apply or Restore done: what was tried on goes, and the theme is what an Apply left. Only
    /// Apply changes it, through the ownership ledger, so Restore default brings back what was there before (bug 7,
    /// tester's feedback 2026-11-18: leaving kept a clicked designed theme as `themeID`, the pre-pack baseline, and the
    /// default was forgotten).
    @discardableResult func endTrial(made: UInt64? = nil) -> Bool {
        guard mark(made) else { return false }
        let trying = trialID != nil
        trial = nil; trialID = nil
        resolve()
        if PilotFolder.readOnly, trying { StoreSync.request("theme", ["end-try", String(trialMark)]) }
        return true
    }

    /// An Apply or Restore press from Look is running. The controls for the parts a theme owns (theme, Glass, Transparency,
    /// Blur, cursor colours, bar layout) wait, so no edit lands during macOS's mode wait and trips recovery's "later
    /// personal appearance edit" (review 4 note).
    var themePressing: Bool { themePresses > 0 }
    /// Presses running or waiting their turn (ThemeCoordinator.takeTurn).
    var themePresses = 0

    var nativeBaseline: ThemeNativeAppearance {
        .init(palette: .stock(themeID), material: .init(glass: glass, transparency: transparency, blur: glassBlur.rawValue))
    }
    var nativeAppearance: ThemeNativeAppearance {
        .init(palette: pack.map(ThemeNativePalette.pack) ?? .stock(themeID),
              material: .init(glass: glass, transparency: transparency, blur: glassBlur.rawValue))
    }
    private func setNativePalette(_ palette: ThemeNativePalette) {
        switch palette {
        case .stock(let id): pack = nil; themeID = id
        case .pack(let value): pack = value; resolve()
        }
        defaults.set(try? ThemeDigest.encoded(palette), forKey: "look.appliedPalette")
        // The folders that follow the theme take the new one's colours (folder-ideas T6). Every Apply, Restore, Undo theme
        // and rollback in the main app writes the palette here (ThemeCoordinator's `native`).
        FolderDesigns.followTheme(pack?.id)
    }
    /// The coordinator journals before this effect, then reads these same public values to verify it.
    func applyNative(_ value: ThemeNativeAppearance) {
        setNativePalette(value.palette)
        if glass != value.material.glass { glass = value.material.glass }
        if transparency != value.material.transparency { transparency = value.material.transparency }
        if glassBlur.rawValue != value.material.blur { glassBlur = GlassBlur(rawValue: value.material.blur) ?? .full }
    }

    #if DEBUG
    /// Tests and the gallery: shows a theme at once, saving nothing and leaving Ghostty alone.
    func preview(_ id: String) { theme = PilotTheme.named(id) ?? .standard }   // resolve()'s fallback
    /// Renders: a wallpaper's brightest spot without reading the Mac's wallpaper.
    func preview(spot: [Double]?) { wallpaperSpot = spot }
    #endif

    /// Follows Reduce transparency, Increase contrast and the wallpaper's brightness; the app does this once at launch.
    func followSystem() {
        readAccessibility()
        if followingSystem == nil {
            followingSystem = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.readAccessibility() }
            }
        }
        readWallpaper()
    }

    private func readAccessibility() {
        let workspace = NSWorkspace.shared
        setAccessibility(reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
                         increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast)
    }

    func setAccessibility(reduceTransparency: Bool, increaseContrast: Bool) {
        if self.reduceTransparency != reduceTransparency { self.reduceTransparency = reduceTransparency }
        if self.increaseContrast != increaseContrast { self.increaseContrast = increaseContrast }
    }

    /// The main screen's wallpaper, its brightest spot read off the main thread.
    func readWallpaper() {
        guard let url = currentWallpaper else { return }
        Task {
            let spot = await Task.detached { WallpaperBrightness.brightest(url) }.value
            if spot != wallpaperSpot { wallpaperSpot = spot }
        }
    }

    /// Reads the layouts and, the first time, follows macOS's notices that the selected or enabled ones changed.
    func followLayouts() {
        layouts = keyboard.choices
        guard followingLayouts.isEmpty else { return }
        let center = DistributedNotificationCenter.default()
        followingLayouts = [kTISNotifySelectedKeyboardInputSourceChanged, kTISNotifyEnabledKeyboardInputSourcesChanged].map { name in
            center.addObserver(forName: Notification.Name(name as String), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self.map { $0.layouts = $0.keyboard.choices } }
            }
        }
    }

    /// The layout in use, as macOS last said.
    var currentLayout: InputSource? { layouts.first(where: \.isCurrent) }

    /// The next enabled layout, wrapping round: Next in the keyboard layout's popover and its menu (card agent-bo-95422852).
    func pickNextLayout() {
        if let next = KeyboardLayouts.next(in: layouts) { pickLayout(next.id) }
    }

    /// The keyboard layout picked on Setup or the top bar; Pilot only selects among the enabled ones.
    func pickLayout(_ id: String) {
        do {
            guard try keyboard.pick(id, from: layouts) else { return }
            layoutError = nil
            looklog.notice("keyboard layout: \(id, privacy: .public)")
        } catch {
            layoutError = "keyboard layout not changed: \(error)"
            looklog.error("\(self.layoutError ?? "", privacy: .public)")
        }
        layouts = keyboard.choices
    }

    /// Pilot's monospace face: JetBrains Mono, else the system's.
    func monoFont(size: CGFloat, medium: Bool = false) -> NSFont {
        let key = "\(size)\(medium)"
        if let made = monoFonts[key] { return made }
        let (face, system): (String, NSFont.Weight) = medium ? ("JetBrainsMono-Medium", .medium) : ("JetBrainsMono-Regular", .regular)
        let made = NSFont(name: face, size: size) ?? .monospacedSystemFont(ofSize: size, weight: system)
        monoFonts[key] = made
        return made
    }
}

/// A theme's colours as SwiftUI draws them, by the theme's role names, made once per theme rather than on every read.
struct ThemeColors {
    let ground, sidebar, surface, raised, line, line2, text, text2, text3, accent, second, third, good, amber, problem: Color
    let selection, onAccent, accentText, windowLine, keyFill, keyHighlight: Color
    let graphs, modules: [Color]
    /// The quiet, good and problem colours as words (PilotTheme.asWords).
    let quietWords, goodWords, problemWords: Color

    init(_ t: PilotTheme) {
        let c = { Color(hex: $0) }
        let p = { (paint: Paint) in Color(paint) }
        ground = c(t.ground); sidebar = c(t.sidebar); surface = c(t.surface); raised = c(t.raised)
        line = c(t.line); line2 = c(t.line2); text = c(t.text); text2 = c(t.text2); text3 = c(t.text3)
        accent = c(t.accent); second = c(t.second); third = c(t.third); good = c(t.good); amber = c(t.amber); problem = c(t.problem)
        selection = p(t.selection); onAccent = c(t.onAccent); accentText = c(t.accentText); windowLine = p(t.windowLine)
        keyFill = c(t.keyFill); keyHighlight = p(t.keyHighlight)
        graphs = t.graphs.map(c); modules = t.modules.map(c)
        quietWords = c(t.asWords(t.text3)); goodWords = c(t.asWords(t.good)); problemWords = c(t.asWords(t.problem))
    }
}
