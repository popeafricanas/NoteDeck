import AppKit
import Carbon.HIToolbox
import SwiftUI
import UniformTypeIdentifiers

enum QuickField: Hashable {
    case label, issue
    case line(UUID)
}

/// What's typed into the quick-add popup.
@MainActor
final class QuickAddModel: ObservableObject {
    @Published var label = ""
    @Published var issue = ""
    @Published var lines: [QuickLine] = [QuickLine()]
    @Published var focusRequest: QuickField?
    @Published private(set) var opened = Date()
    var current: QuickField?
    var onDone: ((UUID?) -> Void)?
    let store: NoteStore

    init(store: NoteStore) { self.store = store }

    var currentLineID: UUID? {
        if case .line(let id)? = current { return id }
        return lines.last?.id
    }

    func reset() {
        label = ""
        issue = ""
        lines = [QuickLine()]
        opened = Date()
        current = nil
    }

    func focusFirstLine() {
        focusRequest = .line(lines[0].id)
    }

    func addLine(after id: UUID?, kind: BlockKind = .checkbox) {
        let line = QuickLine(kind: kind)
        if let id, let i = lines.firstIndex(where: { $0.id == id }) {
            lines.insert(line, at: i + 1)
        } else {
            lines.append(line)
        }
        focusRequest = .line(line.id)
    }

    func remove(_ id: UUID) {
        guard let i = lines.firstIndex(where: { $0.id == id }) else { return }
        lines.remove(at: i)
        if lines.isEmpty { lines = [QuickLine()] }
        let target = lines[max(0, min(i - 1, lines.count - 1))]
        if target.kind != .image { focusRequest = .line(target.id) }
    }

    /// Switches the current line between checkbox and code.
    func setKind(_ kind: BlockKind) {
        guard let id = currentLineID, let i = lines.firstIndex(where: { $0.id == id }) else { return }
        if lines[i].kind == .image {
            addLine(after: id, kind: kind)
        } else {
            lines[i].kind = kind
            focusRequest = .line(id)
        }
    }

    func addImages(_ sources: [ImageSource]) {
        let names = sources.compactMap { store.importImage($0) }
        guard !names.isEmpty else { return }
        var at = lines.count
        if let id = currentLineID, let i = lines.firstIndex(where: { $0.id == id }) {
            // An empty line the cursor is on gets replaced by the images.
            if lines[i].kind != .image && lines[i].text.isEmpty && lines.count > 1 {
                lines.remove(at: i)
                at = i
            } else {
                at = i + 1
            }
        }
        let images = names.map { QuickLine(kind: .image, image: $0) }
        lines.insert(contentsOf: images, at: at)
        let after = at + images.count
        if after >= lines.count || lines[after].kind == .image {
            let line = QuickLine()
            lines.insert(line, at: after)
            focusRequest = .line(line.id)
        } else {
            focusRequest = .line(lines[after].id)
        }
    }

    /// Pastes images from the clipboard. Returns false when the clipboard has text instead.
    func pasteImagesIfAny() -> Bool {
        guard let sources = ImageSource.read(from: .general, preferText: true), !sources.isEmpty else { return false }
        addImages(sources)
        return true
    }

    func submit() {
        if let id = store.quickAdd(label: label, issue: issue, lines: lines) {
            onDone?(id)
        } else {
            NSSound.beep()
        }
    }

    func cancel() { onDone?(nil) }

    /// What will happen to the lines when you press Add.
    var hint: (text: String, appends: Bool) {
        let name = Labels.normalize(label)
        let shown = name ?? "No label"
        if let existing = store.todaysNote(label: name) {
            return ("Adds to today's \(shown) note (\(existing.openCount) of \(existing.items.count) open)", true)
        }
        return ("Starts a new \(shown) note for today", false)
    }
}

