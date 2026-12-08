import AppKit
import Combine

/// Pure AppKit View 1: 扫描优化三栏工作台
/// 左栏：StudioSidebarNSView ｜ 零抖动屏幕坐标分割线 ｜ 中栏：StageCanvasNSView + 38pt 底栏 ｜ 右栏：StudioInspectorNSView
@MainActor
final class StudioNSView: LeafFlippedView, NSPopoverDelegate {
    private let vm: AppViewModel
    private var cancellables = Set<AnyCancellable>()
    private var syncPending = false

    private let sidebarView: StudioSidebarNSView
    private var sidebarWidthConstraint: NSLayoutConstraint!
    private let splitterView: LeafSplitterView
    private let stageColumn = LeafFlippedView()
    private let stageHost = LeafFlippedView()
    let canvasView = StageCanvasNSView()
    private let emptyStage = LeafFlippedView()
    private let drawBanner = LeafFloatingPillView()
    private let drawBannerIcon = NSImageView()
    private let drawBannerLabel = LeafTheme.makeLabel("", size: LeafMetrics.fontCaption, weight: .medium, color: LeafTheme.textPrimary)
    private let renderingSpinner = NSProgressIndicator()
    private let bottomDivider = LeafDivider(axis: .horizontal)
    private let bottomBar = LeafFlippedView()

    // Bottom bar controls
    private let pageJumperCapsule = LeafConnectedCapsuleView(equalWidthSegments: false)
    private let zoomBtn = LeafTactileButton(title: "100%", tone: .secondary, height: LeafMetrics.controlHeightRegular, horizontalPadding: 6)
    private let compareBtn: LeafMomentaryCompareButton
    private let dimLabel = LeafTheme.makeLabel("", size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary, monospacedDigits: true, alignment: .right)
    private var bottomJumpPopover: NSPopover?

    private let rightDivider = LeafDivider(axis: .vertical)
    private let inspectorView: StudioInspectorNSView

    private var lastSyncedZoom: CGFloat = 1.0
    private var lastSyncedPan: CGSize = .zero
    private var lastSyncedDocId: String? = nil
    private var lastSyncedPage: Int = 0
    private var lastSyncedJumperSig = ""

