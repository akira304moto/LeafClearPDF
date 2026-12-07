import AppKit
import Combine

/// Pure AppKit Root Application View:
/// 44pt Topbar (Brand + Document Switcher Popup Menu | Dead-Center 300×28 4-Mode Picker | Global Controls)
/// + Full-Height Active Workspace (扫描优化 / 书签编辑 / 结构优化 / 图片提取)
/// + Frosted NSVisualEffectView Global Drag Overlay + Spacious Bottom-Center Toast (Leaf Green `.info` dot!)
@MainActor
final class RootContentNSView: LeafFlippedView {
    private let vm: AppViewModel
    private var cancellables = Set<AnyCancellable>()
    private var syncPending = false
    private var lastActiveMode: AppMode?

    // Topbar
    private let topbar = LeafFlippedView()
    private let leftSlot = LeafFlippedView()
    private let docSwitcherBtn: LeafDocSwitcherButton
    private let modePicker: LeafSegmentedControl<AppMode>
    private let rightSlot = LeafFlippedView()
    private let undoBtn = LeafTactileButton(systemImage: "arrow.uturn.backward", tone: .icon)
    private let redoBtn = LeafTactileButton(systemImage: "arrow.uturn.forward", tone: .icon)
    private let configMenuBtn: LeafActionMenuButton
    private let exportPdfBtn = LeafTactileButton(title: L10n.t("导出 PDF", "Export PDF"), systemImage: "square.and.arrow.down", tone: .prominent, horizontalPadding: 13)
    private let stopExportBtn = LeafTactileButton(title: L10n.t("停止", "Stop"), tone: .danger, horizontalPadding: 12)

    // Workspace host
    private let workspaceHost = LeafFlippedView()
    private let studioView: StudioNSView
    private let bookmarkView: BookmarkEditorNSView
    private let optimizeView: StructureOptimizeNSView
    private let extractView: ImageExtractNSView

    // Frosted drop overlay (hitTest pass-through prevents drag-exit flicker)
    private let dropOverlay = LeafPassThroughVisualEffectView()
    private let dropIconView = NSImageView()
    private let dropTitleLabel = LeafTheme.makeLabel(L10n.t("打开 PDF", "Open PDF"), size: LeafMetrics.fontTitle, weight: .semibold, color: LeafTheme.textPrimary, alignment: .center)
    private var isDropOverlayShown = false

    // Spacious bottom-center Toast
    private let toastPill = LeafFlippedView()
    private let toastDot = LeafFlippedView()
    private let toastLabel = LeafTheme.makeLabel("", size: LeafMetrics.fontBody, weight: .medium, color: LeafTheme.textPrimary)
    private var isToastShown = false

