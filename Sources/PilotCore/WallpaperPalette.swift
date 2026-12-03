import Foundation

/// A theme read out of a picture (spec launcher-best T15): Theme from wallpaper. The picture's own hue tints the grounds
/// and texts, its most vivid hue is the accent, and the six terminal colours sit at fixed hue anchors pulled toward the
/// picture's colours, so a one-hue or grey picture still gets a red that is no green. Light or dark follows the picture's
/// median lightness. Every text role is held to a contrast floor on the background (foreground 7:1, the rest 4.5:1).
/// Pure arithmetic on a small sRGB thumbnail with fixed tie-breaks: the same picture gives the same palette every time.
public enum WallpaperPalette {
    /// The colours of the picture at `path`, read from a thumbnail at most 96 px on its long side; nil when ImageIO cannot read it.
    static func read(_ path: String) -> (dark: Bool, palette: [String: String])? {
        guard let bytes = WallpaperBrightness.rgba(URL(fileURLWithPath: path), maxSize: 96, always: true)?.bytes, !bytes.isEmpty else { return nil }
        return palette(stride(from: 0, to: bytes.count, by: 4).map { (bytes[$0], bytes[$0 + 1], bytes[$0 + 2]) })
    }

    /// A user pack wearing the picture's colours: palette only, so applying it changes no wallpaper.
    public static func pack(_ path: String, id: String, title: String) throws -> ThemePack {
        guard let read = read(path) else { throw ThemeFailure("\((path as NSString).lastPathComponent) is no picture Pilot can read") }
        return ThemePack(id: id, title: title, dark: read.dark, palette: read.palette, styles: ["instrument", "toybox"],
                         adapters: ["ghostty": .object([:]), "zed": .object([:]), "obsidian": .object([:])])
    }

    /// The pack id for a picture named `name`: one pack a picture, so a second read replaces its own.
    public static func id(for name: String) -> String { "wallpaper-" + Notes.slug(name) }

    /// Each text role's contrast on the palette's background, WCAG 2, to two places: what the floors held.
    public static func contrast(_ palette: [String: String]) -> [String: Double] {
        let ground = Contrast.hex(palette["background"] ?? "")
        return floors.keys.reduce(into: [:]) { answer, role in
            answer[role] = (Contrast.ratio(Contrast.hex(palette[role] ?? ""), ground) * 100).rounded() / 100
        }
    }

