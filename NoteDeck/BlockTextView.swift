import AppKit
import SwiftUI

/// Tracks which line is being edited, so the toolbar and menu commands know where to apply,
/// and moves the cursor between lines.
@MainActor
final class EditorFocus: ObservableObject {
    static let shared = EditorFocus()

    enum Caret {
        case start, end
        case offset(Int)
    }

    struct Typing: Equatable {
        var family: String? = nil
        var size: CGFloat = Styles.bodySize
        var bold = false
        var italic = false
        var underline = false
        var strike = false
        var color: String? = nil
    }

    @Published private(set) var noteID: UUID?
    @Published private(set) var blockID: UUID?
    @Published private(set) var typing = Typing()
    private(set) weak var view: BlockNSTextView?

    private let views = NSMapTable<NSUUID, BlockNSTextView>.strongToWeakObjects()
    private var pending: (id: UUID, caret: Caret)?

    func register(_ view: BlockNSTextView) {
        views.setObject(view, forKey: view.blockID as NSUUID)
    }

    func unregister(_ view: BlockNSTextView) {
        if views.object(forKey: view.blockID as NSUUID) === view {
            views.removeObject(forKey: view.blockID as NSUUID)
        }
    }

    /// Puts the cursor in a line. If the line isn't on screen yet, it happens when it appears.
    func focus(_ id: UUID, caret: Caret) {
        if let view = views.object(forKey: id as NSUUID), view.window != nil {
            Task { @MainActor in view.focus(caret) }
        } else {
            pending = (id, caret)
        }
    }

    func viewAppeared(_ view: BlockNSTextView) {
        guard let p = pending, p.id == view.blockID else { return }
        pending = nil
        Task { @MainActor in view.focus(p.caret) }
    }

    func didFocus(_ view: BlockNSTextView) {
        self.view = view
        if noteID != view.noteID { noteID = view.noteID }
        if blockID != view.blockID { blockID = view.blockID }
        refreshTyping(view)
    }

    /// Updates the toolbar to show the style at the cursor.
    func refreshTyping(_ view: BlockNSTextView) {
        guard view === self.view else { return }
        let range = view.selectedRange()
        let attrs: [NSAttributedString.Key: Any]
        if range.length > 0, let storage = view.textStorage, range.location < storage.length {
            attrs = storage.attributes(at: range.location, effectiveRange: nil)
        } else {
            attrs = view.typingAttributes
        }
        var t = Typing()
        if let font = attrs[.font] as? NSFont {
            let tr = Styles.traits(of: font)
            t.family = tr.family
            t.size = tr.size
            t.bold = tr.bold
            t.italic = tr.italic
        }
        t.underline = ((attrs[.underlineStyle] as? Int) ?? 0) != 0
        t.strike = ((attrs[.strikethroughStyle] as? Int) ?? 0) != 0
        t.color = (attrs[.foregroundColor] as? NSColor).flatMap { Styles.hex($0) }
        if t != typing { typing = t }
    }
}

