import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

/// Settings saved in ~/Library/Application Support/NoteDeck/settings.json.
@MainActor
final class AppSettings: ObservableObject {
    struct Stored: Codable, Equatable {
        var addNote = Shortcut.addNoteDefault
        var openApp = Shortcut.openAppDefault
        var loginConfigured = false
    }

    @Published var stored: Stored {
        didSet { save() }
    }
    private let url: URL

    init(url: URL) {
        self.url = url
        if let data = try? Data(contentsOf: url), let decoded = try? JSONDecoder().decode(Stored.self, from: data) {
            stored = decoded
        } else {
            stored = Stored()
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(stored) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    let dataFolder: URL
    /// Re-registers the shortcuts; returns a warning to show, if any.
    let applyShortcuts: () -> String?
    /// Turns the global shortcuts off while you record a new one.
    let pauseShortcuts: (Bool) -> Void

    @State private var warning: String?
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginMessage: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Add Note") {
                    ShortcutField(shortcut: $settings.stored.addNote, pause: pauseShortcuts)
                        .frame(width: 170, height: 26)
                }
                LabeledContent("Open App") {
                    ShortcutField(shortcut: $settings.stored.openApp, pause: pauseShortcuts)
                        .frame(width: 170, height: 26)
                }
                HStack {
                    Text("Click a box, then press the new keys. Include ⌘, ⌥ or ⌃.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Restore Defaults") {
                        settings.stored.addNote = .addNoteDefault
                        settings.stored.openApp = .openAppDefault
                    }
                }
                if let warning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Shortcuts (work from any app)")
            }

            Section("General") {
                Toggle("Open NoteDeck when you log in", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in setLaunchAtLogin(on) }
                if let loginMessage {
                    Text(loginMessage).font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Storage") {
                LabeledContent("Notes are saved in") {
                    Text(dataFolder.path)
                        .font(.caption)
                        .textSelection(.enabled)
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([dataFolder]) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            warning = applyShortcuts()
            refreshLoginMessage()
        }
        .onChange(of: settings.stored) { _, _ in warning = applyShortcuts() }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        let enabled = SMAppService.mainApp.status == .enabled
        guard on != enabled else { return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            loginMessage = "Couldn't change this: \(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
            return
        }
        refreshLoginMessage()
    }

    private func refreshLoginMessage() {
        switch SMAppService.mainApp.status {
        case .requiresApproval:
            loginMessage = "Turn NoteDeck on in System Settings → General → Login Items."
        case .enabled where !Bundle.main.bundlePath.hasPrefix("/Applications"):
            loginMessage = "This copy runs from \(Bundle.main.bundlePath). Move NoteDeck to Applications so login opens the right one."
        default:
            loginMessage = nil
        }
    }
}

/// Click, then press a key combination to record a shortcut.
struct ShortcutField: NSViewRepresentable {
    @Binding var shortcut: Shortcut
    let pause: (Bool) -> Void

    func makeNSView(context: Context) -> RecorderView {
        let view = RecorderView()
        view.shortcut = shortcut
        view.onChange = { shortcut = $0 }
        view.onRecording = pause
        return view
    }

    func updateNSView(_ view: RecorderView, context: Context) {
        if view.shortcut != shortcut { view.shortcut = shortcut }
        view.onChange = { shortcut = $0 }
        view.onRecording = pause
    }
}

final class RecorderView: NSView {
    var shortcut = Shortcut.addNoteDefault { didSet { needsDisplay = true } }
    var onChange: ((Shortcut) -> Void)?
    var onRecording: ((Bool) -> Void)?
    private var recording = false {
        didSet {
            needsDisplay = true
            if recording != oldValue { onRecording?(recording) }
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 170, height: 26) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        recording = true
    }

    override func resignFirstResponder() -> Bool {
        recording = false
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { return super.keyDown(with: event) }
        if Int(event.keyCode) == kVK_Escape {
            recording = false
            return
        }
        if let new = Shortcut(event: event) {
            shortcut = new
            onChange?(new)
            recording = false
            window?.makeFirstResponder(nil)
        } else {
            NSSound.beep()
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if recording, event.type == .keyDown {
            keyDown(with: event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        (recording ? NSColor.controlAccentColor.withAlphaComponent(0.12) : NSColor.controlBackgroundColor).setFill()
        path.fill()
        (recording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        path.lineWidth = recording ? 2 : 1
        path.stroke()

        let text = recording ? "Type shortcut…" : shortcut.display
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: recording ? .regular : .medium),
            .foregroundColor: recording ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let origin = NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2)
        (text as NSString).draw(at: origin, withAttributes: attrs)
    }
}
