import AppKit
import OSLog
import PilotCore

/// Runs a file ring's wedge on the files in hand (spec better-rings): today's File actions as the list runs them, Send to
/// an app and the file buffer (SelectionActions), All actions (the list itself, at the pointer), AirDrop through macOS's
/// own sharing service, Convert, and the tools that write a new file beside the original (FileToolWork), off the main
/// thread, one run at a time per pick, the tip naming the result with Undo.
@MainActor
enum FileToolRun {
    /// `id` on `urls`; `pointer` is where the ring opened (screen points, bottom-left origin), where a picker it opens goes.
    static func run(_ id: String, on urls: [URL], at pointer: CGPoint) {
        guard !urls.isEmpty else { return }
        let name = String(id.dropFirst(FileTools.prefix.count))
        toolLog.notice("file ring: \(id, privacy: .public) on \(urls.count) files")
        if let action = FileAction(rawValue: name) {
            return PilotMenu.$anchor.withValue(pointer) { FileActionsMenu.run(action, on: urls) }
        }
        if let format = FileTools.convertFormat(id) { return convert(urls, to: format) }
        switch name {
        case "all": FileActionsMenu.show(urls, at: pointer, extra: SelectionActions.extras(urls))
        case "send": PilotMenu.$anchor.withValue(pointer) { SelectionActions.offerSend(.files(urls)) }
        case "buffer": SelectionActions.gather(urls)
        case "airdrop": airDrop(urls)
        default:
            guard FileTools.tool(id)?.writes == true else { return toolLog.notice("file ring: no tool \(id, privacy: .public)") }
            write(name == "metadata" ? "Removed metadata" : name == "merge" ? "Merged" : "Compressed", id, urls)
        }
    }

    /// macOS's AirDrop sheet with the files; its panel does the rest.
    private static func airDrop(_ urls: [URL]) {
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else {
            return HUD.tip("AirDrop is not available")
        }
        service.perform(withItems: urls)
    }

    /// Convert to `format`, as the list's Convert to… picks it: a format waiting for its tool offers Install.
    private static func convert(_ urls: [URL], to format: ConvertFormat) {
        let converter = Converter.installed()
        guard let option = converter.options(for: urls).first(where: { $0.format == format }) else {
            return HUD.tip(urls.count == 1 ? "\(urls[0].lastPathComponent) can't be converted to \(format.title)" : "These files can't be converted to \(format.title)")
        }
        if let tool = option.needs, let package = tool.package { return InstallModule.pick(package.key) }
        ConvertFiles.start(urls, to: format, with: converter)
    }

    /// The writing tool `id` (FileToolWork.run) off the main thread at user-initiated priority; the tip names the result
    /// and its Undo sends what was written to the Trash. A progress tip shows only past a second.
    private static func write(_ done: String, _ id: String, _ urls: [URL]) {
        let slow = DispatchWorkItem { HUD.tip("Working on \(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files")…", seconds: .infinity) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: slow)
        Task {
            let results = await Task.detached(priority: .userInitiated) { FileToolWork.run(id, urls) ?? [] }.value
            slow.cancel()
            tip(done, results)
        }
    }

    private static func tip(_ done: String, _ results: [Result<FileToolWork.Written, Error>]) {
        let written = results.compactMap { try? $0.get() }, wrote = written.filter { $0.output != nil }, kept = wrote.compactMap(\.output)
        let failed = results.compactMap { if case .failure(let e) = $0 { e } else { nil } }
        for e in failed { toolLog.error("file ring: \(String(describing: e), privacy: .public)") }
        guard !kept.isEmpty else {
            if let first = failed.first { return HUD.tip(String(describing: first)) }
            return HUD.tip(written.count == 1 ? "\(written[0].original.lastPathComponent) is already as small as it goes" : "None got smaller")
        }
        let before = wrote.reduce(0) { $0 + $1.before }, after = wrote.reduce(0) { $0 + $1.after }
        let what = kept.count == 1 ? kept[0].lastPathComponent : "\(kept.count) files"
        let sizes = "\(RemoveList.size(Int64(before))) → \(RemoveList.size(Int64(after)))"
        let skipped = written.count - kept.count + failed.count
        // A tip holds one button: Undo, as the new file already sits beside the original.
        HUD.tip("\(done): \(what), \(sizes)" + (skipped > 0 ? "; \(skipped) left as they were" : ""), seconds: 8,
                action: HUD.TipAction(title: "Undo") { undo(kept) })
    }

    /// The files a tool wrote, to the Trash.
    private static func undo(_ urls: [URL]) {
        var trashed = 0
        for url in urls { if (try? FileOps.trashNow(url)) != nil { trashed += 1 } }
        HUD.tip(trashed == urls.count ? "Moved to the Trash" : "\(urls.count - trashed) could not be moved to the Trash")
    }
}

private let toolLog = Logger(subsystem: "dev.banozz.pilot", category: "files")