struct QuickAddView: View {
    @ObservedObject var model: QuickAddModel
    @ObservedObject var store: NoteStore
    @FocusState private var focus: QuickField?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                row("Label") {
                    HStack(spacing: 4) {
                        TextField("Optional, blank goes to “No label”", text: $model.label)
                            .textFieldStyle(.roundedBorder)
                            .focused($focus, equals: .label)
                            .onSubmit { focus = .issue }
                        Menu {
                            Button("No label") { model.label = "" }
                            if !store.labels.isEmpty { Divider() }
                            ForEach(store.labels, id: \.self) { label in
                                Button(label) { model.label = label }
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Pick a label you've used before")
                    }
                }
                hint.padding(.leading, 58)
                row("Issue") {
                    TextField("Optional, becomes a heading in the note", text: $model.issue)
                        .textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .issue)
                        .onSubmit { model.focusFirstLine() }
                }
                Divider().padding(.vertical, 2)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach($model.lines) { $line in
                                lineRow($line).id(line.id)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .frame(minHeight: 80, maxHeight: 280)
                    .onChange(of: model.lines.count) { _, _ in
                        if let last = model.lines.last { proxy.scrollTo(last.id) }
                    }
                }
                HStack(spacing: 14) {
                    Button { model.setKind(.checkbox) } label: { Label("Checkbox", systemImage: "checkmark.circle") }
                    Button { model.setKind(.code) } label: { Label("Code", systemImage: "chevron.left.forwardslash.chevron.right") }
                    Button(action: pickImages) { Label("Image", systemImage: "photo") }
                    Spacer()
                    Text("↩ next checkbox · ⇥ next field").foregroundStyle(.tertiary)
                }
                .buttonStyle(.borderless)
                .font(.callout)
            }
            .padding(16)
            Divider()
            footer
        }
        .frame(width: 540)
        .onChange(of: model.focusRequest) { _, request in
            guard let request else { return }
            focus = request
            model.focusRequest = nil
        }
        .onChange(of: focus) { _, value in
            if let value { model.current = value }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
            ImageSource.load(providers) { model.addImages($0) }
            return true
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "checklist").foregroundStyle(Styles.accentColor)
            Text("Add Note").font(.headline)
            Spacer()
            Label(model.opened.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()),
                  systemImage: "clock")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var hint: some View {
        let info = model.hint
        return Label(info.text, systemImage: info.appends ? "arrow.turn.down.right" : "plus.circle")
            .font(.caption)
            .foregroundStyle(Color(nsColor: .systemBrown))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6).fill(Styles.accentColor.opacity(0.14)))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text("Saves to NoteDeck with today's timestamp")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button { model.cancel() } label: {
                HStack(spacing: 6) { Text("Cancel"); Text("esc").foregroundStyle(.secondary) }
            }
            Button { model.submit() } label: {
                HStack(spacing: 6) { Text("Add").fontWeight(.semibold); Text("⌘↩").opacity(0.8) }
            }
            .buttonStyle(.borderedProminent)
            .tint(Styles.accentColor)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .leading)
            content()
        }
    }

    @ViewBuilder
    private func lineRow(_ line: Binding<QuickLine>) -> some View {
        let item = line.wrappedValue
        HStack(alignment: .top, spacing: 10) {
            switch item.kind {
            case .image:
                if let name = item.image { SmallThumb(url: store.imageURL(name)) }
                Spacer(minLength: 0)
                removeButton(item.id)
            case .code:
                TextEditor(text: line.text)
                    .font(.system(size: 12, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(height: 72)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                    .focused($focus, equals: .line(item.id))
                removeButton(item.id)
            case .checkbox, .text:
                Circle()
                    .strokeBorder(Color.secondary.opacity(0.7), lineWidth: 1.5)
                    .frame(width: 16, height: 16)
                    .padding(.top, 2)
                TextField(item.id == model.lines.first?.id ? "Type a to-do, press ↩ for the next one" : "",
                          text: line.text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($focus, equals: .line(item.id))
                    .onSubmit { model.addLine(after: item.id) }
                    .onKeyPress(.delete) {
                        guard line.wrappedValue.text.isEmpty, model.lines.count > 1 else { return .ignored }
                        model.remove(item.id)
                        return .handled
                    }
            }
        }
    }

    private func removeButton(_ id: UUID) -> some View {
        Button { model.remove(id) } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
        }
        .buttonStyle(.plain)
        .help("Remove")
    }

    private func pickImages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.level = .floating
        guard panel.runModal() == .OK else { return }
        model.addImages(panel.urls.map { .file($0) })
    }
}

/// The floating popup. It shows on whatever Space you're on, including over full-screen apps,
/// and takes typing without switching away from the app you're in.
@MainActor
final class QuickAddPanel: NSPanel {
    let model: QuickAddModel

    init(store: NoteStore, onAdded: @escaping (UUID) -> Void) {
        model = QuickAddModel(store: store)
        super.init(contentRect: NSRect(x: 0, y: 0, width: 540, height: 440),
                   styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        let host = NSHostingController(rootView: QuickAddView(model: model, store: store))
        host.sizingOptions = [.preferredContentSize]
        contentViewController = host
        model.onDone = { [weak self] id in
            self?.orderOut(nil)
            if let id { onAdded(id) }
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func present() {
        model.reset()
        placeOnActiveScreen()
        makeKeyAndOrderFront(nil)
        // Focus after the window is key, otherwise SwiftUI ignores it.
        Task { @MainActor in self.model.focusFirstLine() }
    }

    private func placeOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else {
            center()
            return
        }
        let area = screen.visibleFrame
        let size = frame.size
        setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.maxY - size.height - area.height * 0.15))
    }

    override func cancelOperation(_ sender: Any?) { model.cancel() }

    /// Handles ⌘↩, Esc and the editing shortcuts, which otherwise don't reach a panel
    /// while another app is in front.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if Int(event.keyCode) == kVK_Escape && flags.isEmpty {
            model.cancel()
            return true
        }
        if flags == .command && (Int(event.keyCode) == kVK_Return || Int(event.keyCode) == kVK_ANSI_KeypadEnter) {
            model.submit()
            return true
        }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command {
            switch key {
            case "v":
                if model.pasteImagesIfAny() { return true }
                return send(#selector(NSText.paste(_:)))
            case "c": return send(#selector(NSText.copy(_:)))
            case "x": return send(#selector(NSText.cut(_:)))
            case "a": return send(#selector(NSText.selectAll(_:)))
            case "z": return send(Selector(("undo:")))
            case "w":
                model.cancel()
                return true
            default: break
            }
        }
        if flags == [.command, .shift], key == "z" { return send(Selector(("redo:"))) }
        return super.performKeyEquivalent(with: event)
    }

    private func send(_ action: Selector) -> Bool {
        guard let responder = firstResponder else { return false }
        return responder.tryToPerform(action, with: self)
    }
}
