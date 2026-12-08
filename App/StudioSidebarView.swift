import AppKit
import Combine

/// Pure AppKit Left Sidebar of Scan Studio:
/// 1) 缩略图（顶部「图文检测」与「跳转」NSPopover + 可展开筛选条 + 缩略图列表）
/// 2) 书签（纯只读定位导航）
@MainActor
final class StudioSidebarNSView: LeafFlippedView {
    private let vm: AppViewModel
    private var cancellables = Set<AnyCancellable>()
    private var syncPending = false

    private let tabSegment: LeafSegmentedControl<SidebarTab>
    private let thumbsContainer = LeafFlippedView()
    private let bookmarksContainer = LeafFlippedView()

    // Thumbs toolbar
    private let analyzeBtn: LeafTactileButton
    private let jumpBtn: LeafTactileButton
    private let analyzeProgress = LeafProgressBar()
    private let filterRow = NSStackView()
    private let filterSeg: LeafSegmentedControl<ThumbFilter>
    private let rescanBtn: LeafTactileButton

    private let thumbScroll = NSScrollView()
    private let thumbDocView = LeafFlippedView()
    private let thumbStack = NSStackView()
    private let thumbEmptyView = LeafEmptyStateView(style: .compact, symbolName: "line.3.horizontal.decrease.circle", title: L10n.t("当前筛选无匹配页面", "No matching pages"))

    private var thumbCardViews: [Int: LeafThumbnailCardView] = [:]
    private var lastRenderedPages: [Int] = []
    private var lastScrolledPage: Int = -1
    private var lastThumbDocId: String? = nil
    private var lastThumbCurrentPage: Int = -1
    private var lastThumbSelectedPages: Set<Int> = []
    private var lastThumbCacheCount: Int = -1
    private var lastThumbImagesCount: Int = -1
    private var lastThumbOptionsRev: Int = -1
    private var lastFilterSig: String = ""

    // Read-only bookmarks pane
    private let bmScroll = NSScrollView()
    private let bmDocView = LeafFlippedView()
    private let bmStack = NSStackView()
    private let bmEmptyView = LeafEmptyStateView(style: .compact, symbolName: "bookmark", title: L10n.t("暂无书签目录", "No Bookmarks"), subtitle: L10n.t("可在书签编辑中新建或批量导入", "Create or import in Bookmarks"))
    private let bmFooter = LeafFlippedView()
    private let bmCountLabel = LeafTheme.makeLabel("", size: LeafMetrics.fontCaption, color: LeafTheme.textTertiary)
    private var lastBookmarkSignature: String = ""

    private var jumpPopover: NSPopover?

    init(vm: AppViewModel) {
        self.vm = vm
        self.tabSegment = LeafSegmentedControl(
            options: [(L10n.t("缩略图", "Pages"), .thumbs), (L10n.t("书签", "Bookmarks"), .bookmarks)],
            selection: vm.sidebarTab
        )
        self.analyzeBtn = LeafTactileButton(title: L10n.t("图文检测", "Detect"), systemImage: "photo.on.rectangle", horizontalPadding: 8)
        self.jumpBtn = LeafTactileButton(title: L10n.t("跳转", "Go to"), systemImage: "arrow.right.to.line", horizontalPadding: 8)
        self.filterSeg = LeafSegmentedControl(
            options: [(L10n.t("全部", "All"), .all), (L10n.t("含图 0", "Img 0"), .withImage), (L10n.t("无图", "Text"), .noImage)],
            selection: vm.thumbFilter
        )
        self.rescanBtn = LeafTactileButton(systemImage: "arrow.clockwise", tone: .icon, horizontalPadding: 6)

        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        fillColor = LeafTheme.surface

        setupLayout()
        bindViewModel()
        syncAll()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setupLayout() {
        tabSegment.onSelectionChange = { [weak self] tab in
            self?.vm.sidebarTab = tab
        }

        let topDivider = LeafDivider(axis: .horizontal)
        addSubview(tabSegment)
        addSubview(topDivider)
        addSubview(thumbsContainer)
        addSubview(bookmarksContainer)

        thumbsContainer.translatesAutoresizingMaskIntoConstraints = false
        bookmarksContainer.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            tabSegment.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            tabSegment.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            tabSegment.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            tabSegment.heightAnchor.constraint(equalToConstant: LeafMetrics.controlHeightRegular),

            topDivider.topAnchor.constraint(equalTo: tabSegment.bottomAnchor, constant: 7),
            topDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: trailingAnchor),

            thumbsContainer.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
            thumbsContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            thumbsContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            thumbsContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            bookmarksContainer.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
            bookmarksContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            bookmarksContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            bookmarksContainer.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        setupThumbsPane()
        setupBookmarksPane()
    }

