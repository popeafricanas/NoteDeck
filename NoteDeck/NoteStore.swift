import AppKit
import SwiftUI

/// Loads and saves notes as JSON files in ~/Library/Application Support/NoteDeck.
@MainActor
final class NoteStore: ObservableObject {
    @Published private(set) var notes: [Note] = []

    let root: URL
    let notesFolder: URL
    let imagesFolder: URL

    private var dirty = Set<UUID>()
    private var saveWork: DispatchWorkItem?
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    init() throws {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        root = support.appendingPathComponent("NoteDeck", isDirectory: true)
        notesFolder = root.appendingPathComponent("notes", isDirectory: true)
        imagesFolder = root.appendingPathComponent("images", isDirectory: true)
        for folder in [notesFolder, imagesFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        var loaded: [Note] = []
        let files = try FileManager.default.contentsOfDirectory(at: notesFolder, includingPropertiesForKeys: nil)
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url) else { continue }
            do { loaded.append(try decoder.decode(Note.self, from: data)) }
            catch { NSLog("NoteDeck: skipped unreadable note \(url.lastPathComponent): \(error)") }
        }
        notes = loaded.sorted { $0.created > $1.created }
    }

    // MARK: Lookup

    func note(_ id: UUID) -> Note? { notes.first { $0.id == id } }
    private func index(_ id: UUID) -> Int? { notes.firstIndex { $0.id == id } }

    /// Every label in use, once each, alphabetical.
    var labels: [String] {
        var seen = Set<String>()
        return notes.compactMap { Labels.normalize($0.label) }
            .filter { seen.insert($0.lowercased()).inserted }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var openCount: Int { notes.reduce(0) { $0 + $1.openCount } }

    func openItemCount(filter: LabelFilter) -> Int {
        notes.filter(filter.matches).reduce(0) { $0 + $1.openCount }
    }

    /// Today's note for a label (blank = "No label"). A new day starts at midnight.
    func todaysNote(label: String?) -> Note? {
        notes.first { Calendar.current.isDateInToday($0.created) && Labels.same($0.label, label) }
    }

    struct NoteGroup: Identifiable {
        let id: String
        let title: String
        var notes: [Note]
    }

    /// Notes grouped into Today, This Week, Last Week, then by month.
    func groups(filter: LabelFilter, search: String) -> [NoteGroup] {
        let query = search.trimmingCharacters(in: .whitespaces)
        let visible = notes.filter { filter.matches($0) && (query.isEmpty || $0.matches(query)) }
        let cal = Calendar.current
        let now = Date()
        let today = cal.startOfDay(for: now)
        let thisWeek = cal.dateInterval(of: .weekOfYear, for: now)?.start ?? today
        let lastWeek = cal.date(byAdding: .weekOfYear, value: -1, to: thisWeek) ?? thisWeek
        let monthStyle = Date.FormatStyle().month(.wide).year()

        var result: [NoteGroup] = []
        for note in visible {
            let key: String
            let title: String
            if note.created >= today {
                key = "today"; title = "Today"
            } else if note.created >= thisWeek {
                key = "this-week"; title = "This Week"
            } else if note.created >= lastWeek {
                key = "last-week"; title = "Last Week"
            } else {
                let c = cal.dateComponents([.year, .month], from: note.created)
                key = "\(c.year ?? 0)-\(c.month ?? 0)"
                title = note.created.formatted(monthStyle)
            }
            if let i = result.firstIndex(where: { $0.id == key }) {
                result[i].notes.append(note)
            } else {
                result.append(NoteGroup(id: key, title: title, notes: [note]))
            }
        }
        return result
    }

    struct OpenGroup: Identifiable {
        let note: Note
        let blocks: [Block]
        var id: UUID { note.id }
    }

    /// Unchecked items from every note, oldest note first.
    func openItems(filter: LabelFilter) -> [OpenGroup] {
        notes.filter(filter.matches)
            .sorted { $0.created < $1.created }
            .compactMap { note in
                let open = note.items.filter { !$0.checked }
                return open.isEmpty ? nil : OpenGroup(note: note, blocks: open)
            }
    }

    // MARK: Changes

    func update(_ id: UUID, _ body: (inout Note) -> Void) {
        guard let i = index(id) else { return }
        body(&notes[i])
        notes[i].modified = Date()
        markDirty(id)
    }

    @discardableResult
    func updateBlock(_ noteID: UUID, _ blockID: UUID, _ body: (inout Block) -> Void) -> Block? {
        var result: Block?
        update(noteID) { note in
            guard let j = note.blocks.firstIndex(where: { $0.id == blockID }) else { return }
            body(&note.blocks[j])
            result = note.blocks[j]
        }
        return result
    }

    @discardableResult
    func newNote(label: String? = nil) -> Note {
        let note = Note(label: Labels.normalize(label), blocks: [Block(kind: .checkbox)])
        notes.insert(note, at: 0)
        markDirty(note.id)
        return note
    }

    func delete(_ id: UUID) {
        guard let i = index(id) else { return }
        let note = notes.remove(at: i)
        dirty.remove(id)
        try? FileManager.default.removeItem(at: file(for: id))
        for block in note.blocks {
            if let name = block.image { try? FileManager.default.removeItem(at: imageURL(name)) }
        }
    }

    func insert(_ blocks: [Block], in noteID: UUID, after blockID: UUID?) {
        update(noteID) { note in
            let position = blockID.flatMap { id in note.blocks.firstIndex { $0.id == id } }.map { $0 + 1 }
            note.blocks.insert(contentsOf: blocks, at: position ?? note.blocks.count)
        }
    }

    func removeBlock(_ blockID: UUID, in noteID: UUID) {
        update(noteID) { note in
            note.blocks.removeAll { $0.id == blockID }
            if !note.blocks.contains(where: \.isEditable) { note.blocks.append(Block(kind: .checkbox)) }
        }
    }

    func setKind(_ kind: BlockKind, block blockID: UUID, in noteID: UUID) {
        updateBlock(noteID, blockID) { b in
            guard b.kind != kind, b.kind != .image, kind != .image else { return }
            if kind == .code || b.kind == .code {
                // Code is plain monospace; formatting is dropped going in or out.
                let text = b.plain
                b.runs = text.isEmpty ? [] : [Run(t: text)]
            }
            if kind != .checkbox { b.checked = false }
            b.kind = kind
            b.rev += 1
        }
    }

    func toggle(_ blockID: UUID, in noteID: UUID) {
        updateBlock(noteID, blockID) { $0.checked.toggle() }
    }

    /// The line to type on at the end of a note, adding an empty checkbox if needed.
    func typingLineAtEnd(_ noteID: UUID) -> UUID? {
        guard let note = note(noteID) else { return nil }
        if let last = note.blocks.last, last.isEditable { return last.id }
        let line = Block(kind: .checkbox)
        insert([line], in: noteID, after: nil)
        return line.id
    }

    // MARK: Images

    func imageURL(_ name: String) -> URL { imagesFolder.appendingPathComponent(name) }

    /// Copies an image into NoteDeck's images folder and returns its file name.
    func importImage(_ source: ImageSource) -> String? {
        switch source {
        case .file(let url):
            let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased()
            let name = UUID().uuidString + "." + ext
            do { try FileManager.default.copyItem(at: url, to: imageURL(name)) } catch { return nil }
            return name
        case .png(let data):
            let name = UUID().uuidString + ".png"
            do { try data.write(to: imageURL(name), options: .atomic) } catch { return nil }
            return name
        }
    }

    func insertImages(_ sources: [ImageSource], in noteID: UUID, after blockID: UUID?) {
        let images = sources.compactMap { importImage($0) }.map { Block(kind: .image, image: $0) }
        guard !images.isEmpty, let note = note(noteID) else { return }
        let target = blockID ?? note.blocks.last?.id
        var blocks = images
        // Keep a line to type on after the images.
        let next = target.flatMap { t in note.blocks.firstIndex { $0.id == t } }.map { $0 + 1 } ?? note.blocks.count
        if next >= note.blocks.count || !note.blocks[next].isEditable {
            blocks.append(Block(kind: .checkbox))
        }
        insert(blocks, in: noteID, after: target)
    }

    // MARK: Quick add

    /// Adds popup lines to today's note for the label, or starts a new note. Returns the note's id.
    @discardableResult
    func quickAdd(label raw: String, issue: String, lines: [QuickLine]) -> UUID? {
        let label = Labels.normalize(raw)
        var blocks: [Block] = []
        let heading = issue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !heading.isEmpty {
            blocks.append(Block(kind: .text, runs: [Run(t: heading, b: true, size: 17)]))
        }
        for line in lines {
            switch line.kind {
            case .image:
                if let name = line.image { blocks.append(Block(kind: .image, image: name)) }
            case .code:
                if !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    blocks.append(Block(kind: .code, text: line.text))
                }
            case .checkbox, .text:
                let text = line.text.trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { blocks.append(Block(kind: .checkbox, text: text)) }
            }
        }
        guard !blocks.isEmpty else { return nil }
        blocks.append(Block(kind: .checkbox))

        if let existing = todaysNote(label: label) {
            update(existing.id) { note in
                while let last = note.blocks.last, last.isEditable, last.isBlank { note.blocks.removeLast() }
                note.blocks.append(contentsOf: blocks)
            }
            return existing.id
        }
        let note = Note(label: label, blocks: blocks)
        notes.insert(note, at: 0)
        markDirty(note.id)
        return note.id
    }

    // MARK: Saving

    private func file(for id: UUID) -> URL { notesFolder.appendingPathComponent(id.uuidString + ".json") }

    private func markDirty(_ id: UUID) {
        dirty.insert(id)
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.flush() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Writes any changed notes to disk now.
    func flush() {
        for id in dirty {
            guard let note = note(id) else { continue }
            do {
                try encoder.encode(note).write(to: file(for: id), options: .atomic)
            } catch {
                NSLog("NoteDeck: could not save note \(id): \(error)")
            }
        }
        dirty.removeAll()
    }
}
