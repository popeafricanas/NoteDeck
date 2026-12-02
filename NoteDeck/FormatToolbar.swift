import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Formatting commands shared by the toolbar and the Format menu.
@MainActor
enum EditorCommands {
    private static var view: BlockNSTextView? { EditorFocus.shared.view }

    private static var formattableView: BlockNSTextView? {
        guard let view, let coordinator = view.coordinator, coordinator.parent.block.kind != .code else { return nil }
        return view
    }

    static func setKind(_ kind: BlockKind, store: NoteStore) {
        guard let view else { return }
        store.setKind(kind, block: view.blockID, in: view.noteID)
        EditorFocus.shared.focus(view.blockID, caret: .offset(view.selectedRange().location))
    }

    static func toggleBold() { toggleFontTrait(bold: true) }
    static func toggleItalic() { toggleFontTrait(bold: false) }

    private static func currentTraits(_ attrs: [NSAttributedString.Key: Any]) -> Styles.Traits {
        Styles.traits(of: (attrs[.font] as? NSFont) ?? NSFont.systemFont(ofSize: Styles.bodySize))
    }

    private static func toggleFontTrait(bold: Bool) {
        guard let view = formattableView else { return }
        let allOn = view.allSelected { attrs in
            let tr = currentTraits(attrs)
            return bold ? tr.bold : tr.italic
        }
        view.restyle { attrs in
            var attrs = attrs
            var tr = currentTraits(attrs)
            if bold { tr.bold = !allOn } else { tr.italic = !allOn }
            attrs[.font] = Styles.font(family: tr.family, size: tr.size, bold: tr.bold, italic: tr.italic)
            return attrs
        }
    }

    static func toggleUnderline() { toggleLine(.underlineStyle) }
    static func toggleStrikethrough() { toggleLine(.strikethroughStyle) }

    private static func toggleLine(_ key: NSAttributedString.Key) {
        guard let view = formattableView else { return }
        let allOn = view.allSelected { (($0[key] as? Int) ?? 0) != 0 }
        view.restyle { attrs in
            var attrs = attrs
            attrs[key] = allOn ? nil : NSUnderlineStyle.single.rawValue
            return attrs
        }
    }

    /// nil sets the default text colour.
    static func setColor(_ hex: String?) {
        guard let view = formattableView else { return }
        view.restyle { attrs in
            var attrs = attrs
            attrs[.foregroundColor] = hex.flatMap { Styles.color(hex: $0) } ?? NSColor.textColor
            return attrs
        }
    }

    static func setSize(_ size: CGFloat) {
        guard let view = formattableView else { return }
        view.restyle { attrs in
            var attrs = attrs
            let tr = currentTraits(attrs)
            attrs[.font] = Styles.font(family: tr.family, size: size, bold: tr.bold, italic: tr.italic)
            return attrs
        }
    }

    /// nil sets the system font (SF Pro).
    static func setFamily(_ family: String?) {
        guard let view = formattableView else { return }
        view.restyle { attrs in
            var attrs = attrs
            let tr = currentTraits(attrs)
            attrs[.font] = Styles.font(family: family, size: tr.size, bold: tr.bold, italic: tr.italic)
            return attrs
        }
    }
}

/// The bar across the top of a note: line type, font, size, colour, B I U S and image.
struct FormatToolbar: View {
    @ObservedObject var store: NoteStore
    @ObservedObject private var focus = EditorFocus.shared
    let noteID: UUID
    @State private var showColors = false

    private var activeBlock: Block? {
        guard focus.noteID == noteID, let id = focus.blockID else { return nil }
        return store.note(noteID)?.blocks.first { $0.id == id }
    }

