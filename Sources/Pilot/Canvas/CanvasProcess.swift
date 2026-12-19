import Foundation
import PilotCore

/// The canvas windows, each in a process of its own (spec canvas T3): the main app spawns them and is the only one to
/// talk to them. One writer per canvas: while a canvas is open, only its process writes its file, so the main app asks it
/// (`Request`) to rename, save or close.
@MainActor
final class CanvasProcess {
    static let shared = CanvasProcess()

    /// What the main app asks an open canvas's process to do to its file.
    enum Request: Equatable {
        case save, close
        case rename(String)
    }

    func isOpen(_ id: String) -> Bool { false }

    func open(_ entry: CanvasStore.Entry) throws {
        throw CanvasStore.Problem("canvas windows come with spec canvas T3")
    }

    func ask(_ id: String, _ request: Request) async -> Bool { false }
}
