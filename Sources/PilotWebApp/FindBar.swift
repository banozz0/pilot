import AppKit
import WebKit
import WebApps

/// The find bar over the page (card agent-bo-95422811): the search field, how many matches, previous, next and Done.
/// It counts the matches in the page's text once typing pauses, lights the next one with WKWebView's own find, and
/// hands the keyboard back to the page when it closes.
@MainActor final class FindBar: NSStackView, NSSearchFieldDelegate {
    /// Set again when the page gets a new web view (WebPage.attach, after unload).
    weak var webView: WKWebView?
    private let field = NSSearchField()
    private let label = NSTextField(labelWithString: "")
    private var pending: DispatchWorkItem?

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        isHidden = true
        orientation = .horizontal
        edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        field.placeholderString = "Find in page"
        field.delegate = self
        field.widthAnchor.constraint(equalToConstant: 260).isActive = true
        label.textColor = .secondaryLabelColor
        let button = { (image: String, name: String, action: Selector) -> NSButton in
            let button = NSButton(image: NSImage(systemSymbolName: image, accessibilityDescription: name)!, target: self, action: action)
            button.bezelStyle = .accessoryBarAction
            return button
        }
        let done = NSButton(title: "Done", target: self, action: #selector(close))
        done.bezelStyle = .accessoryBarAction
        [NSView(), field, label, button("chevron.up", "Previous match", #selector(previous)),
         button("chevron.down", "Next match", #selector(next)), done].forEach(addArrangedSubview)
    }

    required init?(coder: NSCoder) { nil }

    /// Cmd+F: opens with the keyboard in the field; again, it closes.
    func toggle() {
        guard isHidden else { return close() }
        isHidden = false
        window?.makeFirstResponder(field)
        search(field.stringValue)
    }

    func step(_ step: FindInPage.Step) {
        // Return before the typed word was searched: search it now, which lights the first match.
        if let pending, !pending.isCancelled, step == .next || step == .previous { return search(field.stringValue) }
        switch step {
        case .next: find(backwards: false)
        case .previous: find(backwards: true)
        case .close: close()
        case .show: toggle()
        }
    }

    @objc private func next() { step(.next) }
    @objc private func previous() { step(.previous) }

    @objc private func close() {
        isHidden = true
        webView?.evaluateJavaScript("getSelection().removeAllRanges()")
        window?.makeFirstResponder(webView)
    }

    /// Each keystroke waits 120 ms for the next, so a word typed is one search of the page, not one per letter.
    func controlTextDidChange(_ note: Notification) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self.map { $0.search($0.field.stringValue) } } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// Return and Shift+Return step, Escape closes; the field types everything else.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): step(FindInPage.step(for: .return, shift: NSEvent.modifierFlags.contains(.shift)))
        case #selector(NSResponder.cancelOperation(_:)): step(FindInPage.step(for: .escape))
        default: return false
        }
        return true
    }

    /// Counts the matches in the page's text, says how many, and lights the next one; `report` gets the label and
    /// whether WebKit found one (the headless PILOT_FIND hook).
    func search(_ query: String, report: (@MainActor (String, Bool) -> Void)? = nil) {
        pending?.cancel()
        if field.stringValue != query { field.stringValue = query }  // never while typing: the caret would jump
        guard !query.isEmpty, let webView else { label.stringValue = ""; return }
        webView.evaluateJavaScript("document.body ? document.body.innerText : ''") { [weak self] text, _ in
            guard let self, query == self.field.stringValue else { return }
            let said = FindInPage.label(query: query, count: FindInPage.count(query, in: text as? String ?? ""))
            self.label.stringValue = said
            self.find(backwards: false) { report?(said, $0) }
        }
    }

    private func find(backwards: Bool, then done: (@MainActor (Bool) -> Void)? = nil) {
        guard !field.stringValue.isEmpty, let webView else { return }
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.caseSensitive = false
        configuration.wraps = true
        webView.find(field.stringValue, configuration: configuration) { done?($0.matchFound) }
    }
}
