import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The right-hand side of the main window: toolbar, title, timestamp, label and the note's lines.
struct NoteEditorView: View {
    @ObservedObject var store: NoteStore
    let noteID: UUID

    var body: some View {
        if let note = store.note(noteID) {
            VStack(spacing: 0) {
                FormatToolbar(store: store, noteID: noteID)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        NoteHeader(store: store, note: note)
                            .padding(.bottom, 18)
                        ForEach(segments(note.blocks)) { segment in
                            switch segment.content {
                            case .block(let block):
                                BlockRow(store: store, noteID: noteID, block: block)
                            case .images(let blocks):
                                ImageStrip(store: store, noteID: noteID, blocks: blocks)
                            }
                        }
                        // Clicking below the last line puts the cursor at the end.
                        Color.clear
                            .frame(height: 220)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if let id = store.typingLineAtEnd(noteID) { EditorFocus.shared.focus(id, caret: .end) }
                            }
                    }
                    .padding(.horizontal, 48)
                    .padding(.top, 26)
                    .frame(maxWidth: 900, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
                    ImageSource.load(providers) { sources in
                        let focus = EditorFocus.shared
                        store.insertImages(sources, in: noteID, after: focus.noteID == noteID ? focus.blockID : nil)
                    }
                    return true
                }
                Divider()
                StatusLine(note: note)
            }
            .background(Color(nsColor: .textBackgroundColor))
        } else {
            ContentUnavailableView("Note not found", systemImage: "note.text")
        }
    }

    struct Segment: Identifiable {
        enum Content {
            case block(Block)
            case images([Block])
        }
        let id: UUID
        let content: Content
    }

    /// Lines in order, with images next to each other grouped into one row.
    private func segments(_ blocks: [Block]) -> [Segment] {
        var result: [Segment] = []
        var images: [Block] = []
        for block in blocks {
            if block.kind == .image {
                images.append(block)
                continue
            }
            if let first = images.first {
                result.append(Segment(id: first.id, content: .images(images)))
                images = []
            }
            result.append(Segment(id: block.id, content: .block(block)))
        }
        if let first = images.first { result.append(Segment(id: first.id, content: .images(images))) }
        return result
    }
}

struct NoteHeader: View {
    @ObservedObject var store: NoteStore
    let note: Note

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Title", text: Binding(
                get: { note.title },
                set: { value in store.update(note.id) { $0.title = value } }
            ))
            .textFieldStyle(.plain)
            .font(.system(size: 28, weight: .bold))

            HStack(spacing: 12) {
                Label("Created \(note.created.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))",
                      systemImage: "clock")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                LabelPicker(
                    text: Binding(
                        get: { note.label ?? "" },
                        set: { value in store.update(note.id) { $0.label = value.isEmpty ? nil : value } }
                    ),
                    labels: store.labels
                )
                if !note.items.isEmpty {
                    ProgressSummary(note: note)
                }
                Spacer()
            }
        }
    }
}

struct ProgressSummary: View {
    let note: Note

    var body: some View {
        let total = note.items.count
        let open = note.openCount
        HStack(spacing: 8) {
            ProgressView(value: Double(total - open), total: Double(max(total, 1)))
                .progressViewStyle(.linear)
                .tint(Styles.accentColor)
                .frame(width: 90)
            Text("\(open) of \(total) open")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

/// A label field with a menu of labels already in use.
struct LabelPicker: View {
    @Binding var text: String
    let labels: [String]
    var width: CGFloat = 140
    var prompt = "Add label"

    var body: some View {
        let color = Labels.normalize(text).map { Styles.labelColor($0) } ?? Color.secondary
        HStack(spacing: 2) {
            Image(systemName: "tag").font(.caption).foregroundStyle(color)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.callout.weight(.semibold))
                .foregroundStyle(color)
                .frame(width: width)
            Menu {
                Button("No label") { text = "" }
                if !labels.isEmpty { Divider() }
                ForEach(labels, id: \.self) { label in
                    Button(label) { text = label }
                }
            } label: {
                Image(systemName: "chevron.down")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 6).fill(color.opacity(0.12)))
    }
}

struct LabelChip: View {
    let label: String

    var body: some View {
        let color = Styles.labelColor(label)
        Text(label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.15)))
    }
}

struct CheckCircle: View {
    let checked: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if checked {
                    Circle().fill(Styles.accentColor)
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                } else {
                    Circle().strokeBorder(Color.secondary.opacity(0.7), lineWidth: 1.5)
                }
            }
            .frame(width: 18, height: 18)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(checked ? "Mark as not done" : "Mark as done")
    }
}

/// One line: a checkbox with text, plain text, or a code block.
struct BlockRow: View {
    let store: NoteStore
    let noteID: UUID
    let block: Block

    var body: some View {
        Group {
            switch block.kind {
            case .checkbox:
                HStack(alignment: .top, spacing: 10) {
                    CheckCircle(checked: block.checked) { store.toggle(block.id, in: noteID) }
                        .padding(.top, 1)
                    BlockTextView(store: store, noteID: noteID, block: block)
                }
            case .code:
                BlockTextView(store: store, noteID: noteID, block: block)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08)))
                    .padding(.vertical, 6)
            case .text, .image:
                BlockTextView(store: store, noteID: noteID, block: block)
            }
        }
        .padding(.vertical, 3)
    }
}

/// Images that sit next to each other in a note.
struct ImageStrip: View {
    let store: NoteStore
    let noteID: UUID
    let blocks: [Block]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 150), spacing: 12, alignment: .leading)],
                  alignment: .leading, spacing: 12) {
            ForEach(blocks) { block in
                if let name = block.image {
                    ImageThumb(url: store.imageURL(name)) { store.removeBlock(block.id, in: noteID) }
                }
            }
        }
        .padding(.vertical, 6)
    }
}

struct StatusLine: View {
    let note: Note

    var body: some View {
        let total = note.items.count
        let count = total == 1 ? "1 checkbox" : "\(total) checkboxes"
        HStack(spacing: 16) {
            Text("\(count) · \(total - note.openCount) done")
            Text("Saved")
            Spacer()
            Text("Select an image and press Space to preview")
        }
        .font(.caption)
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 16)
        .frame(height: 28)
    }
}
