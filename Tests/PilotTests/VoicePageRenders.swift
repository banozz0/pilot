#if DEBUG
import AppKit
import AVFoundation
import Foundation
import PilotCore
import SwiftUI
import Testing
@testable import Pilot

extension SharedLook {
/// Tools › Voice with a made-up word list and takes, in a dark and a light theme: as it opens, each take picked, the bar alone,
/// without the microphone or an AI, as the window opens and across a wide screen, and its two popups. Opt-in, in a moved home:
/// `CFFIXED_USER_HOME=<tmp> PILOT_RENDER_DIR=<tmp> swift test --filter VoicePageRenders`
@MainActor
@Suite("Voice page renders")
struct VoicePageRenders {
    nonisolated static let env = ProcessInfo.processInfo.environment

    @Test("The Voice page", .enabled(if: env["PILOT_RENDER_DIR"] != nil && env["CFFIXED_USER_HOME"] != nil))
    func page() async throws {
        let dir = try ClockRenders.dir("voice-page")
        testApp()
        DisplayFaces.directory = LookThemeTests.fonts
        DisplayFaces.register()
        let own = try #require(UserDefaults.runStore)
        own.set(try JSONEncoder().encode(TopBarSwitch(isOn: true, savedAutohide: nil)), forKey: "topBar.switch")
        let engine = Engine()
        own.removeObject(forKey: "topBar.switch")
        let off = Engine(), look = Look.shared, was = (look.style, look.themeID, look.glass), ai = AISettings.shared, asked = ai.checkCLI
        defer { (look.style, look.themeID, look.glass) = was; ai.checkCLI = asked }
        for engine in [engine, off] { engine.settings.dictationKey = .rightControl }
        let rig = try PilotDictationTests.Rig().onDisk(), pilot = rig.pilot, now = Date(timeIntervalSince1970: 1_798_838_000)
        for word in ["Porto", "Obsidian", "sourdough", "Figma", "Kyoto"] { pilot.vocabulary.learn(word) }
        for (heard, written) in [("git hub", "GitHub"), ("air drop", "AirDrop"), ("my mail", "hello@example.com"), ("why fi", "Wi-Fi")] { pilot.vocabulary.replace(heard, with: written) }
        for (text, typed, app) in [("Best way to proof sourdough in a cold kitchen", nil, "Google Chrome"),
                                   ("Um, plan for Thursday: finish the the outline, send the draft, then book the train.", "Plan for Thursday: finish the outline, send the draft, then book the train.", "Obsidian"),
                                   ("Running ten minutes late, save me a seat by the window.", nil, "Messages")] as [(String, String?, String)] {
            pilot.takes.add(DictationTake(text: text, typed: typed, at: now, seconds: 6, model: "Parakeet Ultra", app: app))
        }
        let still = Self.env["PILOT_DOCK_WALL"].flatMap(NSImage.init(contentsOfFile:)) ?? DockRenders.dusk()
        func shot(_ name: String, _ view: some View, _ size: CGSize? = nil, _ seconds: Double = 1, then: (NSWindow) -> Void = { _ in }) async throws {
            let window = hosted(view.background(Theme.background).styled(.window, look: look).pilotTheme(look: look).frame(width: size?.width, height: size?.height))
            defer { window.close() }
            await DockRenders.settled(window, seconds)
            then(window)
            await DockRenders.settled(window, seconds)
            for panel in DockRenders.all(DrawnPanel.self, in: window.contentView!) { for spot in panel.sheet.spots { #expect(spot.rect.width > 4 && spot.rect.height > 4, "\(spot.label) has no place") } }
            try #require(drawn(window, scale: 2)?.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name).png"))
        }
        for theme in ["dracula", "porcelain"] {
            (look.style, look.themeID, look.glass) = (.instrument, theme, false)
            for (name, popup, words, showIn, picked, width) in [
                ("open", .pill, false, .pill, false, 1650), ("pill", .pill, true, .pill, true, 1650), ("cursor", .cursor, true, .pill, true, 1650), ("cursor-open", .cursor, true, .pill, false, 1650),
                ("tiny", .tiny, true, .pill, false, 1650), ("both", .pill, true, .both, true, 1650), ("bar", .pill, true, .topBar, true, 1650), ("off", .pill, true, .both, false, 1650),
                ("first", .pill, true, .pill, false, 1180), ("wide", .pill, true, .pill, true, 3348),
            ] as [(String, PilotDictation.Popup, Bool, PilotDictation.ShowIn, Bool, CGFloat)] {
                (pilot.popup, pilot.whileSpeaking, pilot.showIn, pilot.waveColour, pilot.asksAI) = (popup, words ? .words : .waveform, showIn, .theme, true)
                let heard = name != "off"
                ai.checkCLI = { _ in heard ? .signedIn(path: "/usr/local/bin/claude") : .missing }
                await ai.refreshCLIs()
                let page = VoicePage(dictation: pilot, microphone: MicrophoneGrant(read: { heard ? .authorized : .notDetermined }))
                    .environment(heard ? engine : off).environment(AppWindowModel()).environment(\.pageShown, true).environment(\.lookPreviewStill, still)
                try await shot("\(theme)-\(name)", page, CGSize(width: width - 232, height: name == "first" ? 2100 : 1110)) { window in
                    DockRenders.find(DrawnVoiceView.self, in: window.contentView)?.state.picked = picked
                }
            }
            try await shot("\(theme)-popup-models", SpeechModelsPopup(models: pilot.models).environment(\.blockRowRule, false).environment(engine), nil, 0.5)
            try await shot("\(theme)-popup-takes", DictationTakesPopup(takes: pilot.takes, vocabulary: pilot.vocabulary, models: pilot.models).environment(\.blockRowRule, false).environment(engine), nil, 0.5)
        }
    }
}
}
#endif
