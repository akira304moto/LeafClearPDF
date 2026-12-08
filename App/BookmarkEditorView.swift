import AppKit
import Combine
import UniformTypeIdentifiers

/// Pure AppKit View 2: 独立书签编辑器
/// - 居中均衡工具栏（编辑操作 / 外置标签 + 触感连体页码偏移胶囊 / 导出 JSON & PDF）
/// - 统一卡片式列表：支持真实鼠标拖拽排序（含子树 + 绿色插入指示线）、行内原位双击/Enter 编辑（双击页码直接聚焦页码）
/// - 简洁无虚线框空态
/// - 左右双栏文本书签编辑器（头部圆角完整裁切 + 精简底部按钮组）
@MainActor
final class BookmarkEditorNSView: LeafFlippedView {
    private let vm: AppViewModel
    private var cancellables = Set<AnyCancellable>()
    private var syncPending = false

    // Centered balanced toolbar (connected capsule icon groups + separate offset 应用 button)
    private let toolbarBar = LeafFlippedView()
    private let textEditBtn = LeafTactileButton(title: L10n.t("文本书签", "Text Editor"), systemImage: "doc.text", tone: .secondary, horizontalPadding: 10)
    private let clipboardCapsule = LeafConnectedCapsuleView(height: LeafMetrics.controlHeightRegular, equalWidthSegments: false)
    private let itemOpsCapsule = LeafConnectedCapsuleView(height: LeafMetrics.controlHeightRegular, equalWidthSegments: false)
    private let indentCapsule = LeafConnectedCapsuleView(height: LeafMetrics.controlHeightRegular, equalWidthSegments: false)

    private let offsetLabel = LeafTheme.makeLabel(L10n.t("偏移", "Offset"), size: LeafMetrics.fontCaption, weight: .medium, color: LeafTheme.textSecondary)
    private let offsetCapsule = LeafIntegratedOffsetStepper()
    private let offsetApplyBtn = LeafTactileButton(title: L10n.t("应用", "Apply"), tone: .secondary, horizontalPadding: 12)
    private let exportJsonBtn = LeafTactileButton(title: L10n.t("导出 JSON", "JSON"), tone: .secondary, horizontalPadding: 10)
    private let saveLosslessBtn = LeafTactileButton(title: L10n.t("导出 PDF", "Export PDF"), systemImage: "square.and.arrow.down", tone: .prominent, horizontalPadding: 12)

    // Unified card container
    private let listCard = LeafFlippedView()
    private let scrollView = NSScrollView()
    private let docView = LeafFlippedView()
    private let listStack = NSStackView()
    private let dropIndicator = LeafFlippedView()

    // Drag reorder & exclusive hover state
    private var draggingSourceIndex: Int? = nil
    private var draggingTargetIndex: Int? = nil
    private weak var hoveredRow: LeafBookmarkEditorRow?

    // Unified empty state
    private let emptyContainer = LeafEmptyStateView(style: .regular, symbolName: "doc.badge.plus", title: L10n.t("打开 PDF 后可在此编辑书签目录", "Open a PDF to edit bookmarks"))

    private var lastRenderSig: String = ""
    private var lastToolbarSig: String = ""
    private var editingFocusPage: Bool = false

