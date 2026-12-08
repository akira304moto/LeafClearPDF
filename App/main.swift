import AppKit
import Darwin

/// Native AppKit NSWindow with rock-solid window-wide file drag-and-drop (PDF + JSON config).
final class LeafMainWindow: NSWindow, NSDraggingDestination {
    var onDropEntered: ((String, String) -> Void)?
    var onDropExited: (() -> Void)?
    var onDropURLs: (([URL]) -> Void)?

    private static let legacyFilenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")

    override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        registerForDraggedTypes([.fileURL, Self.legacyFilenamesType])
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown,
           let first = firstResponder,
           (first is NSTextView || first is NSTextField),
           let content = contentView {
            let pt = content.convert(event.locationInWindow, from: nil)
            let hit = content.hitTest(pt)
            let isTextTarget: Bool = {
                var v = hit
                while let cur = v {
                    if cur is NSTextView || cur is NSTextField || cur is LeafTextFieldView {
                        return true
                    }
                    v = cur.superview
                }
                return false
            }()
            if !isTextTarget {
                makeFirstResponder(nil)
            }
        }
        super.sendEvent(event)
    }

    private func extractSupportedURLs(from sender: NSDraggingInfo) -> [URL] {
        let pb = sender.draggingPasteboard
        var urls: [URL] = []
        if let objs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            urls.append(contentsOf: objs.map { $0.standardizedFileURL })
        }
        if urls.isEmpty, let paths = pb.propertyList(forType: Self.legacyFilenamesType) as? [String] {
            urls.append(contentsOf: paths.map { URL(fileURLWithPath: $0).standardizedFileURL })
        }
        if urls.isEmpty, let items = pb.pasteboardItems {
            for item in items {
                if let str = item.string(forType: .fileURL), let u = URL(string: str) {
                    urls.append(u.standardizedFileURL)
                }
            }
        }
        return urls.filter {
            let ext = $0.pathExtension.lowercased()
            return ext == "pdf" || ext == "json"
        }
    }

    private func classify(_ urls: [URL]) -> (title: String, icon: String)? {
        let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
        if !pdfs.isEmpty {
            return (pdfs.count > 1 ? L10n.t("打开 \(pdfs.count) 个 PDF", "Open \(pdfs.count) PDFs") : L10n.t("打开 PDF", "Open PDF"), "doc.badge.plus")
        }
        let jsons = urls.filter { $0.pathExtension.lowercased() == "json" }
        if !jsons.isEmpty {
            return (L10n.t("导入配置", "Import Config"), "slider.horizontal.3")
        }
        return nil
    }

    private var cachedDropMatch: (title: String, icon: String)?
    private var exitWorkItem: DispatchWorkItem?

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        exitWorkItem?.cancel()
        exitWorkItem = nil
        let urls = extractSupportedURLs(from: sender)
        guard let match = classify(urls) else {
            cachedDropMatch = nil
            onDropExited?()
            return []
        }
        cachedDropMatch = match
        onDropEntered?(match.title, match.icon)
        return .copy
    }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        exitWorkItem?.cancel()
        exitWorkItem = nil
        return cachedDropMatch != nil ? .copy : []
    }

    func draggingExited(_ sender: NSDraggingInfo?) {
        exitWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.cachedDropMatch = nil
            self?.onDropExited?()
        }
        exitWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.07, execute: item)
    }

    func draggingEnded(_ sender: NSDraggingInfo) {
        exitWorkItem?.cancel()
        exitWorkItem = nil
        cachedDropMatch = nil
        onDropExited?()
    }

    func wantsPeriodicDraggingUpdates() -> Bool {
        false
    }

    func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        cachedDropMatch != nil || classify(extractSupportedURLs(from: sender)) != nil
    }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        exitWorkItem?.cancel()
        exitWorkItem = nil
        cachedDropMatch = nil
        onDropExited?()
        let urls = extractSupportedURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onDropURLs?(urls)
        return true
    }
}

final class NativeMainWindowController: NSWindowController, NSWindowDelegate {
    let viewModel: AppViewModel
    private var keyDownMonitor: Any?
    private var keyUpMonitor: Any?

    init() {
        let vm = AppViewModel()
        self.viewModel = vm

        let window = LeafMainWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1400, height: 880),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "LeafClear PDF"
        window.minSize = NSSize(width: 1080, height: 680)
        window.center()
        window.setFrameAutosaveName("LeafClearPDFMainWindow")
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = false