    var body: some View {
        let block = activeBlock
        let canFormat = block != nil && block?.kind != .code
        let typing = focus.typing

        HStack(spacing: 6) {
            HStack(spacing: 2) {
                kindButton(.checkbox, title: "Checkbox", icon: "checkmark.circle", shortcut: "⇧⌘L", active: block)
                kindButton(.text, title: "Text", icon: "textformat", shortcut: "⇧⌘T", active: block)
                kindButton(.code, title: "Code", icon: "chevron.left.forwardslash.chevron.right", shortcut: "⇧⌘K", active: block)
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))

            divider

            Menu(typing.family ?? "SF Pro") {
                Button("SF Pro (System)") { EditorCommands.setFamily(nil) }
                ForEach(Styles.families, id: \.self) { family in
                    Button(family) { EditorCommands.setFamily(family) }
                }
                Divider()
                Button("Show Fonts…") { NSFontManager.shared.orderFrontFontPanel(nil) }
            }
            .frame(width: 128)
            .disabled(!canFormat)
            .help("Font")

            Menu("\(Int(typing.size.rounded()))") {
                ForEach([11, 12, 13, 14, 15, 17, 20, 24, 28, 36], id: \.self) { size in
                    Button("\(size)") { EditorCommands.setSize(CGFloat(size)) }
                }
            }
            .frame(width: 56)
            .disabled(!canFormat)
            .help("Font size")

            Button { showColors.toggle() } label: {
                Circle()
                    .fill(typing.color.flatMap { Styles.swiftColor(hex: $0) } ?? Color.primary)
                    .frame(width: 14, height: 14)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.2)))
                    .frame(width: 26, height: 24)
            }
            .popover(isPresented: $showColors, arrowEdge: .bottom) {
                ColorGrid { showColors = false }
            }
            .disabled(!canFormat)
            .help("Text colour")

            divider

            styleButton(Text("B").fontWeight(.heavy), on: typing.bold, help: "Bold ⌘B") { EditorCommands.toggleBold() }
                .disabled(!canFormat)
            styleButton(Text("I").italic().font(.system(size: 14, design: .serif)), on: typing.italic, help: "Italic ⌘I") {
                EditorCommands.toggleItalic()
            }
            .disabled(!canFormat)
            styleButton(Text("U").underline(), on: typing.underline, help: "Underline ⌘U") { EditorCommands.toggleUnderline() }
                .disabled(!canFormat)
            styleButton(Text("S").strikethrough(), on: typing.strike, help: "Strikethrough ⇧⌘X") {
                EditorCommands.toggleStrikethrough()
            }
            .disabled(!canFormat)

            divider

            Button(action: pickImages) {
                Image(systemName: "photo").frame(width: 26, height: 24)
            }
            .help("Insert image (or paste / drag one in)")

            Spacer()
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    private var divider: some View {
        Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1, height: 18).padding(.horizontal, 4)
    }

    private func kindButton(_ kind: BlockKind, title: String, icon: String, shortcut: String, active: Block?) -> some View {
        let on = active?.kind == kind
        return Button {
            EditorCommands.setKind(kind, store: store)
        } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 5).fill(on ? Color(nsColor: .controlBackgroundColor) : .clear))
                .shadow(color: on ? .black.opacity(0.12) : .clear, radius: 1, y: 0.5)
        }
        .disabled(active == nil || active?.kind == .image)
        .help("\(title) \(shortcut)")
    }

    private func styleButton(_ label: Text, on: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            label
                .frame(width: 26, height: 24)
                .background(RoundedRectangle(cornerRadius: 5).fill(on ? Styles.accentColor.opacity(0.22) : .clear))
        }
        .help(help)
    }

    private func pickImages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        let after = focus.noteID == noteID ? focus.blockID : nil
        store.insertImages(panel.urls.map { .file($0) }, in: noteID, after: after)
    }
}

/// Colour choices for the toolbar's colour button.
struct ColorGrid: View {
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button("Default colour") {
                EditorCommands.setColor(nil)
                done()
            }
            .buttonStyle(.link)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 8), count: 4), spacing: 8) {
                ForEach(Styles.palette, id: \.self) { swatch in
                    Button {
                        EditorCommands.setColor(swatch.hex)
                        done()
                    } label: {
                        Circle().fill(Styles.swiftColor(hex: swatch.hex) ?? .gray).frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .help(swatch.name)
                }
            }
            Button("More Colours…") {
                NSColorPanel.shared.orderFront(nil)
                done()
            }
            .buttonStyle(.link)
        }
        .padding(12)
    }
}
