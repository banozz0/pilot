import AppKit
import CoreAudio
import CoreWLAN
import PilotCore

/// An answer only macOS can give, kept until macOS says it changed. The launcher's rows need a few at every open, and
/// asked on the main thread each time they made the open wait on a busy Mac: up to 180 ms for the sound outputs alone
/// (Sven, 2026-12-24: a 574 ms open while builds ran).
@MainActor
final class KeptAnswer<Value> {
    private var value: Value?
    private var watch: AnyObject?
    private let read: () -> Value
    private let follow: (@escaping @MainActor () -> Void) -> AnyObject?

    /// `follow` calls back after each change for as long as what it returns is held; nil when it cannot follow, and then
    /// every ask is macOS's own.
    init(read: @escaping () -> Value, follow: @escaping (@escaping @MainActor () -> Void) -> AnyObject?) {
        self.read = read
        self.follow = follow
    }

    /// The answer as it stands: read at the first ask and at the first after a change.
    func now() -> Value {
        if let value { return value }
        // Followed before it is read, so a change in between is not missed.
        if watch == nil { watch = follow { [weak self] in self?.value = nil } }
        let answer = read()
        if watch != nil { value = answer }
        return answer
    }
}

/// The answers of macOS's the launcher's rows are made with.
@MainActor
enum KeptAnswers {
    /// Which apps run, by bundle id. NSWorkspace's list is followed by KVO, which tells of menu-bar-only apps too (AppWatcher).
    static let runningApps = KeptAnswer(read: {
        SpeedCounts.add("running apps read")
        return Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }, follow: { changed in
        NSWorkspace.shared.observe(\.runningApplications) { _, _ in DispatchQueue.main.async { MainActor.assumeIsolated { changed() } } }
    })

    /// The sound outputs and the one in use: again after one came, went, was picked or renamed.
    static let soundOutputs = KeptAnswer(read: {
        SpeedCounts.add("sound outputs read")
        let devices = audio.devices(.output)
        soundNames = devices.map { PropertyKey($0.id, kAudioObjectPropertyName) }
        soundListeners?.arm()
        return (devices: devices, current: audio.defaultDevice(.output))
    }, follow: { changed in
        let listeners = PropertyListeners(.audio, wanted: {
            Set([kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice].map { PropertyKey(AudioObjectID(kAudioObjectSystemObject), $0) }
                + soundNames)
        }, changed: changed)
        soundListeners = listeners.arm() ? listeners : nil
        return soundListeners
    })
    /// The names of the devices last read, so following them lists no device again.
    private static var soundNames: [PropertyKey] = []
    private static weak var soundListeners: PropertyListeners?

    /// Whether Wi-Fi is on, nil with none in this Mac: again after macOS says its power changed. Asked at every open it
    /// could hold the menu for as long as macOS's Wi-Fi service took to answer (2 s once, 2026-12-27).
    static let wifi = KeptAnswer(read: {
        SpeedCounts.add("wi-fi power read")
        return CoreWLANSystem().isOn()
    }, follow: { WiFiPowerWatch($0) })

    private static let audio = CoreAudioSystem()
}

/// Tells when Wi-Fi was turned on or off, by anyone; nil when macOS will not say. CoreWLAN has one delegate per process.
private final class WiFiPowerWatch: NSObject, CWEventDelegate {
    private let changed: @MainActor () -> Void

    @MainActor init?(_ changed: @escaping @MainActor () -> Void) {
        self.changed = changed
        super.init()
        let client = CWWiFiClient.shared()
        client.delegate = self
        guard (try? client.startMonitoringEvent(with: .powerDidChange)) != nil else { return nil }
    }

    func powerStateDidChangeForWiFiInterface(withName interfaceName: String) {
        DispatchQueue.main.async { [changed] in MainActor.assumeIsolated { changed() } }
    }
}
