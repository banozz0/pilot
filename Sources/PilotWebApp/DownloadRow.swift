import AppKit
import WebApps

/// One download under the page: its line (Downloads.status), its buttons once it is done (Downloads.actions), and a
/// close button.
@MainActor final class DownloadRow: NSStackView {
    let file: URL
    private let label = NSTextField(labelWithString: "")
    private var buttons: [NSButton] = []  // one per Downloads.Action, in its order
    private var observation: NSKeyValueObservation?
    private var ended = false

    init(file: URL, progress: Progress) {
        self.file = file
        super.init(frame: .zero)
        orientation = .horizontal
        edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 6)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // A stack view drops a subview that leaves it, so closing is removing.
        let closer = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")!, target: self,
                              action: #selector(removeFromSuperview))
        closer.bezelStyle = .accessoryBarAction
        closer.isBordered = false
        addArrangedSubview(label)
        addArrangedSubview(NSView())
        for (index, action) in Downloads.Action.allCases.enumerated() {
            let button = NSButton(title: action.rawValue, target: self, action: #selector(press(_:)))
            button.bezelStyle = .accessoryBarAction
            button.isHidden = true
            button.tag = index
            buttons.append(button)
            addArrangedSubview(button)
        }
        addArrangedSubview(closer)
        show(.progress(received: 0, total: -1))
        observation = progress.observe(\.completedUnitCount) { [weak self] progress, _ in
            let state = Downloads.State.progress(received: progress.completedUnitCount, total: progress.totalUnitCount)
            DispatchQueue.main.async { self?.show(state) }
        }
    }

    required init?(coder: NSCoder) { nil }

    /// Every received chunk reports; the label changes only when its text does (a percent, a size step). An end state
    /// stops the progress and shows the buttons it offers.
    func show(_ state: Downloads.State) {
        if ended, case .progress = state { return }  // a tick queued before the end must not cover it
        let text = Downloads.status(name: file.lastPathComponent, state)
        if label.stringValue != text { label.stringValue = text }
        if case .progress = state { return }
        let offered = Downloads.actions(state)
        for (action, button) in zip(Downloads.Action.allCases, buttons) { button.isHidden = !offered.contains(action) }
        ended = true
        observation = nil
    }

    @objc private func press(_ sender: NSButton) {
        switch Downloads.Action.allCases[sender.tag] {
        case .open: NSWorkspace.shared.open(file)
        case .showInFinder: NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }
}
