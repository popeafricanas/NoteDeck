import AppKit
import ImageIO
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

/// An image arriving from paste, drag and drop or the file picker.
enum ImageSource {
    case file(URL)
    case png(Data)

    /// Images on a pasteboard. With `preferText`, plain text wins over a picture
    /// (so copying text from a web page pastes the text).
    static func read(from pasteboard: NSPasteboard, preferText: Bool) -> [ImageSource]? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier],
        ]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            return urls.map { .file($0) }
        }
        if preferText, pasteboard.string(forType: .string) != nil { return nil }
        if let data = pasteboard.data(forType: .png) { return [.png(data)] }
        if let data = pasteboard.data(forType: .tiff), let png = pngData(data) { return [.png(png)] }
        return nil
    }

    static func hasImages(_ pasteboard: NSPasteboard) -> Bool {
        read(from: pasteboard, preferText: false)?.isEmpty == false
    }

    static func pngData(_ data: Data) -> Data? {
        NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
    }

    /// Loads images from a SwiftUI drop.
    static func load(_ providers: [NSItemProvider], completion: @escaping @MainActor ([ImageSource]) -> Void) {
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var items: [ImageSource] = []
            func add(_ item: ImageSource) { lock.lock(); items.append(item); lock.unlock() }
        }
        let box = Box()
        let group = DispatchGroup()
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                group.enter()
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url, let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) {
                        box.add(.file(url))
                    }
                    group.leave()
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                group.enter()
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    if let data, let png = pngData(data) { box.add(.png(png)) }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated { completion(box.items) }
        }
    }
}

/// Small cached thumbnails so big screenshots don't slow the editor.
final class ThumbCache {
    static let shared = ThumbCache()
    private let cache = NSCache<NSURL, NSImage>()

    func image(for url: URL) -> NSImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 480,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}

/// Thumbnail in a note. Click to select, Space for Quick Look, Delete to remove.
struct ImageThumb: View {
    let url: URL
    let onRemove: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        thumbnail
            .frame(width: 150, height: 104)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(focused ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: focused ? 3 : 1)
            )
            .contentShape(Rectangle())
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onTapGesture(count: 2) { QuickLook.shared.show(url) }
            .onTapGesture { focused = true }
            .onKeyPress(.space) {
                QuickLook.shared.toggle(url)
                return .handled
            }
            .onKeyPress(.delete) {
                onRemove()
                return .handled
            }
            .contextMenu {
                Button("Quick Look") { QuickLook.shared.show(url) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Divider()
                Button("Remove Image", role: .destructive, action: onRemove)
            }
            .help("Click to select, then press Space to preview")
    }

    @ViewBuilder private var thumbnail: some View {
        if let image = ThumbCache.shared.image(for: url) {
            Image(nsImage: image).resizable().scaledToFill()
        } else {
            Rectangle().fill(Color.primary.opacity(0.06))
                .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
        }
    }
}

/// Smaller thumbnail used in the quick-add popup.
struct SmallThumb: View {
    let url: URL

    var body: some View {
        Group {
            if let image = ThumbCache.shared.image(for: url) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Rectangle().fill(Color.primary.opacity(0.06))
            }
        }
        .frame(width: 110, height: 76)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))
    }
}

/// Finder-style Quick Look preview.
@MainActor
final class QuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLook()
    private(set) var url: URL?

    func show(_ url: URL) {
        self.url = url
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    func toggle(_ url: URL) {
        if let panel = QLPreviewPanel.shared(), panel.isVisible, self.url == url {
            panel.orderOut(nil)
        } else {
            show(url)
        }
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { url == nil ? 0 : 1 }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        guard let current = MainActor.assumeIsolated({ url }) else { return nil }
        return current as NSURL
    }
}