    init(vm: AppViewModel) {
        self.vm = vm
        self.docSwitcherBtn = LeafDocSwitcherButton(vm: vm)
        self.modePicker = LeafSegmentedControl(
            options: AppMode.allCases.map { ($0.localizedTitle, $0) },
            selection: vm.activeMode
        )
        self.configMenuBtn = LeafActionMenuButton(
            title: L10n.t("配置", "Config"),
            systemImage: "slider.horizontal.3",
            horizontalPadding: 10
        ) { [weak vm] in
            guard let vm else { return [] }
            return [
                LeafMenuOption(title: L10n.t("导入扫描配置 JSON…", "Import Scan Config JSON…"), systemImage: "square.and.arrow.down") {
                    vm.importConfigJSON()
                },
                LeafMenuOption(title: L10n.t("导出当前配置 JSON…", "Export Current Config JSON…"), systemImage: "square.and.arrow.up", isDisabled: vm.docInfo == nil) {
                    vm.exportConfigJSON()
                },
                LeafMenuOption(title: L10n.t("模型管理…", "Model Manager…"), systemImage: "cpu") {
                    ModelManagerWindowController.shared.show(relativeTo: NSApp.keyWindow ?? NSApp.mainWindow)
                }
            ]
        }
        self.studioView = StudioNSView(vm: vm)
        self.bookmarkView = BookmarkEditorNSView(vm: vm)
        self.optimizeView = StructureOptimizeNSView(vm: vm)
        self.extractView = ImageExtractNSView(vm: vm)

        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = true
        autoresizingMask = [.width, .height]
        fillColor = LeafTheme.windowBg

        setupLayout()
        wireActions()
        bindViewModel()
        syncAll()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupLayout() {
        // --- Topbar ---
        topbar.translatesAutoresizingMaskIntoConstraints = false
        topbar.fillColor = LeafTheme.surface
        topbar.onLayout = { [weak self] in
            guard let self, LeafLayoutProbe.enabled else { return }
            LeafLayoutProbe.record("topbar_left_slot", for: self.leftSlot)
            LeafLayoutProbe.record("topbar_mode_picker", for: self.modePicker)
            LeafLayoutProbe.record("topbar_right_slot", for: self.rightSlot)
        }

        leftSlot.translatesAutoresizingMaskIntoConstraints = false
        leftSlot.probeID = "topbar_left_slot"

        let appIcon = NSImageView()
        appIcon.image = LeafTheme.appIconImage()
        appIcon.imageScaling = .scaleProportionallyUpOrDown
        appIcon.wantsLayer = true
        appIcon.layer?.cornerRadius = LeafMetrics.radiusControl
        appIcon.layer?.masksToBounds = true
        appIcon.translatesAutoresizingMaskIntoConstraints = false
        appIcon.widthAnchor.constraint(equalToConstant: 26).isActive = true
        appIcon.heightAnchor.constraint(equalToConstant: 26).isActive = true

        let brandLbl = LeafTheme.makeLabel("LeafClear PDF", size: LeafMetrics.fontTitle, weight: .semibold, color: LeafTheme.textPrimary)
        let brandDiv = LeafDivider(axis: .vertical, length: 16)
        let leftStack = NSStackView(views: [appIcon, brandLbl, brandDiv, docSwitcherBtn])
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 8
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        leftSlot.addSubview(leftStack)
        NSLayoutConstraint.activate([
            leftStack.topAnchor.constraint(equalTo: leftSlot.topAnchor),
            leftStack.bottomAnchor.constraint(equalTo: leftSlot.bottomAnchor),
            leftStack.leadingAnchor.constraint(equalTo: leftSlot.leadingAnchor),
            leftStack.trailingAnchor.constraint(equalTo: leftSlot.trailingAnchor)
        ])

        modePicker.probeID = "topbar_mode_picker"

        rightSlot.translatesAutoresizingMaskIntoConstraints = false
        rightSlot.probeID = "topbar_right_slot"

        let undoGroup = NSStackView(views: [undoBtn, redoBtn])
        undoGroup.orientation = .horizontal
        undoGroup.spacing = 4

        let vDiv = LeafDivider(axis: .vertical, length: 16)
        let rightStack = NSStackView(views: [undoGroup, vDiv, configMenuBtn, exportPdfBtn, stopExportBtn])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = 10
        rightStack.translatesAutoresizingMaskIntoConstraints = false
        rightSlot.addSubview(rightStack)
        NSLayoutConstraint.activate([
            rightStack.topAnchor.constraint(equalTo: rightSlot.topAnchor),
            rightStack.bottomAnchor.constraint(equalTo: rightSlot.bottomAnchor),
            rightStack.leadingAnchor.constraint(equalTo: rightSlot.leadingAnchor),
            rightStack.trailingAnchor.constraint(equalTo: rightSlot.trailingAnchor)
        ])

        topbar.addSubview(leftSlot)
        topbar.addSubview(modePicker)
        topbar.addSubview(rightSlot)

        let topbarDivider = LeafDivider(axis: .horizontal)

        // --- Workspace Host (connects directly below topbarDivider for max vertical space) ---
        workspaceHost.translatesAutoresizingMaskIntoConstraints = false
        for v in [studioView, bookmarkView, optimizeView, extractView] {
            workspaceHost.addSubview(v)
            NSLayoutConstraint.activate([
                v.topAnchor.constraint(equalTo: workspaceHost.topAnchor),
                v.leadingAnchor.constraint(equalTo: workspaceHost.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: workspaceHost.trailingAnchor),
                v.bottomAnchor.constraint(equalTo: workspaceHost.bottomAnchor)
            ])
        }

        addSubview(topbar)
        addSubview(topbarDivider)
        addSubview(workspaceHost)

        // --- Frosted Drop Overlay ---
        dropOverlay.translatesAutoresizingMaskIntoConstraints = false
        dropOverlay.material = .hudWindow
        dropOverlay.blendingMode = .withinWindow
        dropOverlay.state = .active
        dropOverlay.alphaValue = 0
        dropOverlay.isHidden = true

        let dropCard = LeafFlippedView()
        dropCard.translatesAutoresizingMaskIntoConstraints = false
        dropCard.fillColor = LeafTheme.cardBg
        dropCard.borderColor = LeafTheme.border
        dropCard.borderWidth = 0.75
        dropCard.cornerRadius = 16

        let iconCircle = LeafFlippedView()
        iconCircle.translatesAutoresizingMaskIntoConstraints = false
        iconCircle.fillColor = LeafTheme.accentSoft
        iconCircle.cornerRadius = 24
        dropIconView.translatesAutoresizingMaskIntoConstraints = false
        dropIconView.contentTintColor = LeafTheme.accent
        iconCircle.addSubview(dropIconView)

        let dropStack = NSStackView(views: [iconCircle, dropTitleLabel])
        dropStack.orientation = .vertical
        dropStack.alignment = .centerX
        dropStack.spacing = 10
        dropStack.translatesAutoresizingMaskIntoConstraints = false
        dropCard.addSubview(dropStack)
        dropOverlay.addSubview(dropCard)
        addSubview(dropOverlay)

        // --- Spacious Bottom-Center Toast ---
        toastPill.translatesAutoresizingMaskIntoConstraints = false
        toastPill.fillColor = LeafTheme.cardBg
        toastPill.borderColor = LeafTheme.border
        toastPill.borderWidth = 0.75
        toastPill.cornerRadius = 19
        toastPill.alphaValue = 0
        toastPill.isHidden = true
        toastPill.wantsLayer = true
        toastPill.onLayout = { [weak self] in
            self?.updateToastShadow()
        }

        toastDot.translatesAutoresizingMaskIntoConstraints = false
        toastDot.cornerRadius = 3.75
        toastLabel.maximumNumberOfLines = 2
        let toastRow = NSStackView(views: [toastDot, toastLabel])
        toastRow.orientation = .horizontal
        toastRow.alignment = .centerY
        toastRow.spacing = 9
        toastRow.translatesAutoresizingMaskIntoConstraints = false
        toastPill.addSubview(toastRow)
        addSubview(toastPill)

        NSLayoutConstraint.activate([
            topbar.topAnchor.constraint(equalTo: topAnchor),
            topbar.leadingAnchor.constraint(equalTo: leadingAnchor),
            topbar.trailingAnchor.constraint(equalTo: trailingAnchor),
            topbar.heightAnchor.constraint(equalToConstant: 44),

            topbarDivider.topAnchor.constraint(equalTo: topbar.bottomAnchor),
            topbarDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            topbarDivider.trailingAnchor.constraint(equalTo: trailingAnchor),

            workspaceHost.topAnchor.constraint(equalTo: topbarDivider.bottomAnchor),
            workspaceHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            workspaceHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            workspaceHost.bottomAnchor.constraint(equalTo: bottomAnchor),

            leftSlot.leadingAnchor.constraint(equalTo: topbar.leadingAnchor, constant: 12),
            leftSlot.centerYAnchor.constraint(equalTo: topbar.centerYAnchor),
            leftSlot.trailingAnchor.constraint(lessThanOrEqualTo: modePicker.leadingAnchor, constant: -10),

            // Mathematically dead-centered 300×28 4-mode picker
            modePicker.centerXAnchor.constraint(equalTo: topbar.centerXAnchor),
            modePicker.centerYAnchor.constraint(equalTo: topbar.centerYAnchor),
            modePicker.widthAnchor.constraint(equalToConstant: L10n.isChinese ? 300 : 340),
            modePicker.heightAnchor.constraint(equalToConstant: LeafMetrics.controlHeightRegular),

            rightSlot.trailingAnchor.constraint(equalTo: topbar.trailingAnchor, constant: -12),
            rightSlot.centerYAnchor.constraint(equalTo: topbar.centerYAnchor),

            // Drop overlay
            dropOverlay.topAnchor.constraint(equalTo: topAnchor),
            dropOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            dropOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            dropOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),

            dropCard.centerXAnchor.constraint(equalTo: dropOverlay.centerXAnchor),
            dropCard.centerYAnchor.constraint(equalTo: dropOverlay.centerYAnchor),
            dropCard.widthAnchor.constraint(equalToConstant: 210),
            dropCard.heightAnchor.constraint(equalToConstant: 124),

            iconCircle.widthAnchor.constraint(equalToConstant: 48),
            iconCircle.heightAnchor.constraint(equalToConstant: 48),
            dropIconView.centerXAnchor.constraint(equalTo: iconCircle.centerXAnchor),
            dropIconView.centerYAnchor.constraint(equalTo: iconCircle.centerYAnchor),
            dropStack.centerXAnchor.constraint(equalTo: dropCard.centerXAnchor),
            dropStack.centerYAnchor.constraint(equalTo: dropCard.centerYAnchor),

            // Toast
            toastPill.centerXAnchor.constraint(equalTo: centerXAnchor),
            toastPill.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -52),
            toastDot.widthAnchor.constraint(equalToConstant: 7.5),
            toastDot.heightAnchor.constraint(equalToConstant: 7.5),
            toastRow.topAnchor.constraint(equalTo: toastPill.topAnchor, constant: 10),
            toastRow.bottomAnchor.constraint(equalTo: toastPill.bottomAnchor, constant: -10),
            toastRow.leadingAnchor.constraint(equalTo: toastPill.leadingAnchor, constant: 18),
            toastRow.trailingAnchor.constraint(equalTo: toastPill.trailingAnchor, constant: -18)
        ])
    }

    private func wireActions() {
        modePicker.onSelectionChange = { [weak self] m in
            self?.window?.makeFirstResponder(nil)
            self?.vm.activeMode = m
        }
        undoBtn.toolTip = L10n.t("撤销 (⌘Z)", "Undo (⌘Z)")
        undoBtn.onClick = { [weak self] in self?.vm.undo() }
        redoBtn.toolTip = L10n.t("重做 (⌘⇧Z / ⌘Y)", "Redo (⌘⇧Z / ⌘Y)")
        redoBtn.onClick = { [weak self] in self?.vm.redo() }
        configMenuBtn.toolTip = L10n.t("导入 / 导出扫描优化配置 JSON", "Import / Export scan config JSON")

        exportPdfBtn.toolTip = L10n.t("导出整本优化后的 PDF (⌘E)", "Export full optimized PDF (⌘E)")
        exportPdfBtn.onClick = { [weak self] in self?.vm.exportStudioPDFDialog(part: false) }
        stopExportBtn.toolTip = L10n.t("停止导出并保存已完成页", "Stop export and save completed pages")
        stopExportBtn.onClick = { [weak self] in self?.vm.cancelStudioExport() }
    }

    private func bindViewModel() {
        vm.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.scheduleSync()
            }
            .store(in: &cancellables)
    }

    private func scheduleSync() {
        guard !syncPending else { return }
        syncPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.syncPending = false
            self.syncAll()
        }
    }

    func syncAll() {
        modePicker.selectedValue = vm.activeMode
        undoBtn.isEnabled = vm.canUndo
        redoBtn.isEnabled = vm.canRedo

        let inScan = (vm.activeMode == .scan)
        exportPdfBtn.isHidden = !inScan || vm.studioRunning
        exportPdfBtn.isEnabled = (vm.docInfo != nil)
        stopExportBtn.isHidden = !inScan || !vm.studioRunning
        if vm.studioRunning {
            stopExportBtn.titleText = vm.studioTotalPages > 0 ? L10n.t("停止 \(vm.studioDonePages)/\(vm.studioTotalPages)", "Stop \(vm.studioDonePages)/\(vm.studioTotalPages)") : L10n.t("停止", "Stop")
        }

        docSwitcherBtn.syncState()

        let modeChanged = (lastActiveMode != vm.activeMode)
        lastActiveMode = vm.activeMode
        studioView.isHidden = (vm.activeMode != .scan)
        bookmarkView.isHidden = (vm.activeMode != .bookmarks)
        optimizeView.isHidden = (vm.activeMode != .optimize)
        extractView.isHidden = (vm.activeMode != .extract)
        if modeChanged {
            window?.makeFirstResponder(nil)
            switch vm.activeMode {
            case .scan:      studioView.syncAllAndChildren()
            case .bookmarks: bookmarkView.syncAll()
            case .optimize:  optimizeView.syncAll()
            case .extract:   extractView.syncAll()
            }
        }

        // Drop overlay (smooth fade, pass-through prevents drag-exit jitter)
        if vm.isDropTargeted {
            dropIconView.image = LeafTheme.symbolImage(vm.dropOverlayIcon, pointSize: 20, weight: .medium)
            dropTitleLabel.stringValue = vm.dropOverlayTitle
        }
        if vm.isDropTargeted != isDropOverlayShown {
            isDropOverlayShown = vm.isDropTargeted
            if vm.isDropTargeted {
                dropOverlay.isHidden = false
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.14
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    dropOverlay.animator().alphaValue = 1.0
                }
            } else {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.12
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                    dropOverlay.animator().alphaValue = 0.0
                }, completionHandler: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, !self.isDropOverlayShown else { return }
                        self.dropOverlay.isHidden = true
                    }
                })
            }
        }

        // Toast (`.info` unified to leaf green `LeafTheme.accent` + smooth fade)
        let shouldShowToast = (vm.toastMessage != nil)
        if let msg = vm.toastMessage {
            toastLabel.stringValue = msg
            switch vm.toastKind {
            case .success, .info: toastDot.fillColor = LeafTheme.accent
            case .warning:        toastDot.fillColor = LeafTheme.amber
            case .error:          toastDot.fillColor = LeafTheme.danger
            }
        }
        if shouldShowToast != isToastShown {
            isToastShown = shouldShowToast
            if shouldShowToast {
                toastPill.isHidden = false
                toastPill.layoutSubtreeIfNeeded()
                updateToastShadow()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.18
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    toastPill.animator().alphaValue = 1.0
                }
            } else {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.16
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                    toastPill.animator().alphaValue = 0.0
                }, completionHandler: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, !self.isToastShown else { return }
                        self.toastPill.isHidden = true
                    }
                })
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateToastShadow()
    }

    private func updateToastShadow() {
        let bounds = toastPill.bounds
        guard bounds.width > 2 && bounds.height > 2 else { return }
        let radius = bounds.height * 0.5
        if abs(toastPill.cornerRadius - radius) > 0.25 {
            toastPill.cornerRadius = radius
        }
        guard let layer = toastPill.layer else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer.masksToBounds = false
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = isDark ? 0.36 : 0.14
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: -3)
        layer.shadowPath = LeafTactileDrawing.safeRoundedRect(bounds, radius: radius)
    }
}