    /// How far apart the colours are, in OKLab distance (about 0.02 is the smallest difference an eye sees): `accent` the
    /// accent from the nearest of red, yellow and green; `colours` the nearest two of the six terminal colours.
    public static func apart(_ palette: [String: String]) -> [String: Double] {
        func lab(_ role: String) -> (Double, Double, Double) {
            let c = OKLCH(srgb: Contrast.hex(palette[role] ?? ""))
            return (c.l, c.c * cos(c.h * .pi / 180), c.c * sin(c.h * .pi / 180))
        }
        func distance(_ a: String, _ b: String) -> Double {
            let (x, y) = (lab(a), lab(b))
            return ((x.0 - y.0) * (x.0 - y.0) + (x.1 - y.1) * (x.1 - y.1) + (x.2 - y.2) * (x.2 - y.2)).squareRoot()
        }
        let roles = anchors.map(\.role)
        let pairs = roles.indices.flatMap { i in roles.indices.filter { $0 > i }.map { distance(roles[i], roles[$0]) } }
        func round(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
        return ["accent": round(roles.prefix(3).map { distance("accent", $0) }.min()!), "colours": round(pairs.min()!)]
    }

    /// Each text role's floor on the background, WCAG 2 contrast.
    static let floors = Dictionary(uniqueKeysWithValues: [("foreground", 7.0), ("bright_foreground", 7), ("light_foreground", 4.5), ("native_text3", 4.5), ("accent", 4.5)]
        + anchors.flatMap { [($0.role, 4.5), ("bright_" + $0.role, 4.5)] })

    /// Where each terminal colour sits on OKLCH's hue circle, in degrees: 50° or more apart.
    static let anchors: [(role: String, hue: Double)] = [("red", 27), ("yellow", 88), ("green", 145), ("cyan", 195), ("blue", 258), ("magenta", 328)]
    /// The hues red, yellow and green may take, 35° or more apart.
    static let bands: [ClosedRange<Double>] = [8...40, 78...108, 135...160]

    static func palette(_ pixels: [(UInt8, UInt8, UInt8)]) -> (dark: Bool, palette: [String: String]) {
        let colours = pixels.map(OKLCH.init(srgb:)), hued = colours.filter { $0.c > 0.015 }  // Near-greys carry no hue.
        let lightness = colours.map(\.l).sorted()
        let dark = lightness[lightness.count / 2] < 0.62

        // A hue histogram, 36 bins of 10°: `tint` weighs by chroma (the colour most of the picture is), `vivid` by chroma
        // squared (its most saturated light).
        var tint = [Double](repeating: 0, count: 36), vivid = tint
        for c in hued { tint[bin(c.h)] += c.c; vivid[bin(c.h)] += c.c * c.c }
        // The heaviest bin of `among`, the lowest on a tie.
        func peak(_ bins: [Double], among: [Int] = Array(0..<36)) -> Int? { among.max { bins[$0] < bins[$1] || (bins[$0] == bins[$1] && $0 > $1) } }
        // The chroma-weighted circular mean hue, and the mean chroma, of the colours in a bin and its two neighbours.
        func centre(_ at: Int) -> (hue: Double, chroma: Double) {
            var x = 0.0, y = 0.0, weight = 0.0, n = 0.0
            for c in hued where min(abs(bin(c.h) - at), 36 - abs(bin(c.h) - at)) <= 1 {
                x += c.c * cos(c.h * .pi / 180); y += c.c * sin(c.h * .pi / 180); weight += c.c; n += 1
            }
            return weight > 0 ? (degrees(atan2(y, x) * 180 / .pi), weight / n) : (Double(at) * 10 + 5, 0)
        }
        let total = tint.reduce(0, +), grey = total < Double(colours.count) * 0.01
        let base = grey ? (hue: 250.0, chroma: 0.0) : centre(peak(tint)!), bright = grey ? base : centre(peak(vivid)!)

        // Grounds and texts: the base hue at a share of the picture's chroma. A dark theme's ground follows the picture's
        // shadows (its 20th-percentile lightness, held to 0.16...0.24) and the other grounds step from it.
        let groundC = min(base.chroma * 0.5, 0.045), textC = min(base.chroma * 0.25, 0.03)
        func neutral(_ l: Double, _ c: Double) -> OKLCH { OKLCH(l: l, c: c, h: base.hue) }
        let shadow = min(max(lightness[lightness.count / 5], 0.16), 0.24)
        var p: [String: OKLCH] = dark ? [
            "background": neutral(shadow, groundC), "dark_background": neutral(shadow - 0.035, groundC), "darker_background": neutral(shadow + 0.03, groundC),
            "lighter_background": neutral(shadow + 0.065, groundC), "selection": neutral(shadow + 0.135, groundC * 1.3), "native_line": neutral(shadow + 0.105, groundC),
            "native_line2": neutral(shadow + 0.175, groundC), "muted": neutral(0.52, textC), "native_text3": neutral(0.64, textC),
            "dark_foreground": neutral(0.58, textC), "light_foreground": neutral(0.80, textC), "foreground": neutral(0.90, textC),
            "bright_foreground": neutral(0.96, textC * 0.6),
        ] : [
            "background": neutral(0.97, groundC * 0.6), "dark_background": neutral(0.94, groundC * 0.7), "darker_background": neutral(0.92, groundC * 0.7),
            "lighter_background": neutral(0.95, groundC * 0.7), "selection": neutral(0.87, groundC), "native_line": neutral(0.86, groundC),
            "native_line2": neutral(0.79, groundC), "muted": neutral(0.62, textC), "native_text3": neutral(0.50, textC),
            "dark_foreground": neutral(0.64, textC), "light_foreground": neutral(0.42, textC), "foreground": neutral(0.29, textC),
            "bright_foreground": neutral(0.21, textC),
        ]
        // The accent: the picture's most vivid hue, kept vivid enough to read as a colour.
        p["accent"] = OKLCH(l: dark ? 0.75 : 0.52, c: grey ? 0.10 : min(max(bright.chroma * 1.2, 0.11), 0.17), h: bright.hue)

        // The terminal colours: an anchor takes the picture's own hue within 20° where it holds 5 % of the picture's colour,
        // else leans up to 10° toward the base hue. Chroma follows the picture's, with a floor that keeps a grey picture's apart.
        let ansiC = grey ? 0.12 : min(max(base.chroma * 1.1, 0.11), 0.16)
        var hues = anchors.map { anchor -> Double in
            guard !grey else { return anchor.hue }
            let near = (0..<36).filter { angle(Double($0) * 10 + 5, anchor.hue) <= 20 && tint[$0] >= total * 0.05 }
            if let own = peak(tint, among: near) {
                return anchor.hue + min(max(signed(centre(own).hue, anchor.hue), -20), 20)
            }
            return anchor.hue + min(max(signed(base.hue, anchor.hue) * 0.25, -10), 10)
        }
        // Red, yellow and green are Pilot's problem, warning and good, so each stays in its own band (`bands`), and one
        // within 25° of the accent goes to its band's far end from it: on a red or gold picture a warning never reads as
        // the accent, and red never turns orange.
        for (i, band) in bands.enumerated() {
            hues[i] = min(max(hues[i], band.lowerBound), band.upperBound)
            if angle(hues[i], bright.hue) < 25 {
                hues[i] = angle(band.lowerBound, bright.hue) > angle(band.upperBound, bright.hue) ? band.lowerBound : band.upperBound
            }
        }
        // Cyan, blue and magenta pulled closer than 30° to a neighbour go back to their anchors.
        for i in 3..<hues.count where angle(hues[i], hues[i - 1]) < 30 || angle(hues[i], hues[(i + 1) % hues.count]) < 30 {
            hues[i] = anchors[i].hue
        }
        for (i, anchor) in anchors.enumerated() {
            p[anchor.role] = OKLCH(l: dark ? 0.73 : 0.52, c: ansiC, h: degrees(hues[i]))
            p["bright_" + anchor.role] = OKLCH(l: dark ? 0.80 : 0.46, c: ansiC + 0.02, h: degrees(hues[i]))
        }

        // The floors: a role's lightness moves away from the background until it reads.
        let ground = p["background"]!.rgb
        for (role, floor) in floors {
            var colour = p[role]!
            while Contrast.ratio(colour.rgb, ground) < floor, dark ? colour.l < 1 : colour.l > 0 { colour.l += dark ? 0.01 : -0.01 }
            p[role] = colour
        }
        return (dark, p.mapValues { ColourAnswer.hex($0.rgb) })
    }

    static func bin(_ hue: Double) -> Int { Int(hue / 10) % 36 }
    static func degrees(_ x: Double) -> Double { (x.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) }
    /// How far hue `a` is from `b` round the circle, -180 to 180; `angle` the same unsigned.
    static func signed(_ a: Double, _ b: Double) -> Double { let d = degrees(a - b); return d > 180 ? d - 360 : d }
    static func angle(_ a: Double, _ b: Double) -> Double { abs(signed(a, b)) }
}

/// Björn Ottosson's OKLab in polar form: lightness 0 to 1, chroma, hue in degrees.
struct OKLCH {
    var l, c, h: Double

