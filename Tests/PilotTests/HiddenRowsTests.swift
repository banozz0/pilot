import CoreAudio
import Foundation
import Testing
@testable import Pilot

/// Hidden rows (spec hide-rows): what a list folds under Hidden (N), and that a hide outlives the store, on a throwaway
/// defaults suite.
@MainActor
@Suite("Hidden rows")
struct HiddenRowsTests {
    private let speakers = AudioDevice(id: 10, name: "Mac mini Speakers", uid: "BuiltInSpeakerDevice")
    private let monitor = AudioDevice(id: 11, name: "24G1WG4", uid: "monitor-a")
    private let other = AudioDevice(id: 12, name: "CU34G4Z", uid: "monitor-b")
    private let noUID = AudioDevice(id: 13, name: "AB13X USB Audio")

    private func split(_ store: HiddenRows, current: UInt32 = 10) -> (shown: [String], hidden: [String]) {
        let parts = store.split([speakers, monitor, other, noUID], in: .soundOutput, keys: { $0.keys(among: [$0]) }, inUse: { $0.id == current })
        return (parts.shown.map(\.name), parts.hidden.map(\.name))
    }

    @Test("A hidden row folds, keeps the list's order, and Show brings it back")
    func hideAndShow() {
        let store = HiddenRows(defaults: UserDefaults(suiteName: testSuite())!)
        store.set(["monitor-b"], hidden: true, in: .soundOutput)
        store.set(["monitor-a"], hidden: true, in: .soundOutput)
        #expect(split(store) == (["Mac mini Speakers", "AB13X USB Audio"], ["24G1WG4", "CU34G4Z"]))
        store.set(["monitor-a"], hidden: false, in: .soundOutput)
        #expect(split(store) == (["Mac mini Speakers", "24G1WG4", "AB13X USB Audio"], ["CU34G4Z"]))
    }

    @Test("The device in use shows even when hidden, and folds again once it is not")
    func inUseShows() {
        let store = HiddenRows(defaults: UserDefaults(suiteName: testSuite())!)
        store.set(["monitor-a"], hidden: true, in: .soundOutput)
        #expect(split(store, current: 11).hidden.isEmpty)
        #expect(split(store, current: 10).hidden == ["24G1WG4"])
    }

    @Test("Each list hides on its own, and a new store reads what the last one saved")
    func persists() {
        let defaults = UserDefaults(suiteName: testSuite())!
        HiddenRows(defaults: defaults).set(["monitor-a"], hidden: true, in: .soundOutput)
        let again = HiddenRows(defaults: defaults)
        #expect(again.isHidden(["monitor-a"], in: .soundOutput))
        #expect(!again.isHidden(["monitor-a"], in: .soundInput))
        #expect(defaults.stringArray(forKey: "hidden.soundOutput") == ["monitor-a"])
    }

    /// macOS names one monitor's speaker by its EDID, whose build date and port suffix differ by the port and the reconnect.
    @Test("A hidden monitor's speaker stays hidden under its next UID; twins connected together hide one by one")
    func monitorSpeakerKeepsItsHide() {
        let store = HiddenRows(defaults: UserDefaults(suiteName: testSuite())!)
        func monitor(_ uid: String) -> AudioDevice { AudioDevice(id: 20, name: "Desk", uid: uid) }
        func hidden(_ device: AudioDevice, among: [AudioDevice]) -> Bool { store.isHidden(device.keys(among: among), in: .soundOutput) }
        let first = monitor("1E6D0A5B-0000-0000-0624-010380502178"), next = monitor("1E6D0A5B-0000-0000-1722-010380502178_00000040")
        store.set([first.uid!], hidden: true, in: .soundOutput)
        #expect(hidden(next, among: [next]))
        #expect(hidden(first, among: [first, next]) && !hidden(next, among: [first, next]))
        store.set(next.keys(among: [next]), hidden: false, in: .soundOutput)
        #expect(!hidden(first, among: [first]))
    }

    /// The iPhone's UID has an EDID's shape but is none; a USB device with no serial is named by its port.
    @Test("A USB microphone with no serial keeps its hide on another port; a serial and an iPhone's UID stay whole")
    func usbPortIsNotTheDevice() {
        func key(_ uid: String) -> String? { AudioDevice(id: 1, name: "Mic", uid: uid).keys(among: []).first }
        #expect(key("AppleUSBAudioEngine:Acme:Cam:1120000:3") == key("AppleUSBAudioEngine:Acme:Cam:14200000:3"))
        #expect(key("AppleUSBAudioEngine:Acme:Headset:20210726905926:2,1") == "AppleUSBAudioEngine:Acme:Headset:20210726905926:2,1")
        #expect(key("BC67C89F-758C-4DE4-A3E5-2ECE00000003") == "BC67C89F-758C-4DE4-A3E5-2ECE00000003")
    }

    @Test("A display turned off stays hidden when macOS gives it a new UUID")
    func displayKeepsItsHide() {
        let store = HiddenRows(defaults: UserDefaults(suiteName: testSuite())!)
        func screen(_ uuid: String) -> ConnectionScreen {
            ConnectionScreen(id: 2, name: "Desk", identity: "1507:46104:1010101:serial:64", state: .off, main: false, builtIn: false, asleep: false,
                             frame: .zero, mode: DisplayConnectionsTests.mode, rotation: 0, supported: true, displayUUID: uuid)
        }
        let before = screen("AAAAAAAA-0000-4000-8000-000000000001"), after = screen("AAAAAAAA-0000-4000-8000-000000000002")
        store.set(before.keys(among: [before]), hidden: true, in: .displays)
        #expect(store.isHidden(after.keys(among: [after]), in: .displays))
        // One hidden before identities, by its UUID, still reads.
        store.set(before.keys(among: [before]), hidden: false, in: .displays)
        store.set([after.displayUUID!], hidden: true, in: .displays)
        #expect(store.isHidden(after.keys(among: [after]), in: .displays))
    }

    /// The device the visualizer's tap makes, told by its UID: its name is any device's to have.
    @Test("The dock visualizer's own device is in no list of microphones or speakers")
    func visualizerIsNoDevice() throws {
        let made = CoreAudioTapSource.device(on: "BuiltInSpeakerDevice", tap: "tap")
        let own = AudioDevice(id: 30, name: "Any name", uid: try #require(made[kAudioAggregateDeviceUIDKey] as? String))
        let other = AudioDevice(id: 31, name: "Pilot dock visualizer", uid: "someone-elses")
        #expect(CoreAudioSystem.listed([speakers, own, other]) == [speakers, other])
    }
}