    private func setupThumbsPane() {
        analyzeBtn.toolTip = L10n.t("扫描全书并按是否含插图区域筛选页面", "Scan document to filter pages with illustrations")
        analyzeBtn.onClick = { [weak self] in
            guard let self else { return }
            if self.vm.hasBatchAnalyzed && !self.vm.isBatchAnalyzing {
                self.vm.showFilterBar.toggle()
            } else {
                self.vm.batchAnalyzeAllPages()
            }
        }

        jumpBtn.toolTip = L10n.t("跳转到指定页码", "Jump to page")
        jumpBtn.onClick = { [weak self] in
            self?.showJumpPopover()
        }

        let btnRow = NSStackView(views: [analyzeBtn, jumpBtn])
        btnRow.orientation = .horizontal
        btnRow.distribution = .fillEqually
        btnRow.spacing = 6
        btnRow.translatesAutoresizingMaskIntoConstraints = false

        filterSeg.onSelectionChange = { [weak self] f in
            self?.vm.thumbFilter = f
        }
        rescanBtn.toolTip = L10n.t("重新扫描或切换识别方式", "Rescan or switch detection engine")
        rescanBtn.fixedWidth = 28
        rescanBtn.onClick = { [weak self] in
            guard let self else { return }
            self.showDetectEngineMenu(anchor: self.rescanBtn)
        }

        filterRow.orientation = .horizontal
        filterRow.alignment = .centerY
        filterRow.spacing = 5
        filterRow.addArrangedSubview(filterSeg)
        filterRow.addArrangedSubview(rescanBtn)
        filterRow.translatesAutoresizingMaskIntoConstraints = false

        let toolbarStack = NSStackView(views: [btnRow, analyzeProgress, filterRow])
        toolbarStack.orientation = .vertical
        toolbarStack.alignment = .leading
        toolbarStack.spacing = 6
        toolbarStack.translatesAutoresizingMaskIntoConstraints = false

        let div = LeafDivider(axis: .horizontal)

        thumbScroll.translatesAutoresizingMaskIntoConstraints = false
        thumbScroll.drawsBackground = false
        thumbScroll.hasVerticalScroller = true
        thumbScroll.autohidesScrollers = true
        thumbScroll.scrollerStyle = .overlay
        thumbScroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleThumbScrollBoundsChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: thumbScroll.contentView
        )

        thumbDocView.translatesAutoresizingMaskIntoConstraints = false
        thumbStack.orientation = .vertical
        thumbStack.alignment = .centerX
        thumbStack.spacing = 8
        thumbStack.translatesAutoresizingMaskIntoConstraints = false
        thumbDocView.addSubview(thumbStack)
        thumbScroll.documentView = thumbDocView

        thumbsContainer.addSubview(toolbarStack)
        thumbsContainer.addSubview(div)
        thumbsContainer.addSubview(thumbScroll)
        thumbsContainer.addSubview(thumbEmptyView)