/// The text view for one line.
final class BlockNSTextView: NSTextView {
    var blockID = UUID()
    var noteID = UUID()
    weak var coordinator: BlockTextView.Coordinator?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { EditorFocus.shared.didFocus(self) }
        return accepted
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { EditorFocus.shared.viewAppeared(self) }
    }

    /// Always wrap text to the view's real width.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if let container = textContainer, abs(container.containerSize.width - newSize.width) > 0.5 {
            container.containerSize = NSSize(width: newSize.width, height: .greatestFiniteMagnitude)
        }
    }

    func focus(_ caret: EditorFocus.Caret) {
        guard let window else { return }
        window.makeFirstResponder(self)
        let length = (string as NSString).length
        let location: Int
        switch caret {
        case .start: location = 0
        case .end: location = length
        case .offset(let n): location = min(max(0, n), length)
        }
        setSelectedRange(NSRange(location: location, length: 0))
        scrollRangeToVisible(selectedRange())
    }

    // MARK: Paste and drop

    override func paste(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        if let images = ImageSource.read(from: pasteboard, preferText: true), !images.isEmpty {
            coordinator?.insertImages(images)
            return
        }
        if let text = pasteboard.string(forType: .string) {
            coordinator?.pastePlain(text)
            return
        }
        super.paste(sender)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if ImageSource.hasImages(sender.draggingPasteboard) { return .copy }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if ImageSource.hasImages(sender.draggingPasteboard) { return .copy }
        return super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let images = ImageSource.read(from: sender.draggingPasteboard, preferText: false), !images.isEmpty {
            coordinator?.insertImages(images)
            return true
        }
        return super.performDragOperation(sender)
    }

    // MARK: Cursor position

    /// Whether the cursor is on the first and/or last visual line.
    var caretLine: (first: Bool, last: Bool) {
        guard let lm = layoutManager, let tc = textContainer else { return (true, true) }
        lm.ensureLayout(for: tc)
        let text = string as NSString
        let length = text.length
        if length == 0 || lm.numberOfGlyphs == 0 { return (true, true) }
        let location = selectedRange().location
        let caretRect: NSRect
        if location >= length && text.hasSuffix("\n") {
            caretRect = lm.extraLineFragmentRect
        } else {
            let glyph = lm.glyphIndexForCharacter(at: min(location, length - 1))
            caretRect = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        }
        let firstRect = lm.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        var lastRect = lm.lineFragmentRect(forGlyphAt: lm.numberOfGlyphs - 1, effectiveRange: nil)
        if !lm.extraLineFragmentRect.isEmpty { lastRect = lm.extraLineFragmentRect }
        return (caretRect.minY <= firstRect.minY + 0.5, caretRect.minY >= lastRect.minY - 0.5)
    }

    // MARK: Formatting

    /// Applies a change to the selected text, or to what you type next if nothing is selected.
    func restyle(_ transform: ([NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any]) {
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        if ranges.isEmpty {
            typingAttributes = transform(typingAttributes)
            EditorFocus.shared.refreshTyping(self)
            return
        }
        guard let storage = textStorage else { return }
        var changed = false
        for range in ranges where shouldChangeText(in: range, replacementString: nil) {
            storage.beginEditing()
            storage.enumerateAttributes(in: range) { attrs, sub, _ in
                storage.setAttributes(transform(attrs), range: sub)
            }
            storage.endEditing()
            changed = true
        }
        if changed { didChangeText() }
        EditorFocus.shared.refreshTyping(self)
    }

    /// True if every selected character passes the test (or the typing style does, with no selection).
    func allSelected(_ test: ([NSAttributedString.Key: Any]) -> Bool) -> Bool {
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        if ranges.isEmpty { return test(typingAttributes) }
        var all = true
        for range in ranges {
            textStorage?.enumerateAttributes(in: range) { attrs, _, stop in
                if !test(attrs) { all = false; stop.pointee = true }
            }
        }
        return all
    }
}

/// SwiftUI wrapper around one line's text view.
struct BlockTextView: NSViewRepresentable {
    let store: NoteStore
    let noteID: UUID
    let block: Block

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> BlockNSTextView {
        let tv = BlockNSTextView(usingTextLayoutManager: false)
        tv.blockID = block.id
        tv.noteID = noteID
        tv.coordinator = context.coordinator
        tv.delegate = context.coordinator
        tv.isRichText = true
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFontPanel = true
        tv.drawsBackground = false
        tv.focusRingType = .none
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        tv.textContainerInset = NSSize(width: 0, height: 1)
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.registerForDraggedTypes([.fileURL, .png, .tiff])
        context.coordinator.textView = tv
        context.coordinator.load(block, force: true)
        EditorFocus.shared.register(tv)
        return tv
    }

    func updateNSView(_ tv: BlockNSTextView, context: Context) {
        context.coordinator.parent = self
        tv.noteID = noteID
        context.coordinator.load(block, force: false)
    }