    init(vm: AppViewModel) {
        self.vm = vm
        self.sidebarView = StudioSidebarNSView(vm: vm)
        self.splitterView = LeafSplitterView()
        self.inspectorView = StudioInspectorNSView(vm: vm)
        self.compareBtn = LeafMomentaryCompareButton { holding in
            if vm.compareOriginal != holding {
                vm.compareOriginal = holding
                vm.refreshPreview()
            }
        }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        setupLayout()
        wireCanvasAndSplitter()
        bindViewModel()
        syncAll()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupLayout() {
        addSubview(sidebarView)
        addSubview(splitterView)
        addSubview(stageColumn)
        addSubview(rightDivider)
        addSubview(inspectorView)

        stageColumn.translatesAutoresizingMaskIntoConstraints = false
        stageHost.translatesAutoresizingMaskIntoConstraints = false
        canvasView.translatesAutoresizingMaskIntoConstraints = false
        canvasView.wantsLayer = true
        canvasView.layer?.masksToBounds = true

        stageHost.addSubview(canvasView)
        stageHost.addSubview(emptyStage)
        stageHost.addSubview(drawBanner)
        stageHost.addSubview(renderingSpinner)

        stageColumn.addSubview(stageHost)
        stageColumn.addSubview(bottomDivider)
        stageColumn.addSubview(bottomBar)

        sidebarWidthConstraint = sidebarView.widthAnchor.constraint(equalToConstant: vm.sidebarWidth)

        NSLayoutConstraint.activate([
            sidebarView.topAnchor.constraint(equalTo: topAnchor),
            sidebarView.leadingAnchor.constraint(equalTo: leadingAnchor),
            sidebarView.bottomAnchor.constraint(equalTo: bottomAnchor),
            sidebarWidthConstraint,

            splitterView.topAnchor.constraint(equalTo: topAnchor),
            splitterView.leadingAnchor.constraint(equalTo: sidebarView.trailingAnchor),
            splitterView.bottomAnchor.constraint(equalTo: bottomAnchor),
            splitterView.widthAnchor.constraint(equalToConstant: 1),

            stageColumn.topAnchor.constraint(equalTo: topAnchor),
            stageColumn.leadingAnchor.constraint(equalTo: splitterView.trailingAnchor),
            stageColumn.trailingAnchor.constraint(equalTo: rightDivider.leadingAnchor),
            stageColumn.bottomAnchor.constraint(equalTo: bottomAnchor),

            rightDivider.topAnchor.constraint(equalTo: topAnchor),
            rightDivider.trailingAnchor.constraint(equalTo: inspectorView.leadingAnchor),
            rightDivider.bottomAnchor.constraint(equalTo: bottomAnchor),

            inspectorView.topAnchor.constraint(equalTo: topAnchor),
            inspectorView.trailingAnchor.constraint(equalTo: trailingAnchor),
            inspectorView.bottomAnchor.constraint(equalTo: bottomAnchor),
            inspectorView.widthAnchor.constraint(equalToConstant: 320),

            stageHost.topAnchor.constraint(equalTo: stageColumn.topAnchor),
            stageHost.leadingAnchor.constraint(equalTo: stageColumn.leadingAnchor),
            stageHost.trailingAnchor.constraint(equalTo: stageColumn.trailingAnchor),
            stageHost.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor),

            canvasView.topAnchor.constraint(equalTo: stageHost.topAnchor),
            canvasView.leadingAnchor.constraint(equalTo: stageHost.leadingAnchor),
            canvasView.trailingAnchor.constraint(equalTo: stageHost.trailingAnchor),
            canvasView.bottomAnchor.constraint(equalTo: stageHost.bottomAnchor),

            emptyStage.topAnchor.constraint(equalTo: stageHost.topAnchor),
            emptyStage.leadingAnchor.constraint(equalTo: stageHost.leadingAnchor),
            emptyStage.trailingAnchor.constraint(equalTo: stageHost.trailingAnchor),
            emptyStage.bottomAnchor.constraint(equalTo: stageHost.bottomAnchor),

            bottomDivider.leadingAnchor.constraint(equalTo: stageColumn.leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: stageColumn.trailingAnchor),
            bottomDivider.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: stageColumn.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: stageColumn.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: stageColumn.bottomAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 38)
        ])

        setupEmptyDropStage()
        setupDrawBanner()
        setupBottomBar()

