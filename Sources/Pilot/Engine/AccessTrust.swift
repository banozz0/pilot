import ApplicationServices
import PilotCore

/// Whether macOS lets Pilot see keys and move windows in every app. From 27.3 a user may allow an app for some apps only,
/// and `AXIsProcessTrusted` says yes to that too (AXUIElement.h), so there macOS is also asked about all apps. That
/// question's two names are looked up as Pilot runs, since the SDK it is built with may not have them; on an older macOS, or
/// without them, the answer is `AXIsProcessTrusted`'s alone, as it always was.
enum AccessTrust: Equatable {
    case no, someApps, yes

    static func read() -> AccessTrust {
        let plain = AXIsProcessTrusted()
        return of(plain: plain, allApps: plain ? allApps.map { AXIsProcessTrustedWithOptions([$0.option: $0.all] as CFDictionary) } : nil)
    }

    static var isGiven: Bool { read() == .yes }

    /// `allApps` is nil where macOS has no such question.
    static func of(plain: Bool, allApps: Bool?) -> AccessTrust { !plain ? .no : allApps == false ? .someApps : .yes }

    /// Asks macOS, which shows its prompt or lists Pilot under Recently Requested; from 27.3 for all apps.
    static func ask() -> AccessTrust {
        var options: [CFString: Any] = ["AXTrustedCheckOptionPrompt" as CFString: true]
        if let allApps { options[allApps.option] = allApps.all }
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        return read()
    }

    nonisolated(unsafe) private static let allApps: (option: CFString, all: CFString)? = {
        guard AccessPage.system == .protectionOverride, let option = constant("kAXTrustedCheckOptionTargetBundleIdentifier"),
              let all = constant("kAXTrustedCheckTargetAllApplications") else { return nil }
        return (option, all)
    }()

    /// A string constant of the frameworks loaded, by name; nil when this macOS has none.
    static func constant(_ name: String) -> CFString? {
        let everyImage = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
        return dlsym(everyImage, name)?.assumingMemoryBound(to: Unmanaged<CFString>?.self).pointee?.takeUnretainedValue()
    }
}
