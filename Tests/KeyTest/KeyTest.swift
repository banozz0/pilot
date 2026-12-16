import AppKit
import Carbon.HIToolbox
import Observation
import PilotCore
@testable import Pilot

/// The test's steps and the keys it takes meanwhile. The classes that take them are Pilot's, wired as Engine wires them;
/// what is the test's own is the field, the steps, and that nothing is taken while its window is not in front.
@Observable @MainActor
final class KeyTest {
    enum Step: String, CaseIterable, Codable {
        case bug, command, typing, otherSide, option, panel, control

        /// The Hyper key of the step's part.
        var hyper: LayerKey {
            switch self {
            case .bug, .command, .typing, .otherSide: .leftCommand
            case .option, .panel: .leftOption
            case .control: .leftControl
            }
        }
        /// Pilot's switch, Use Hyper in password fields.
        var isFixed: Bool { self != .bug }

        func title(_ letter: String) -> String {
            switch self {
            case .bug: "Hold left ⌘ Command and press \(letter)"
            case .command: "Again: hold left ⌘ Command and press \(letter)"
            case .typing: "Press \(letter) on its own"
            case .otherSide: "Hold the right ⌘ Command and press \(letter)"
            case .option: "Hold left ⌥ Option and press \(letter)"
            case .panel: "Press ⇧⌘ Space (Shift, Command and Space)"
            case .control: "Hold left ⌃ Control and press \(letter)"
            }
        }
        var expected: String {
            switch self {
            case .bug: "The fix is off, so nothing should happen. That is the bug."
            case .command: "The fix is on now. A small panel should open."
            case .typing: "A plain key must still type: one dot in the field, no panel."
            case .otherSide: "The other Command must stay a normal Command: no panel."
            case .option, .control: "A small panel should open."
            case .panel: "A shortcut with Command, as a launcher uses. A small panel should open."
            }
        }
        func name(_ letter: String) -> String {
            switch self {
            case .bug: "Command + \(letter), fix off: the bug shows"
            case .command: "Command + \(letter), fix on"
            case .typing: "\(letter) alone still types"
            case .otherSide: "Right Command stays Command"
            case .option: "Option + \(letter)"
            case .panel: "⇧⌘ Space opens a panel"
            case .control: "Control + \(letter)"
            }
        }
    }

    enum Result: String, Codable { case pass, fail, skipped }
    enum Phase: Equatable { case permission, start, preparing, waiting, paused, done }

    private(set) var phase: Phase = .start
    private(set) var step: Step = .bug
    private(set) var results: [Step: Result] = [:]
    /// What the last press did, under the field.
    private(set) var said = ""
    /// Every key is itself again, read back from macOS; nil until the end.
    private(set) var keysBack: Bool?
    /// Empties the field, so nothing typed stays in it.
    var clearField: () -> Void = { }
    var focusField: () -> Void = { }
    var onPanel: (String) -> Void = { _ in }
    /// A letter with no Hyper bind in the Pilot beside it: that Pilot hears the test's Hyper as its own.
    let letter: String

    @ObservationIgnored private let tap: HyperTap
    @ObservationIgnored private let hotKeys: SecureHotKeys
    @ObservationIgnored private let fields: HyperInFields
    @ObservationIgnored private let secureInput = SecureInputMonitor()
    @ObservationIgnored private var ready = false
    /// The test's own hold on secure input, longer than its mapping on both ends: Pilot changes its mapping as secure input
    /// comes and goes, so the two never write at once.
    @ObservationIgnored private var holdsSecureInput = false
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var monitor: Any?

    static let folder = URL.applicationSupportDirectory.appending(path: "Hyper Key Test")
    static let note = folder.appending(path: "keys-sent-as-control.json")
    /// The test closes itself after this; one that hangs is ended `grace` later.
    static let limit: TimeInterval = 600, grace: TimeInterval = 15
    /// Pilot beside it puts its own key back within a second and a bit of the field going: both at once, one could write
    /// over the other.
    static let settle: TimeInterval = 2

