import AppKit
import SwiftUI

/// Fonts, colours and the conversion between stored runs and on-screen text.
enum Styles {
    static let bodySize: CGFloat = 15
    static let codeSize: CGFloat = 13

    static let accent = NSColor(srgbRed: 0.91, green: 0.64, blue: 0.09, alpha: 1)
    static let accentColor = Color(nsColor: accent)

    /// Fonts offered in the toolbar besides the system font (SF Pro).
    static let families = ["Helvetica Neue", "Avenir Next", "Georgia", "Times New Roman", "Menlo", "Courier New"]

    struct Swatch: Hashable {
        let name: String
        let hex: String
    }

    static let palette: [Swatch] = [
        Swatch(name: "Red", hex: "D93025"), Swatch(name: "Orange", hex: "E8710A"),
        Swatch(name: "Yellow", hex: "C99A06"), Swatch(name: "Green", hex: "1E8E3E"),
        Swatch(name: "Blue", hex: "1A73E8"), Swatch(name: "Purple", hex: "8E44AD"),
        Swatch(name: "Pink", hex: "D01884"), Swatch(name: "Grey", hex: "80868B"),
    ]

    private static let labelPalette: [Color] = [
        Color(red: 0.11, green: 0.37, blue: 0.75), Color(red: 0.42, green: 0.25, blue: 0.72),
        Color(red: 0.12, green: 0.53, blue: 0.33), Color(red: 0.75, green: 0.35, blue: 0.12),
        Color(red: 0.70, green: 0.16, blue: 0.40), Color(red: 0.10, green: 0.50, blue: 0.55),
    ]

    /// The same label always gets the same colour.
    static func labelColor(_ label: String) -> Color {
        let sum = label.lowercased().unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return labelPalette[sum % labelPalette.count]
    }

    // MARK: Fonts

    struct Traits {
        var family: String?
        var size: CGFloat
        var bold: Bool
        var italic: Bool
    }

    /// `family` nil means the system font (SF Pro).
    static func font(family: String?, size: CGFloat, bold: Bool, italic: Bool) -> NSFont {
        var font: NSFont
        if let family, let f = NSFontManager.shared.font(withFamily: family, traits: bold ? .boldFontMask : [],
                                                         weight: 5, size: size) {
            font = f
        } else {
            font = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        }
        if italic {
            let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic))
            font = NSFont(descriptor: descriptor, size: size) ?? font
        }
        return font
    }

    static func isSystemFont(_ font: NSFont) -> Bool {
        let system = NSFont.systemFont(ofSize: font.pointSize).familyName
        return font.familyName == system || font.fontName.hasPrefix(".") || (font.familyName ?? "").hasPrefix(".")
    }

    static func traits(of font: NSFont) -> Traits {
        let st = font.fontDescriptor.symbolicTraits
        return Traits(family: isSystemFont(font) ? nil : font.familyName, size: font.pointSize,
                      bold: st.contains(.bold), italic: st.contains(.italic))
    }

    static func baseAttributes(for kind: BlockKind) -> [NSAttributedString.Key: Any] {
        let font = kind == .code
            ? NSFont.monospacedSystemFont(ofSize: codeSize, weight: .regular)
            : NSFont.systemFont(ofSize: bodySize)
        return [.font: font, .foregroundColor: NSColor.textColor]
    }

    // MARK: Runs <-> attributed text

    static func attributed(_ block: Block) -> NSAttributedString {
        if block.kind == .code {
            return NSAttributedString(string: block.plain, attributes: baseAttributes(for: .code))
        }
        let out = NSMutableAttributedString()
        for run in block.runs {
            var a: [NSAttributedString.Key: Any] = [:]
            a[.font] = font(family: run.family, size: CGFloat(run.size ?? Double(bodySize)),
                            bold: run.b ?? false, italic: run.i ?? false)
            a[.foregroundColor] = run.color.flatMap { color(hex: $0) } ?? NSColor.textColor
            if run.u == true { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if run.s == true { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            out.append(NSAttributedString(string: run.t, attributes: a))
        }
        return out
    }

    static func runs(from text: NSAttributedString, kind: BlockKind) -> [Run] {
        if kind == .code { return text.length == 0 ? [] : [Run(t: text.string)] }
        var result: [Run] = []
        let string = text.string as NSString
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attrs, range, _ in
            var run = Run(t: string.substring(with: range))
            if let f = attrs[.font] as? NSFont {
                let tr = traits(of: f)
                if tr.bold { run.b = true }
                if tr.italic { run.i = true }
                if abs(tr.size - bodySize) > 0.01 { run.size = Double(tr.size) }
                run.family = tr.family
            }
            if let u = attrs[.underlineStyle] as? Int, u != 0 { run.u = true }
            if let s = attrs[.strikethroughStyle] as? Int, s != 0 { run.s = true }
            if let c = attrs[.foregroundColor] as? NSColor { run.color = hex(c) }
            if let last = result.last, last.sameStyle(as: run) {
                result[result.count - 1].t += run.t
            } else {
                result.append(run)
            }
        }
        return result
    }

    // MARK: Colours

    /// Hex for a chosen colour, or nil for the default text colour.
    static func hex(_ color: NSColor) -> String? {
        if color.type == .catalog { return nil }
        guard let c = color.usingColorSpace(.sRGB) else { return nil }
        let r = Int((c.redComponent * 255).rounded())
        let g = Int((c.greenComponent * 255).rounded())
        let b = Int((c.blueComponent * 255).rounded())
        if r < 10 && g < 10 && b < 10 { return nil } // plain black counts as the default colour
        return String(format: "%02X%02X%02X", r, g, b)
    }

    static func color(hex: String) -> NSColor? {
        guard hex.count == 6, let v = Int(hex, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255,
                       green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    static func swiftColor(hex: String) -> Color? {
        color(hex: hex).map { Color(nsColor: $0) }
    }
}