        renderingSpinner.style = .spinning
        renderingSpinner.controlSize = .regular
        renderingSpinner.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            renderingSpinner.centerXAnchor.constraint(equalTo: stageHost.centerXAnchor),
            renderingSpinner.centerYAnchor.constraint(equalTo: stageHost.centerYAnchor)
        ])
    }

    private func setupEmptyDropStage() {
        emptyStage.translatesAutoresizingMaskIntoConstraints = false
        emptyStage.fillColor = LeafTheme.stageBg

        let card = LeafFlippedView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.fillColor = LeafTheme.cardBg
        card.borderColor = LeafTheme.border
        card.borderWidth = 1.0
        card.cornerRadius = 16

        let emptyState = LeafEmptyStateView(
            style: .regular,
            customImage: LeafTheme.appIconImage(),
            title: L10n.t("拖入 PDF 或点击打开", "Drop PDF Here or Click to Open"),
            subtitle: L10n.t("原分辨率本地处理 · 滚轮缩放 · 空格对比原图", "Native local processing · Scroll to zoom · Hold Space to compare"),
            actionTitle: L10n.t("选择 PDF 文件…", "Choose PDF File…"),
            actionSymbol: "doc.badge.plus",
            actionTone: .prominent
        ) { [weak self] in
            self?.vm.openDocumentDialog()
        }
        card.addSubview(emptyState)
        emptyStage.addSubview(card)

        NSLayoutConstraint.activate([
            emptyState.topAnchor.constraint(equalTo: card.topAnchor, constant: 24),
            emptyState.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            emptyState.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            emptyState.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),

            card.widthAnchor.constraint(greaterThanOrEqualToConstant: 440),
            card.centerXAnchor.constraint(equalTo: emptyStage.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: emptyStage.centerYAnchor, constant: -6)
        ])
    }

    private func setupDrawBanner() {
        drawBanner.translatesAutoresizingMaskIntoConstraints = false
        drawBanner.fillColor = LeafTheme.cardBg
        drawBanner.borderColor = LeafTheme.border
        drawBanner.borderWidth = 0.75

        drawBannerIcon.translatesAutoresizingMaskIntoConstraints = false
        let doneBtn = LeafTactileButton(title: L10n.t("确定", "Done"), tone: .prominent, height: 24, horizontalPadding: 12) { [weak self] in
            self?.vm.drawMode = .none
        }
        let row = NSStackView(views: [drawBannerIcon, drawBannerLabel, doneBtn])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        drawBanner.addSubview(row)

        let pad = LeafFloatingPillView.shadowInset
        NSLayoutConstraint.activate([
            drawBanner.topAnchor.constraint(equalTo: stageHost.topAnchor, constant: 12 - pad),
            drawBanner.centerXAnchor.constraint(equalTo: stageHost.centerXAnchor),
            row.topAnchor.constraint(equalTo: drawBanner.topAnchor, constant: pad + 6),
            row.bottomAnchor.constraint(equalTo: drawBanner.bottomAnchor, constant: -(pad + 6)),
            row.leadingAnchor.constraint(equalTo: drawBanner.leadingAnchor, constant: pad + 14),
            row.trailingAnchor.constraint(equalTo: drawBanner.trailingAnchor, constant: -(pad + 10))
        ])
    }

    private func setupBottomBar() {
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.fillColor = LeafTheme.surface

        pageJumperCapsule.heightAnchor.constraint(equalToConstant: LeafMetrics.controlHeightRegular).isActive = true

        zoomBtn.fixedWidth = 48
        zoomBtn.monospacedDigits = true
        zoomBtn.onClick = { [weak self] in self?.vm.resetZoom() }
        compareBtn.probeID = "topbar_compare_btn"
        compareBtn.toolTip = L10n.t("悬停或按住对比原图（也可按住空格键），移开或松开恢复处理效果", "Hover or hold to compare original (or hold Spacebar)")

        bottomBar.addSubview(pageJumperCapsule)
        bottomBar.addSubview(zoomBtn)
        bottomBar.addSubview(compareBtn)
        bottomBar.addSubview(dimLabel)

        NSLayoutConstraint.activate([
            pageJumperCapsule.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 12),
            pageJumperCapsule.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),

            zoomBtn.leadingAnchor.constraint(equalTo: pageJumperCapsule.trailingAnchor, constant: 8),
            zoomBtn.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),

            compareBtn.centerXAnchor.constraint(equalTo: bottomBar.centerXAnchor),
            compareBtn.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),

            dimLabel.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -12),
            dimLabel.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            dimLabel.leadingAnchor.constraint(greaterThanOrEqualTo: compareBtn.trailingAnchor, constant: 8)
        ])
    }

    private func wireCanvasAndSplitter() {
        // Zero-jitter screen-coordinate sidebar splitter!
        splitterView.onDragWidth = { [weak self] newW in
            guard let self else { return }
            self.sidebarWidthConstraint.constant = newW
            self.vm.sidebarWidth = newW
        }
        splitterView.onResetWidth = { [weak self] in
            guard let self else { return }
            self.sidebarWidthConstraint.constant = 248
            self.vm.sidebarWidth = 248
        }
        splitterView.currentWidthProvider = { [weak self] in
            self?.sidebarWidthConstraint.constant ?? 248
        }

        canvasView.onZoomPanChanged = { [weak self] z, p in
            guard let self else { return }
            self.lastSyncedZoom = z
            self.lastSyncedPan = p
            DispatchQueue.main.async {
                if abs(self.vm.zoomScale - z) > 0.0001 { self.vm.zoomScale = z }
                if abs(self.vm.panOffset.width - p.width) > 0.05 || abs(self.vm.panOffset.height - p.height) > 0.05 {
                    self.vm.panOffset = p
                }
            }
        }
        canvasView.onCommitCrop = { [weak self] rect in
            self?.vm.setCrop(rect)
            self?.vm.drawMode = .none
        }
        canvasView.onAddRegion = { [weak self] rect in
            self?.vm.addProtectedRegion(rect)
        }
        canvasView.onUpdateRegion = { [weak self] idx, rect in
            self?.vm.updateProtectedRegion(at: idx, rect: rect)
        }
        canvasView.onDeleteRegion = { [weak self] idx in
            self?.vm.removeProtectedRegion(at: idx)
        }
    }

    private func showBottomJumpPopover() {
        guard let total = vm.docInfo?.pageCount, total > 0 else { return }
        if let existing = bottomJumpPopover, existing.isShown {
            existing.close()
            vm.showJumpPopover = false
            return
        }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.delegate = self
        let vc = NSViewController()
        let root = LeafFlippedView()
        root.translatesAutoresizingMaskIntoConstraints = false

        let field = LeafTextFieldView(placeholder: "1-\(total)", text: "\(vm.currentPage)")
        let goBtn = LeafTactileButton(title: L10n.t("跳转", "Go"), tone: .prominent, horizontalPadding: 12)
        let doJump: () -> Void = { [weak self, weak pop] in
            if let p = Int(field.text.trimmingCharacters(in: .whitespaces)) {
                self?.vm.goToPage(p)
            }
            self?.vm.showJumpPopover = false
            pop?.close()
        }
        field.onSubmit = { _ in doJump() }
        goBtn.onClick = doJump

        let row = NSStackView(views: [field, goBtn])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(row)

        NSLayoutConstraint.activate([
            field.widthAnchor.constraint(equalToConstant: 84),
            row.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            row.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            row.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10)
        ])
        vc.view = root
        pop.contentViewController = vc
        let segRect = pageJumperCapsule.rectForSegment(at: 1)
        pop.show(relativeTo: segRect, of: pageJumperCapsule, preferredEdge: .minY)
        self.bottomJumpPopover = pop
        root.window?.makeFirstResponder(field.textField)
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
            guard !self.isHidden else { return }
            self.syncAll()
        }
    }

    func syncAllAndChildren() {
        syncAll()
        sidebarView.syncAll()
        inspectorView.syncAll()
    }

    func syncAll() {
        let hasDoc = vm.docInfo != nil
        emptyStage.isHidden = hasDoc
        canvasView.isHidden = !hasDoc
        bottomDivider.isHidden = !hasDoc
        bottomBar.isHidden = !hasDoc

        if abs(sidebarWidthConstraint.constant - vm.sidebarWidth) > 0.5 {
            sidebarWidthConstraint.constant = vm.sidebarWidth
        }

        // Sync canvas
        let docId = vm.docInfo?.docId
        if lastSyncedDocId != docId || lastSyncedPage != vm.currentPage {
            lastSyncedDocId = docId
            lastSyncedPage = vm.currentPage
            canvasView.selectedRegionIndex = nil
        }
        let imgChanged = (canvasView.cgImage !== vm.previewImage)
        let cropChanged = (canvasView.cropRect != vm.activeOptions.crop)
        let regChanged = (canvasView.protectedRegions != vm.activeOptions.protectedRegions)
        let modeChanged = (canvasView.drawMode != vm.drawMode)
        canvasView.cgImage = vm.previewImage
        canvasView.cropRect = vm.activeOptions.crop
        canvasView.protectedRegions = vm.activeOptions.protectedRegions
        canvasView.drawMode = vm.drawMode

        let extZoom = abs(vm.zoomScale - lastSyncedZoom) > 0.001
        let extPan = abs(vm.panOffset.width - lastSyncedPan.width) > 0.5 || abs(vm.panOffset.height - lastSyncedPan.height) > 0.5
        if extZoom || extPan {
            lastSyncedZoom = vm.zoomScale
            lastSyncedPan = vm.panOffset
            canvasView.zoomScale = vm.zoomScale
            canvasView.panOffset = vm.panOffset
            canvasView.needsDisplay = true
        } else if imgChanged || cropChanged || regChanged || modeChanged {
            canvasView.needsDisplay = true
        }

        // Draw mode banner
        drawBanner.isHidden = !hasDoc || (vm.drawMode == .none)
        if vm.drawMode == .crop {
            drawBannerIcon.image = LeafTheme.symbolImage("crop", pointSize: 13, weight: .semibold)
            drawBannerIcon.contentTintColor = LeafTheme.accent
            drawBannerLabel.stringValue = L10n.t("拖拽框选裁切区域 · Delete 清除 · Enter 确定", "Drag to crop · Delete to clear · Enter to confirm")
        } else if vm.drawMode == .manualRegion {
            drawBannerIcon.image = LeafTheme.symbolImage("rectangle.dashed", pointSize: 13, weight: .semibold)
            drawBannerIcon.contentTintColor = LeafTheme.amber
            drawBannerLabel.stringValue = L10n.t("拖拽框选插图保护区 · 双击删除 · Enter 确定", "Drag to protect image region · Double-click to delete · Enter to confirm")
        }

        // Spinner
        let showSpin = hasDoc && vm.isRenderingPreview && vm.previewImage == nil
        renderingSpinner.isHidden = !showSpin
        if showSpin { renderingSpinner.startAnimation(nil) } else { renderingSpinner.stopAnimation(nil) }

        // Bottom bar
        let total = vm.docInfo?.pageCount ?? 0
        pageJumperCapsule.containerActive = vm.showJumpPopover
        let jumperSig = "\(hasDoc)|\(vm.currentPage)|\(total)|\(vm.showJumpPopover)|\(L10n.isChinese)"
        if jumperSig != lastSyncedJumperSig {
            lastSyncedJumperSig = jumperSig
            pageJumperCapsule.items = [
                LeafCapsuleSegmentItem(
                    systemImage: "chevron.left",
                    isEnabled: vm.currentPage > 1,
                    fixedWidth: 26,
                    toolTip: L10n.t("上一页 (← / ↑)", "Previous Page (← / ↑)")
                ) { [weak self] in self?.vm.stepPage(-1) },
                LeafCapsuleSegmentItem(
                    title: "\(vm.currentPage) / \(total)",
                    isActive: vm.showJumpPopover,
                    isEnabled: hasDoc,
                    fixedWidth: 64,
                    toolTip: L10n.t("点击跳转到指定页码 (⌘G)", "Jump to page (⌘G)")
                ) { [weak self] in
                    guard let self else { return }
                    self.vm.jumpText = "\(self.vm.currentPage)"
                    self.vm.showJumpPopover = true
                    self.showBottomJumpPopover()
                },
                LeafCapsuleSegmentItem(
                    systemImage: "chevron.right",
                    isEnabled: vm.currentPage < total,
                    fixedWidth: 26,
                    toolTip: L10n.t("下一页 (→ / ↓)", "Next Page (→ / ↓)")
                ) { [weak self] in self?.vm.stepPage(1) }
            ]
        }

        if vm.showJumpPopover && (bottomJumpPopover?.isShown != true) && window != nil {
            showBottomJumpPopover()
        } else if !vm.showJumpPopover && (bottomJumpPopover?.isShown == true) {
            bottomJumpPopover?.close()
        }

        let isZoomed = abs(vm.zoomScale - 1.0) > 0.01
        zoomBtn.titleText = String(format: "%d%%", Int((vm.zoomScale * 100).rounded()))
        zoomBtn.tone = isZoomed ? .active : .secondary
        zoomBtn.toolTip = isZoomed ? L10n.t("点击复位到 100%（滚轮或双指缩放）", "Click to reset zoom to 100%") : L10n.t("当前 100% 缩放（滚轮或双指缩放）", "100% zoom (scroll or pinch to zoom)")

        compareBtn.isEnabled = hasDoc
        compareBtn.isComparing = vm.compareOriginal
        dimLabel.stringValue = vm.currentPageNativeDimText
    }

    func popoverDidClose(_ notification: Notification) {
        if (notification.object as? NSPopover) === bottomJumpPopover {
            bottomJumpPopover = nil
            if vm.showJumpPopover {
                vm.showJumpPopover = false
            }
        }
    }
}

