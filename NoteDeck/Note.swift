import Foundation

enum BlockKind: String, Codable, CaseIterable {
    case checkbox, text, code, image
}

/// One stretch of text with a single style. Only values that differ from the default are stored.
struct Run: Codable, Equatable {
    var t: String
    var b: Bool? = nil
    var i: Bool? = nil
    var u: Bool? = nil
    var s: Bool? = nil
    var size: Double? = nil
    var family: String? = nil
    var color: String? = nil

    func sameStyle(as other: Run) -> Bool {
        b == other.b && i == other.i && u == other.u && s == other.s
            && size == other.size && family == other.family && color == other.color
    }
}

/// One line of a note: a checkbox, plain text, a code block or an image.
struct Block: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: BlockKind
    var runs: [Run] = []
    var checked = false
    var image: String? = nil
    /// Bumped whenever the text changes so editors know when to reload.
    var rev = 0

    init(kind: BlockKind, text: String = "", image: String? = nil) {
        self.kind = kind
        self.runs = text.isEmpty ? [] : [Run(t: text)]
        self.image = image
    }

    init(kind: BlockKind, runs: [Run]) {
        self.kind = kind
        self.runs = runs
    }

    var plain: String { runs.map(\.t).joined() }
    var isBlank: Bool { plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// Checkboxes with text are the to-do items that get counted.
    var isItem: Bool { kind == .checkbox && !isBlank }
    var isEditable: Bool { kind != .image }
}

struct Note: Codable, Identifiable, Equatable {
    var id = UUID()
    var title = ""
    var label: String? = nil
    var created = Date()
    var modified = Date()
    var blocks: [Block] = []

    var items: [Block] { blocks.filter(\.isItem) }
    var openCount: Int { items.filter { !$0.checked }.count }

    /// The title, or the first line of text when the title is blank.
    var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        if let first = blocks.first(where: { $0.isEditable && !$0.isBlank }) {
            let line = first.plain.components(separatedBy: .newlines).first ?? ""
            return line.trimmingCharacters(in: .whitespaces)
        }
        return "New Note"
    }

    func matches(_ query: String) -> Bool {
        if title.localizedCaseInsensitiveContains(query) { return true }
        if let label, label.localizedCaseInsensitiveContains(query) { return true }
        return blocks.contains { $0.plain.localizedCaseInsensitiveContains(query) }
    }
}

enum Labels {
    /// Trims a label; blank means "No label".
    static func normalize(_ raw: String?) -> String? {
        let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? nil : t
    }

    /// Labels match ignoring case and surrounding spaces. Two blank labels match.
    static func same(_ a: String?, _ b: String?) -> Bool {
        normalize(a)?.lowercased() == normalize(b)?.lowercased()
    }
}

enum LabelFilter: Hashable {
    case all
    case unlabeled
    case label(String)

    func matches(_ note: Note) -> Bool {
        switch self {
        case .all: return true
        case .unlabeled: return Labels.normalize(note.label) == nil
        case .label(let l): return Labels.same(note.label, l)
        }
    }
}

/// A line in the quick-add popup before it is saved.
struct QuickLine: Identifiable, Equatable {
    var id = UUID()
    var kind: BlockKind = .checkbox
    var text = ""
    var image: String? = nil
}
