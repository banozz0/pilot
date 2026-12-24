import AppKit
import Clipboard
import PilotCore

/// Pastes a sticker into the app in front (card agent-bo-95423130): the picture goes on the pasteboard alone, Cmd+V
/// pastes it, and a second later the pasteboard gets back what Sven had copied, unless he copied something since (PasteBack).
@MainActor
enum StickerPaster {
    /// How long the app in front has to read the picture before the pasteboard is given back.
    static let restoreAfter: TimeInterval = 1

    static func paste(_ sticker: Sticker, on board: NSPasteboard = .general, post: () -> Void = { Post.key(KeyCode.v, .cmd) },
                      later: PasteBack.Later = PasteBack.onMain) {
        do {
            try PasteBack.paste(to: board, for: restoreAfter, put: { try Stickers.put(sticker, on: board) }, post: post, later: later)
            mlog.notice("menu: sticker pasted")
        } catch {
            mlog.error("menu: sticker not read: \(String(describing: error), privacy: .public)")
            HUD.tip("That picture could not be read")
        }
    }

    /// A GIPHY pick (story 164) once its download (started at the pick) lands in Pilot's cache: pasted as that file, as
    /// a GIF of the folder is, so chats get it animated.
    static func paste(_ gif: WebGIF, file: Task<URL, any Error>, on board: NSPasteboard = .general) {
        Task {
            do { paste(.image(try await file.value.path), on: board) } catch {
                mlog.error("menu: GIPHY GIF \(gif.id, privacy: .public) not downloaded: \(Giphy.describe(error), privacy: .public)")
                HUD.tip("That GIF did not download")
            }
        }
    }
}