    static func dismantleNSView(_ tv: BlockNSTextView, coordinator: Coordinator) {
        EditorFocus.shared.unregister(tv)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: BlockNSTextView, context: Context) -> CGSize? {
        let width = max(40, min(proposal.width ?? 500, 5000))
        guard let lm = tv.layoutManager, let tc = tv.textContainer else { return nil }
        // Measure at the proposed width, then put the wrapping width back to the view's
        // real width. SwiftUI also measures at very narrow trial widths, and leaving one
        // of those in place squashed the text into a thin column.
        tc.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        var height = lm.usedRect(for: tc).height
        let realWidth = tv.frame.width > 1 ? tv.frame.width : width
        tc.containerSize = NSSize(width: realWidth, height: .greatestFiniteMagnitude)
        let font = (tv.typingAttributes[.font] as? NSFont) ?? NSFont.systemFont(ofSize: Styles.bodySize)
        height = max(height, lm.defaultLineHeight(for: font))
        return CGSize(width: width, height: ceil(height) + tv.textContainerInset.height * 2)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: BlockTextView
        weak var textView: BlockNSTextView?
        private var loadedRev = -1
        private var loadedKind: BlockKind?
        private var loadedChecked: Bool?
        /// True while stored text is being put into the view, so it isn't treated as typing.
        private var loading = false

        init(_ parent: BlockTextView) { self.parent = parent }

        private var store: NoteStore { parent.store }
        private var noteID: UUID { parent.noteID }
        private var block: Block { parent.block }

        /// Loads stored text into the view when it changed somewhere else.
        func load(_ block: Block, force: Bool) {
            guard let tv = textView else { return }
            if force || block.rev != loadedRev || block.kind != loadedKind {
                let kindChanged = block.kind != loadedKind
                loading = true
                defer { loading = false }
                let selection = tv.selectedRange()
                tv.textStorage?.setAttributedString(Styles.attributed(block))
                let length = (tv.string as NSString).length
                tv.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
                if length == 0 || kindChanged { tv.typingAttributes = Styles.baseAttributes(for: block.kind) }
                tv.isContinuousSpellCheckingEnabled = block.kind != .code
                loadedRev = block.rev
                loadedKind = block.kind
                loadedChecked = nil
                tv.invalidateIntrinsicContentSize()
            }
            if loadedChecked != block.checked {
                loadedChecked = block.checked
                applyCheckedLook()
            }
        }

        /// Checked items are struck through and greyed out without changing the stored text.
        private func applyCheckedLook() {
            guard let tv = textView, let lm = tv.layoutManager else { return }
            let full = NSRange(location: 0, length: (tv.string as NSString).length)
            lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: full)
            lm.removeTemporaryAttribute(.strikethroughStyle, forCharacterRange: full)
            if loadedKind == .checkbox, loadedChecked == true {
                lm.addTemporaryAttributes([.foregroundColor: NSColor.tertiaryLabelColor,
                                           .strikethroughStyle: NSUnderlineStyle.single.rawValue],
                                          forCharacterRange: full)
            }
        }

        // MARK: Delegate