    init(vm: AppViewModel) {
        self.vm = vm
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        fillColor = LeafTheme.windowBg

        setupLayout()
        wireActions()
        bindViewModel()
        syncAll()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupLayout() {
        toolbarBar.translatesAutoresizingMaskIntoConstraints = false
        toolbarBar.fillColor = LeafTheme.surface

        for cap in [clipboardCapsule, itemOpsCapsule, indentCapsule] {
            cap.iconPointSize = 12.5
            cap.iconWeight = .medium
        }

        let offsetGroup = NSStackView(views: [offsetLabel, offsetCapsule, offsetApplyBtn])
        offsetGroup.orientation = .horizontal
        offsetGroup.alignment = .centerY
        offsetGroup.spacing = 6

        let toolbarRow = NSStackView(views: [
            textEditBtn,
            LeafDivider(axis: .vertical, length: 16),
            clipboardCapsule,
            itemOpsCapsule,
            indentCapsule,
            LeafDivider(axis: .vertical, length: 16),
            offsetGroup,
            LeafDivider(axis: .vertical, length: 16),
            exportJsonBtn,
            saveLosslessBtn
        ])
        toolbarRow.orientation = .horizontal
        toolbarRow.alignment = .centerY
        toolbarRow.spacing = 8
        toolbarRow.translatesAutoresizingMaskIntoConstraints = false
        toolbarBar.addSubview(toolbarRow)

        let topDiv = LeafDivider(axis: .horizontal)

        // Elevated card container
        listCard.translatesAutoresizingMaskIntoConstraints = false
        listCard.cornerRadius = LeafMetrics.radiusContainer
        listCard.borderWidth = 0.75
        listCard.fillColor = LeafTheme.cardBg
        listCard.borderColor = LeafTheme.border

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay

        docView.translatesAutoresizingMaskIntoConstraints = false
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 2
        listStack.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(listStack)

        dropIndicator.translatesAutoresizingMaskIntoConstraints = true
        dropIndicator.fillColor = LeafTheme.accent
        dropIndicator.cornerRadius = 1
        dropIndicator.isHidden = true
        docView.addSubview(dropIndicator)

        scrollView.documentView = docView
        scrollView.contentView.postsBoundsChangedNotifications = true

        listCard.addSubview(scrollView)
        listCard.addSubview(emptyContainer)

        addSubview(toolbarBar)
        addSubview(topDiv)
        addSubview(listCard)

        let cardPreferredWidth = listCard.widthAnchor.constraint(equalToConstant: 840)
        cardPreferredWidth.priority = .defaultHigh

        NSLayoutConstraint.activate([
            toolbarBar.topAnchor.constraint(equalTo: topAnchor),
            toolbarBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            toolbarBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            toolbarBar.heightAnchor.constraint(equalToConstant: 46),

            toolbarRow.centerXAnchor.constraint(equalTo: toolbarBar.centerXAnchor),
            toolbarRow.leadingAnchor.constraint(greaterThanOrEqualTo: toolbarBar.leadingAnchor, constant: 16),
            toolbarRow.trailingAnchor.constraint(lessThanOrEqualTo: toolbarBar.trailingAnchor, constant: -16),
            toolbarRow.centerYAnchor.constraint(equalTo: toolbarBar.centerYAnchor),

            topDiv.topAnchor.constraint(equalTo: toolbarBar.bottomAnchor),
            topDiv.leadingAnchor.constraint(equalTo: leadingAnchor),
            topDiv.trailingAnchor.constraint(equalTo: trailingAnchor),

            listCard.topAnchor.constraint(equalTo: topDiv.bottomAnchor, constant: 12),
            listCard.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            listCard.centerXAnchor.constraint(equalTo: centerXAnchor),
            cardPreferredWidth,
            listCard.widthAnchor.constraint(lessThanOrEqualToConstant: 840),
            listCard.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
            listCard.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),

            scrollView.topAnchor.constraint(equalTo: listCard.topAnchor, constant: 6),
            scrollView.leadingAnchor.constraint(equalTo: listCard.leadingAnchor, constant: 6),
            scrollView.trailingAnchor.constraint(equalTo: listCard.trailingAnchor, constant: -6),
            scrollView.bottomAnchor.constraint(equalTo: listCard.bottomAnchor, constant: -6),

            docView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            docView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            docView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            docView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            listStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 4),
            listStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 4),
            listStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -4),
            listStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -8),

            emptyContainer.topAnchor.constraint(equalTo: listCard.topAnchor),
            emptyContainer.leadingAnchor.constraint(equalTo: listCard.leadingAnchor),
            emptyContainer.trailingAnchor.constraint(equalTo: listCard.trailingAnchor),
            emptyContainer.bottomAnchor.constraint(equalTo: listCard.bottomAnchor)
        ])
    }

    private func wireActions() {
        textEditBtn.toolTip = L10n.t("文本书签编辑器（批量导入/导出与实时预览）", "Text bookmark editor (batch import/export with live preview)")
        offsetApplyBtn.toolTip = L10n.t("对所有书签应用当前页码偏移量", "Apply page offset to bookmarks")
        exportJsonBtn.toolTip = L10n.t("导出书签结构为 JSON 文件", "Export bookmarks as JSON")
        saveLosslessBtn.toolTip = L10n.t("将当前书签无损写入 PDF（不重新压缩页面）", "Write bookmarks into PDF losslessly")

        textEditBtn.onClick = { [weak self] in self?.showBookmarkTextSheet() }

        offsetCapsule.onApply = { [weak self] delta in
            guard let self else { return }
            if delta != 0 {
                self.vm.bookmarkOffset = delta
                self.vm.applyBookmarkOffset()
            } else {
                self.vm.showToast(L10n.t("请输入非零整数页码偏移（如 +2 或 -1）", "Enter a non-zero page offset (e.g. +2 or -1)"), kind: .warning)
            }
        }
        offsetApplyBtn.onClick = { [weak self] in
            self?.offsetCapsule.triggerApply()
        }

        exportJsonBtn.onClick = { [weak self] in self?.vm.exportBookmarksJSON() }
        saveLosslessBtn.onClick = { [weak self] in self?.vm.saveBookmarksLosslessDialog() }

        emptyContainer.actionButton.onClick = { [weak self] in
            guard let self else { return }
            if self.vm.docInfo == nil {
                self.vm.openDocumentDialog()
            } else {
                self.vm.addBookmarkAtCurrentPage()
            }
        }

        NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification, object: scrollView.contentView)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncHoverToCurrentMouse()
            }
            .store(in: &cancellables)
    }

    private func updateHoveredRow(_ row: LeafBookmarkEditorRow?) {
        guard hoveredRow !== row else { return }
        hoveredRow?.setHovered(false)
        hoveredRow = row
        hoveredRow?.setHovered(true)
    }

    private func syncHoverToCurrentMouse() {
        guard let win = self.window else {
            updateHoveredRow(nil)
            return
        }
        let winPt = win.mouseLocationOutsideOfEventStream
        let clipPt = scrollView.contentView.convert(winPt, from: nil)
        guard scrollView.contentView.bounds.contains(clipPt) else {
            updateHoveredRow(nil)
            return
        }
        let docPt = docView.convert(winPt, from: nil)
        for v in listStack.arrangedSubviews {
            guard let row = v as? LeafBookmarkEditorRow else { continue }
            let f = docView.convert(row.bounds, from: row)
            if f.contains(docPt) {
                updateHoveredRow(row)
                return
            }
        }
        updateHoveredRow(nil)
    }

    private func commitActiveEditIfNeeded() {
        guard vm.editingBookmarkID != nil else { return }
        for v in listStack.arrangedSubviews {
            if let row = v as? LeafBookmarkEditorRow {
                row.commitIfEditing()
            }
        }
        window?.makeFirstResponder(nil)
    }

    override func mouseDown(with event: NSEvent) {
        commitActiveEditIfNeeded()
        super.mouseDown(with: event)
    }

    private func handleRowDragUpdated(sourceIndex: Int, windowPoint: NSPoint) {
        draggingSourceIndex = sourceIndex
        let docPt = docView.convert(windowPoint, from: nil)
        let rows = listStack.arrangedSubviews
        guard !rows.isEmpty else { return }

        var target = rows.count
        var indicatorY: CGFloat = listStack.frame.maxY + 1
        for (i, row) in rows.enumerated() {
            let f = docView.convert(row.bounds, from: row)
            if docPt.y < f.midY {
                target = i
                indicatorY = f.minY - 1
                break
            }
        }
        draggingTargetIndex = target
        dropIndicator.frame = CGRect(x: 10, y: indicatorY, width: max(40, docView.bounds.width - 20), height: 2)
        dropIndicator.isHidden = false
    }

    private func handleRowDragEnded() {
        defer {
            draggingSourceIndex = nil
            draggingTargetIndex = nil
            dropIndicator.isHidden = true
        }
        guard let src = draggingSourceIndex, let dst = draggingTargetIndex else { return }
        guard vm.bookmarks.indices.contains(src) else { return }
        let draggedID = vm.bookmarks[src].id
        if vm.selectedBookmarkIDs.contains(draggedID) && vm.selectedBookmarkIDs.count > 1 {
            let selectedIndices = IndexSet(vm.bookmarks.indices.filter { vm.selectedBookmarkIDs.contains(vm.bookmarks[$0].id) })
            vm.moveBookmarks(from: selectedIndices, to: dst)
        } else {
            vm.moveBookmarks(from: IndexSet(integer: src), to: dst)
        }
    }

    private func showBookmarkTextSheet() {
        guard let parentWindow = self.window else { return }
        let sheet = BookmarkTextSheetWindow(vm: vm)
        parentWindow.beginSheet(sheet) { _ in }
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

    func syncAll() {
        let hasDoc = vm.docInfo != nil
        let hasSel = !vm.selectedBookmarkIDs.isEmpty
        let hasBms = !vm.bookmarks.isEmpty
        let hasClip = !vm.bookmarkClipboard.isEmpty

        textEditBtn.isEnabled = hasDoc
        let toolbarSig = "\(hasDoc)|\(hasSel)|\(hasClip)|\(L10n.isChinese)"
        if toolbarSig != lastToolbarSig {
            lastToolbarSig = toolbarSig
            clipboardCapsule.items = [
                LeafCapsuleSegmentItem(systemImage: "scissors", isEnabled: hasDoc && hasSel, fixedWidth: 32, toolTip: L10n.t("剪切选中书签 (⌘X)", "Cut selected bookmarks (⌘X)")) { [weak self] in
                    self?.vm.cutSelectedBookmarks()
                },
                LeafCapsuleSegmentItem(systemImage: "doc.on.doc", isEnabled: hasDoc && hasSel, fixedWidth: 32, toolTip: L10n.t("复制选中书签 (⌘C)", "Copy selected bookmarks (⌘C)")) { [weak self] in
                    self?.vm.copySelectedBookmarks()
                },
                LeafCapsuleSegmentItem(systemImage: "doc.on.clipboard", isEnabled: hasDoc && hasClip, fixedWidth: 32, toolTip: L10n.t("粘贴书签 (⌘V)", "Paste bookmarks (⌘V)")) { [weak self] in
                    self?.vm.pasteBookmarks()
                }
            ]
            itemOpsCapsule.items = [
                LeafCapsuleSegmentItem(systemImage: "plus", isEnabled: hasDoc, fixedWidth: 32, toolTip: L10n.t("新建书签", "New bookmark")) { [weak self] in
                    self?.vm.addBookmarkAtCurrentPage()
                },
                LeafCapsuleSegmentItem(systemImage: "trash", isEnabled: hasDoc && hasSel, fixedWidth: 32, toolTip: L10n.t("删除选中书签 (Delete)", "Delete selected bookmarks (Delete)")) { [weak self] in
                    self?.vm.deleteSelectedBookmarks()
                }
            ]
            indentCapsule.items = [
                LeafCapsuleSegmentItem(systemImage: "decrease.indent", isEnabled: hasDoc && hasSel, fixedWidth: 32, toolTip: L10n.t("升级 / 减少缩进 (⇧Tab)", "Outdent (⇧Tab)")) { [weak self] in
                    self?.vm.adjustBookmarkLevel(delta: -1)
                },
                LeafCapsuleSegmentItem(systemImage: "increase.indent", isEnabled: hasDoc && hasSel, fixedWidth: 32, toolTip: L10n.t("降级 / 增加缩进 (Tab)", "Indent (Tab)")) { [weak self] in
                    self?.vm.adjustBookmarkLevel(delta: 1)
                }
            ]
        }

        offsetLabel.alphaValue = (hasDoc && hasBms) ? 1.0 : 0.45
        offsetCapsule.isEnabled = hasDoc && hasBms
        offsetApplyBtn.isEnabled = hasDoc && hasBms
        exportJsonBtn.isEnabled = hasDoc && hasBms
        saveLosslessBtn.isEnabled = hasDoc

        if !hasDoc || !hasBms {
            if !lastRenderSig.isEmpty {
                lastRenderSig = ""
                hoveredRow = nil
                for v in listStack.arrangedSubviews {
                    listStack.removeArrangedSubview(v)
                    v.removeFromSuperview()
                }
            }
            scrollView.isHidden = true
            emptyContainer.isHidden = false
            if !hasDoc {
                emptyContainer.configure(
                    symbolName: "doc.badge.plus",
                    title: L10n.t("打开 PDF 后可编辑书签", "Open a PDF to Edit Bookmarks"),
                    actionTitle: L10n.t("选择 PDF 文件…", "Choose PDF File…"),
                    actionSymbol: "doc.badge.plus",
                    actionTone: .prominent
                )
            } else {
                emptyContainer.configure(
                    symbolName: "bookmark",
                    title: L10n.t("当前文档暂无书签", "No Bookmarks Yet"),
                    actionTitle: L10n.t("添加第一条书签", "Add First Bookmark"),
                    actionSymbol: "plus",
                    actionTone: .prominent
                )
            }
            return
        }

        scrollView.isHidden = false
        emptyContainer.isHidden = true

        let sig = "\(vm.editingBookmarkID ?? "")|\(editingFocusPage)|\(vm.selectedBookmarkIDs.sorted().joined(separator: ","))|" + vm.bookmarks.map { "\($0.id):\($0.title):\($0.page):\($0.level)" }.joined(separator: ";")
        guard sig != lastRenderSig else { return }
        lastRenderSig = sig
        hoveredRow = nil

        for v in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        let singleSelCount = vm.selectedBookmarkIDs.count == 1
        for (idx, bm) in vm.bookmarks.enumerated() {
            let isSel = vm.selectedBookmarkIDs.contains(bm.id)
            let isEditing = (vm.editingBookmarkID == bm.id)
            let row = LeafBookmarkEditorRow(
                rowIndex: idx,
                bookmark: bm,
                isSelected: isSel,
                isSingleSelected: isSel && singleSelCount,
                isEditing: isEditing,
                focusPageOnEdit: isEditing && editingFocusPage,
                onSelect: { [weak self] shift, cmd in
                    self?.commitActiveEditIfNeeded()
                    self?.vm.handleBookmarkClick(id: bm.id, index: idx, shift: shift, command: cmd)
                },
                onEnterEdit: { [weak self] focusPage in
                    self?.commitActiveEditIfNeeded()
                    self?.editingFocusPage = focusPage
                    self?.vm.selectedBookmarkIDs = [bm.id]
                    self?.vm.beginEditingSelectedBookmark()
                },
                onCommitEdit: { [weak self] newTitle, newPage in
                    guard let self else { return }
                    let maxP = self.vm.docInfo?.pageCount ?? 9999
                    if let pos = self.vm.bookmarks.firstIndex(where: { $0.id == bm.id }) {
                        let cleaned = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        let clampedPage = max(1, min(maxP, newPage))
                        let titleChanged = !cleaned.isEmpty && cleaned != self.vm.bookmarks[pos].title
                        let pageChanged = clampedPage != self.vm.bookmarks[pos].page
                        if titleChanged || pageChanged {
                            self.vm.pushUndoSnapshot()
                            if titleChanged { self.vm.bookmarks[pos].title = cleaned }
                            if pageChanged { self.vm.bookmarks[pos].page = clampedPage }
                            self.vm.syncBookmarksToStore()
                        }
                    }
                    self.editingFocusPage = false
                    self.vm.editingBookmarkID = nil
                },
                onCancelEdit: { [weak self] in
                    self?.editingFocusPage = false
                    self?.vm.editingBookmarkID = nil
                },
                onJump: { [weak self] in
                    self?.commitActiveEditIfNeeded()
                    self?.vm.goToPage(bm.page)
                    self?.vm.activeMode = .scan
                },
                onDragUpdated: { [weak self] winPt in
                    self?.handleRowDragUpdated(sourceIndex: idx, windowPoint: winPt)
                },
                onDragEnded: { [weak self] in
                    self?.handleRowDragEnded()
                }
            )
            row.onHoverChanged = { [weak self] targetRow, entered in
                guard let self else { return }
                if entered {
                    self.updateHoveredRow(targetRow)
                } else if self.hoveredRow === targetRow {
                    self.updateHoveredRow(nil)
                }
            }
            listStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        }
    }
}

