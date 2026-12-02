import AppKit
import QuickLookUI
import ServiceManagement
import SwiftUI

@main
enum NoteDeckApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let controller = AppController()
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }
}

/// The main window. It also lets Quick Look preview images from the editor.
final class NoteDeckWindow: NSWindow {
    /// NoteDeck has no visible menu bar of its own, so send shortcuts (⌘C, ⌘V, ⌘B, ⇧⌘L…)
    /// to its menu directly.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = QuickLook.shared
        panel.delegate = QuickLook.shared
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}
}

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var store: NoteStore!
    private var settings: AppSettings!
    private let nav = Navigation()

    private var statusItem: NSStatusItem!
    private let addNoteItem = NSMenuItem(title: "Add Note…", action: nil, keyEquivalent: "")
    private let openAppItem = NSMenuItem(title: "Open App", action: nil, keyEquivalent: "")
    private let countItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    private var mainWindow: NoteDeckWindow?
    private var settingsWindow: NSWindow?
    private var quickAdd: QuickAddPanel?

    // MARK: Startup

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        do {
            store = try NoteStore()
        } catch {
            NSApp.activate()
            NSAlert(error: error).runModal()
            NSApp.terminate(nil)
            return
        }
        settings = AppSettings(url: store.root.appendingPathComponent("settings.json"))
        buildMainMenu()
        buildStatusItem()
        registerShortcuts()
        turnOnLaunchAtLoginOnce()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMain()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        store?.flush()
    }

    /// Open at login is on by default, once NoteDeck runs from the Applications folder.
    private func turnOnLaunchAtLoginOnce() {
        guard !settings.stored.loginConfigured, Bundle.main.bundlePath.hasPrefix("/Applications") else { return }
        try? SMAppService.mainApp.register()
        settings.stored.loginConfigured = true
    }

    // MARK: Menu bar

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "checklist", accessibilityDescription: "NoteDeck")
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = "NoteDeck"

        let menu = NSMenu()
        menu.delegate = self
        addNoteItem.action = #selector(showQuickAdd)
        addNoteItem.target = self
        openAppItem.action = #selector(openMain)
        openAppItem.target = self
        countItem.isEnabled = false
        menu.addItem(addNoteItem)
        menu.addItem(openAppItem)
        menu.addItem(.separator())
        menu.addItem(countItem)
        menu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        menu.addItem(NSMenuItem(title: "Quit NoteDeck", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
        refreshStatusMenu()
    }

    func menuNeedsUpdate(_ menu: NSMenu) { refreshStatusMenu() }

    /// Shows the current shortcuts (greyed out on the right) and the open-item count.
    private func refreshStatusMenu() {
        for (item, shortcut) in [(addNoteItem, settings.stored.addNote), (openAppItem, settings.stored.openApp)] {
            item.keyEquivalent = shortcut.menuKey
            item.keyEquivalentModifierMask = shortcut.flags
        }
        let open = store.openCount
        countItem.title = open == 1 ? "1 open item" : "\(open) open items"
    }

    // MARK: Shortcuts

    @discardableResult
    private func registerShortcuts() -> String? {
        var failed: [String] = []
        if !HotKeys.shared.register(id: 1, shortcut: settings.stored.addNote, handler: { [weak self] in self?.showQuickAdd() }) {
            failed.append("Add Note (\(settings.stored.addNote.display))")
        }
        if !HotKeys.shared.register(id: 2, shortcut: settings.stored.openApp, handler: { [weak self] in self?.openMain() }) {
            failed.append("Open App (\(settings.stored.openApp.display))")
        }
        refreshStatusMenu()
        if settings.stored.addNote == settings.stored.openApp {
            return "Both actions use the same shortcut. Pick a different one for one of them."
        }
        if !failed.isEmpty {
            return "macOS didn't accept \(failed.joined(separator: " and ")). Another app may be using it."
        }
        return nil
    }

    // MARK: Windows

    @objc func showQuickAdd() {
        if quickAdd == nil {
            quickAdd = QuickAddPanel(store: store) { [weak self] noteID in
                guard let self, self.mainWindow?.isVisible == true else { return }
                self.nav.filter = .all
                self.nav.selection = .note(noteID)
            }
        }
        quickAdd?.present()
    }

    @objc func openMain() {
        if mainWindow == nil {
            let window = NoteDeckWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1120, height: 740),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            window.title = "NoteDeck"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.minSize = NSSize(width: 780, height: 480)
            // Opens on top of whatever Space you're on, including full-screen apps.
            // The green button fills the screen instead of making a separate full-screen Space.
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.contentViewController = NSHostingController(
                rootView: ContentView(store: store, nav: nav, newNote: { [weak self] in self?.newNote() }))
            window.setContentSize(NSSize(width: 1120, height: 740))
            if !window.setFrameUsingName("NoteDeckMain") { window.center() }
            window.setFrameAutosaveName("NoteDeckMain")
            mainWindow = window
        }
        if nav.selection == nil {
            if store.openCount > 0 {
                nav.selection = .openItems
            } else if let first = store.notes.first {
                nav.selection = .note(first.id)
            }
        }
        // NoteDeck stays a menu-bar-only app. Switching to a Dock app stopped the
        // menu-bar icon working on full-screen Spaces.
        NSApp.activate()
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func newNote() {
        openMain()
        var label: String?
        if case .label(let l) = nav.filter { label = l }
        if nav.filter == .unlabeled { nav.filter = .all }
        nav.search = ""
        let note = store.newNote(label: label)
        nav.selection = .note(note.id)
        if let first = note.blocks.first { EditorFocus.shared.focus(first.id, caret: .start) }
    }

    @objc func openSettings() {
        if settingsWindow == nil {
            let view = SettingsView(
                settings: settings,
                dataFolder: store.root,
                applyShortcuts: { [weak self] in self?.registerShortcuts() },
                pauseShortcuts: { [weak self] paused in
                    if paused { HotKeys.shared.unregisterAll() } else { self?.registerShortcuts() }
                })
            let host = NSHostingController(rootView: view)
            host.sizingOptions = [.preferredContentSize]
            let window = NSWindow(contentViewController: host)
            window.title = "NoteDeck Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === mainWindow else { return }
        store.flush()
    }

    // MARK: Format menu

    @objc private func formatCheckbox() { EditorCommands.setKind(.checkbox, store: store) }
    @objc private func formatText() { EditorCommands.setKind(.text, store: store) }
    @objc private func formatCode() { EditorCommands.setKind(.code, store: store) }
    @objc private func formatBold() { EditorCommands.toggleBold() }
    @objc private func formatItalic() { EditorCommands.toggleItalic() }
    @objc private func formatUnderline() { EditorCommands.toggleUnderline() }
    @objc private func formatStrikethrough() { EditorCommands.toggleStrikethrough() }

    /// Not shown on screen (NoteDeck is menu-bar only), but it's what makes ⌘C, ⌘V and the
    /// Format shortcuts work.
    private func buildMainMenu() {
        let main = NSMenu()

        func item(_ title: String, _ action: Selector?, _ key: String,
                  _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = target
            return item
        }
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            items.forEach { menu.addItem($0) }
            top.submenu = menu
            main.addItem(top)
        }

        submenu("NoteDeck", [
            item("About NoteDeck", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            item("Settings…", #selector(openSettings), ",", target: self),
            .separator(),
            item("Hide NoteDeck", #selector(NSApplication.hide(_:)), "h"),
            item("Quit NoteDeck", #selector(NSApplication.terminate(_:)), "q"),
        ])
        submenu("File", [
            item("New Note", #selector(newNote), "n", target: self),
            item("Add Note (popup)…", #selector(showQuickAdd), "", target: self),
            .separator(),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])
        submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Delete", #selector(NSText.delete(_:)), ""),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        submenu("Format", [
            item("Checkbox", #selector(formatCheckbox), "l", [.command, .shift], target: self),
            item("Text", #selector(formatText), "t", [.command, .shift], target: self),
            item("Code", #selector(formatCode), "k", [.command, .shift], target: self),
            .separator(),
            item("Bold", #selector(formatBold), "b", target: self),
            item("Italic", #selector(formatItalic), "i", target: self),
            item("Underline", #selector(formatUnderline), "u", target: self),
            item("Strikethrough", #selector(formatStrikethrough), "x", [.command, .shift], target: self),
            .separator(),
            item("Show Fonts", #selector(NSFontManager.orderFrontFontPanel(_:)), "t", target: NSFontManager.shared),
            item("Show Colours", #selector(NSApplication.orderFrontColorPanel(_:)), "c", [.command, .shift]),
        ])
        submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Fill Screen", #selector(NSWindow.performZoom(_:)), "f", [.command, .control]),
        ])
        NSApp.mainMenu = main
    }
}