    init(letter: String) {
        self.letter = letter
        let bind = Key(letter.lowercased()), panel = Key("space", [.shift, .cmd], hyper: false)
        let binds = [bind: "test.hyper", panel: Dropdown.launcherAction]
        tap = HyperTap(layer: HyperLayer(layerKeys: [Step.bug.hyper]))
        hotKeys = SecureHotKeys(tap: tap, registrar: CarbonHotKeys())
        fields = HyperInFields(tap: tap, hotKeys: hotKeys, note: Self.note, left: [], keysBack: KeysBack(note: Self.note, settle: Self.settle))
        tap.isBound = { @Sendable in binds[$0] != nil }
        tap.isLayerKeyDown = HyperTap.hidKeyState
        tap.modifiersNow = HyperTap.sessionModifiers
        tap.onRun = { @Sendable [weak self] key, autorepeat in
            if !autorepeat { DispatchQueue.main.async { MainActor.assumeIsolated { self?.ran(key) } } }
        }
        tap.onLayerChange = { @Sendable [weak self] down in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.hotKeys.follow(); if !down { self?.fields.follow() } } }
        }
        tap.onOtherControl = { @Sendable [weak self] in DispatchQueue.main.async { MainActor.assumeIsolated { self?.hotKeys.follow() } } }
        tap.onSecureInput = { @Sendable [weak self] in DispatchQueue.main.async { MainActor.assumeIsolated { self?.secureInput.look() } } }
        hotKeys.binds = { binds }
        hotKeys.isFull = { [unowned self] in step.isFixed }
        hotKeys.onEarly = { [unowned self] in secureInput.look() }
        fields.isOn = { [unowned self] in step.isFixed }
        fields.layerKeys = { [unowned self] in [step.hyper] }
        fields.isSecure = { [unowned self] in ready && secureInput.isActive }
        fields.onWrite = { [unowned self] wrote in if !wrote { said = "macOS refused the key change. Close the test." } }
        secureInput.onChange = { [unowned self] on in
            if on, tap.controlIsHyper == nil { tap.mayHaveLostRelease() }
            tap.setSecureInput(on)
            hotKeys.secureInputChanged()
            fields.follow()
        }
    }

    // MARK: the steps

    func begin() {
        guard AXIsProcessTrusted() else { phase = .permission; return waitForPermission() }
        if monitor == nil { monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [unowned self] in typed($0) ? nil : $0 } }
        // The permission is given in another app: the window's own click goes on.
        guard NSApp.isActive else { phase = .paused; return }
        prepare()
    }

    func askPermission() { _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }

    private func waitForPermission() {
        guard phase == .permission else { return }
        if AXIsProcessTrusted() { return begin() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.waitForPermission() }
    }

    /// Takes the step's keys on once the last step's are up and, the first time, Pilot beside it has done its own.
    private func prepare() {
        phase = .preparing
        turn += 1
        let turn = turn
        clearField()
        focusField()
        do { try tap.start() } catch { said = "The test could not listen to the keyboard. Close it and try again."; return }
        if !holdsSecureInput { EnableSecureEventInput(); holdsSecureInput = true }
        secureInput.start()
        secureInput.refresh()
        wait(ready ? 0.2 : Self.settle, turn)
    }

    private func wait(_ seconds: TimeInterval, _ turn: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.turn == turn, phase == .preparing else { return }
            guard NSEvent.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]), !tap.layer.isDown else { return wait(0.2, turn) }
            ready = true
            // As Engine.settingsChanged does for a new Hyper key.
            tap.update(layerKeys: [step.hyper], quickTapEscape: false)
            hotKeys.sync()
            fields.write()
            if fields.isUnwatched { said = "The test's safety process did not start, so no key is changed. Close it and try again."; return }
            // Sent only once that process watches; and Pilot beside it may have written from a list read before this.
            guard let now = CapsLockRemap.current, Set(fields.control?.entries ?? []).isSubset(of: now) else { return wait(0.5, turn) }
            phase = .waiting
        }
    }

    /// A bind ran.
    private func ran(_ key: Key) {
        guard phase == .waiting else { return }
        let isPanel = !key.hyper
        switch step {
        case .command, .option, .control where !isPanel: onPanel("Hyper + \(letter) worked"); finish(.pass, "It worked.")
        case .panel where isPanel: onPanel("The panel opened"); finish(.pass, "It worked.")
        case .bug where !isPanel: finish(.fail, "Hyper worked with the fix off, so the bug did not show.")
        case .typing, .otherSide: finish(.fail, "A bind ran, and it should not have.")
        default: break
        }
    }

    /// A key reached the test's own window. Only whether it is the step's letter is looked at; nothing is kept.
    private func typed(_ event: NSEvent) -> Bool {
        guard phase == .waiting, !event.isARepeat, Int64(event.keyCode) == Key(letter.lowercased()).keyCode else { return false }
        let isPlain = event.modifierFlags.isDisjoint(with: [.command, .option, .control])
        switch step {
        case .bug: finish(.pass, "Hyper did nothing: that is the bug.")
        case .typing where isPlain: finish(.pass, "It typed, as it should."); return false
        case .otherSide where event.modifierFlags.contains(.command): finish(.pass, "It stayed a normal Command.")
        case .command, .option, .control: finish(.fail, "The key went past Hyper into the field.")
        default: return false
        }
        return true
    }

    func didNothing() { finish(step == .bug ? .pass : .fail, "") }
    func skip() { finish(.skipped, "") }

    private func finish(_ result: Result, _ text: String) {
        guard phase == .waiting else { return }
        results[step] = result
        save()
        said = text
        phase = .preparing
        turn += 1
        let turn = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            if let self, self.turn == turn { goOn() }
        }
    }

    /// The first step with no result yet, or the end.
    private func goOn() {
        guard let next = Step.allCases.first(where: { results[$0] == nil }) else { return end() }
        step = next
        said = ""
        prepare()
    }

    // MARK: every key back

    /// Another window is in front, where no key is the test's.
    func pause() {
        guard phase == .preparing || phase == .waiting else { return }
        putBack()
        phase = .paused
    }

    func resume() { if phase == .paused { goOn() } }

    func end() {
        putBack()
        keysBack = CapsLockRemap.current.map(Set(Step.allCases.flatMap { HyperAsControl(layerKeys: [$0.hyper])?.entries ?? [] }).isDisjoint(with:))
        phase = .done
        save()
    }

    /// As Engine.disarmBinds: the keys themselves first, then the tap and its shortcuts, and secure input last.
    func putBack() {
        turn += 1
        fields.unmap()
        ready = false
        tap.stop()
        hotKeys.sync()
        clearField()
        if holdsSecureInput { DisableSecureEventInput(); holdsSecureInput = false }
        secureInput.stop()
        hotKeys.secureInputChanged()
    }

    /// Pass, fail or skipped for each step, and nothing else.
    private func save() {
        let words = Dictionary(uniqueKeysWithValues: results.map { ($0.key.rawValue, $0.value.rawValue) })
        let keys = keysBack.map { ["keysBack": $0 ? Result.pass.rawValue : Result.fail.rawValue] } ?? [:]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(words.merging(keys) { $1 }).write(to: Self.folder.appending(path: "results.json"), options: .atomic)
    }

    /// The first of these letters no Hyper bind of the Pilot on this Mac uses, its binds only read.
    static func freeLetter() -> String {
        struct File: Decodable { struct Bind: Decodable { struct Trigger: Decodable { var hyper: Bool; var key: String }; var trigger: Trigger? }; var binds: [Bind] }
        let url = URL.applicationSupportDirectory.appending(path: "Pilot/binds.json")
        let file = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(File.self, from: $0) }
        let taken = Set((file?.binds ?? []).compactMap(\.trigger).filter(\.hyper).map { $0.key.uppercased() })
        return ["J", "U", "I", "Y", "K", "B"].first { !taken.contains($0) } ?? "J"
    }

    #if DEBUG
    func seed(_ phase: Phase, _ step: Step, results: [Step: Result] = [:], said: String = "", keysBack: Bool? = nil) {
        self.phase = phase; self.step = step; self.results = results; self.said = said; self.keysBack = keysBack
    }
    #endif
}