// MARK: - Tactile Connected-Capsule Page Offset Stepper ([ − | 0 | + ])

private final class LeafIntegratedOffsetStepper: NSView, NSTextFieldDelegate {
    var onApply: ((Int) -> Void)?
    var isEnabled: Bool = true {
        didSet {
            valueField.isEnabled = isEnabled
            valueField.textColor = isEnabled ? LeafTheme.textPrimary : LeafTheme.textPrimary.withAlphaComponent(0.42)
            if !isEnabled {
                hoveredSeg = nil
                pressedSeg = nil
            }
            needsDisplay = true
        }
    }

    private let valueField = NSTextField()
    private var currentValue: Int = 0
    private var hoveredSeg: Int? = nil
    private var pressedSeg: Int? = nil
    private var trackingAreaRef: NSTrackingArea?

    // 3 segments: [ − (28) | valueField (42) | + (28) ] + 2×1pt dividers = 100pt
    private let segWidths: [CGFloat] = [28, 42, 28]

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        valueField.isBordered = false
        valueField.drawsBackground = false
        valueField.focusRingType = .none
        valueField.alignment = .center
        valueField.font = NSFont.monospacedDigitSystemFont(ofSize: LeafMetrics.fontCaption, weight: .medium)
        valueField.textColor = LeafTheme.textPrimary
        valueField.stringValue = "0"
        valueField.usesSingleLineMode = true
        valueField.delegate = self
        valueField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(valueField)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: segWidths.reduce(0, +) + 2),
            heightAnchor.constraint(equalToConstant: LeafMetrics.controlHeightRegular),
            valueField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: segWidths[0] + 1),
            valueField.widthAnchor.constraint(equalToConstant: segWidths[1]),
            valueField.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: segWidths.reduce(0, +) + 2, height: LeafMetrics.controlHeightRegular)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingAreaRef { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingAreaRef = t
    }

    private func segmentRects() -> [CGRect] {
        var rects: [CGRect] = []
        var x: CGFloat = 0
        for (i, w) in segWidths.enumerated() {
            let rw = (i == segWidths.count - 1 && bounds.width > 0) ? max(0, bounds.width - x) : w
            rects.append(CGRect(x: x, y: 0, width: rw, height: bounds.height))
            x += rw + 1
        }
        return rects
    }

    private func clickableSegment(at pt: CGPoint) -> Int? {
        for (i, r) in segmentRects().enumerated() where i != 1 {
            if r.contains(pt) { return i }
        }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        guard isEnabled else { return }
        let idx = clickableSegment(at: convert(event.locationInWindow, from: nil))
        if hoveredSeg != idx {
            hoveredSeg = idx
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoveredSeg = nil
        pressedSeg = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if let idx = clickableSegment(at: pt) {
            pressedSeg = idx
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let target = pressedSeg
        pressedSeg = nil
        needsDisplay = true
        guard let idx = target, clickableSegment(at: pt) == idx else { return }
        switch idx {
        case 0: decTapped()
        case 2: incTapped()
        default: break
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 2 && bounds.height > 2 else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let disabledAlpha: CGFloat = 0.42
            let r = bounds.height * 0.5
            let clipPath = LeafTactileDrawing.safeRoundedRect(bounds, radius: r)
            let rects = segmentRects()

            ctx.saveGState()
            if !isEnabled { ctx.setAlpha(disabledAlpha) }
            LeafTactileDrawing.drawTactileSurface(in: ctx, rect: bounds, tone: .secondary, pressed: false, hovered: false, radius: r)

            ctx.saveGState()
            ctx.addPath(clipPath)
            ctx.clip()
            for (i, segRect) in rects.enumerated() where i != 1 {
                if pressedSeg == i && isEnabled {
                    ctx.setFillColor(LeafTheme.textPrimary.withAlphaComponent(0.11).cgColor)
                    ctx.fill(segRect)
                } else if hoveredSeg == i && isEnabled {
                    ctx.setFillColor(LeafTheme.textPrimary.withAlphaComponent(0.055).cgColor)
                    ctx.fill(segRect)
                }
            }
            ctx.restoreGState()

            for i in 1..<rects.count {
                ctx.setFillColor(LeafTheme.border.withAlphaComponent(0.75).cgColor)
                ctx.fill(CGRect(x: rects[i].minX - 1, y: floor((bounds.height - 14) * 0.5), width: 1, height: 14))
            }
            ctx.restoreGState()

            let symColor = isEnabled ? LeafTheme.textPrimary : LeafTheme.textPrimary.withAlphaComponent(disabledAlpha)
            if let img = LeafTheme.symbolImage("minus", pointSize: 10.5, weight: .semibold) {
                let tinted = LeafTactileButton.tintedImage(img, color: symColor)
                let sr = rects[0]
                let ix = ((sr.midX - tinted.size.width * 0.5 + 1.5) * 2).rounded() * 0.5
                let iy = ((sr.midY - tinted.size.height * 0.5) * 2).rounded() * 0.5
                tinted.draw(
                    in: CGRect(x: ix, y: iy, width: tinted.size.width, height: tinted.size.height),
                    from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil
                )
            }

            if let img = LeafTheme.symbolImage("plus", pointSize: 10.5, weight: .semibold) {
                let tinted = LeafTactileButton.tintedImage(img, color: symColor)
                let sr = rects[2]
                let ix = ((sr.midX - tinted.size.width * 0.5 - 1.5) * 2).rounded() * 0.5
                let iy = ((sr.midY - tinted.size.height * 0.5) * 2).rounded() * 0.5
                tinted.draw(
                    in: CGRect(x: ix, y: iy, width: tinted.size.width, height: tinted.size.height),
                    from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil
                )
            }
        }
    }

    private func setOffset(_ val: Int) {
        currentValue = val
        valueField.stringValue = val > 0 ? "+\(val)" : "\(val)"
    }

    private func decTapped() {
        let parsed = Int(valueField.stringValue.trimmingCharacters(in: .whitespaces)) ?? currentValue
        setOffset(parsed - 1)
    }

    private func incTapped() {
        let parsed = Int(valueField.stringValue.trimmingCharacters(in: .whitespaces)) ?? currentValue
        setOffset(parsed + 1)
    }

    func triggerApply() {
        let parsed = Int(valueField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        currentValue = parsed
        window?.makeFirstResponder(nil)
        onApply?(parsed)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            triggerApply()
            return true
        }
        return false
    }
}

// MARK: - LeafBookmarkEditorRow (Fixed 34pt Height · Click Selected Row to Edit · In-Place Capsule & Pill Edit)

private final class LeafBookmarkEditorRow: LeafFlippedView, NSTextFieldDelegate {
    private let rowIndex: Int
    private let bookmark: BookmarkItem
    private let isSelected: Bool
    private let isSingleSelected: Bool
    private let isEditing: Bool
    private let onSelect: (Bool, Bool) -> Void
    private let onEnterEdit: (Bool) -> Void
    private let onCommitEdit: (String, Int) -> Void
    private let onCancelEdit: () -> Void
    private let onDragUpdated: (NSPoint) -> Void
    private let onDragEnded: () -> Void

    private let handleView = NSImageView()
    private let badgeView = LeafFlippedView()
    private let jumpBtn: LeafTactileButton
    private var inlineTitleField: NSTextField?
    private var inlinePageField: NSTextField?
    private var didFinishEdit = false

    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?
    private var mouseDownPoint: NSPoint?
    private var isDraggingRow = false
    private var wasSingleSelectedOnMouseDown = false
    private var wasMultiSelectedOnMouseDown = false
    private var mouseDownHitPage = false

    init(
        rowIndex: Int,
        bookmark: BookmarkItem,
        isSelected: Bool,
        isSingleSelected: Bool,
        isEditing: Bool,
        focusPageOnEdit: Bool = false,
        onSelect: @escaping (Bool, Bool) -> Void,
        onEnterEdit: @escaping (Bool) -> Void,
        onCommitEdit: @escaping (String, Int) -> Void,
        onCancelEdit: @escaping () -> Void,
        onJump: @escaping () -> Void,
        onDragUpdated: @escaping (NSPoint) -> Void,
        onDragEnded: @escaping () -> Void
    ) {
        self.rowIndex = rowIndex
        self.bookmark = bookmark
        self.isSelected = isSelected
        self.isSingleSelected = isSingleSelected
        self.isEditing = isEditing
        self.onSelect = onSelect
        self.onEnterEdit = onEnterEdit
        self.onCommitEdit = onCommitEdit
        self.onCancelEdit = onCancelEdit
        self.onDragUpdated = onDragUpdated
        self.onDragEnded = onDragEnded
        self.jumpBtn = LeafTactileButton(systemImage: "arrow.up.right.square", tone: .icon, height: 22, horizontalPadding: 4, onClick: onJump)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        cornerRadius = 9

        let indent = CGFloat(min(bookmark.level, 6)) * 20

        // Grip handle
        handleView.translatesAutoresizingMaskIntoConstraints = false
        handleView.image = LeafTheme.symbolImage("line.3.horizontal", pointSize: 10, weight: .medium)
        handleView.contentTintColor = LeafTheme.textTertiary
        handleView.alphaValue = isSelected ? 0.55 : 0.0

        // Dead-centered geometric hierarchy marker (no font-baseline drift)
        let markerHost = LeafFlippedView()
        markerHost.translatesAutoresizingMaskIntoConstraints = false
        if bookmark.level == 0 {
            let dot = LeafFlippedView()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.cornerRadius = 2.25
            dot.fillColor = (isSelected || isEditing) ? LeafTheme.accent : LeafTheme.textTertiary
            markerHost.addSubview(dot)
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 4.5),
                dot.heightAnchor.constraint(equalToConstant: 4.5),
                dot.centerXAnchor.constraint(equalTo: markerHost.centerXAnchor),
                dot.centerYAnchor.constraint(equalTo: markerHost.centerYAnchor)
            ])
        } else {
            let branch = NSImageView()
            branch.translatesAutoresizingMaskIntoConstraints = false
            branch.image = LeafTheme.symbolImage("arrow.turn.down.right", pointSize: 9.5, weight: .medium)
            branch.contentTintColor = (isSelected || isEditing) ? LeafTheme.accent : LeafTheme.textTertiary
            markerHost.addSubview(branch)
            NSLayoutConstraint.activate([
                branch.centerXAnchor.constraint(equalTo: markerHost.centerXAnchor),
                branch.centerYAnchor.constraint(equalTo: markerHost.centerYAnchor)
            ])
        }

        // Pill-shaped page badge: identical size & position in both view & edit states (zero jump!)
        let badgeWidth: CGFloat = bookmark.page >= 1000 ? 52 : 40
        badgeView.translatesAutoresizingMaskIntoConstraints = false
        badgeView.cornerRadius = 11
        badgeView.fillColor = isEditing ? LeafTheme.fieldBg : (isSelected ? LeafTheme.accentFill : LeafTheme.surface)
        badgeView.borderWidth = isEditing ? 1.0 : (isSelected ? 0 : 0.75)
        badgeView.borderColor = isEditing ? LeafTheme.accent : LeafTheme.border

        addSubview(handleView)
        addSubview(markerHost)
        addSubview(badgeView)

        jumpBtn.fixedWidth = 26
        jumpBtn.setContentHuggingPriority(.required, for: .horizontal)
        jumpBtn.toolTip = L10n.t("在扫描优化中跳转到第 \(bookmark.page) 页", "Jump to page \(bookmark.page) in Scan")
        jumpBtn.alphaValue = 0.0
        jumpBtn.isEnabled = !isEditing
        addSubview(jumpBtn)

        let titleTextView: NSView
        if isEditing {
            // Outward-wrapped capsule text box: keeps text glyphs at the EXACT same X/Y (0.0pt shift!)
            let titleBox = LeafFlippedView()
            titleBox.translatesAutoresizingMaskIntoConstraints = false
            titleBox.cornerRadius = 12
            titleBox.borderWidth = 1.0
            titleBox.borderColor = LeafTheme.accent
            titleBox.fillColor = LeafTheme.fieldBg
            addSubview(titleBox)

            let tf = NSTextField()
            tf.isBordered = false
            tf.drawsBackground = false
            tf.focusRingType = .none
            tf.font = NSFont.systemFont(ofSize: LeafMetrics.fontBody, weight: .medium)
            tf.textColor = LeafTheme.textPrimary
            tf.stringValue = bookmark.title
            tf.usesSingleLineMode = true
            tf.cell?.isScrollable = true
            tf.delegate = self
            tf.setContentHuggingPriority(.defaultLow, for: .horizontal)
            tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            tf.translatesAutoresizingMaskIntoConstraints = false
            self.inlineTitleField = tf
            titleBox.addSubview(tf)
            titleTextView = tf

            NSLayoutConstraint.activate([
                titleBox.leadingAnchor.constraint(equalTo: markerHost.trailingAnchor, constant: 1),
                titleBox.trailingAnchor.constraint(equalTo: badgeView.leadingAnchor, constant: -6),
                titleBox.heightAnchor.constraint(equalToConstant: 24),
                titleBox.centerYAnchor.constraint(equalTo: centerYAnchor),

                tf.leadingAnchor.constraint(equalTo: titleBox.leadingAnchor, constant: 7),
                tf.trailingAnchor.constraint(equalTo: titleBox.trailingAnchor, constant: -7),
                tf.centerYAnchor.constraint(equalTo: titleBox.centerYAnchor)
            ])

            let pf = NSTextField()
            pf.isBordered = false
            pf.drawsBackground = false
            pf.focusRingType = .none
            pf.alignment = .center
            pf.font = NSFont.monospacedDigitSystemFont(ofSize: LeafMetrics.fontMicro, weight: .semibold)
            pf.textColor = LeafTheme.textPrimary
            pf.stringValue = "\(bookmark.page)"
            pf.usesSingleLineMode = true
            pf.cell?.isScrollable = true
            pf.delegate = self
            pf.setContentHuggingPriority(.required, for: .horizontal)
            pf.translatesAutoresizingMaskIntoConstraints = false
            self.inlinePageField = pf
            badgeView.addSubview(pf)

            NSLayoutConstraint.activate([
                pf.leadingAnchor.constraint(equalTo: badgeView.leadingAnchor, constant: 6),
                pf.trailingAnchor.constraint(equalTo: badgeView.trailingAnchor, constant: -6),
                pf.centerYAnchor.constraint(equalTo: badgeView.centerYAnchor)
            ])

            let focusTarget: NSTextField = focusPageOnEdit ? pf : tf
            DispatchQueue.main.async { [weak focusTarget] in
                guard let focusTarget, let win = focusTarget.window else { return }
                win.makeFirstResponder(focusTarget)
                focusTarget.currentEditor()?.selectAll(nil)
            }
        } else {
            let titleLbl = LeafTheme.makeLabel(
                bookmark.title,
                size: LeafMetrics.fontBody,
                weight: isSelected ? .medium : .regular,
                color: LeafTheme.textPrimary
            )
            titleLbl.setContentHuggingPriority(.defaultLow, for: .horizontal)
            titleLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addSubview(titleLbl)
            titleTextView = titleLbl

            NSLayoutConstraint.activate([
                titleLbl.leadingAnchor.constraint(equalTo: markerHost.trailingAnchor, constant: 8),
                titleLbl.trailingAnchor.constraint(equalTo: badgeView.leadingAnchor, constant: -13),
                titleLbl.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])

            let pageLbl = LeafTheme.makeLabel(
                "\(bookmark.page)",
                size: LeafMetrics.fontMicro,
                weight: .semibold,
                color: isSelected ? .white : LeafTheme.textPrimary,
                monospacedDigits: true,
                alignment: .center
            )
            pageLbl.setContentHuggingPriority(.required, for: .horizontal)
            badgeView.addSubview(pageLbl)
            NSLayoutConstraint.activate([
                pageLbl.leadingAnchor.constraint(equalTo: badgeView.leadingAnchor, constant: 6),
                pageLbl.trailingAnchor.constraint(equalTo: badgeView.trailingAnchor, constant: -6),
                pageLbl.centerYAnchor.constraint(equalTo: badgeView.centerYAnchor)
            ])
        }

        badgeView.setContentHuggingPriority(.required, for: .horizontal)

        if isEditing {
            if let titleBox = inlineTitleField?.superview as? LeafFlippedView {
                titleBox.onLayout = { [weak self] in
                    guard let self, LeafLayoutProbe.enabled, let tf = self.inlineTitleField else { return }
                    LeafLayoutProbe.record("bm_edit_title", for: tf)
                }
            }
            self.onLayout = { [weak badgeView] in
                guard LeafLayoutProbe.enabled, let bv = badgeView else { return }
                LeafLayoutProbe.record("bm_edit_page_badge", for: bv)
            }
        } else if isSingleSelected {
            self.onLayout = { [weak titleTextView, weak badgeView] in
                guard LeafLayoutProbe.enabled else { return }
                if let tv = titleTextView { LeafLayoutProbe.record("bm_selected_title", for: tv) }
                if let bv = badgeView { LeafLayoutProbe.record("bm_selected_page_badge", for: bv) }
            }
        }

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),

            handleView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10 + indent),
            handleView.centerYAnchor.constraint(equalTo: centerYAnchor),
            handleView.widthAnchor.constraint(equalToConstant: 12),

            markerHost.leadingAnchor.constraint(equalTo: handleView.trailingAnchor, constant: 4),
            markerHost.centerYAnchor.constraint(equalTo: centerYAnchor),
            markerHost.widthAnchor.constraint(equalToConstant: 12),
            markerHost.heightAnchor.constraint(equalToConstant: 12),

            badgeView.widthAnchor.constraint(equalToConstant: badgeWidth),
            badgeView.heightAnchor.constraint(equalToConstant: 22),
            badgeView.trailingAnchor.constraint(equalTo: jumpBtn.leadingAnchor, constant: -6),
            badgeView.centerYAnchor.constraint(equalTo: centerYAnchor),

            jumpBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            jumpBtn.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func commitIfEditing() {
        guard isEditing, !didFinishEdit else { return }
        commitInlineEdit()
    }

    private func commitInlineEdit() {
        guard !didFinishEdit else { return }
        didFinishEdit = true
        let newTitle = inlineTitleField?.stringValue ?? bookmark.title
        let newPage = Int((inlinePageField?.stringValue ?? "").trimmingCharacters(in: .whitespaces)) ?? bookmark.page
        onCommitEdit(newTitle, newPage)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitInlineEdit()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            didFinishEdit = true
            onCancelEdit()
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.didFinishEdit else { return }
            let fr = self.window?.firstResponder
            let stillInTitle = (self.inlineTitleField != nil && fr === self.inlineTitleField?.currentEditor())
            let stillInPage = (self.inlinePageField != nil && fr === self.inlinePageField?.currentEditor())
            if !stillInTitle && !stillInPage {
                self.commitInlineEdit()
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingAreaRef { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingAreaRef = t
    }

    var onHoverChanged: ((LeafBookmarkEditorRow, Bool) -> Void)?

    func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        if !isEditing {
            handleView.alphaValue = hovered ? 0.7 : (isSelected ? 0.55 : 0.0)
            jumpBtn.alphaValue = hovered ? 0.95 : 0.0
        } else {
            jumpBtn.alphaValue = 0.0
        }
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(self, true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(self, false)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 2 && bounds.height > 2 else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = LeafTactileDrawing.safeRoundedRect(rect, radius: 9)

            if isSelected || isEditing {
                ctx.addPath(path)
                ctx.setFillColor(LeafTheme.accentSoft.cgColor)
                ctx.fillPath()

                ctx.addPath(path)
                ctx.setStrokeColor(LeafTheme.accent.withAlphaComponent(0.32).cgColor)
                ctx.setLineWidth(0.75)
                ctx.strokePath()
            } else if isHovered {
                ctx.addPath(path)
                ctx.setFillColor(LeafTheme.surfaceMuted.withAlphaComponent(0.65).cgColor)
                ctx.fillPath()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard !isEditing else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let hitPage = badgeView.frame.insetBy(dx: -4, dy: -4).contains(pt)
        if event.clickCount == 2 {
            onEnterEdit(hitPage)
            return
        }
        mouseDownPoint = event.locationInWindow
        isDraggingRow = false
        let mods = event.modifierFlags
        let plainClick = !mods.contains(.shift) && !mods.contains(.command)
        wasSingleSelectedOnMouseDown = isSingleSelected && plainClick
        wasMultiSelectedOnMouseDown = isSelected && !isSingleSelected && plainClick
        mouseDownHitPage = hitPage
        if !wasSingleSelectedOnMouseDown && !wasMultiSelectedOnMouseDown {
            onSelect(mods.contains(.shift), mods.contains(.command))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isEditing, let start = mouseDownPoint else { return }
        let cur = event.locationInWindow
        if !isDraggingRow && hypot(cur.x - start.x, cur.y - start.y) >= 5 {
            isDraggingRow = true
            NSCursor.closedHand.push()
        }
        if isDraggingRow {
            onDragUpdated(cur)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            mouseDownPoint = nil
            wasSingleSelectedOnMouseDown = false
            wasMultiSelectedOnMouseDown = false
        }
        if isDraggingRow {
            NSCursor.pop()
            isDraggingRow = false
            onDragEnded()
            return
        }
        if !isEditing {
            let pt = convert(event.locationInWindow, from: nil)
            if bounds.contains(pt) {
                if wasSingleSelectedOnMouseDown {
                    onEnterEdit(mouseDownHitPage)
                } else if wasMultiSelectedOnMouseDown {
                    onSelect(false, false)
                }
            }
        }
    }
}

// MARK: - 2-Pane Live-Preview Text Bookmark Modal (Clean Header Clipping + Uncluttered Footer)

@MainActor
private final class BookmarkTextSheetWindow: NSWindow, NSDraggingDestination, NSTextViewDelegate {
    private let vm: AppViewModel
    private let textView = NSTextView()
    private let previewCountLabel = LeafTheme.makeLabel(L10n.t("解析预览 · 0 条", "Preview · 0 items"), size: LeafMetrics.fontCaption, weight: .semibold, color: LeafTheme.textSecondary, monospacedDigits: true)
    private let previewStack = NSStackView()
    private let previewScroll = NSScrollView()
    private let previewDoc = LeafFlippedView()

    init(vm: AppViewModel) {
        self.vm = vm
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        title = L10n.t("文本书签编辑器", "Text Bookmark Editor")
        minSize = NSSize(width: 680, height: 460)
        registerForDraggedTypes([.fileURL])

        let root = LeafFlippedView()
        root.fillColor = LeafTheme.windowBg
        contentView = root

        let headerHint = LeafTheme.makeLabel(
            L10n.t("每行一条：行首 Tab（或 2 空格）决定层级，末尾 Tab 后跟页码；支持直接拖入 .txt 文件", "One per line: leading Tab (or 2 spaces) sets level, trailing Tab + page number; drop .txt files directly"),
            size: LeafMetrics.fontCaption,
            color: LeafTheme.textSecondary
        )

        // Left Pane: Monospace Editor (cleanly clipped rounded card with adaptive border)
        let leftPane = LeafFlippedView()
        leftPane.translatesAutoresizingMaskIntoConstraints = false
        leftPane.wantsLayer = true
        leftPane.layer?.cornerRadius = LeafMetrics.radiusCard
        leftPane.layer?.masksToBounds = true
        leftPane.cornerRadius = LeafMetrics.radiusCard
        leftPane.borderWidth = 0.75
        leftPane.borderColor = LeafTheme.border
        leftPane.fillColor = LeafTheme.fieldBg

        let editorTitle = LeafTheme.makeLabel(L10n.t("纯文本输入", "Plain Text"), size: LeafMetrics.fontCaption, weight: .semibold, color: LeafTheme.textSecondary)
        let leftHeader = LeafFlippedView()
        leftHeader.translatesAutoresizingMaskIntoConstraints = false
        leftHeader.fillColor = LeafTheme.surface
        leftHeader.addSubview(editorTitle)

        let leftDiv = LeafDivider(axis: .horizontal)

        let editorScroll = NSScrollView()
        editorScroll.translatesAutoresizingMaskIntoConstraints = false
        editorScroll.hasVerticalScroller = true
        editorScroll.drawsBackground = false

        textView.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textColor = LeafTheme.textPrimary
        textView.drawsBackground = false
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.string = BookmarkEngine.formatText(vm.bookmarks)
        textView.autoresizingMask = [.width]
        textView.delegate = self
        editorScroll.documentView = textView

        leftPane.addSubview(leftHeader)
        leftPane.addSubview(leftDiv)
        leftPane.addSubview(editorScroll)

        // Right Pane: Live Parsed Tree Preview (cleanly clipped rounded card with adaptive border)
        let rightPane = LeafFlippedView()
        rightPane.translatesAutoresizingMaskIntoConstraints = false
        rightPane.wantsLayer = true
        rightPane.layer?.cornerRadius = LeafMetrics.radiusCard
        rightPane.layer?.masksToBounds = true
        rightPane.cornerRadius = LeafMetrics.radiusCard
        rightPane.borderWidth = 0.75
        rightPane.borderColor = LeafTheme.border
        rightPane.fillColor = LeafTheme.cardBg

        let rightHeader = LeafFlippedView()
        rightHeader.translatesAutoresizingMaskIntoConstraints = false
        rightHeader.fillColor = LeafTheme.surface
        rightHeader.addSubview(previewCountLabel)

        let rightDiv = LeafDivider(axis: .horizontal)

        previewScroll.translatesAutoresizingMaskIntoConstraints = false
        previewScroll.hasVerticalScroller = true
        previewScroll.drawsBackground = false
        previewDoc.translatesAutoresizingMaskIntoConstraints = false

        previewStack.orientation = .vertical
        previewStack.alignment = .leading
        previewStack.spacing = 3
        previewStack.translatesAutoresizingMaskIntoConstraints = false
        previewDoc.addSubview(previewStack)
        previewScroll.documentView = previewDoc

        rightPane.addSubview(rightHeader)
        rightPane.addSubview(rightDiv)
        rightPane.addSubview(previewScroll)

        // Split Container
        let splitRow = NSStackView(views: [leftPane, rightPane])
        splitRow.orientation = .horizontal
        splitRow.distribution = .fillEqually
        splitRow.spacing = 12
        splitRow.translatesAutoresizingMaskIntoConstraints = false

        // Clean, uncluttered footer: Left (导入 .txt… + 更多▾), Right (取消 / 追加 / 替换导入)
        let importTxtBtn = LeafTactileButton(title: L10n.t("导入 .txt…", "Import .txt…"), systemImage: "square.and.arrow.down", tone: .secondary) { [weak self] in
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.plainText]
            panel.canChooseFiles = true
            panel.title = L10n.t("导入书签文本 (.txt)", "Import Bookmark Text (.txt)")
            panel.directoryURL = self?.vm.preferredDirectoryURL
            if panel.runModal() == .OK, let url = panel.url, let content = try? String(contentsOf: url, encoding: .utf8) {
                self?.vm.rememberDirectory(from: url)
                self?.textView.string = content
                self?.refreshPreview()
            }
        }
        let moreMenuBtn = LeafActionMenuButton(title: L10n.t("更多", "More"), systemImage: "ellipsis.circle") { [weak self] in
            guard let self else { return [] }
            return [
                LeafMenuOption(title: L10n.t("载入当前书签", "Load Current Bookmarks"), systemImage: "arrow.counterclockwise") { [weak self] in
                    guard let self else { return }
                    self.textView.string = BookmarkEngine.formatText(self.vm.bookmarks)
                    self.refreshPreview()
                },
                LeafMenuOption(title: L10n.t("导出 .txt…", "Export .txt…"), systemImage: "square.and.arrow.up") { [weak self] in
                    guard let self else { return }
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [.plainText]
                    panel.nameFieldStringValue = "bookmarks.txt"
                    panel.title = L10n.t("导出书签文本 (.txt)", "Export Bookmark Text (.txt)")
                    panel.directoryURL = self.vm.preferredDirectoryURL
                    if panel.runModal() == .OK, let url = panel.url {
                        self.vm.rememberDirectory(from: url)
                        try? self.textView.string.write(to: url, atomically: true, encoding: .utf8)
                        self.vm.showToast(L10n.t("已导出书签文本至 \(url.lastPathComponent)", "Exported bookmark text to \(url.lastPathComponent)"))
                    }
                },
                LeafMenuOption(title: L10n.t("复制全部文本", "Copy All Text"), systemImage: "doc.on.doc") { [weak self] in
                    guard let self else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(self.textView.string, forType: .string)
                    self.vm.showToast(L10n.t("已复制书签文本到剪贴板", "Copied bookmark text to clipboard"), kind: .info)
                },
                LeafMenuOption(title: L10n.t("清空编辑区", "Clear Editor"), systemImage: "trash") { [weak self] in
                    guard let self else { return }
                    self.textView.string = ""
                    self.refreshPreview()
                }
            ]
        }

        let cancelBtn = LeafTactileButton(title: L10n.t("取消", "Cancel"), tone: .secondary, horizontalPadding: 14) { [weak self] in
            guard let self, let parent = self.sheetParent else { return }
            parent.endSheet(self)
        }
        let appendBtn = LeafTactileButton(title: L10n.t("追加导入", "Append"), tone: .secondary, horizontalPadding: 14) { [weak self] in
            guard let self, let parent = self.sheetParent else { return }
            self.vm.importBookmarksText(self.textView.string, replace: false)
            parent.endSheet(self)
        }
        let replaceBtn = LeafTactileButton(title: L10n.t("替换导入", "Replace All"), tone: .prominent, horizontalPadding: 16) { [weak self] in
            guard let self, let parent = self.sheetParent else { return }
            self.vm.importBookmarksText(self.textView.string, replace: true)
            parent.endSheet(self)
        }

        let btnRow = NSStackView(views: [importTxtBtn, moreMenuBtn, NSView(), cancelBtn, appendBtn, replaceBtn])
        btnRow.orientation = .horizontal
        btnRow.alignment = .centerY
        btnRow.spacing = 8
        btnRow.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(headerHint)
        root.addSubview(splitRow)
        root.addSubview(btnRow)

        NSLayoutConstraint.activate([
            headerHint.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            headerHint.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            headerHint.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

            splitRow.topAnchor.constraint(equalTo: headerHint.bottomAnchor, constant: 10),
            splitRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            splitRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            splitRow.bottomAnchor.constraint(equalTo: btnRow.topAnchor, constant: -12),

            leftHeader.topAnchor.constraint(equalTo: leftPane.topAnchor),
            leftHeader.leadingAnchor.constraint(equalTo: leftPane.leadingAnchor),
            leftHeader.trailingAnchor.constraint(equalTo: leftPane.trailingAnchor),
            leftHeader.heightAnchor.constraint(equalToConstant: 34),
            editorTitle.leadingAnchor.constraint(equalTo: leftHeader.leadingAnchor, constant: 12),
            editorTitle.centerYAnchor.constraint(equalTo: leftHeader.centerYAnchor),

            leftDiv.topAnchor.constraint(equalTo: leftHeader.bottomAnchor),
            leftDiv.leadingAnchor.constraint(equalTo: leftPane.leadingAnchor),
            leftDiv.trailingAnchor.constraint(equalTo: leftPane.trailingAnchor),

            editorScroll.topAnchor.constraint(equalTo: leftDiv.bottomAnchor),
            editorScroll.leadingAnchor.constraint(equalTo: leftPane.leadingAnchor),
            editorScroll.trailingAnchor.constraint(equalTo: leftPane.trailingAnchor),
            editorScroll.bottomAnchor.constraint(equalTo: leftPane.bottomAnchor),

            rightHeader.topAnchor.constraint(equalTo: rightPane.topAnchor),
            rightHeader.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor),
            rightHeader.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor),
            rightHeader.heightAnchor.constraint(equalToConstant: 34),
            previewCountLabel.leadingAnchor.constraint(equalTo: rightHeader.leadingAnchor, constant: 12),
            previewCountLabel.centerYAnchor.constraint(equalTo: rightHeader.centerYAnchor),

            rightDiv.topAnchor.constraint(equalTo: rightHeader.bottomAnchor),
            rightDiv.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor),
            rightDiv.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor),

            previewScroll.topAnchor.constraint(equalTo: rightDiv.bottomAnchor),
            previewScroll.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor),
            previewScroll.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor),
            previewScroll.bottomAnchor.constraint(equalTo: rightPane.bottomAnchor),

            previewDoc.topAnchor.constraint(equalTo: previewScroll.contentView.topAnchor),
            previewDoc.leadingAnchor.constraint(equalTo: previewScroll.contentView.leadingAnchor),
            previewDoc.trailingAnchor.constraint(equalTo: previewScroll.contentView.trailingAnchor),
            previewDoc.widthAnchor.constraint(equalTo: previewScroll.contentView.widthAnchor),

            previewStack.topAnchor.constraint(equalTo: previewDoc.topAnchor, constant: 8),
            previewStack.leadingAnchor.constraint(equalTo: previewDoc.leadingAnchor, constant: 10),
            previewStack.trailingAnchor.constraint(equalTo: previewDoc.trailingAnchor, constant: -10),
            previewStack.bottomAnchor.constraint(equalTo: previewDoc.bottomAnchor, constant: -10),

            btnRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            btnRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            btnRow.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14)
        ])

        refreshPreview()
    }

    func textDidChange(_ notification: Notification) {
        refreshPreview()
    }

    private func refreshPreview() {
        let maxP = vm.docInfo?.pageCount ?? 9999
        let parsed = BookmarkEngine.parseTextDetailed(textView.string, maxPage: maxP)
        let warnSuffix = parsed.warnings.isEmpty ? "" : L10n.t(" · \(parsed.warnings.count) 条提示", " · \(parsed.warnings.count) warnings")
        previewCountLabel.stringValue = L10n.t("解析预览 · 共 \(parsed.items.count) 条\(warnSuffix)", "Preview · \(parsed.items.count) items\(warnSuffix)")

        for v in previewStack.arrangedSubviews {
            previewStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        if parsed.items.isEmpty && parsed.warnings.isEmpty {
            let emptyLbl = LeafTheme.makeLabel(L10n.t("暂无解析结果", "No parsed items"), size: LeafMetrics.fontCaption, color: LeafTheme.textTertiary)
            previewStack.addArrangedSubview(emptyLbl)
            return
        }

        for item in parsed.items.prefix(300) {
            let row = LeafFlippedView()
            row.translatesAutoresizingMaskIntoConstraints = false
            let indent = CGFloat(min(item.level, 6)) * 16
            let marker = LeafTheme.makeLabel(item.level == 0 ? "•" : "└", size: 11, color: LeafTheme.textTertiary)
            let titleLbl = LeafTheme.makeLabel(item.title, size: LeafMetrics.fontCaption, color: LeafTheme.textPrimary)
            titleLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let pgLbl = LeafTheme.makeLabel("\(item.page)", size: LeafMetrics.fontMicro, weight: .medium, color: LeafTheme.textSecondary, monospacedDigits: true, alignment: .right)

            row.addSubview(marker)
            row.addSubview(titleLbl)
            row.addSubview(pgLbl)
            NSLayoutConstraint.activate([
                row.heightAnchor.constraint(equalToConstant: 24),
                marker.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: indent),
                marker.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                titleLbl.leadingAnchor.constraint(equalTo: marker.trailingAnchor, constant: 6),
                titleLbl.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: pgLbl.leadingAnchor, constant: -8),
                pgLbl.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -2),
                pgLbl.centerYAnchor.constraint(equalTo: row.centerYAnchor)
            ])
            previewStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: previewStack.widthAnchor).isActive = true
        }

        if parsed.items.count > 300 {
            let more = LeafTheme.makeLabel(L10n.t("… 其余 \(parsed.items.count - 300) 条已省略预览，导入时会完整写入", "… \(parsed.items.count - 300) more items omitted from preview (all will be imported)"), size: LeafMetrics.fontMicro, color: LeafTheme.textTertiary)
            previewStack.addArrangedSubview(more)
        }

        if !parsed.warnings.isEmpty {
            previewStack.addArrangedSubview(LeafDivider(axis: .horizontal))
            for w in parsed.warnings.prefix(20) {
                let wl = LeafTheme.makeLabel("⚠ \(w)", size: LeafMetrics.fontMicro, color: LeafTheme.amber)
                wl.maximumNumberOfLines = 0
                wl.lineBreakMode = .byWordWrapping
                previewStack.addArrangedSubview(wl)
                wl.widthAnchor.constraint(equalTo: previewStack.widthAnchor).isActive = true
            }
        }
    }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              let first = urls.first,
              let content = try? String(contentsOf: first, encoding: .utf8) else { return false }
        textView.string = content
        refreshPreview()
        return true
    }
}