// MARK: - Topbar Document Switcher Popup Menu Button (Next to Logo)

@MainActor
private final class LeafDocSwitcherButton: NSControl {
    private let vm: AppViewModel
    private var displayTitle: String = L10n.t("打开 PDF…", "Open PDF…")
    private var docCount: Int = 0
    private var hasActiveDoc: Bool = false
    private var isHovered = false
    private var isPressed = false
    private var trackingAreaRef: NSTrackingArea?
    private var menuActions: [() -> Void] = []

    override var isFlipped: Bool { true }

    init(vm: AppViewModel) {
        self.vm = vm
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        toolTip = L10n.t("切换或管理已打开的 PDF 文档", "Switch or manage open PDF documents")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingAreaRef { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingAreaRef = t
    }

    func syncState() {
        let newHas = vm.docInfo != nil
        let newCount = vm.sessions.count
        let newTitle = vm.docInfo?.name ?? L10n.t("打开 PDF…", "Open PDF…")
        if newHas != hasActiveDoc || newCount != docCount || newTitle != displayTitle {
            hasActiveDoc = newHas
            docCount = newCount
            displayTitle = newTitle
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    override var intrinsicContentSize: NSSize {
        let font = NSFont.systemFont(ofSize: LeafMetrics.fontCaption, weight: .medium)
        let titleW = ceil((displayTitle as NSString).size(withAttributes: [.font: font]).width)
        if !hasActiveDoc {
            let totalW = max(98, 12 + 11 + 6 + titleW + 12)
            return NSSize(width: totalW, height: LeafMetrics.controlHeightRegular)
        }
        let badgeW: CGFloat = docCount > 1 ? 26 : 0
        let totalW = min(195, max(106, 26 + titleW + badgeW + 22))
        return NSSize(width: totalW, height: LeafMetrics.controlHeightRegular)
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        needsDisplay = true

        if vm.sessions.isEmpty {
            isPressed = false
            needsDisplay = true
            vm.openDocumentDialog()
            return
        }

        menuActions.removeAll()
        let menu = NSMenu()
        menu.autoenablesItems = false

        for session in vm.sessions {
            let sid = session.id
            let isActive = (sid == vm.activeSessionID)
            let item = NSMenuItem(title: session.info.name, action: #selector(handleMenuPick(_:)), keyEquivalent: "")
            item.target = self
            item.tag = menuActions.count
            item.state = isActive ? .on : .off
            menuActions.append { [weak self] in
                self?.vm.switchToSession(sid)
            }
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: L10n.t("打开 PDF…", "Open PDF…"), action: #selector(handleMenuPick(_:)), keyEquivalent: "o")
        openItem.target = self
        openItem.tag = menuActions.count
        openItem.image = LeafTheme.symbolImage("plus", pointSize: 12, weight: .medium)
        menuActions.append { [weak self] in
            self?.vm.openDocumentDialog()
        }
        menu.addItem(openItem)

        if let activeId = vm.activeSessionID {
            let closeItem = NSMenuItem(title: L10n.t("关闭当前文档", "Close Current Document"), action: #selector(handleMenuPick(_:)), keyEquivalent: "w")
            closeItem.target = self
            closeItem.tag = menuActions.count
            closeItem.image = LeafTheme.symbolImage("xmark", pointSize: 11, weight: .medium)
            menuActions.append { [weak self] in
                self?.vm.closeSession(activeId)
            }
            menu.addItem(closeItem)
        }

        if vm.sessions.count > 1, let activeId = vm.activeSessionID {
            let closeOthers = NSMenuItem(title: L10n.t("关闭其他文档", "Close Other Documents"), action: #selector(handleMenuPick(_:)), keyEquivalent: "")
            closeOthers.target = self
            closeOthers.tag = menuActions.count
            menuActions.append { [weak self] in
                guard let self else { return }
                let others = self.vm.sessions.map(\.id).filter { $0 != activeId }
                for id in others { self.vm.closeSession(id) }
            }
            menu.addItem(closeOthers)
        }

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
        isPressed = false
        needsDisplay = true
    }

    @objc private func handleMenuPick(_ sender: NSMenuItem) {
        let idx = sender.tag
        guard idx >= 0 && idx < menuActions.count else { return }
        menuActions[idx]()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 4 && bounds.height > 4 else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            LeafTactileDrawing.drawTactileSurface(
                in: ctx,
                rect: bounds,
                tone: .secondary,
                pressed: isPressed,
                hovered: isHovered
            )

            // Clean centered "+ 打开 PDF…" button when no document is open (no dropdown arrows!)
            if !hasActiveDoc {
                let font = NSFont.systemFont(ofSize: LeafMetrics.fontCaption, weight: .medium)
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: LeafTheme.textPrimary]
                let sz = (displayTitle as NSString).size(withAttributes: attrs)
                let plusImg = LeafTheme.symbolImage("plus", pointSize: 11, weight: .semibold)
                let tintedPlus = plusImg.map { LeafTactileButton.tintedImage($0, color: LeafTheme.accent) }
                let iconW = tintedPlus?.size.width ?? 0
                let totalW = iconW + (iconW > 0 ? 5 : 0) + sz.width
                var curX = round((bounds.width - totalW) * 0.5)
                if let tinted = tintedPlus {
                    let iy = round((bounds.height - tinted.size.height) * 0.5)
                    tinted.draw(in: CGRect(x: curX, y: iy, width: tinted.size.width, height: tinted.size.height), from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                    curX += tinted.size.width + 5
                }
                (displayTitle as NSString).draw(at: CGPoint(x: curX, y: round((bounds.height - sz.height) * 0.5)), withAttributes: attrs)
                return
            }

            // Active document switcher: [ green dot | filename | optional count pill | ⌃⌄ ]
            var curX: CGFloat = 10
            let dotRect = CGRect(x: curX, y: floor((bounds.height - 6) * 0.5), width: 6, height: 6)
            ctx.setFillColor(LeafTheme.accent.cgColor)
            ctx.fillEllipse(in: dotRect)
            curX += 11

            var rightLimit = bounds.width - 9
            if let chev = LeafTheme.symbolImage("chevron.up.chevron.down", pointSize: 9, weight: .semibold) {
                let tinted = LeafTactileButton.tintedImage(chev, color: LeafTheme.textSecondary)
                let cx = round(rightLimit - tinted.size.width)
                let cy = round((bounds.height - tinted.size.height) * 0.5)
                tinted.draw(in: CGRect(x: cx, y: cy, width: tinted.size.width, height: tinted.size.height), from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                rightLimit = cx - 5
            }

            if docCount > 1 {
                let cntStr = "\(docCount)" as NSString
                let cntFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
                let cntAttrs: [NSAttributedString.Key: Any] = [.font: cntFont, .foregroundColor: LeafTheme.accent]
                let cntSz = cntStr.size(withAttributes: cntAttrs)
                let pillW = max(18, ceil(cntSz.width) + 8)
                let pillH: CGFloat = 16
                let pillRect = CGRect(x: rightLimit - pillW, y: floor((bounds.height - pillH) * 0.5), width: pillW, height: pillH)
                let pp = LeafTactileDrawing.safeRoundedRect(pillRect, radius: pillH * 0.5)
                ctx.addPath(pp)
                ctx.setFillColor(LeafTheme.accentSoft.cgColor)
                ctx.fillPath()
                cntStr.draw(at: CGPoint(x: pillRect.minX + floor((pillW - cntSz.width) * 0.5), y: pillRect.minY + floor((pillH - cntSz.height) * 0.5)), withAttributes: cntAttrs)
                rightLimit = pillRect.minX - 5
            }

            let font = NSFont.systemFont(ofSize: LeafMetrics.fontCaption, weight: .medium)
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingMiddle
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: LeafTheme.textPrimary,
                .paragraphStyle: para
            ]
            let sz = (displayTitle as NSString).size(withAttributes: attrs)
            let availW = max(20, rightLimit - curX)
            let textRect = CGRect(x: curX, y: floor((bounds.height - sz.height) * 0.5), width: availW, height: sz.height + 2)
            (displayTitle as NSString).draw(in: textRect, withAttributes: attrs)
        }
    }
}
