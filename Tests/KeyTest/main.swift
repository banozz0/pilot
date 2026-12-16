// The password field key test (Scripts/build-key-test.sh): a window of its own that makes left Command, then left Option,
// then left Control Hyper in its own password field, through Pilot's own HyperTap, SecureHotKeys and HyperInFields, so a
// person can try a Hyper key without changing theirs or Pilot's settings. Never part of Pilot.
import AppKit
import SwiftUI

switch CommandLine.arguments.dropFirst().first {
case "--watch": KeyWatcher.run()
case "--render": KeyTestRenders.run()
default:
    let app = NSApplication.shared, delegate = KeyTestApp()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
}