        window.onDropEntered = { title, icon in
            Task { @MainActor in
                vm.dropOverlayTitle = title
                vm.dropOverlayIcon = icon
                vm.isDropTargeted = true
            }
        }
        window.onDropExited = {
            Task { @MainActor in
                vm.isDropTargeted = false
            }
        }
        window.onDropURLs = { urls in
            Task { @MainActor in
                for url in urls {
                    if url.pathExtension.lowercased() == "json" {
                        vm.importConfigFromURL(url)
                    } else {
                        vm.openPDF(url: url)
                    }
                }
            }
        }

        let rootView = RootContentNSView(vm: vm)
        rootView.frame = NSRect(x: 0, y: 0, width: 1400, height: 880)
        window.contentView = rootView
        window.initialFirstResponder = nil

        super.init(window: window)
        window.delegate = self
        installKeyboardMonitors()
        DispatchQueue.main.async { [weak window] in
            window?.makeFirstResponder(nil)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    deinit {
        if let m = keyDownMonitor { NSEvent.removeMonitor(m) }
        if let m = keyUpMonitor { NSEvent.removeMonitor(m) }
    }

    func openPDF(url: URL) {
        Task { @MainActor in viewModel.openPDF(url: url) }
    }

    func triggerOpenDialog() {
        Task { @MainActor in viewModel.openDocumentDialog() }
    }

    func triggerExportPrimary() {
        Task { @MainActor in
            guard viewModel.docInfo != nil else { return }
            switch viewModel.activeMode {
            case .scan:
                viewModel.exportStudioPDFDialog()
            case .bookmarks:
                viewModel.saveBookmarksLosslessDialog()
            case .optimize:
                if viewModel.optResult != nil && !viewModel.optRunning {
                    viewModel.saveOptimizedPDFDialog()
                } else {
                    viewModel.runStructureOptimizeDialog()
                }
            case .extract:
                if !viewModel.selectedExtractedPaths.isEmpty && !viewModel.extRunning {
                    viewModel.exportSelectedExtractedImagesDialog()
                } else {
                    viewModel.runImageExtractDialog()
                }
            }
        }
    }

    func triggerExportOCRText() {
        Task { @MainActor in
            guard viewModel.docInfo != nil else { return }
            viewModel.exportOCRTextDialog()
        }
    }

    func triggerCloseTabOrWindow() {
        Task { @MainActor in
            if let activeId = viewModel.activeSessionID {
                viewModel.closeSession(activeId)
            } else {
                window?.performClose(nil)
            }
        }
    }

    func triggerUndo() {
        Task { @MainActor in viewModel.undo() }
    }

    func triggerRedo() {
        Task { @MainActor in viewModel.redo() }
    }

    func triggerSwitchMode(_ mode: AppMode) {
        Task { @MainActor in viewModel.activeMode = mode }
    }

    func triggerSwitchTab(delta: Int) {
        Task { @MainActor in viewModel.switchSessionByOffset(delta) }
    }

    func triggerZoom(_ factor: CGFloat?) {
        Task { @MainActor in
            guard viewModel.activeMode == .scan, viewModel.docInfo != nil else { return }
            if let f = factor {
                viewModel.zoomBy(f)
            } else {
                viewModel.resetZoom()
            }
        }
    }

    func triggerJumpPage() {
        Task { @MainActor in
            guard viewModel.activeMode == .scan, viewModel.docInfo != nil else { return }
            viewModel.jumpText = "\(viewModel.currentPage)"
            viewModel.showJumpPopover = true
        }
    }

    func triggerToggleIAMode() {
        Task { @MainActor in
            guard viewModel.activeMode == .scan, viewModel.docInfo != nil else { return }
            viewModel.toggleIAMode()
        }
    }

    func triggerResetCurrentPage() {
        Task { @MainActor in
            guard viewModel.activeMode == .scan, viewModel.docInfo != nil else { return }
            viewModel.resetCurrentPageParams()
        }
    }

    private func isEditingText() -> Bool {
        guard let responder = window?.firstResponder else { return false }
        return responder is NSTextView || responder is NSTextField
    }

    private func installKeyboardMonitors() {
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.window?.isKeyWindow == true else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            // Control+Tab / Control+Shift+Tab or ⌘⌥← / ⌘⌥→: cycle document tabs
            if (event.keyCode == 48 && (mods == .control || mods == [.control, .shift]))
                || ((event.keyCode == 123 || event.keyCode == 124) && mods == [.command, .option]) {
                if Thread.isMainThread {
                    let delta: Int = (event.keyCode == 48)
                        ? (mods.contains(.shift) ? -1 : 1)
                        : (event.keyCode == 123 ? -1 : 1)
                    let handled = MainActor.assumeIsolated { () -> Bool in
                        guard self.viewModel.sessions.count > 1 else { return false }
                        self.viewModel.switchSessionByOffset(delta)
                        return true
                    }
                    if handled { return nil }
                }
            }

            // Esc: exit drawing mode, dismiss jump popover, or let active text field cancel cleanly
            if event.keyCode == 53 {
                if self.isEditingText() {
                    return event
                }
                var handled = false
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        if self.viewModel.drawMode != .none {
                            self.viewModel.drawMode = .none
                            handled = true
                        } else if self.viewModel.showJumpPopover {
                            self.viewModel.showJumpPopover = false
                            handled = true
                        } else if self.viewModel.editingBookmarkID != nil {
                            self.viewModel.editingBookmarkID = nil
                            handled = true
                        }
                    }
                }
                if handled { return nil }
            }