        NSLayoutConstraint.activate([
            toolbarStack.topAnchor.constraint(equalTo: thumbsContainer.topAnchor, constant: 7),
            toolbarStack.leadingAnchor.constraint(equalTo: thumbsContainer.leadingAnchor, constant: 9),
            toolbarStack.trailingAnchor.constraint(equalTo: thumbsContainer.trailingAnchor, constant: -9),
            btnRow.widthAnchor.constraint(equalTo: toolbarStack.widthAnchor),
            analyzeProgress.widthAnchor.constraint(equalTo: toolbarStack.widthAnchor),
            filterRow.widthAnchor.constraint(equalTo: toolbarStack.widthAnchor),
            filterSeg.heightAnchor.constraint(equalToConstant: LeafMetrics.controlHeightRegular),

            div.topAnchor.constraint(equalTo: toolbarStack.bottomAnchor, constant: 7),
            div.leadingAnchor.constraint(equalTo: thumbsContainer.leadingAnchor),
            div.trailingAnchor.constraint(equalTo: thumbsContainer.trailingAnchor),

            thumbScroll.topAnchor.constraint(equalTo: div.bottomAnchor),
            thumbScroll.leadingAnchor.constraint(equalTo: thumbsContainer.leadingAnchor),
            thumbScroll.trailingAnchor.constraint(equalTo: thumbsContainer.trailingAnchor),
            thumbScroll.bottomAnchor.constraint(equalTo: thumbsContainer.bottomAnchor),

            thumbDocView.topAnchor.constraint(equalTo: thumbScroll.contentView.topAnchor),
            thumbDocView.leadingAnchor.constraint(equalTo: thumbScroll.contentView.leadingAnchor),
            thumbDocView.trailingAnchor.constraint(equalTo: thumbScroll.contentView.trailingAnchor),
            thumbDocView.widthAnchor.constraint(equalTo: thumbScroll.contentView.widthAnchor),

            thumbStack.topAnchor.constraint(equalTo: thumbDocView.topAnchor, constant: 9),
            thumbStack.leadingAnchor.constraint(equalTo: thumbDocView.leadingAnchor, constant: 9),
            thumbStack.trailingAnchor.constraint(equalTo: thumbDocView.trailingAnchor, constant: -9),
            thumbStack.bottomAnchor.constraint(equalTo: thumbDocView.bottomAnchor, constant: -9),

            thumbEmptyView.topAnchor.constraint(equalTo: div.bottomAnchor),
            thumbEmptyView.leadingAnchor.constraint(equalTo: thumbsContainer.leadingAnchor),
            thumbEmptyView.trailingAnchor.constraint(equalTo: thumbsContainer.trailingAnchor),
            thumbEmptyView.bottomAnchor.constraint(equalTo: thumbsContainer.bottomAnchor)
        ])
    }

    private func setupBookmarksPane() {
        bmScroll.translatesAutoresizingMaskIntoConstraints = false
        bmScroll.drawsBackground = false
        bmScroll.hasVerticalScroller = true
        bmScroll.autohidesScrollers = true
        bmScroll.scrollerStyle = .overlay

        bmDocView.translatesAutoresizingMaskIntoConstraints = false
        bmStack.orientation = .vertical
        bmStack.alignment = .leading
        bmStack.spacing = 3
        bmStack.translatesAutoresizingMaskIntoConstraints = false
        bmDocView.addSubview(bmStack)
        bmScroll.documentView = bmDocView

        let footerDiv = LeafDivider(axis: .horizontal)
        bmFooter.translatesAutoresizingMaskIntoConstraints = false
        bmFooter.fillColor = LeafTheme.surface

        let editBmBtn = LeafTactileButton(title: L10n.t("编辑书签 ↗", "Edit ↗"), tone: .secondary, horizontalPadding: 9) { [weak self] in
            self?.vm.activeMode = .bookmarks
        }
        let footerRow = NSStackView(views: [bmCountLabel, NSView(), editBmBtn])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.translatesAutoresizingMaskIntoConstraints = false
        bmFooter.addSubview(footerRow)

        bmEmptyView.configure(
            symbolName: "bookmark",
            title: L10n.t("暂无书签", "No Bookmarks"),
            actionTitle: L10n.t("前往书签编辑 ↗", "Open Bookmarks ↗"),
            actionTone: .secondary
        ) { [weak self] in
            self?.vm.activeMode = .bookmarks
        }

        bookmarksContainer.addSubview(bmScroll)
        bookmarksContainer.addSubview(footerDiv)
        bookmarksContainer.addSubview(bmFooter)
        bookmarksContainer.addSubview(bmEmptyView)

        NSLayoutConstraint.activate([
            bmScroll.topAnchor.constraint(equalTo: bookmarksContainer.topAnchor),
            bmScroll.leadingAnchor.constraint(equalTo: bookmarksContainer.leadingAnchor),
            bmScroll.trailingAnchor.constraint(equalTo: bookmarksContainer.trailingAnchor),
            bmScroll.bottomAnchor.constraint(equalTo: footerDiv.topAnchor),

            bmDocView.topAnchor.constraint(equalTo: bmScroll.contentView.topAnchor),
            bmDocView.leadingAnchor.constraint(equalTo: bmScroll.contentView.leadingAnchor),
            bmDocView.trailingAnchor.constraint(equalTo: bmScroll.contentView.trailingAnchor),
            bmDocView.widthAnchor.constraint(equalTo: bmScroll.contentView.widthAnchor),

            bmStack.topAnchor.constraint(equalTo: bmDocView.topAnchor, constant: 7),
            bmStack.leadingAnchor.constraint(equalTo: bmDocView.leadingAnchor, constant: 7),
            bmStack.trailingAnchor.constraint(equalTo: bmDocView.trailingAnchor, constant: -7),
            bmStack.bottomAnchor.constraint(equalTo: bmDocView.bottomAnchor, constant: -7),

            footerDiv.leadingAnchor.constraint(equalTo: bookmarksContainer.leadingAnchor),
            footerDiv.trailingAnchor.constraint(equalTo: bookmarksContainer.trailingAnchor),
            footerDiv.bottomAnchor.constraint(equalTo: bmFooter.topAnchor),

            bmFooter.leadingAnchor.constraint(equalTo: bookmarksContainer.leadingAnchor),
            bmFooter.trailingAnchor.constraint(equalTo: bookmarksContainer.trailingAnchor),
            bmFooter.bottomAnchor.constraint(equalTo: bookmarksContainer.bottomAnchor),

            footerRow.topAnchor.constraint(equalTo: bmFooter.topAnchor, constant: 6),
            footerRow.bottomAnchor.constraint(equalTo: bmFooter.bottomAnchor, constant: -6),
            footerRow.leadingAnchor.constraint(equalTo: bmFooter.leadingAnchor, constant: 10),
            footerRow.trailingAnchor.constraint(equalTo: bmFooter.trailingAnchor, constant: -10),

            bmEmptyView.topAnchor.constraint(equalTo: bookmarksContainer.topAnchor),
            bmEmptyView.leadingAnchor.constraint(equalTo: bookmarksContainer.leadingAnchor),
            bmEmptyView.trailingAnchor.constraint(equalTo: bookmarksContainer.trailingAnchor),
            bmEmptyView.bottomAnchor.constraint(equalTo: bookmarksContainer.bottomAnchor)
        ])
    }

    private func showJumpPopover() {
        guard let total = vm.docInfo?.pageCount, total > 0 else { return }
        if let existing = jumpPopover, existing.isShown {
            existing.close()
            return
        }
        let pop = NSPopover()
        pop.behavior = .transient
        let vc = NSViewController()
        let root = LeafFlippedView()
        root.translatesAutoresizingMaskIntoConstraints = false

        let header = LeafTheme.makeLabel(L10n.t("跳转到页码 (1–\(total))", "Go to page (1–\(total))"), size: LeafMetrics.fontCaption, weight: .semibold, color: LeafTheme.textSecondary)
        let field = LeafTextFieldView(placeholder: L10n.t("页码", "Page"), text: "\(vm.currentPage)")
        let goBtn = LeafTactileButton(title: L10n.t("跳转", "Go"), tone: .prominent, horizontalPadding: 12)

        let doJump: () -> Void = { [weak self, weak pop] in
            if let p = Int(field.text.trimmingCharacters(in: .whitespaces)) {
                self?.vm.goToPage(p)
            }
            pop?.close()
        }
        field.onSubmit = { _ in doJump() }
        goBtn.onClick = doJump

        let row = NSStackView(views: [field, goBtn])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false

        let vstack = NSStackView(views: [header, row])
        vstack.orientation = .vertical
        vstack.alignment = .leading
        vstack.spacing = 8
        vstack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(vstack)

        NSLayoutConstraint.activate([
            field.widthAnchor.constraint(equalToConstant: 86),
            vstack.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            vstack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            vstack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            vstack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10)
        ])
        vc.view = root
        pop.contentViewController = vc
        pop.show(relativeTo: jumpBtn.bounds, of: jumpBtn, preferredEdge: .maxY)
        self.jumpPopover = pop
        root.window?.makeFirstResponder(field.textField)
    }

    private func showDetectEngineMenu(anchor: NSView) {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let rescanItem = NSMenuItem(
            title: L10n.t("重新扫描", "Rescan"),
            action: #selector(triggerRescan(_:)),
            keyEquivalent: ""
        )
        rescanItem.target = self
        menu.addItem(rescanItem)
        menu.addItem(.separator())

        let heuristicItem = NSMenuItem(
            title: L10n.t("启发式算法", "Heuristic"),
            action: #selector(pickDetectEngine(_:)),
            keyEquivalent: ""
        )
        heuristicItem.target = self
        heuristicItem.tag = 0
        heuristicItem.state = vm.defaultOptions.aiLayoutDetect ? .off : .on
        menu.addItem(heuristicItem)

        let aiItem = NSMenuItem(
            title: L10n.t("AI 模型 (PP-DocLayoutV4)", "AI Model (PP-DocLayoutV4)"),
            action: #selector(pickDetectEngine(_:)),
            keyEquivalent: ""
        )
        aiItem.target = self
        aiItem.tag = 1
        aiItem.state = vm.defaultOptions.aiLayoutDetect ? .on : .off
        menu.addItem(aiItem)

        menu.addItem(.separator())

        let mgrItem = NSMenuItem(
            title: L10n.t("模型管理…", "Model Manager…"),
            action: #selector(openModelManager(_:)),
            keyEquivalent: ""
        )
        mgrItem.target = self
        mgrItem.image = LeafTheme.symbolImage("cpu", pointSize: 12, weight: .regular)
        menu.addItem(mgrItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 3), in: anchor)
    }

    @objc private func triggerRescan(_ sender: NSMenuItem) {
        vm.batchAnalyzeAllPages()
    }

    @objc private func openModelManager(_ sender: NSMenuItem) {
        ModelManagerWindowController.shared.show(relativeTo: window)
    }

    @objc private func pickDetectEngine(_ sender: NSMenuItem) {
        let useAI = (sender.tag == 1)
        if useAI && !VisionIntelligence.isDocLayoutModelAvailable {
            ModelManagerWindowController.shared.show(relativeTo: window)
            vm.showToast(L10n.t("请先在模型管理中下载 PP-DocLayoutV4 模型", "Download PP-DocLayoutV4 in Model Manager first"), kind: .info)
            return
        }
        vm.setLayoutDetectionEngine(useAI: useAI, triggerAnalyze: false)
        vm.batchAnalyzeAllPages()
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
            guard !self.isHiddenOrHasHiddenAncestor else { return }
            self.syncAll()
        }
    }

    func syncAll() {
        let hasDoc = vm.docInfo != nil
        tabSegment.selectedValue = vm.sidebarTab
        thumbsContainer.isHidden = (vm.sidebarTab != .thumbs)
        bookmarksContainer.isHidden = (vm.sidebarTab != .bookmarks)

        let isBatchHere = vm.isBatchAnalyzingCurrentDoc
        analyzeBtn.isEnabled = hasDoc
        analyzeBtn.titleText = isBatchHere ? L10n.t("停止检测", "Stop") : L10n.t("图文检测", "Detect")
        analyzeBtn.systemImageName = isBatchHere ? "stop.circle" : "photo.on.rectangle"
        analyzeBtn.tone = (vm.showFilterBar || isBatchHere) ? .active : .secondary

        jumpBtn.isEnabled = hasDoc
        analyzeProgress.isHidden = !isBatchHere
        analyzeProgress.progress = isBatchHere ? vm.batchAnalyzeProgress : 0

        filterRow.isHidden = !(vm.showFilterBar && vm.hasBatchAnalyzed)
        let filterSig = "\(vm.pagesWithImages.count)|\(L10n.isChinese)"
        if filterSig != lastFilterSig {
            lastFilterSig = filterSig
            filterSeg.options = [
                (L10n.t("全部", "All"), .all),
                (L10n.t("含图 \(vm.pagesWithImages.count)", "Img \(vm.pagesWithImages.count)"), .withImage),
                (L10n.t("无图", "Text"), .noImage)
            ]
        }
        filterSeg.selectedValue = vm.thumbFilter

        if vm.sidebarTab == .thumbs {
            syncThumbnails()
        } else {
            syncBookmarks()
        }
    }

    private func syncThumbnails() {
        guard let info = vm.docInfo, info.pageCount > 0 else {
            thumbScroll.isHidden = true
            thumbEmptyView.isHidden = true
            if !lastRenderedPages.isEmpty {
                clearThumbCards()
            }
            return
        }

        let pages = vm.filteredThumbnailPages
        if pages.isEmpty {
            thumbScroll.isHidden = true
            thumbEmptyView.isHidden = false
            thumbEmptyView.configure(
                symbolName: "line.3.horizontal.decrease.circle",
                title: L10n.t("无匹配页面", "No Matching Pages"),
                actionTitle: L10n.t("显示全部", "Show All"),
                actionTone: .secondary
            ) { [weak self] in
                self?.vm.thumbFilter = .all
            }
            return
        }

        thumbScroll.isHidden = false
        thumbEmptyView.isHidden = true

        let pagesChanged = (pages != lastRenderedPages || info.docId != lastThumbDocId)
        if pagesChanged {
            clearThumbCards()
            lastRenderedPages = pages
            lastThumbDocId = info.docId
            for p in pages {
                let card = LeafThumbnailCardView(page: p) { [weak self] page, shift, cmd in
                    self?.vm.handleThumbClick(page: page, shift: shift, command: cmd)
                }
                thumbCardViews[p] = card
                thumbStack.addArrangedSubview(card)
                card.widthAnchor.constraint(equalTo: thumbStack.widthAnchor).isActive = true
            }
        }

        let needsFullMetadataUpdate = pagesChanged
            || lastThumbCurrentPage != vm.currentPage
            || lastThumbSelectedPages != vm.selectedPages
            || lastThumbImagesCount != vm.pagesWithImages.count
            || lastThumbOptionsRev != vm.optionsRevision

        let needsImageOnlyUpdate = !needsFullMetadataUpdate && (lastThumbCacheCount != vm.thumbnails.count)

        if needsFullMetadataUpdate {
            lastThumbCurrentPage = vm.currentPage
            lastThumbSelectedPages = vm.selectedPages
            lastThumbCacheCount = vm.thumbnails.count
            lastThumbImagesCount = vm.pagesWithImages.count
            lastThumbOptionsRev = vm.optionsRevision

            let multiSelected = vm.selectedPages.count > 1
            for p in pages {
                guard let card = thumbCardViews[p] else { continue }
                let effMode = vm.effectiveOptions(for: p).mode
                let modeBadge = effMode == "orig" ? L10n.t("原色", "Color") : (effMode == "gray" ? L10n.t("灰度", "Gray") : L10n.t("黑白", "Mono"))
                let hasOverride = vm.hasPageOverride(p)
                let hasImg = vm.pagesWithImages.contains(p) || !(vm.pageOverrides[p]?.protectedRegions.isEmpty ?? true)
                let cg = vm.thumbnails[p]
                card.configure(
                    image: cg,
                    isCurrent: p == vm.currentPage,
                    isSelected: vm.selectedPages.contains(p),
                    showMultiCheck: multiSelected && vm.selectedPages.contains(p),
                    modeBadge: modeBadge,
                    isOrigMode: effMode == "orig",
                    hasOverride: hasOverride,
                    hasImage: hasImg
                )
            }
        } else if needsImageOnlyUpdate {
            lastThumbCacheCount = vm.thumbnails.count
            for p in pages {
                if let cg = vm.thumbnails[p], let card = thumbCardViews[p] {
                    card.updateImageIfNeeded(cg)
                }
            }
        }

        requestVisibleThumbnails()

        if lastScrolledPage != vm.currentPage, let card = thumbCardViews[vm.currentPage] {
            lastScrolledPage = vm.currentPage
            DispatchQueue.main.async { [weak self] in
                card.scrollToVisible(card.bounds.insetBy(dx: 0, dy: -24))
                self?.requestVisibleThumbnails()
            }
        }
    }

    @objc private func handleThumbScrollBoundsChanged(_ notification: Notification) {
        requestVisibleThumbnails()
    }

    /// Viewport-driven lazy thumbnail requests (±6 cards buffer) to avoid 500+ page render storms.
    private func requestVisibleThumbnails() {
        guard !lastRenderedPages.isEmpty, !thumbScroll.isHidden else { return }
        let count = lastRenderedPages.count
        let vis = thumbScroll.documentVisibleRect
        let startIdx: Int
        let endIdx: Int
        if vis.height <= 1 {
            let curIdx = lastRenderedPages.firstIndex(of: vm.currentPage) ?? 0
            startIdx = max(0, curIdx - 4)
            endIdx = min(count - 1, curIdx + 10)
        } else {
            let stride: CGFloat = 198 // 190pt card + 8pt stack spacing
            let topY = max(0, vis.minY - 9) - 6 * stride
            let botY = max(0, vis.maxY - 9) + 6 * stride
            startIdx = max(0, Int(floor(topY / stride)))
            endIdx = min(count - 1, Int(ceil(botY / stride)))
        }
        guard startIdx <= endIdx else { return }
        for idx in startIdx...endIdx {
            let p = lastRenderedPages[idx]
            if vm.thumbnails[p] == nil {
                vm.requestThumbnail(for: p)
            }
        }
    }

    private func clearThumbCards() {
        for v in thumbStack.arrangedSubviews {
            thumbStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        thumbCardViews.removeAll()
        lastRenderedPages = []
        lastThumbDocId = nil
        lastThumbCurrentPage = -1
        lastThumbSelectedPages = []
        lastThumbCacheCount = -1
        lastThumbImagesCount = -1
        lastThumbOptionsRev = -1
    }

    private func syncBookmarks() {
        guard vm.docInfo != nil else {
            bmEmptyView.isHidden = true
            bmScroll.isHidden = true
            bmFooter.isHidden = true
            return
        }
        let isEmpty = vm.bookmarks.isEmpty
        bmEmptyView.isHidden = !isEmpty
        bmScroll.isHidden = isEmpty
        bmFooter.isHidden = isEmpty
        if isEmpty { return }

        bmCountLabel.stringValue = L10n.t("共 \(vm.bookmarks.count) 条", "\(vm.bookmarks.count) items")
        let listSig = "\(vm.docInfo?.docId ?? "")|" + vm.bookmarks.map { "\($0.id):\($0.title):\($0.page):\($0.level)" }.joined(separator: ";")
        if listSig != lastBookmarkSignature {
            lastBookmarkSignature = listSig
            for v in bmStack.arrangedSubviews {
                bmStack.removeArrangedSubview(v)
                v.removeFromSuperview()
            }
            for bm in vm.bookmarks {
                let row = LeafReadOnlyBookmarkRow(bookmark: bm, isCurrentPage: bm.page == vm.currentPage) { [weak self] page in
                    self?.vm.goToPage(page)
                }
                bmStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: bmStack.widthAnchor).isActive = true
            }
        } else {
            for case let row as LeafReadOnlyBookmarkRow in bmStack.arrangedSubviews {
                row.setCurrentPage(row.page == vm.currentPage)
            }
        }
    }
}

