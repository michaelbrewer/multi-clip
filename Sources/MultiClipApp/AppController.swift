import AppKit
import Carbon
import Foundation
import MultiClipCore
import SwiftUI

enum ClipFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case text = "Text"
    case images = "Images"
    case files = "Files"
    case pinned = "Pinned"

    var id: String { rawValue }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var items: [ClipItem] = []
    @Published var stats = ClipStats(totalItems: 0, pinnedItems: 0, imageItems: 0, totalBytes: 0)
    @Published var config: MultiClipConfig
    @Published var searchText: String = "" {
        didSet { refresh() }
    }
    @Published var filter: ClipFilter = .all {
        didSet { refresh() }
    }
    @Published var selectedIndex: Int = 0
    @Published var showingSettings: Bool = false
    @Published var isPaused: Bool = false
    @Published var toastMessage: String?
    @Published var focusSearchTrigger: Int = 0

    let paths: MultiClipPaths
    let store: ClipStore
    let monitor: PasteboardMonitor
    private let thumbCache = NSCache<NSString, NSImage>()
    var onDismissPopover: (() -> Void)?
    var onConfigChanged: ((MultiClipConfig) -> Void)?
    var onSetPopoverTransient: ((Bool) -> Void)?

    init(paths: MultiClipPaths = .default) throws {
        self.paths = paths
        let initialConfig = ConfigStore.load(paths: paths)
        self.config = initialConfig
        self.store = try ClipStore(paths: paths)
        self.monitor = PasteboardMonitor(pasteboard: .general, store: store, paths: paths, config: initialConfig)
        self.thumbCache.countLimit = 80

        try? ClipStore.prepareSecureImagesDirectory(at: initialConfig.resolvedImagesURL)

        self.monitor.onChange = { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
        self.monitor.start()
        refresh()
    }

    func refresh() {
        monitor.reloadConfigIfChanged()
        if config != monitor.config {
            config = monitor.config
            onConfigChanged?(config)
        }
        _ = try? store.prune(config: config)
        do {
            let fetched: [ClipItem]
            switch filter {
            case .all:
                fetched = try store.list(limit: 200, search: searchText, includeBlobs: false)
            case .text:
                fetched = try store.list(limit: 200, kinds: [.text, .richText], search: searchText, includeBlobs: false)
            case .images:
                fetched = try store.list(limit: 200, kind: .image, search: searchText, includeBlobs: false)
            case .files:
                fetched = try store.list(limit: 200, kind: .file, search: searchText, includeBlobs: false)
            case .pinned:
                fetched = try store.list(limit: 200, pinnedOnly: true, search: searchText, includeBlobs: false)
            }
            items = fetched
            stats = try store.stats()
            if selectedIndex >= items.count {
                selectedIndex = max(0, items.count - 1)
            }
        } catch {
            showToast("Load failed: \(error.localizedDescription)")
        }
    }

    func saveConfig(_ updated: MultiClipConfig) {
        let validated = updated.validated()
        config = validated
        monitor.updateConfig(validated)
        try? ClipStore.prepareSecureImagesDirectory(at: validated.resolvedImagesURL)
        onConfigChanged?(validated)
        refresh()
    }

    func togglePaused() {
        isPaused.toggle()
        monitor.isPaused = isPaused
        if !isPaused {
            monitor.syncChangeCount()
        }
        onConfigChanged?(config)
        showToast(isPaused ? "Clipboard recording paused" : "Clipboard recording resumed")
    }

    func togglePlainTextDefault() {
        var next = config
        next.plainTextDefault.toggle()
        saveConfig(next)
        showToast(next.plainTextDefault ? "Plain-text default ON" : "Plain-text default OFF (keeping formatting)")
    }

    func select(_ item: ClipItem, mode: PasteMode? = nil, closeAfter: Bool = true) {
        let resolvedMode = mode ?? (config.plainTextDefault ? .plain : .rich)
        var resolvedItem = item
        if resolvedMode == .rich, item.kind == .richText,
           item.rtfData == nil && item.htmlData == nil,
           let full = try? store.item(byId: item.id) {
            resolvedItem = full
        }
        let ok = PasteboardService.write(item: resolvedItem, mode: resolvedMode, to: .general, markInternal: true)
        monitor.syncChangeCount()
        guard ok else {
            showToast("Could not copy item")
            return
        }

        if closeAfter {
            onDismissPopover?()
        } else {
            switch resolvedMode {
            case .filePath: showToast("Copied path")
            case .fileReference: showToast("Copied as file")
            case .rich: showToast("Copied formatted")
            case .plain: showToast("Copied")
            }
        }
    }

    func togglePin(_ item: ClipItem) {
        try? store.setPinned(id: item.id, pinned: !item.pinned)
        refresh()
    }

    func delete(_ item: ClipItem) {
        try? store.delete(id: item.id, imagesDir: config.resolvedImagesURL)
        refresh()
    }

    func clearUnpinned() {
        try? store.clear(includePinned: false, imagesDir: config.resolvedImagesURL)
        refresh()
        showToast("Cleared unpinned items")
    }

    func openImagesFolder() {
        let dir = config.resolvedImagesURL
        try? ClipStore.prepareSecureImagesDirectory(at: dir)
        NSWorkspace.shared.open(dir)
    }

    func revealInFinder(_ path: String) {
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            openImagesFolder()
        }
    }

    func chooseImagesFolder() {
        onSetPopoverTransient?(false)
        defer { onSetPopoverTransient?(true) }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = config.resolvedImagesURL
        panel.prompt = "Select Folder"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            var next = config
            next.imagesDir = url.path
            saveConfig(next)
        }
    }

    func thumbnail(for path: String) -> NSImage? {
        let key = path as NSString
        if let cached = thumbCache.object(forKey: key) {
            return cached
        }
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        let target = NSSize(width: 88, height: 88)
        let scaled = NSImage(size: target)
        scaled.lockFocus()
        let srcSize = image.size
        let aspect = min(target.width / max(srcSize.width, 1), target.height / max(srcSize.height, 1))
        let drawW = srcSize.width * aspect
        let drawH = srcSize.height * aspect
        let rect = NSRect(x: (target.width - drawW) / 2, y: (target.height - drawH) / 2, width: drawW, height: drawH)
        image.draw(in: rect, from: NSRect(origin: .zero, size: srcSize), operation: .copy, fraction: 1.0)
        scaled.unlockFocus()
        thumbCache.setObject(scaled, forKey: key)
        return scaled
    }

    func showToast(_ message: String) {
        toastMessage = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            if self?.toastMessage == message {
                self?.toastMessage = nil
            }
        }
    }
}