            if self.isEditingText() {
                return event
            }

            // Enter: finish active drawing mode OR begin inline edit in Bookmark Editor mode
            if (event.keyCode == 36 || event.keyCode == 76) && mods.isEmpty {
                var handled = false
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        if self.viewModel.drawMode != .none {
                            self.viewModel.drawMode = .none
                            handled = true
                        } else if self.viewModel.activeMode == .bookmarks && !self.viewModel.selectedBookmarkIDs.isEmpty {
                            self.viewModel.beginEditingSelectedBookmark()
                            handled = true
                        }
                    }
                }
                if handled { return nil }
            }

            // Spacebar: hold to compare original in Scan Studio only
            if event.keyCode == 49 && mods.isEmpty {
                if Thread.isMainThread {
                    let handled = MainActor.assumeIsolated { () -> Bool in
                        guard self.viewModel.activeMode == .scan && self.viewModel.docInfo != nil else { return false }
                        if !event.isARepeat && !self.viewModel.compareOriginal {
                            self.viewModel.compareOriginal = true
                            self.viewModel.refreshPreview()
                        }
                        return true
                    }
                    if handled { return nil }
                }
            }

            // Single-key tool shortcut in Scan Studio: C toggles page crop mode
            if mods.isEmpty, event.charactersIgnoringModifiers?.lowercased() == "c" {
                if Thread.isMainThread {
                    let handled = MainActor.assumeIsolated { () -> Bool in
                        guard self.viewModel.activeMode == .scan && self.viewModel.docInfo != nil else { return false }
                        self.viewModel.drawMode = (self.viewModel.drawMode == .crop) ? .none : .crop
                        return true
                    }
                    if handled { return nil }
                }
            }

            // Delete / Backspace: delete selected polygon region on canvas first, else clear crop box OR delete selected bookmarks
            if (event.keyCode == 51 || event.keyCode == 117) && mods.isEmpty {
                if let canvas = self.window?.firstResponder as? StageCanvasNSView, canvas.hasSelectedRegion {
                    return event
                }
                if Thread.isMainThread {
                    let handled = MainActor.assumeIsolated { () -> Bool in
                        if self.viewModel.activeMode == .scan && self.viewModel.activeOptions.crop != nil {
                            self.viewModel.setCrop(nil)
                            return true
                        } else if self.viewModel.activeMode == .bookmarks && !self.viewModel.selectedBookmarkIDs.isEmpty {
                            self.viewModel.deleteSelectedBookmarks()
                            return true
                        }
                        return false
                    }
                    if handled { return nil }
                }
            }

            // Tab / Shift+Tab: indent / outdent selected bookmarks in Bookmark Editor
            if event.keyCode == 48 && (mods.isEmpty || mods == .shift) {
                if Thread.isMainThread {
                    let handled = MainActor.assumeIsolated { () -> Bool in
                        if self.viewModel.activeMode == .bookmarks && !self.viewModel.selectedBookmarkIDs.isEmpty {
                            self.viewModel.adjustBookmarkLevel(delta: mods == .shift ? -1 : 1)
                            return true
                        }
                        return false
                    }
                    if handled { return nil }
                }
            }

            // Arrow / PageUp / PageDown / Home / End navigation
            if mods.isEmpty {
                let code = event.keyCode
                if [126, 125, 123, 124, 116, 121, 115, 119].contains(code), Thread.isMainThread {
                    let handled = MainActor.assumeIsolated { () -> Bool in
                        switch code {
                        case 126: // Up
                            if self.viewModel.activeMode == .bookmarks && !self.viewModel.bookmarks.isEmpty {
                                self.viewModel.moveBookmarkSelection(delta: -1)
                                return true
                            } else if self.viewModel.activeMode == .scan && self.viewModel.docInfo != nil {
                                self.viewModel.stepPage(-1)
                                return true
                            }
                        case 125: // Down
                            if self.viewModel.activeMode == .bookmarks && !self.viewModel.bookmarks.isEmpty {
                                self.viewModel.moveBookmarkSelection(delta: 1)
                                return true
                            } else if self.viewModel.activeMode == .scan && self.viewModel.docInfo != nil {
                                self.viewModel.stepPage(1)
                                return true
                            }
                        case 123, 116: // Left / PageUp
                            if self.viewModel.activeMode == .scan && self.viewModel.docInfo != nil {
                                self.viewModel.stepPage(-1)
                                return true
                            }
                        case 124, 121: // Right / PageDown
                            if self.viewModel.activeMode == .scan && self.viewModel.docInfo != nil {
                                self.viewModel.stepPage(1)
                                return true
                            }
                        case 115: // Home
                            if self.viewModel.activeMode == .scan && self.viewModel.docInfo != nil {
                                self.viewModel.goToPage(1)
                                return true
                            }
                        case 119: // End
                            if self.viewModel.activeMode == .scan, let total = self.viewModel.docInfo?.pageCount {
                                self.viewModel.goToPage(total)
                                return true
                            }
                        default:
                            break
                        }
                        return false
                    }
                    if handled { return nil }
                }
            }

            // Command shortcuts: explicit ⌘1–⌘4 mode switching (guaranteed regardless of AppKit focus) + context overrides
            if mods == .command, let chars = event.charactersIgnoringModifiers?.lowercased() {
                switch chars {
                case "1":
                    Task { @MainActor in self.viewModel.activeMode = .scan }
                    return nil
                case "2":
                    Task { @MainActor in self.viewModel.activeMode = .bookmarks }
                    return nil
                case "3":
                    Task { @MainActor in self.viewModel.activeMode = .optimize }
                    return nil
                case "4":
                    Task { @MainActor in self.viewModel.activeMode = .extract }
                    return nil
                case "a":
                    if Thread.isMainThread {
                        let handled = MainActor.assumeIsolated { () -> Bool in
                            if self.viewModel.activeMode == .scan && self.viewModel.sidebarTab == .thumbs && self.viewModel.docInfo != nil {
                                self.viewModel.selectAllPages()
                                return true
                            } else if self.viewModel.activeMode == .bookmarks {
                                self.viewModel.selectAllBookmarks()
                                return true
                            }
                            return false
                        }
                        if handled { return nil }
                    }
                case "y":
                    Task { @MainActor in self.viewModel.redo() }
                    return nil
                case "c":
                    if Thread.isMainThread {
                        let handled = MainActor.assumeIsolated { () -> Bool in
                            if self.viewModel.activeMode == .bookmarks && !self.viewModel.selectedBookmarkIDs.isEmpty {
                                self.viewModel.copySelectedBookmarks()
                                return true
                            }
                            return false
                        }
                        if handled { return nil }
                    }
                case "x":
                    if Thread.isMainThread {
                        let handled = MainActor.assumeIsolated { () -> Bool in
                            if self.viewModel.activeMode == .bookmarks && !self.viewModel.selectedBookmarkIDs.isEmpty {
                                self.viewModel.cutSelectedBookmarks()
                                return true
                            }
                            return false
                        }
                        if handled { return nil }
                    }
                case "v":
                    if Thread.isMainThread {
                        let handled = MainActor.assumeIsolated { () -> Bool in
                            if self.viewModel.activeMode == .bookmarks {
                                self.viewModel.pasteBookmarks()
                                return true
                            }
                            return false
                        }
                        if handled { return nil }
                    }
                default:
                    break
                }
            }

            return event
        }

        keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 49 {
                Task { @MainActor in
                    if self.viewModel.compareOriginal {
                        self.viewModel.compareOriginal = false
                        self.viewModel.refreshPreview()
                    }
                }
            }
            return event
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        Task { @MainActor in
            if viewModel.compareOriginal {
                viewModel.compareOriginal = false
                viewModel.refreshPreview()
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindow: NativeMainWindowController?
    private var queuedOpenURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMenus()
        let controller = NativeMainWindowController()
        self.mainWindow = controller
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)

        // Pre-warm Metal pipelines + CoreML PP-DocLayoutV4 model in background so first use never stalls
        HardwareAccel.warmUpInBackground()
        VisionIntelligence.warmUpInBackground()

        if !queuedOpenURLs.isEmpty {
            let urls = queuedOpenURLs
            queuedOpenURLs.removeAll()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                for url in urls {
                    controller.openPDF(url: url)
                }
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let supported = urls.filter {
            let ext = $0.pathExtension.lowercased()
            return ext == "pdf" || ext == "json"
        }
        guard !supported.isEmpty else { return }
        if let win = mainWindow {
            for url in supported {
                win.openPDF(url: url)
            }
        } else {
            queuedOpenURLs.append(contentsOf: supported)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        let tmp = FileManager.default.temporaryDirectory
        try? FileManager.default.removeItem(at: tmp.appendingPathComponent("LeafClearPDF-extract", isDirectory: true))
        try? FileManager.default.removeItem(at: tmp.appendingPathComponent("LeafClearPDF-opt", isDirectory: true))
    }

    @objc private func openModelManagerAction(_ sender: Any?) {
        let parent = self.mainWindow?.window
        Task { @MainActor in ModelManagerWindowController.shared.show(relativeTo: parent) }
    }
    @objc private func openDocumentAction(_ sender: Any?) { mainWindow?.triggerOpenDialog() }
    @objc private func exportPrimaryAction(_ sender: Any?) { mainWindow?.triggerExportPrimary() }
    @objc private func exportOCRTextAction(_ sender: Any?) { mainWindow?.triggerExportOCRText() }
    @objc private func closeTabOrWindowAction(_ sender: Any?) {
        if let keyWin = NSApp.keyWindow, keyWin !== mainWindow?.window {
            keyWin.performClose(sender)
            return
        }
        mainWindow?.triggerCloseTabOrWindow()
    }
    @objc private func undoAction(_ sender: Any?) { mainWindow?.triggerUndo() }
    @objc private func redoAction(_ sender: Any?) { mainWindow?.triggerRedo() }
    @objc private func switchScanMode(_ sender: Any?) { mainWindow?.triggerSwitchMode(.scan) }
    @objc private func switchBookmarksMode(_ sender: Any?) { mainWindow?.triggerSwitchMode(.bookmarks) }
    @objc private func switchOptimizeMode(_ sender: Any?) { mainWindow?.triggerSwitchMode(.optimize) }
    @objc private func switchExtractMode(_ sender: Any?) { mainWindow?.triggerSwitchMode(.extract) }
    @objc private func previousTabAction(_ sender: Any?) { mainWindow?.triggerSwitchTab(delta: -1) }
    @objc private func nextTabAction(_ sender: Any?) { mainWindow?.triggerSwitchTab(delta: 1) }
    @objc private func zoomInAction(_ sender: Any?) { mainWindow?.triggerZoom(1.2) }
    @objc private func zoomOutAction(_ sender: Any?) { mainWindow?.triggerZoom(1.0 / 1.2) }
    @objc private func zoomResetAction(_ sender: Any?) { mainWindow?.triggerZoom(nil) }
    @objc private func jumpPageAction(_ sender: Any?) { mainWindow?.triggerJumpPage() }
    @objc private func toggleIAModeAction(_ sender: Any?) { mainWindow?.triggerToggleIAMode() }
    @objc private func resetCurrentPageAction(_ sender: Any?) { mainWindow?.triggerResetCurrentPage() }

    private func setupMenus() {
        let mainMenu = NSMenu()

        // App Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L10n.t("关于 LeafClear PDF", "About LeafClear PDF"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let modelMgrItem = NSMenuItem(title: L10n.t("模型管理…", "Model Manager…"), action: #selector(openModelManagerAction(_:)), keyEquivalent: ",")
        modelMgrItem.target = self
        appMenu.addItem(modelMgrItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L10n.t("退出 LeafClear PDF", "Quit LeafClear PDF"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // File Menu
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: L10n.t("文件", "File"))
        let openItem = NSMenuItem(title: L10n.t("打开 PDF…", "Open PDF…"), action: #selector(openDocumentAction(_:)), keyEquivalent: "o")
        openItem.target = self
        fileMenu.addItem(openItem)

        let exportItem = NSMenuItem(title: L10n.t("导出当前文档…", "Export Document…"), action: #selector(exportPrimaryAction(_:)), keyEquivalent: "e")
        exportItem.target = self
        fileMenu.addItem(exportItem)

        let ocrTextItem = NSMenuItem(title: L10n.t("导出全部 OCR 文本…", "Export All OCR Text…"), action: #selector(exportOCRTextAction(_:)), keyEquivalent: "T")
        ocrTextItem.keyEquivalentModifierMask = [.command, .shift]
        ocrTextItem.target = self
        fileMenu.addItem(ocrTextItem)

        fileMenu.addItem(.separator())
        let closeItem = NSMenuItem(title: L10n.t("关闭标签 / 窗口", "Close Document / Window"), action: #selector(closeTabOrWindowAction(_:)), keyEquivalent: "w")
        closeItem.target = self
        fileMenu.addItem(closeItem)
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Edit Menu
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: L10n.t("编辑", "Edit"))
        let undoItem = NSMenuItem(title: L10n.t("撤销", "Undo"), action: #selector(undoAction(_:)), keyEquivalent: "z")
        undoItem.target = self
        editMenu.addItem(undoItem)
        let redoItem = NSMenuItem(title: L10n.t("重做", "Redo"), action: #selector(redoAction(_:)), keyEquivalent: "Z")
        redoItem.target = self
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L10n.t("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L10n.t("拷贝", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L10n.t("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L10n.t("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // View & Navigation Menu
        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: L10n.t("视图", "View"))
        for (title, sel, key) in [
            (L10n.t("扫描优化", "Scan"), #selector(switchScanMode(_:)), "1"),
            (L10n.t("书签编辑", "Bookmarks"), #selector(switchBookmarksMode(_:)), "2"),
            (L10n.t("结构优化", "Optimize"), #selector(switchOptimizeMode(_:)), "3"),
            (L10n.t("图片提取", "Extract"), #selector(switchExtractMode(_:)), "4")
        ] {
            let item = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            item.target = self
            viewMenu.addItem(item)
        }
        viewMenu.addItem(.separator())
        let prevTab = NSMenuItem(title: L10n.t("上一个标签页", "Previous Document"), action: #selector(previousTabAction(_:)), keyEquivalent: "[")
        prevTab.keyEquivalentModifierMask = [.command, .shift]
        prevTab.target = self
        viewMenu.addItem(prevTab)
        let nextTab = NSMenuItem(title: L10n.t("下一个标签页", "Next Document"), action: #selector(nextTabAction(_:)), keyEquivalent: "]")
        nextTab.keyEquivalentModifierMask = [.command, .shift]
        nextTab.target = self
        viewMenu.addItem(nextTab)
        viewMenu.addItem(.separator())
        let zoomIn = NSMenuItem(title: L10n.t("放大画布", "Zoom In"), action: #selector(zoomInAction(_:)), keyEquivalent: "=")
        zoomIn.target = self
        viewMenu.addItem(zoomIn)
        let zoomOut = NSMenuItem(title: L10n.t("缩小画布", "Zoom Out"), action: #selector(zoomOutAction(_:)), keyEquivalent: "-")
        zoomOut.target = self
        viewMenu.addItem(zoomOut)
        let zoomReset = NSMenuItem(title: L10n.t("适应窗口", "Zoom to Fit"), action: #selector(zoomResetAction(_:)), keyEquivalent: "0")
        zoomReset.target = self
        viewMenu.addItem(zoomReset)
        viewMenu.addItem(.separator())
        let jumpItem = NSMenuItem(title: L10n.t("跳转到指定页…", "Go to Page…"), action: #selector(jumpPageAction(_:)), keyEquivalent: "g")
        jumpItem.target = self
        viewMenu.addItem(jumpItem)
        let iaItem = NSMenuItem(title: L10n.t("锁定 / 解除 IA 模式", "Toggle IA Mode"), action: #selector(toggleIAModeAction(_:)), keyEquivalent: "i")
        iaItem.target = self
        viewMenu.addItem(iaItem)
        let resetPageItem = NSMenuItem(title: L10n.t("重置当前页参数", "Reset Current Page"), action: #selector(resetCurrentPageAction(_:)), keyEquivalent: "r")
        resetPageItem.keyEquivalentModifierMask = [.command, .option]
        resetPageItem.target = self
        viewMenu.addItem(resetPageItem)
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        NSApp.mainMenu = mainMenu
    }
}

signal(SIGPIPE, SIG_IGN)
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