// MARK: - LeafThumbnailCardView

private final class LeafThumbnailCardView: LeafFlippedView {
    let page: Int
    private let onClick: (Int, Bool, Bool) -> Void

    private var cgImage: CGImage?
    private var isCurrent = false
    private var isSelected = false
    private var showMultiCheck = false
    private var modeBadge = "黑白"
    private var isOrigMode = false
    private var hasOverride = false
    private var hasImage = false

    init(page: Int, onClick: @escaping (Int, Bool, Bool) -> Void) {
        self.page = page
        self.onClick = onClick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 190).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func updateImageIfNeeded(_ image: CGImage) {
        guard self.cgImage !== image else { return }
        self.cgImage = image
        needsDisplay = true
    }

    func configure(
        image: CGImage?,
        isCurrent: Bool,
        isSelected: Bool,
        showMultiCheck: Bool,
        modeBadge: String,
        isOrigMode: Bool,
        hasOverride: Bool,
        hasImage: Bool
    ) {
        let changed = (self.cgImage !== image)
            || self.isCurrent != isCurrent
            || self.isSelected != isSelected
            || self.showMultiCheck != showMultiCheck
            || self.modeBadge != modeBadge
            || self.isOrigMode != isOrigMode
            || self.hasOverride != hasOverride
            || self.hasImage != hasImage
        guard changed else { return }
        self.cgImage = image
        self.isCurrent = isCurrent
        self.isSelected = isSelected
        self.showMultiCheck = showMultiCheck
        self.modeBadge = modeBadge
        self.isOrigMode = isOrigMode
        self.hasOverride = hasOverride
        self.hasImage = hasImage
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let mods = event.modifierFlags
        onClick(page, mods.contains(.shift), mods.contains(.command))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let paperW: CGFloat = 118
            let paperH: CGFloat = 154
            let framePad: CGFloat = 3.5
            let frameW = paperW + framePad * 2
            let frameH = paperH + framePad * 2
            let frameRect = CGRect(x: floor((bounds.width - frameW) * 0.5), y: 4, width: frameW, height: frameH)
            let paperRect = CGRect(x: frameRect.minX + framePad, y: frameRect.minY + framePad, width: paperW, height: paperH)

            // Outer selection / current frame (2.0pt for current, crisp 1.0pt for non-current multi-select)
            if isCurrent || isSelected {
                let outerPath = LeafTactileDrawing.safeRoundedRect(frameRect, radius: 7.5)
                ctx.addPath(outerPath)
                ctx.setFillColor(LeafTheme.accent.withAlphaComponent(isCurrent ? 0.16 : 0.11).cgColor)
                ctx.fillPath()

                let lw: CGFloat = isCurrent ? 2.0 : 1.0
                let strokeRect = frameRect.insetBy(dx: lw * 0.5, dy: lw * 0.5)
                let strokePath = LeafTactileDrawing.safeRoundedRect(strokeRect, radius: 7.5)
                ctx.addPath(strokePath)
                ctx.setStrokeColor(LeafTheme.accent.withAlphaComponent(isCurrent ? 1.0 : 0.62).cgColor)
                ctx.setLineWidth(lw)
                ctx.strokePath()
            }

            // Paper sheet with shadow
            let paperPath = LeafTactileDrawing.safeRoundedRect(paperRect, radius: 4)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -1.5), blur: 3, color: NSColor.black.withAlphaComponent(0.09).cgColor)
            ctx.addPath(paperPath)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillPath()
            ctx.restoreGState()

            ctx.addPath(paperPath)
            ctx.setStrokeColor(LeafTheme.border.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(0.5)
            ctx.strokePath()

            // Thumbnail image aspect-fit inside 112x148
            if let img = cgImage {
                let maxW: CGFloat = 112
                let maxH: CGFloat = 148
                let scale = min(maxW / CGFloat(img.width), maxH / CGFloat(img.height))
                let dw = CGFloat(img.width) * scale
                let dh = CGFloat(img.height) * scale
                let imgRect = CGRect(
                    x: paperRect.midX - dw * 0.5,
                    y: paperRect.midY - dh * 0.5,
                    width: dw,
                    height: dh
                )
                ctx.saveGState()
                ctx.interpolationQuality = .high
                ctx.translateBy(x: imgRect.minX, y: imgRect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(img, in: CGRect(origin: .zero, size: imgRect.size))
                ctx.restoreGState()
            }

            // Top-left checkmark for multi-select
            if showMultiCheck, let chk = LeafTheme.symbolImage("checkmark.circle.fill", pointSize: 13, weight: .medium) {
                let tinted = LeafTactileButton.tintedImage(chk, color: LeafTheme.accent)
                let cx = paperRect.minX + 5
                let cy = paperRect.minY + 5
                let bg = CGRect(x: cx + 1, y: cy + 1, width: max(2, tinted.size.width - 2), height: max(2, tinted.size.height - 2))
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fillEllipse(in: bg)
                tinted.draw(in: CGRect(x: cx, y: cy, width: tinted.size.width, height: tinted.size.height), from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            }

            // Top-right badges (override dot + photo badge)
            var rightX = paperRect.maxX - 5
            if hasOverride {
                let dotR = CGRect(x: rightX - 7, y: paperRect.minY + 6, width: 7, height: 7)
                ctx.setFillColor(LeafTheme.accent.cgColor)
                ctx.fillEllipse(in: dotR)
                rightX -= 11
            }
            if hasImage {
                let badgeR = CGRect(x: rightX - 15, y: paperRect.minY + 4, width: 15, height: 15)
                ctx.setFillColor(LeafTheme.amber.cgColor)
                ctx.fillEllipse(in: badgeR)
                if let pImg = LeafTheme.symbolImage("photo.fill", pointSize: 8.5, weight: .medium) {
                    let tinted = LeafTactileButton.tintedImage(pImg, color: .white)
                    let ix = round(badgeR.midX - tinted.size.width * 0.5)
                    let iy = round(badgeR.midY - tinted.size.height * 0.5)
                    tinted.draw(in: CGRect(x: ix, y: iy, width: tinted.size.width, height: tinted.size.height), from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                }
            }

            // Bottom page pill + mode badge (identical 19pt pill height & vertically centered text)
            let pillH: CGFloat = 19
            let pageStr = L10n.t("第 \(page) 页", "P.\(page)") as NSString
            let pageFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: (isCurrent || isSelected) ? .semibold : .medium)
            let pageFg: NSColor = isCurrent ? .white : (isSelected ? LeafTheme.accent : LeafTheme.textSecondary)
            let pageAttrs: [NSAttributedString.Key: Any] = [.font: pageFont, .foregroundColor: pageFg]
            let pageSz = pageStr.size(withAttributes: pageAttrs)
            let pagePillW = ceil(pageSz.width) + 14

            let modeStr = modeBadge as NSString
            let modeFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
            let modeFg: NSColor = isOrigMode ? LeafTheme.amber : LeafTheme.textSecondary
            let modeAttrs: [NSAttributedString.Key: Any] = [.font: modeFont, .foregroundColor: modeFg]
            let modeSz = modeStr.size(withAttributes: modeAttrs)
            let modePillW = ceil(modeSz.width) + 12

            let totalPillW = pagePillW + 5 + modePillW
            let startX = floor((bounds.width - totalPillW) * 0.5)
            let rowY = frameRect.maxY + 5

            let pagePillRect = CGRect(x: startX, y: rowY, width: pagePillW, height: pillH)
            if isCurrent || isSelected {
                let pp = LeafTactileDrawing.safeRoundedRect(pagePillRect, radius: pillH * 0.5)
                ctx.addPath(pp)
                ctx.setFillColor((isCurrent ? LeafTheme.accentFill : LeafTheme.accentSoft).cgColor)
                ctx.fillPath()
                if isSelected && !isCurrent {
                    ctx.addPath(pp)
                    ctx.setStrokeColor(LeafTheme.accent.withAlphaComponent(0.42).cgColor)
                    ctx.setLineWidth(0.75)
                    ctx.strokePath()
                }
            }
            pageStr.draw(
                at: CGPoint(x: pagePillRect.minX + (pagePillW - pageSz.width) * 0.5, y: pagePillRect.minY + (pillH - pageSz.height) * 0.5),
                withAttributes: pageAttrs
            )

            let modePillRect = CGRect(x: pagePillRect.maxX + 5, y: rowY, width: modePillW, height: pillH)
            let mp = LeafTactileDrawing.safeRoundedRect(modePillRect, radius: pillH * 0.5)
            ctx.addPath(mp)
            ctx.setFillColor(LeafTheme.surfaceMuted.cgColor)
            ctx.fillPath()
            modeStr.draw(
                at: CGPoint(x: modePillRect.minX + (modePillW - modeSz.width) * 0.5, y: modePillRect.minY + (pillH - modeSz.height) * 0.5),
                withAttributes: modeAttrs
            )
        }
    }
}

