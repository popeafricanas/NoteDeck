import SwiftUI

enum SidebarSelection: Hashable {
    case openItems
    case note(UUID)
}

/// What the main window is showing. Shared with the menu-bar code so it can jump to a note.
@MainActor
final class Navigation: ObservableObject {
    @Published var selection: SidebarSelection?
    @Published var filter: LabelFilter = .all
    @Published var search = ""
}

struct ContentView: View {
    @ObservedObject var store: NoteStore
    @ObservedObject var nav: Navigation
    let newNote: () -> Void

    var body: some View {
        NavigationSplitView {
            SidebarView(store: store, nav: nav, newNote: newNote)
                .navigationSplitViewColumnWidth(min: 240, ideal: 290, max: 380)
        } detail: {
            switch nav.selection {
            case .openItems?:
                OpenItemsView(store: store, nav: nav)
            case .note(let id)?:
                NoteEditorView(store: store, noteID: id).id(id)
            case nil:
                ContentUnavailableView {
                    Label("No note selected", systemImage: "note.text")
                } description: {
                    Text("Pick a note on the left, or press ⌘N for a new one.")
                }
            }
        }
        .frame(minWidth: 780, minHeight: 480)
        .tint(Styles.accentColor)
    }
}

struct SidebarView: View {
    @ObservedObject var store: NoteStore
    @ObservedObject var nav: Navigation
    let newNote: () -> Void
    @State private var pendingDelete: Note?

    var body: some View {
        VStack(spacing: 0) {
            Button(action: newNote) {
                HStack(spacing: 6) {
                    Image(systemName: "plus").fontWeight(.bold).foregroundStyle(Styles.accentColor)
                    Text("New Note").fontWeight(.semibold)
                    Text("⌘N").font(.caption).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.top, 8)

            TextField("Search", text: $nav.search)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

            List(selection: $nav.selection) {
                Label("Open Items", systemImage: "checklist")
                    .badge(store.openItemCount(filter: nav.filter))
                    .tag(SidebarSelection.openItems)

                ForEach(store.groups(filter: nav.filter, search: nav.search)) { group in
                    Section(group.title) {
                        ForEach(group.notes) { note in
                            NoteRow(note: note)
                                .tag(SidebarSelection.note(note.id))
                                .contextMenu {
                                    Button("Delete Note…", role: .destructive) { pendingDelete = note }
                                }
                        }
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease")
                Text("Label")
                Spacer()
                Picker("Label", selection: $nav.filter) {
                    Text("All labels").tag(LabelFilter.all)
                    Text("No label").tag(LabelFilter.unlabeled)
                    if !store.labels.isEmpty { Divider() }
                    ForEach(store.labels, id: \.self) { label in
                        Text(label).tag(LabelFilter.label(label))
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(10)
        }
        .confirmationDialog(
            "Delete this note?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { note in
            Button("Delete", role: .destructive) {
                if case .note(let id)? = nav.selection, id == note.id { nav.selection = nil }
                store.delete(note.id)
            }
        } message: { note in
            Text("“\(note.displayTitle)” and its images will be removed. This can't be undone.")
        }
    }
}

struct NoteRow: View {
    let note: Note

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(note.displayTitle)
                    .fontWeight(.semibold)
                    .foregroundStyle(note.title.isEmpty && note.displayTitle == "New Note" ? Color.secondary : Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                CountBadge(note: note)
            }
            HStack(spacing: 6) {
                Text(timeText).foregroundStyle(.secondary)
                if let label = Labels.normalize(note.label) { LabelChip(label: label) }
            }
            .font(.caption)
        }
        .padding(.vertical, 3)
    }

    private var timeText: String {
        let cal = Calendar.current
        if cal.isDateInToday(note.created) {
            return note.created.formatted(date: .omitted, time: .shortened)
        }
        if let week = cal.dateInterval(of: .weekOfYear, for: Date()), note.created >= week.start {
            return note.created.formatted(.dateTime.weekday(.abbreviated))
        }
        return note.created.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
}

struct CountBadge: View {
    let note: Note

    var body: some View {
        let total = note.items.count
        let open = note.openCount
        if total > 0 {
            Text(open == 0 ? "All done" : "\(open) of \(total) open")
                .font(.caption.weight(.semibold))
                .foregroundStyle(open == 0 ? Color.green : Color.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 5).fill((open == 0 ? Color.green : Color.primary).opacity(0.08)))
        }
    }
}

/// Every unchecked item across notes, oldest first.
struct OpenItemsView: View {
    @ObservedObject var store: NoteStore
    @ObservedObject var nav: Navigation

    var body: some View {
        let groups = store.openItems(filter: nav.filter)
        let total = groups.reduce(0) { $0 + $1.blocks.count }
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Open Items").font(.system(size: 26, weight: .bold))
                Text("\(total)").font(.title3).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 28)
            .padding(.top, 22)
            Text("Everything not checked off yet, oldest first. Click an item to jump to its note.")
                .foregroundStyle(.secondary)
                .padding(.horizontal, 28)
                .padding(.bottom, 8)

            if groups.isEmpty {
                ContentUnavailableView("All caught up", systemImage: "checkmark.circle",
                                       description: Text("Nothing left to check off."))
            } else {
                List {
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.blocks) { block in
                                HStack(alignment: .top, spacing: 10) {
                                    CheckCircle(checked: false) { store.toggle(block.id, in: group.note.id) }
                                    Text(block.plain)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                        .onTapGesture { open(group.note.id, block: block.id) }
                                }
                                .padding(.vertical, 2)
                            }
                        } header: {
                            HStack(spacing: 6) {
                                Text(group.note.displayTitle).fontWeight(.semibold)
                                if let label = Labels.normalize(group.note.label) { LabelChip(label: label) }
                                Text(group.note.created.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Open note") { open(group.note.id, block: nil) }
                                    .buttonStyle(.link)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func open(_ noteID: UUID, block: UUID?) {
        nav.selection = .note(noteID)
        if let block { EditorFocus.shared.focus(block, caret: .end) }
    }
}
