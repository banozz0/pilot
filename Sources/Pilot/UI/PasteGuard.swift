import AppKit
import OSLog

/// Cmd+V in Pilot's own text fields, decided before AppKit pastes. A board with no plain text makes AppKit turn its HTML
/// into text through WebKit (nsattributedstringagent), on the main thread, where the key tap runs; a browser's copied
/// picture is such a board, and its `<img>` loads until a timeout: 2026-12-06, three pastes froze every key and click on
/// the Mac 63 s each. So a picture goes to the AI chat when it takes one, and web content with no text pastes nothing.
@MainActor
enum PasteGuard {
    enum Outcome: Equatable {
        /// AppKit's own paste: text is on the board, or nothing it would read through WebKit.
        case pass
        /// The picture waits on the AI chat's input (AIChatModel.attach).
        case picture(CaptureAskAI.Source)
        /// Taken and dropped: web content with no text beside it.
        case nothing
    }

    /// What AppKit reads through WebKit to make text of it.
    static let webTypes: [NSPasteboard.PasteboardType] = [.html, NSPasteboard.PasteboardType("com.apple.webarchive")]
    private static let log = Logger(subsystem: "dev.banozz.pilot", category: "paste")
    private static var monitor: Any?

    /// What a Cmd+V of `board` does in a field: `chat` when the AI chat takes pictures there, `viewTakesPictures` when the
    /// field saves pictures itself (Notes' editor). Reads types only, and a picture's bytes when the chat takes it.
    static func outcome(_ board: NSPasteboard, chat: Bool, viewTakesPictures: Bool) -> Outcome {
        if chat, let picture = AIChatModel.pastedPicture(board) { return .picture(picture) }
        if board.availableType(from: [.string]) != nil { return .pass }
        if viewTakesPictures, board.availableType(from: [.png, .tiff, .fileURL]) != nil { return .pass }
        return board.availableType(from: webTypes) == nil ? .pass : .nothing
    }

    /// Whether a picture pasted in `window` goes to the chat: it shows the chat, or the main window behind it does (the
    /// clipboard panel's search key over the AI page; text still pastes in the search, as `outcome` passes it).
    static func chatTakes(_ window: NSWindow, main: NSWindow?, takes: (NSWindow) -> Bool) -> Bool {
        if takes(window) { return true }
        guard let main, main !== window else { return false }
        return takes(main)
    }

    /// Watches Pilot's own key-downs for Cmd+V in a text view; the main app's, at launch.
    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in handle(event) ? nil : event }
    }

    /// True when the paste was taken here, so AppKit never sees it. The text view is the one Paste would reach, as the
    /// menu finds it: the key window's, else the main window's (the clipboard panel key, the AI page's input behind it).
    /// With none, the key or main window still takes a picture when it shows the chat: the clipboard panel's Return
    /// pastes as it closes, before the AI page's input has the keyboard back (check 8).
    static func handle(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
              event.charactersIgnoringModifiers?.lowercased() == "v" else { return false }
        let view = NSApp.target(forAction: #selector(NSText.paste(_:)), to: nil, from: nil) as? NSTextView
        guard let window = view?.window ?? NSApp.keyWindow ?? NSApp.mainWindow else { return false }
        let chat = chatTakes(window, main: NSApp.mainWindow) { AIChatPanel.shared.takesPictures(in: $0) }
        guard view != nil || chat else { return false }
        let ownPictures = view?.readablePasteboardTypes.contains { $0 == .png || $0 == .tiff } ?? false
        switch outcome(.general, chat: chat, viewTakesPictures: ownPictures) {
        case .pass: return false
        case .picture(let source):
            AIChatPanel.shared.model.attach(source)
            log.notice("paste: a picture to the AI chat")
        case .nothing:
            log.notice("paste: web content with no text, not pasted")
        }
        return true
    }
}