// MARK: - Zero-Jitter Screen-Coordinate AppKit Sidebar Splitter

final class LeafSplitterView: NSView {
    var currentWidthProvider: (() -> CGFloat)?
    var onDragWidth: ((CGFloat) -> Void)?
    var onResetWidth: (() -> Void)?

    private var dragStartScreenX: CGFloat = 0
    private var dragStartWidth: CGFloat = 248
    private var isDragging = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = L10n.t("拖动调整侧栏宽度（双击恢复默认 248pt）", "Drag to resize sidebar (double-click to reset)")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func resetCursorRects() {
        addCursorRect(bounds.insetBy(dx: -3, dy: 0), cursor: .resizeLeftRight)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.insetBy(dx: -3.5, dy: 0).contains(local) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onResetWidth?()
            return
        }
        isDragging = true
        dragStartScreenX = NSEvent.mouseLocation.x
        dragStartWidth = currentWidthProvider?() ?? 248
        NSCursor.resizeLeftRight.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let dx = NSEvent.mouseLocation.x - dragStartScreenX
        let clamped = max(216, min(360, round(dragStartWidth + dx)))
        onDragWidth?(clamped)
    }

    override func mouseUp(with event: NSEvent) {
        if isDragging {
            isDragging = false
            NSCursor.pop()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ctx.setFillColor(LeafTheme.border.cgColor)
            ctx.fill(bounds)
        }
    }
}

