// swift-tools-version:6.2
import PackageDescription

// The bar drop's terminal (spec Bar drops T6, T11) links no libghostty (T76): Scripts/build-terminal-pack.sh makes it a signed
// dylib Pilot downloads on first use and loads with dlopen (TerminalPack); CGhostty gives only its types.
// Sparkle 2 (SH6, pinned exactly): its framework sits in Pilot.app/Contents/Frameworks (Scripts/build-app.sh), so the bundled
// binary looks there too.
let sparkleRpath: LinkerSetting = .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])

// AeroSpace's own settings, which the lifted engine was written against.
let tilerSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .strictMemorySafety(),
]

let package = Package(
    name: "Pilot",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Pilot", targets: ["Pilot"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0"),
    ],
    targets: [
        // Pure logic, testable without a window server: layer state machine, keys, action registry.
        .target(name: "PilotCore", dependencies: ["PilotGate"]),
        // The AI agents' one rule for a `pilot` call (Packaging/pilot-agent-shell's): shared by PilotCore's API loop and pilot-mcp.
        .target(name: "PilotGate"),
        // The menu-bar app: event tap, onboarding, observers, UI. Bundled by Scripts/build-app.sh.
        .executableTarget(name: "Pilot", dependencies: ["PilotCore", "WebApps", "Clipboard", "PilotTiler", "PilotTilerPrivateApi", "CGhostty", "ImageScale",
                                                        .product(name: "Sparkle", package: "Sparkle")],
                          exclude: ["Apps/AGENTS.md", "Canvas/AGENTS.md", "Captures/AGENTS.md", "Engine/AGENTS.md", "Settings/AGENTS.md"],
                          linkerSettings: [sparkleRpath]),
        // The clipboard's image text in a child of its own, so Vision's memory leaves with it (story 142); Contents/Helpers/pilot-text.
        .executableTarget(name: "PilotText", dependencies: ["Clipboard"]),
        // Resize's pixels (Q246): resampling and the result's file.
        .target(name: "ImageScale"),
        .testTarget(name: "ImageScaleTests", dependencies: ["ImageScale", "TestRunLoop"]),
        // The pilot command (ADR 0013): talks to the running Pilot's control socket; Foundation and PilotGate only (an agent's
        // answer is cut as its tool's is). Contents/Helpers/pilot, not a target or product named pilot: on a case-insensitive
        // disk that is the app's own Pilot.
        .executableTarget(name: "PilotCLI", dependencies: ["PilotGate"]),
        // Codex's one tool (ADR 0013): an MCP server over stdio that runs one gated `pilot` call; Contents/Helpers/pilot-mcp.
        .executableTarget(name: "PilotMCP", dependencies: ["PilotGate"]),
        // The web-app template: one binary, the site lives in the stamped copy's Info.plist (story 86).
        .executableTarget(name: "PilotWebApp", dependencies: ["WebApps"]),
        .testTarget(name: "PilotCoreTests", dependencies: ["PilotCore", "TestRunLoop"], resources: [.copy("ScrollFrames")]),
        // The app window on a real NSWindow: Cmd+W, Cmd+Q, the Dock rule, and offscreen renders of every page.
        .testTarget(name: "PilotTests", dependencies: ["Pilot", "PilotTiler", "HungAppFixture", "PilotText", "PilotCLI", "PilotMCP", "TestRunLoop"]),
        // A windowless app that stops answering, for the Accessibility timeout test (card agent-bo-95423031).
        .executableTarget(name: "HungAppFixture", path: "Tests/Fixtures/HungApp"),
        // Keeps every test target running to its summary (TestRunLoop.c); tests only.
        .target(name: "TestRunLoop", path: "Tests/Fixtures/TestRunLoop"),
        // Install → Web App: stamps a signed copy of the PilotWebApp template per site (story 86).
        .target(name: "WebApps"),
        .testTarget(name: "WebAppsTests", dependencies: ["WebApps", "PilotWebApp", "TestRunLoop"]),
        // Clipboard history, the store half: polls the pasteboard into SQLite (story 89).
        .target(name: "Clipboard"),
        .testTarget(name: "ClipboardTests", dependencies: ["Clipboard", "TestRunLoop"]),
        // Your setup (spec setup-on-every-mac): one file with everything set up, the copy kept before a change, the change and
        // the way back. In a program of its own, Contents/Helpers/pilot-setup, which Pilot runs while it is shut; Pilot never links it.
        .target(name: "PilotSetup", dependencies: ["PilotCore"]),
        .executableTarget(name: "PilotSetupTool", dependencies: ["PilotSetup"], swiftSettings: [.define("PILOT_SETUP_OPENS")]),
        .testTarget(name: "PilotSetupTests", dependencies: ["PilotSetup", "TestRunLoop"]),
        // The own tiler (card agent-bo-95422996): AeroSpace's engine (MIT, 74a1bf17), lifted per the spike's code review.
        // Pilot's only tiler since 2026-10-10 (ADR 0011), driven through TilerService.
        .target(name: "PilotTilerPrivateApi", exclude: ["LICENSE"]),
        .target(name: "PilotTiler", dependencies: ["PilotTilerPrivateApi", "PilotCore"], exclude: ["LICENSE"], swiftSettings: tilerSettings),
        // Ghostty's embedder API (Sources/CGhostty/ghostty.h, the tag's) and the table of the calls Pilot makes; types only.
        .systemLibrary(name: "CGhostty", path: "Sources/CGhostty"),
        .testTarget(name: "PilotTilerTests", dependencies: ["PilotTiler", "PilotCore", "TestRunLoop"], resources: [.copy("axDumps")], swiftSettings: tilerSettings),
    ]
)

// The password field key test, built only when Scripts/build-key-test.sh names Pilot's own objects as the tests link them
// (SwiftPM links none of an executable's into another one): no build of Pilot has it.
if let pilot = Context.environment["PILOT_KEY_TEST"], let app = package.targets.first(where: { $0.name == "Pilot" }) {
    package.targets.append(.executableTarget(name: "HyperKeyTest", dependencies: app.dependencies + ["Pilot"], path: "Tests/KeyTest",
                                             linkerSettings: [sparkleRpath, .unsafeFlags(["-Xlinker", pilot])]))
}