    init(l: Double, c: Double, h: Double) { self.l = l; self.c = c; self.h = h }
    init(srgb hex: UInt32) { self.init(srgb: (UInt8(hex >> 16 & 0xFF), UInt8(hex >> 8 & 0xFF), UInt8(hex & 0xFF))) }
    init(srgb: (UInt8, UInt8, UInt8)) {
        let r = Self.linear(srgb.0), g = Self.linear(srgb.1), b = Self.linear(srgb.2)
        let l_ = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m_ = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s_ = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let a = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_, bb = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        l = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
        c = (a * a + bb * bb).squareRoot(); h = WallpaperPalette.degrees(atan2(bb, a) * 180 / .pi)
    }
    private static func linear(_ byte: UInt8) -> Double {
        let x = Double(byte) / 255
        return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }

    /// Linear sRGB at chroma `c`, hue and lightness kept.
    private func linear(_ c: Double) -> [Double] {
        let a = c * cos(h * .pi / 180), b = c * sin(h * .pi / 180)
        let l_ = l + 0.3963377774 * a + 0.2158037573 * b, m_ = l - 0.1055613458 * a - 0.0638541728 * b, s_ = l - 0.0894841775 * a - 1.2914855480 * b
        let (L, M, S) = (l_ * l_ * l_, m_ * m_ * m_, s_ * s_ * s_)
        return [4.0767416621 * L - 3.3077115913 * M + 0.2309699292 * S, -1.2684380046 * L + 2.6097574011 * M - 0.3413193965 * S,
                -0.0041960863 * L - 0.7034186147 * M + 1.7076127010 * S]
    }

    /// 0xRRGGBB: chroma comes down until the colour fits sRGB.
    var rgb: UInt32 {
        func fits(_ v: [Double]) -> Bool { v.allSatisfy { $0 >= -0.0001 && $0 <= 1.0001 } }
        var fit = c
        if !fits(linear(c)) {
            var (low, high) = (0.0, c)
            for _ in 0..<24 { let mid = (low + high) / 2; if fits(linear(mid)) { low = mid } else { high = mid } }
            fit = low
        }
        return Contrast.hex(linear(fit).map { v in
            let x = min(max(v, 0), 1)
            return (x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055) * 255
        })
    }
}