        func textDidChange(_ notification: Notification) {
            guard !loading, let tv = textView, let storage = tv.textStorage else { return }
            let runs = Styles.runs(from: storage, kind: loadedKind ?? block.kind)
            if let saved = store.updateBlock(noteID, block.id, { $0.runs = runs; $0.rev += 1 }) {
                loadedRev = saved.rev
            }
            if loadedChecked == true { applyCheckedLook() }
            tv.invalidateIntrinsicContentSize()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !loading, let tv = textView else { return }
            EditorFocus.shared.refreshTyping(tv)
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): return handleReturn()
            case #selector(NSResponder.deleteBackward(_:)): return handleBackspace()
            case #selector(NSResponder.moveUp(_:)): return moveToLine(-1)
            case #selector(NSResponder.moveDown(_:)): return moveToLine(1)
            default: return false
            }
        }

        // MARK: Keys

        /// Return starts a new line of the same kind, carrying any text after the cursor.
        private func handleReturn() -> Bool {
            guard let tv = textView, let storage = tv.textStorage else { return false }
            let kind = loadedKind ?? block.kind
            let selection = tv.selectedRange()
            let text = storage.string as NSString

            if kind == .code {
                // Return on an empty last line leaves the code block.
                if selection.length == 0, selection.location == text.length, text.length > 0, text.hasSuffix("\n") {
                    let last = NSRange(location: text.length - 1, length: 1)
                    if tv.shouldChangeText(in: last, replacementString: "") {
                        storage.deleteCharacters(in: last)
                        tv.didChangeText()
                    }
                    let next = Block(kind: .checkbox)
                    store.insert([next], in: noteID, after: block.id)
                    EditorFocus.shared.focus(next.id, caret: .start)
                    return true
                }
                return false
            }

            // Return on an empty checkbox turns it into a plain line, like Notes.
            if kind == .checkbox, tv.string.trimmingCharacters(in: .whitespaces).isEmpty {
                store.setKind(.text, block: block.id, in: noteID)
                return true
            }

            let tailStart = selection.location + selection.length
            let tail = storage.attributedSubstring(from: NSRange(location: tailStart, length: text.length - tailStart))
            let cut = NSRange(location: selection.location, length: text.length - selection.location)
            if cut.length > 0, tv.shouldChangeText(in: cut, replacementString: "") {
                storage.deleteCharacters(in: cut)
                tv.didChangeText()
            }
            let next = Block(kind: kind == .checkbox ? .checkbox : .text, runs: Styles.runs(from: tail, kind: .text))
            store.insert([next], in: noteID, after: block.id)
            EditorFocus.shared.focus(next.id, caret: .start)
            return true
        }

        /// Backspace at the start of a line turns a checkbox or code line into text,
        /// or joins a text line onto the line above.
        private func handleBackspace() -> Bool {
            guard let tv = textView else { return false }
            let selection = tv.selectedRange()
            guard selection.location == 0, selection.length == 0 else { return false }
            let kind = loadedKind ?? block.kind
            if kind == .checkbox || kind == .code {
                store.setKind(.text, block: block.id, in: noteID)
                return true
            }
            guard let note = store.note(noteID),
                  let i = note.blocks.firstIndex(where: { $0.id == block.id }), i > 0 else { return false }
            let previous = note.blocks[i - 1]
            if previous.kind == .image {
                if tv.string.isEmpty {
                    store.removeBlock(block.id, in: noteID)
                    if let above = note.blocks[..<i].last(where: \.isEditable) {
                        EditorFocus.shared.focus(above.id, caret: .end)
                    }
                }
                return true
            }
            let joinAt = (previous.plain as NSString).length
            let currentText = tv.string
            let currentRuns = tv.textStorage.map { Styles.runs(from: $0, kind: .text) } ?? []
            store.updateBlock(noteID, previous.id) { b in
                if b.kind == .code {
                    b.runs = [Run(t: b.plain + currentText)]
                } else {
                    b.runs += currentRuns
                }
                b.rev += 1
            }
            store.removeBlock(block.id, in: noteID)
            EditorFocus.shared.focus(previous.id, caret: .offset(joinAt))
            return true
        }

        /// Up on the first line or Down on the last line moves to the next line block.
        private func moveToLine(_ direction: Int) -> Bool {
            guard let tv = textView else { return false }
            let position = tv.caretLine
            if direction < 0 && !position.first { return false }
            if direction > 0 && !position.last { return false }
            guard let note = store.note(noteID), let i = note.blocks.firstIndex(where: { $0.id == block.id }) else {
                return false
            }
            let candidates = direction < 0 ? Array(note.blocks[..<i].reversed()) : Array(note.blocks[(i + 1)...])
            guard let target = candidates.first(where: \.isEditable) else { return false }
            EditorFocus.shared.focus(target.id, caret: direction < 0 ? .end : .start)
            return true
        }

        // MARK: Paste

        func insertImages(_ sources: [ImageSource]) {
            store.insertImages(sources, in: noteID, after: block.id)
        }

        /// Pastes text in the line's style. Several lines become several checkboxes (or text lines).
        func pastePlain(_ raw: String) {
            guard let tv = textView, let storage = tv.textStorage else { return }
            let kind = loadedKind ?? block.kind
            let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            if kind == .code || !text.contains("\n") {
                tv.insertText(text, replacementRange: tv.selectedRange())
                return
            }
            var lines = text.components(separatedBy: "\n").map(Self.stripBullet)
            while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
            while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeFirst() }
            guard let firstLine = lines.first else { return }
            if lines.count == 1 {
                tv.insertText(firstLine, replacementRange: tv.selectedRange())
                return
            }

            let selection = tv.selectedRange()
            let length = storage.length
            let tailStart = selection.location + selection.length
            let tail = storage.attributedSubstring(from: NSRange(location: tailStart, length: length - tailStart))
            let replace = NSRange(location: selection.location, length: length - selection.location)
            if tv.shouldChangeText(in: replace, replacementString: firstLine) {
                storage.replaceCharacters(in: replace, with: NSAttributedString(string: firstLine, attributes: tv.typingAttributes))
                tv.didChangeText()
            }

            let newKind: BlockKind = kind == .checkbox ? .checkbox : .text
            var blocks: [Block] = []
            for (n, line) in lines.dropFirst().enumerated() {
                var runs = line.isEmpty ? [] : [Run(t: line)]
                if n == lines.count - 2 { runs += Styles.runs(from: tail, kind: .text) }
                blocks.append(Block(kind: newKind, runs: runs))
            }
            store.insert(blocks, in: noteID, after: block.id)
            if let last = blocks.last, let lastLine = lines.last {
                EditorFocus.shared.focus(last.id, caret: .offset((lastLine as NSString).length))
            }
        }

        /// Removes list markers like "- ", "• " or "[ ] " from pasted lines.
        nonisolated static func stripBullet(_ line: String) -> String {
            var s = line.trimmingCharacters(in: .whitespaces)
            for marker in ["- [ ] ", "- [x] ", "- [X] ", "[ ] ", "[x] ", "- ", "• ", "* ", "– ", "◦ ", "▪ "] where s.hasPrefix(marker) {
                s.removeFirst(marker.count)
                break
            }
            return s
        }
    }
}