final class GlobalHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let callback: () -> Void

    init(keyCode: UInt32, modifiers: UInt32, callback: @escaping () -> Void) {
        self.callback = callback
        register(keyCode: keyCode, modifiers: modifiers)
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    private func register(keyCode: UInt32, modifiers: UInt32) {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let handler: EventHandlerUPP = { _, _, userData in
            guard let userData else { return noErr }
            let instance = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async {
                instance.callback()
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), handler, 1, &eventSpec, selfPtr, &handlerRef)

        let hotKeyID = EventHotKeyID(signature: 0x4D434C50, id: 1) // 'MCLP'
        RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var model: AppModel!
    private var hotKey: GlobalHotKey?
    private var previousApp: NSRunningApplication?
    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        do {
            model = try AppModel()
        } catch {
            let alert = NSAlert()
            alert.messageText = "MultiClip failed to start"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
            return
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusIcon(config: model.config)
        if let button = statusItem.button {
            button.action = #selector(togglePopover)
            button.target = self
        }

        popover = NSPopover()
        popover.contentSize = NSSize(width: 450, height: 540)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: PopoverView(model: model))

        model.onDismissPopover = { [weak self] in
            self?.dismissAndRestoreFocus()
        }
        model.onConfigChanged = { [weak self] cfg in
            self?.updateStatusIcon(config: cfg)
        }
        model.onSetPopoverTransient = { [weak self] transient in
            self?.popover.behavior = transient ? .transient : .applicationDefined
        }

        // Global hotkey: Option + Shift + V (virtual keycode 9 = V)
        hotKey = GlobalHotKey(
            keyCode: UInt32(kVK_ANSI_V),
            modifiers: UInt32(optionKey | shiftKey)
        ) { [weak self] in
            self?.togglePopover()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        removeKeyMonitor()
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                self?.handleKeyDown(event) ?? false
            }
            return handled ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard popover.isShown,
              event.window === popover.contentViewController?.view.window else {
            return false
        }
        if let editor = event.window?.firstResponder as? NSTextView, editor.hasMarkedText() {
            return false
        }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])

        if event.keyCode == 53, modifiers.isEmpty { // Escape
            if model.showingSettings {
                model.showingSettings = false
            } else {
                dismissAndRestoreFocus()
            }
            return true
        }

        guard !model.showingSettings else { return false }

        switch event.keyCode {
        case 125: // Down Arrow
            guard modifiers.isEmpty else { return false }
            if !model.items.isEmpty {
                model.selectedIndex = min(model.selectedIndex + 1, model.items.count - 1)
            }
            return true
        case 126: // Up Arrow
            guard modifiers.isEmpty else { return false }
            if !model.items.isEmpty {
                model.selectedIndex = max(model.selectedIndex - 1, 0)
            }
            return true
        case 36, 76: // Return / Keypad Enter
            guard modifiers.isEmpty || modifiers == .shift else { return false }
            if model.items.indices.contains(model.selectedIndex) {
                let item = model.items[model.selectedIndex]
                let mode: PasteMode? = modifiers.contains(.shift) ? .rich : nil
                model.select(item, mode: mode)
            }
            return true
        default:
            return false
        }
    }

    private func updateStatusIcon(config: MultiClipConfig) {
        guard let button = statusItem.button else { return }
        let symbolName: String
        if model.isPaused {
            symbolName = "pause.circle"
        } else {
            symbolName = config.plainTextDefault ? "doc.on.clipboard.fill" : "doc.on.clipboard"
        }
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "MultiClip")
        img?.isTemplate = true
        button.image = img
        if model.isPaused {
            button.toolTip = "MultiClip (PAUSED · ⌥⇧V)"
        } else {
            button.toolTip = config.plainTextDefault
                ? "MultiClip (Plain-text default ON · ⌥⇧V)"
                : "MultiClip (Keeping formatting · ⌥⇧V)"
        }
    }

    private func dismissAndRestoreFocus() {
        removeKeyMonitor()
        popover.performClose(nil)
        NSApp.hide(nil)
        previousApp?.activate(options: [])
    }

    @objc func togglePopover() {
        if popover.isShown {
            dismissAndRestoreFocus()
            return
        }
        let currentFront = NSWorkspace.shared.frontmostApplication
        if currentFront?.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = currentFront
        }
        model.showingSettings = false
        model.refresh()
        guard let button = statusItem.button else { return }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        installKeyMonitor()
        model.focusSearchTrigger &+= 1
    }
}
