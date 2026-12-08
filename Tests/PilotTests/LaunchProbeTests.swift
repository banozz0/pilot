import Foundation
import Testing
@testable import Pilot

/// Incident 2026-12-07: a launch probe ran beside Sven's Pilot under the same bundle id, LaunchServices handed his Pilot's
/// open to the probe, and the two read as one app. A probe now refuses to start while Sven's Pilot runs.
@Suite("Launch probe")
struct LaunchProbeTests {
    @Test("A probe is refused while Sven's Pilot runs, found by bundle id or by /Applications/Pilot.app, never by itself")
    func refusedBesideSvensPilot() {
        let me: pid_t = 500
        let probe = LaunchProbe.Running(pid: me, bundleID: "dev.banozz.pilot.dev", path: "/Users/x/code/pilot-worktrees/3/build/Pilot.app")
        let child = LaunchProbe.Running(pid: 501, bundleID: "dev.banozz.pilot.dev", path: probe.path)
        let finder = LaunchProbe.Running(pid: 7, bundleID: "com.apple.finder", path: "/System/Library/CoreServices/Finder.app")
        #expect(LaunchProbe.svensPilot(among: [probe, child, finder], me: me) == nil)
        let svens = LaunchProbe.Running(pid: 42, bundleID: "dev.banozz.pilot", path: "/Users/x/pilot-builds/t/Pilot.app")
        #expect(LaunchProbe.svensPilot(among: [probe, svens, finder], me: me)?.pid == 42)
        let installed = LaunchProbe.Running(pid: 43, bundleID: nil, path: "/Applications/Pilot.app/")
        #expect(LaunchProbe.svensPilot(among: [finder, installed], me: me)?.pid == 43)
        let bare = LaunchProbe.Running(pid: 44, bundleID: nil, path: "/Applications/../Applications/Pilot.app")
        #expect(LaunchProbe.svensPilot(among: [finder, bare], me: me)?.pid == 44)
        // The probe itself never counts, whatever id it carries.
        let oldProbe = LaunchProbe.Running(pid: me, bundleID: "dev.banozz.pilot", path: probe.path)
        #expect(LaunchProbe.svensPilot(among: [oldProbe, finder], me: me) == nil)
    }
}