// MARK: - LeafReadOnlyBookmarkRow

private final class LeafReadOnlyBookmarkRow: LeafFlippedView {
    let page: Int
    private let onSelect: (Int) -> Void
    private var isCurrentPageState: Bool
    private let bar = LeafFlippedView()
    private let titleLbl: NSTextField
    private let pagePill = LeafFlippedView()
    private let pageLbl: NSTextField

    init(bookmark: BookmarkItem, isCurrentPage: Bool, onSelect: @escaping (Int) -> Void) {
        self.page = bookmark.page
        self.isCurrentPageState = isCurrentPage
        self.onSelect = onSelect
        self.titleLbl = LeafTheme.makeLabel(
            bookmark.title,
            size: LeafMetrics.fontBody,
            weight: isCurrentPage ? .semibold : .regular,
            color: isCurrentPage ? LeafTheme.accent : LeafTheme.textPrimary
        )
        self.pageLbl = LeafTheme.makeLabel(
            "P.\(bookmark.page)",
            size: LeafMetrics.fontMicro,
            weight: .medium,
            color: isCurrentPage ? .white : LeafTheme.textSecondary,
            monospacedDigits: true
        )
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        cornerRadius = LeafMetrics.radiusControl
        fillColor = isCurrentPage ? LeafTheme.accentSoft : nil

        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.cornerRadius = 1.25
        bar.fillColor = isCurrentPage ? LeafTheme.accent : .clear

        titleLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        pagePill.translatesAutoresizingMaskIntoConstraints = false
        pagePill.cornerRadius = 8
        pagePill.fillColor = isCurrentPage ? LeafTheme.accentFill : LeafTheme.surfaceMuted
        pagePill.addSubview(pageLbl)
        NSLayoutConstraint.activate([
            pageLbl.leadingAnchor.constraint(equalTo: pagePill.leadingAnchor, constant: 6),
            pageLbl.trailingAnchor.constraint(equalTo: pagePill.trailingAnchor, constant: -6),
            pageLbl.topAnchor.constraint(equalTo: pagePill.topAnchor, constant: 2),
            pageLbl.bottomAnchor.constraint(equalTo: pagePill.bottomAnchor, constant: -2)
        ])

        addSubview(bar)
        addSubview(titleLbl)
        addSubview(pagePill)

        let indent = CGFloat(min(bookmark.level, 5)) * 12
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            bar.centerYAnchor.constraint(equalTo: centerYAnchor),
            bar.widthAnchor.constraint(equalToConstant: 2.5),
            bar.heightAnchor.constraint(equalToConstant: 18),

            titleLbl.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 6 + indent),
            titleLbl.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: pagePill.leadingAnchor, constant: -6),

            pagePill.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            pagePill.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    func setCurrentPage(_ isCurrentPage: Bool) {
        guard isCurrentPageState != isCurrentPage else { return }
        isCurrentPageState = isCurrentPage
        fillColor = isCurrentPage ? LeafTheme.accentSoft : nil
        bar.fillColor = isCurrentPage ? LeafTheme.accent : .clear
        titleLbl.font = NSFont.systemFont(ofSize: LeafMetrics.fontBody, weight: isCurrentPage ? .semibold : .regular)
        titleLbl.textColor = isCurrentPage ? LeafTheme.accent : LeafTheme.textPrimary
        pagePill.fillColor = isCurrentPage ? LeafTheme.accentFill : LeafTheme.surfaceMuted
        pageLbl.textColor = isCurrentPage ? .white : LeafTheme.textSecondary
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        onSelect(page)
    }
}
