// What a flow's Pilot must never change, read as one JSON line (Tests/Flows/flow.py, spec setup-overhaul T52): the key and
// mouse taps by owner, the Caps Lock remap, the registered cursors, Dock auto-hide, pointer speed. Reads only.
import AppKit
import CryptoKit
import IOKit.hid

// Every event tap: who taps, at which point, and whether it is on.
var count: UInt32 = 0
CGGetEventTapList(0, nil, &count)
var list = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
CGGetEventTapList(count, &list, &count)
let taps = list.prefix(Int(count)).map { ["pid": Int($0.tappingProcess), "point": Int($0.tapPoint.rawValue), "enabled": $0.enabled ? 1 : 0] }
    .sorted { ($0["pid"]!, $0["point"]!) < ($1["pid"]!, $1["point"]!) }

// The cursors a set registers, as SkyLight holds them now: CursorCalls' read, and CursorNames' arrow and I-beam (27 draws
// the S forms) beside two numbered ones.
typealias MainConnection = @convention(c) () -> Int32
typealias CopyImages = @convention(c) (Int32, UnsafePointer<CChar>, UnsafeMutablePointer<CGSize>, UnsafeMutablePointer<CGPoint>,
                                       UnsafeMutablePointer<UInt>, UnsafeMutablePointer<CGFloat>, UnsafeMutablePointer<Unmanaged<CFArray>?>) -> Int32
var cursors: [String: String] = [:]
if let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
   let c = dlsym(sky, "CGSMainConnectionID"), let i = dlsym(sky, "CGSCopyRegisteredCursorImages") {
    let cid = unsafeBitCast(c, to: MainConnection.self)(), copy = unsafeBitCast(i, to: CopyImages.self)
    for name in ["com.apple.coregraphics.Arrow", "com.apple.coregraphics.ArrowS", "com.apple.coregraphics.IBeam",
                 "com.apple.coregraphics.IBeamS", "com.apple.cursor.13", "com.apple.cursor.4"] {
        var size = CGSize.zero, hot = CGPoint.zero, frames: UInt = 0, duration: CGFloat = 0
        var images: Unmanaged<CFArray>?
        let status = name.withCString { copy(cid, $0, &size, &hot, &frames, &duration, &images) }
        guard status == 0, let first = (images?.takeRetainedValue() as? [CGImage])?.first,
              let bytes = first.dataProvider?.data as Data? else { cursors[name] = "none (\(status))"; continue }
        let digest = SHA256.hash(data: bytes).prefix(6).map { String(format: "%02x", $0) }.joined()
        cursors[name] = "\(Int(size.width))x\(Int(size.height)) hot \(Int(hot.x)),\(Int(hot.y)) frames \(frames) \(digest)"
    }
} else { cursors["error"] = "SkyLight not loaded" }

// The HID services: each one's UserKeyMapping (the Caps Lock remap), grouped with how many services hold it, and the pointer
// speed as Pilot's PointerSpeed writes it, on the event system and on each mouse.
let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] ?? []
let mappings = services.map { IOHIDServiceClientCopyProperty($0, "UserKeyMapping" as CFString).map { "\($0)" } ?? "none" }
    .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
let remap = Dictionary(grouping: mappings, by: { $0 }).map { "\($0.value.count)x \($0.key)" }.sorted()
let acceleration = kIOHIDMouseAccelerationType as CFString
let mice = services.filter { IOHIDServiceClientConformsTo($0, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Mouse)) != 0 }
    .map { (IOHIDServiceClientCopyProperty($0, acceleration) as? NSNumber)?.stringValue ?? "unread" }.sorted()
let live = (IOHIDEventSystemClientCopyProperty(client, acceleration) as? NSNumber)?.stringValue ?? "unread"
let saved = CFPreferencesCopyValue("com.apple.mouse.scaling" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)

let dock = { (key: String) in String(describing: CFPreferencesCopyAppValue(key as CFString, "com.apple.dock" as CFString) ?? "unset" as CFString) }
let reading: [String: Any] = [
    "taps": taps,
    "capsLockRemap": remap,
    "cursors": cursors,
    "dockAutohide": dock("autohide"), "dockAutohideDelay": dock("autohide-delay"),
    "pointerSpeed": ["saved": String(describing: saved ?? "unset" as CFString), "live": live, "mice": mice],
    "frontApp": NSWorkspace.shared.frontmostApplication.map { "\($0.localizedName ?? "?") (\($0.processIdentifier))" } ?? "none",
]
let data = try JSONSerialization.data(withJSONObject: reading, options: [.sortedKeys])
print(String(decoding: data, as: UTF8.self))