// MARK: - ExportResultBannerView

final class ExportResultBannerView: LeafFlippedView {
    init(summary: ExportSummary, onReveal: @escaping () -> Void) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        cornerRadius = LeafMetrics.radiusCard
        borderWidth = 0.75
        fillColor = summary.wasPartial ? LeafTheme.amber.withAlphaComponent(0.12) : LeafTheme.accentSoft
        borderColor = (summary.wasPartial ? LeafTheme.amber : LeafTheme.accent).withAlphaComponent(0.35)

        let icon = NSImageView()
        icon.image = LeafTheme.symbolImage(summary.wasPartial ? "exclamationmark.circle.fill" : "checkmark.circle.fill", pointSize: 13, weight: .semibold)
        icon.contentTintColor = summary.wasPartial ? LeafTheme.amber : LeafTheme.accent

        let title = LeafTheme.makeLabel(
            summary.wasPartial ? L10n.t("已停止 · 保存前 \(summary.pageCount) 页", "Stopped · Saved \(summary.pageCount) pages") : L10n.t("导出完成 · \(summary.pageCount) 页", "Exported · \(summary.pageCount) pages"),
            size: LeafMetrics.fontCaption,
            weight: .semibold,
            color: LeafTheme.textPrimary
        )
        let revealBtn = LeafTactileButton(title: L10n.t("在访达中显示", "Show in Finder"), tone: .secondary, height: 24, horizontalPadding: 9, onClick: onReveal)

        let topRow = NSStackView(views: [icon, title, NSView(), revealBtn])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 6

        let detail = LeafTheme.makeLabel(
            L10n.t("\(formatByteCount(summary.inputBytes)) → \(formatByteCount(summary.outputBytes))（节省 \(String(format: "%.1f%%", summary.savedPercent)) · \(String(format: "%.2f", summary.elapsedMs / 1000.0))s）", "\(formatByteCount(summary.inputBytes)) → \(formatByteCount(summary.outputBytes)) (saved \(String(format: "%.1f%%", summary.savedPercent)) · \(String(format: "%.2f", summary.elapsedMs / 1000.0))s)"),
            size: LeafMetrics.fontMicro,
            color: LeafTheme.textSecondary,
            monospacedDigits: true
        )

        let stack = NSStackView(views: [topRow, detail])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: LeafMetrics.cardPadding),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: LeafMetrics.cardPadding),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -LeafMetrics.cardPadding),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -LeafMetrics.cardPadding),
            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
