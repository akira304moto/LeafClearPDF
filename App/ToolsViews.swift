import AppKit
import Combine

// MARK: - View 3: 结构优化 (Full-Height 2-Column Split — Well-Spaced Cards + Optimize First, Then Save!)

@MainActor
final class StructureOptimizeNSView: LeafFlippedView {
    private let vm: AppViewModel
    private var cancellables = Set<AnyCancellable>()
    private var syncPending = false

    // Left 320pt full-height configuration sidebar
    private let leftPanel = LeafFlippedView()
    private let fileNameLabel = LeafTheme.makeLabel(L10n.t("未打开文档", "No Document"), size: LeafMetrics.fontTitle, weight: .semibold, color: LeafTheme.textPrimary)
    private let fileMetaLabel = LeafTheme.makeLabel("", size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary, monospacedDigits: true)
    private let statusPill = LeafStatusPill(text: L10n.t("等待文档", "Idle"), tone: .neutral)

    private let codecSegment: LeafSegmentedControl<String>
    private let passThroughRow: LeafToggleRow
    private let dpiPopUp: LeafPopUpButton<Double>
    private let uniformWidthRow: LeafToggleRow
    private let keepBookmarksRow: LeafToggleRow
    private let denoiseRow: LeafToggleRow

    private let progressBox = NSStackView()
    private let progressBar = LeafProgressBar()
    private let progressMsg = LeafTheme.makeLabel("", size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary)

    private let runBtn = LeafTactileButton(title: L10n.t("开始优化", "Optimize"), systemImage: "bolt.fill", tone: .prominent, height: 34, horizontalPadding: 14)
    private let stopBtn = LeafTactileButton(title: L10n.t("停止优化", "Stop"), tone: .danger, height: 34, horizontalPadding: 14)
    private let saveBtn = LeafTactileButton(title: L10n.t("保存优化后的 PDF…", "Save Optimized PDF…"), systemImage: "square.and.arrow.down", tone: .prominent, height: 34, horizontalPadding: 14)

    // Right full-height results & log workspace
    private let rightPanel = LeafFlippedView()
    private let noDocEmptyView = LeafEmptyStateView(style: .regular, symbolName: "doc.badge.plus", title: L10n.t("打开 PDF 后可进行结构优化", "Open a PDF to Optimize Structure"))
    private let resultCard = LeafFlippedView()
    private let resultTitleLabel = LeafTheme.makeLabel(L10n.t("优化结果概览", "Optimization Summary"), size: LeafMetrics.fontBody, weight: .semibold, color: LeafTheme.textSecondary)
    private let saveHeaderBtn = LeafTactileButton(title: L10n.t("保存 PDF…", "Save PDF…"), systemImage: "square.and.arrow.down", tone: .prominent, height: 26, horizontalPadding: 12)
    private let statOrigVal = LeafTheme.makeLabel("—", size: 16, weight: .semibold, color: LeafTheme.textPrimary, monospacedDigits: true)
    private let statOutVal = LeafTheme.makeLabel("—", size: 16, weight: .semibold, color: LeafTheme.textPrimary, monospacedDigits: true)
    private let statSavedVal = LeafTheme.makeLabel("—", size: 16, weight: .bold, color: LeafTheme.accent, monospacedDigits: true)
    private let statPagesVal = LeafTheme.makeLabel("—", size: 16, weight: .semibold, color: LeafTheme.textPrimary, monospacedDigits: true)
    private var lastResultKey: String?

    private let logCard = LeafFlippedView()
    private let logTextView = NSTextView()
    private let logScroll = NSScrollView()
    private let logEmptyView = LeafEmptyStateView(style: .regular, symbolName: "bolt.fill", title: L10n.t("准备就绪", "Ready"))
    private var lastLogSig = ""

    init(vm: AppViewModel) {
        self.vm = vm
        self.codecSegment = LeafSegmentedControl(
            options: [
                (L10n.t("JBIG2 无损", "JB2 Lossless"), "jbig2_lossless"),
                (L10n.t("JBIG2 有损", "JB2 Lossy"), "jbig2_lossy"),
                ("CCITT G4", "ccitt_g4")
            ],
            selection: vm.optCodec,
            height: 30,
            fontSize: LeafMetrics.fontCaption
        )
        self.passThroughRow = LeafToggleRow(title: L10n.t("原生图片流无损直通", "Lossless Stream Pass-Through"), isOn: vm.optPassThrough, fontSize: LeafMetrics.fontBody) { _ in }
        self.dpiPopUp = LeafPopUpButton(
            options: [(L10n.t("保持原分辨率", "Native"), 0.0), ("300 DPI", 300.0), ("200 DPI", 200.0), ("150 DPI", 150.0)],
            selection: vm.optDpi,
            height: 28
        )
        self.uniformWidthRow = LeafToggleRow(title: L10n.t("统一页面宽度", "Uniform Page Width"), isOn: vm.optUniformWidth, fontSize: LeafMetrics.fontBody) { _ in }
        self.keepBookmarksRow = LeafToggleRow(title: L10n.t("保留书签目录", "Keep Bookmarks"), isOn: vm.optKeepBookmarks, fontSize: LeafMetrics.fontBody) { _ in }
        self.denoiseRow = LeafToggleRow(title: L10n.t("黑白轻度降噪", "Light Mono Denoise"), isOn: vm.optDenoise, fontSize: LeafMetrics.fontBody) { _ in }

        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        fillColor = LeafTheme.windowBg

        wireActions()
        setupLayout()
        bindViewModel()
        syncAll()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func wireActions() {
        codecSegment.onSelectionChange = { [weak self] v in self?.vm.optCodec = v }
        passThroughRow.toggleSwitch.onToggle = { [weak self] v in self?.vm.optPassThrough = v }
        dpiPopUp.onSelectionChange = { [weak self] v in self?.vm.optDpi = v }
        uniformWidthRow.toggleSwitch.onToggle = { [weak self] v in self?.vm.optUniformWidth = v }
        keepBookmarksRow.toggleSwitch.onToggle = { [weak self] v in self?.vm.optKeepBookmarks = v }
        denoiseRow.toggleSwitch.onToggle = { [weak self] v in self?.vm.optDenoise = v }

        runBtn.probeID = "tools_optimize_cta"
        runBtn.onClick = { [weak self] in self?.vm.runStructureOptimizeDialog() }
        stopBtn.onClick = { [weak self] in self?.vm.cancelStructureOptimize() }
        saveBtn.onClick = { [weak self] in self?.vm.saveOptimizedPDFDialog() }
        saveHeaderBtn.onClick = { [weak self] in self?.vm.saveOptimizedPDFDialog() }
    }

    private func setupLayout() {
        // --- Left Panel (320pt fixed width, comfortably spaced grouped cards, actions right below settings) ---
        leftPanel.translatesAutoresizingMaskIntoConstraints = false
        leftPanel.fillColor = LeafTheme.surface
        leftPanel.probeID = "tools_optimize_card"

        // Card 1: Document Info
        let docCard = LeafCardView(spacing: 6)
        let docHeaderRow = NSStackView(views: [fileNameLabel, NSView(), statusPill])
        docHeaderRow.orientation = .horizontal
        docHeaderRow.alignment = .centerY
        docHeaderRow.spacing = 8
        fileNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        docCard.addContentRow(docHeaderRow)
        docCard.addContentRow(fileMetaLabel)

        // Card 2: Compression & Layout Options (generous breathing room)
        let optsCard = LeafCardView(title: L10n.t("优化参数", "Settings"), spacing: 14)
        let codecTitle = LeafTheme.makeLabel(L10n.t("1-bit 编码格式", "1-bit Codec"), size: LeafMetrics.fontCaption, weight: .medium, color: LeafTheme.textSecondary)
        let codecBlock = NSStackView(views: [codecTitle, codecSegment])
        codecBlock.orientation = .vertical
        codecBlock.alignment = .leading
        codecBlock.spacing = 7
        codecSegment.widthAnchor.constraint(equalTo: codecBlock.widthAnchor).isActive = true

        let dpiLbl = LeafTheme.makeLabel(L10n.t("重采样分辨率", "Resample DPI"), size: LeafMetrics.fontBody, color: LeafTheme.textPrimary)
        dpiPopUp.widthAnchor.constraint(equalToConstant: 136).isActive = true
        let dpiRow = NSStackView(views: [dpiLbl, NSView(), dpiPopUp])
        dpiRow.orientation = .horizontal
        dpiRow.alignment = .centerY
        dpiRow.spacing = 8

        optsCard.addContentRow(codecBlock)
        optsCard.addContentRow(LeafDivider(axis: .horizontal))
        passThroughRow.toolTip = L10n.t("直接复用 PDF 内嵌原图流，不重新采样", "Reuse embedded PDF image streams without resampling")
        optsCard.addContentRow(passThroughRow)
        optsCard.addContentRow(dpiRow)
        optsCard.addContentRow(denoiseRow)
        optsCard.addContentRow(uniformWidthRow)
        optsCard.addContentRow(keepBookmarksRow)

        // Actions directly below settings card
        progressBox.orientation = .vertical
        progressBox.alignment = .leading
        progressBox.spacing = 6
        progressBox.addArrangedSubview(progressBar)
        progressBox.addArrangedSubview(progressMsg)
        progressBar.widthAnchor.constraint(equalTo: progressBox.widthAnchor).isActive = true

        let leftStack = NSStackView(views: [
            docCard,
            optsCard,
            progressBox,
            runBtn,
            stopBtn,
            saveBtn
        ])
        leftStack.orientation = .vertical
        leftStack.alignment = .leading
        leftStack.spacing = 12
        leftStack.setCustomSpacing(14, after: optsCard)
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        leftPanel.addSubview(leftStack)

        for v in [docCard, optsCard, progressBox, runBtn, stopBtn, saveBtn] {
            v.widthAnchor.constraint(equalTo: leftStack.widthAnchor).isActive = true
        }

        let splitDiv = LeafDivider(axis: .vertical)

        // --- Right Panel (Full-height KPI summary + expanding monospace log console) ---
        rightPanel.translatesAutoresizingMaskIntoConstraints = false
        rightPanel.fillColor = LeafTheme.windowBg

        resultCard.translatesAutoresizingMaskIntoConstraints = false
        resultCard.cornerRadius = LeafMetrics.radiusCard
        resultCard.borderWidth = 0.75
        resultCard.fillColor = LeafTheme.cardBg
        resultCard.borderColor = LeafTheme.border

        let resHead = NSStackView(views: [resultTitleLabel, NSView(), saveHeaderBtn])
        resHead.orientation = .horizontal
        resHead.alignment = .centerY

        let tile1 = makeStatTile(label: L10n.t("原始大小", "Original"), valueLabel: statOrigVal)
        let tile2 = makeStatTile(label: L10n.t("优化后", "Optimized"), valueLabel: statOutVal)
        let tile3 = makeStatTile(label: L10n.t("节省空间", "Saved"), valueLabel: statSavedVal)
        let tile4 = makeStatTile(label: L10n.t("处理页数 · 耗时", "Pages · Time"), valueLabel: statPagesVal)

        let statsGrid = NSStackView(views: [tile1, tile2, tile3, tile4])
        statsGrid.orientation = .horizontal
        statsGrid.distribution = .fillEqually
        statsGrid.spacing = 10

        let resStack = NSStackView(views: [resHead, statsGrid])
        resStack.orientation = .vertical
        resStack.alignment = .leading
        resStack.spacing = 12
        resStack.translatesAutoresizingMaskIntoConstraints = false
        resultCard.addSubview(resStack)

        logCard.translatesAutoresizingMaskIntoConstraints = false
        logCard.wantsLayer = true
        logCard.layer?.cornerRadius = LeafMetrics.radiusCard
        logCard.layer?.masksToBounds = true
        logCard.cornerRadius = LeafMetrics.radiusCard
        logCard.fillColor = LeafTheme.fieldBg
        logCard.borderColor = LeafTheme.border
        logCard.borderWidth = 0.75

        let logHeader = LeafFlippedView()
        logHeader.translatesAutoresizingMaskIntoConstraints = false
        logHeader.fillColor = LeafTheme.surface
        let logTitle = LeafTheme.makeLabel(L10n.t("运行日志", "Activity Log"), size: LeafMetrics.fontBody, weight: .semibold, color: LeafTheme.textPrimary)
        let copyLogBtn = LeafTactileButton(title: L10n.t("复制日志", "Copy Log"), tone: .secondary, height: 24, horizontalPadding: 10) { [weak self] in
            self?.vm.copyOptLogs()
        }
        let logHeaderRow = NSStackView(views: [logTitle, NSView(), copyLogBtn])
        logHeaderRow.orientation = .horizontal
        logHeaderRow.alignment = .centerY
        logHeaderRow.translatesAutoresizingMaskIntoConstraints = false
        logHeader.addSubview(logHeaderRow)

        let logDiv = LeafDivider(axis: .horizontal)

        logScroll.translatesAutoresizingMaskIntoConstraints = false
        logScroll.hasVerticalScroller = true
        logScroll.drawsBackground = false

        logTextView.isEditable = false
        logTextView.drawsBackground = false
        logTextView.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        logTextView.textColor = LeafTheme.textSecondary
        logTextView.textContainerInset = NSSize(width: 10, height: 10)
        logTextView.autoresizingMask = [.width]
        logScroll.documentView = logTextView

        logEmptyView.fillColor = LeafTheme.fieldBg
        logCard.addSubview(logHeader)
        logCard.addSubview(logDiv)
        logCard.addSubview(logScroll)
        logCard.addSubview(logEmptyView)

        noDocEmptyView.configure(
            symbolName: "doc.badge.plus",
            title: L10n.t("打开 PDF 后可进行结构优化", "Open a PDF to Optimize Structure"),
            subtitle: L10n.t("无损重封装页面流，压缩 1-bit 黑白图", "Repackage page streams losslessly and compress 1-bit monochrome images"),
            actionTitle: L10n.t("选择 PDF 文件…", "Choose PDF File…"),
            actionSymbol: "doc.badge.plus",
            actionTone: .prominent
        ) { [weak self] in
            self?.vm.openDocumentDialog()
        }

        rightPanel.addSubview(resultCard)
        rightPanel.addSubview(logCard)
        rightPanel.addSubview(noDocEmptyView)

        addSubview(leftPanel)
        addSubview(splitDiv)
        addSubview(rightPanel)

        NSLayoutConstraint.activate([
            leftPanel.topAnchor.constraint(equalTo: topAnchor),
            leftPanel.leadingAnchor.constraint(equalTo: leadingAnchor),
            leftPanel.bottomAnchor.constraint(equalTo: bottomAnchor),
            leftPanel.widthAnchor.constraint(equalToConstant: 320),

            leftStack.topAnchor.constraint(equalTo: leftPanel.topAnchor, constant: 16),
            leftStack.leadingAnchor.constraint(equalTo: leftPanel.leadingAnchor, constant: 14),
            leftStack.trailingAnchor.constraint(equalTo: leftPanel.trailingAnchor, constant: -14),

            splitDiv.topAnchor.constraint(equalTo: topAnchor),
            splitDiv.leadingAnchor.constraint(equalTo: leftPanel.trailingAnchor),
            splitDiv.bottomAnchor.constraint(equalTo: bottomAnchor),

            rightPanel.topAnchor.constraint(equalTo: topAnchor),
            rightPanel.leadingAnchor.constraint(equalTo: splitDiv.trailingAnchor),
            rightPanel.trailingAnchor.constraint(equalTo: trailingAnchor),
            rightPanel.bottomAnchor.constraint(equalTo: bottomAnchor),

            noDocEmptyView.topAnchor.constraint(equalTo: rightPanel.topAnchor),
            noDocEmptyView.leadingAnchor.constraint(equalTo: rightPanel.leadingAnchor),
            noDocEmptyView.trailingAnchor.constraint(equalTo: rightPanel.trailingAnchor),
            noDocEmptyView.bottomAnchor.constraint(equalTo: rightPanel.bottomAnchor),

            resultCard.topAnchor.constraint(equalTo: rightPanel.topAnchor, constant: 16),
            resultCard.leadingAnchor.constraint(equalTo: rightPanel.leadingAnchor, constant: 16),
            resultCard.trailingAnchor.constraint(equalTo: rightPanel.trailingAnchor, constant: -16),

            resStack.topAnchor.constraint(equalTo: resultCard.topAnchor, constant: 14),
            resStack.leadingAnchor.constraint(equalTo: resultCard.leadingAnchor, constant: 14),
            resStack.trailingAnchor.constraint(equalTo: resultCard.trailingAnchor, constant: -14),
            resStack.bottomAnchor.constraint(equalTo: resultCard.bottomAnchor, constant: -14),
            resHead.widthAnchor.constraint(equalTo: resStack.widthAnchor),
            statsGrid.widthAnchor.constraint(equalTo: resStack.widthAnchor),

            logCard.topAnchor.constraint(equalTo: resultCard.bottomAnchor, constant: 14),
            logCard.leadingAnchor.constraint(equalTo: rightPanel.leadingAnchor, constant: 16),
            logCard.trailingAnchor.constraint(equalTo: rightPanel.trailingAnchor, constant: -16),
            logCard.bottomAnchor.constraint(equalTo: rightPanel.bottomAnchor, constant: -16),

            logHeader.topAnchor.constraint(equalTo: logCard.topAnchor),
            logHeader.leadingAnchor.constraint(equalTo: logCard.leadingAnchor),
            logHeader.trailingAnchor.constraint(equalTo: logCard.trailingAnchor),
            logHeader.heightAnchor.constraint(equalToConstant: 38),

            logHeaderRow.leadingAnchor.constraint(equalTo: logHeader.leadingAnchor, constant: 14),
            logHeaderRow.trailingAnchor.constraint(equalTo: logHeader.trailingAnchor, constant: -12),
            logHeaderRow.centerYAnchor.constraint(equalTo: logHeader.centerYAnchor),

            logDiv.topAnchor.constraint(equalTo: logHeader.bottomAnchor),
            logDiv.leadingAnchor.constraint(equalTo: logCard.leadingAnchor),
            logDiv.trailingAnchor.constraint(equalTo: logCard.trailingAnchor),

            logScroll.topAnchor.constraint(equalTo: logDiv.bottomAnchor),
            logScroll.leadingAnchor.constraint(equalTo: logCard.leadingAnchor),
            logScroll.trailingAnchor.constraint(equalTo: logCard.trailingAnchor),
            logScroll.bottomAnchor.constraint(equalTo: logCard.bottomAnchor),

            logEmptyView.topAnchor.constraint(equalTo: logDiv.bottomAnchor),
            logEmptyView.leadingAnchor.constraint(equalTo: logCard.leadingAnchor),
            logEmptyView.trailingAnchor.constraint(equalTo: logCard.trailingAnchor),
            logEmptyView.bottomAnchor.constraint(equalTo: logCard.bottomAnchor)
        ])
    }

    private func makeStatTile(label: String, valueLabel: NSTextField) -> LeafFlippedView {
        let tile = LeafFlippedView()
        tile.translatesAutoresizingMaskIntoConstraints = false
        tile.cornerRadius = LeafMetrics.radiusControl
        tile.fillColor = LeafTheme.surface
        tile.borderWidth = 0.5
        tile.borderColor = LeafTheme.border.withAlphaComponent(0.75)

        let kLbl = LeafTheme.makeLabel(label, size: LeafMetrics.fontMicro, color: LeafTheme.textSecondary)
        let stack = NSStackView(views: [kLbl, valueLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: tile.topAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -10)
        ])
        return tile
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
        if let info = vm.docInfo {
            fileNameLabel.stringValue = info.name
            fileMetaLabel.stringValue = L10n.t("\(info.pageCount) 页 · \(formatByteCount(info.fileSize))", "\(info.pageCount) pages · \(formatByteCount(info.fileSize))")
            fileMetaLabel.isHidden = false
            if vm.optRunning {
                statusPill.update(text: L10n.t("处理中…", "Running…"), tone: .amber)
            } else if let res = vm.optResult {
                statusPill.update(text: res.wasPartial ? L10n.t("已停止", "Stopped") : L10n.t("已完成", "Done"), tone: res.wasPartial ? .amber : .accent)
            } else {
                statusPill.update(text: L10n.t("就绪", "Ready"), tone: .neutral)
            }
        } else {
            fileNameLabel.stringValue = L10n.t("未打开文档", "No Document")
            fileMetaLabel.stringValue = ""
            fileMetaLabel.isHidden = true
            statusPill.update(text: L10n.t("等待文档", "Idle"), tone: .neutral)
        }

        codecSegment.selectedValue = vm.optCodec
        passThroughRow.toggleSwitch.isOn = vm.optPassThrough
        dpiPopUp.selectedValue = vm.optDpi
        dpiPopUp.isEnabled = !vm.optPassThrough
        denoiseRow.isHidden = vm.optPassThrough
        denoiseRow.toggleSwitch.isOn = vm.optDenoise
        uniformWidthRow.toggleSwitch.isOn = vm.optUniformWidth
        keepBookmarksRow.toggleSwitch.isOn = vm.optKeepBookmarks

        let hasResult = (vm.optResult != nil)
        runBtn.isEnabled = hasDoc && !vm.optRunning
        runBtn.isHidden = vm.optRunning
        runBtn.titleText = hasResult ? L10n.t("重新优化", "Re-optimize") : L10n.t("开始优化", "Optimize")
        runBtn.tone = hasResult ? .secondary : .prominent
        stopBtn.isHidden = !vm.optRunning
        saveBtn.isHidden = !hasResult || vm.optRunning
        saveHeaderBtn.isHidden = !hasResult || vm.optRunning

        progressBox.isHidden = !vm.optRunning
        progressBar.progress = vm.optProgress
        progressMsg.stringValue = vm.optProgressMsg

        noDocEmptyView.isHidden = hasDoc
        resultCard.isHidden = !hasDoc
        logCard.isHidden = !hasDoc
        guard hasDoc else { return }

        if let res = vm.optResult {
            resultCard.fillColor = LeafTheme.accentSoft
            resultCard.borderColor = LeafTheme.accent.withAlphaComponent(0.35)
            let key = "\(res.outputPath)|\(res.outputBytes)|\(res.wasPartial)"
            if lastResultKey != key {
                lastResultKey = key
                resultTitleLabel.stringValue = res.wasPartial ? L10n.t("已暂存部分优化结果", "Partial result staged") : L10n.t("✓ 结构优化完成，请保存 PDF", "✓ Optimization complete — save PDF")
                resultTitleLabel.textColor = LeafTheme.accent
                statOrigVal.stringValue = formatByteCount(res.inputBytes)
                statOutVal.stringValue = formatByteCount(res.outputBytes)
                let sign = res.savedPercent >= 0 ? "−" : "+"
                statSavedVal.stringValue = String(format: "%@%.1f%%", sign, abs(res.savedPercent))
                statPagesVal.stringValue = L10n.t(String(format: "%d 页 · %.2fs", res.pageCount, res.elapsedMs / 1000.0), String(format: "%d pp · %.2fs", res.pageCount, res.elapsedMs / 1000.0))
            }
        } else {
            resultCard.fillColor = LeafTheme.cardBg
            resultCard.borderColor = LeafTheme.border
            if lastResultKey != nil || statOrigVal.stringValue != "—" {
                lastResultKey = nil
                resultTitleLabel.stringValue = L10n.t("优化结果", "Results")
                resultTitleLabel.textColor = LeafTheme.textSecondary
                statOrigVal.stringValue = "—"
                statOutVal.stringValue = "—"
                statSavedVal.stringValue = "—"
                statPagesVal.stringValue = "—"
            }
        }

        if vm.optLogs.isEmpty {
            logScroll.isHidden = true
            logEmptyView.isHidden = false
            lastLogSig = ""
        } else {
            logScroll.isHidden = false
            logEmptyView.isHidden = true
            let sig = "\(vm.docInfo?.docId ?? "")|\(vm.optLogs.count)|\(vm.optLogs.first?.id.uuidString ?? "")|\(vm.optLogs.last?.id.uuidString ?? "")"
            if lastLogSig != sig {
                lastLogSig = sig
                let attr = NSMutableAttributedString()
                for entry in vm.optLogs {
                    let col: NSColor
                    switch entry.level {
                    case .ok:   col = LeafTheme.accent
                    case .warn: col = LeafTheme.amber
                    case .err:  col = LeafTheme.danger
                    case .dim:  col = LeafTheme.textSecondary
                    }
                    let line = "[\(entry.time)] \(entry.message)\n"
                    attr.append(NSAttributedString(string: line, attributes: [
                        .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular),
                        .foregroundColor: col
                    ]))
                }
                logTextView.textStorage?.setAttributedString(attr)
                logTextView.scrollToEndOfDocument(nil)
            }
        }
    }
}

// MARK: - View 4: 图片提取 (Full-Height 2-Column Split + True Viewport Virtualized Lazy Loading)

@MainActor
final class ImageExtractNSView: LeafFlippedView {
    enum FormatFilter: String, Equatable {
        case all, jpg, jp2, png, mono
    }

    private let vm: AppViewModel
    private var cancellables = Set<AnyCancellable>()
    private var syncPending = false
    private var lastDocId: String? = nil
    private var activeFilter: FormatFilter = .all

    // Virtualized viewport state — only visible tiles (±1 buffer row) are created & loaded on demand
    private var tileCache: [String: LeafExtractedImageTile] = [:]
    private var mountedTiles: [Int: LeafExtractedImageTile] = [:]
    private var currentVisibleItems: [ExtractedImageItem] = []
    private var cachedResultSig: String = ""
    private var lastFilterBarSig: String = ""
    private var lastGridLayoutSig: String = ""
    private var scrollObserver: NSObjectProtocol?
    private var filterBarHeightConstraint: NSLayoutConstraint?
    private var galleryDocHeightConstraint: NSLayoutConstraint?

    // Left 280pt full-height control sidebar
    private let leftPanel = LeafFlippedView()
    private let fileNameLabel = LeafTheme.makeLabel(L10n.t("未打开文档", "No Document"), size: LeafMetrics.fontTitle, weight: .semibold, color: LeafTheme.textPrimary)
    private let fileMetaLabel = LeafTheme.makeLabel("", size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary, monospacedDigits: true)
    private let statusPill = LeafStatusPill(text: L10n.t("等待文档", "Idle"), tone: .neutral)

    private let minSizeSlider: LeafSliderRow
    private let scanBtn = LeafTactileButton(title: L10n.t("开始扫描", "Scan Images"), systemImage: "photo.on.rectangle.angled", tone: .prominent, height: 32, horizontalPadding: 14)
    private let stopBtn = LeafTactileButton(title: L10n.t("停止扫描", "Stop"), tone: .danger, height: 32, horizontalPadding: 14)

    private let progressBox = NSStackView()
    private let progressBar = LeafProgressBar()
    private let progressMsg = LeafTheme.makeLabel("", size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary)

    private let selectionSummaryLabel = LeafTheme.makeLabel(L10n.t("尚未扫描图片", "Not scanned yet"), size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary, monospacedDigits: true)
    private let toggleSelectAllBtn = LeafTactileButton(title: L10n.t("全选", "Select All"), tone: .secondary, height: 30, horizontalPadding: 12)
    private let exportZipBtn = LeafTactileButton(title: L10n.t("打包所选为 ZIP…", "Export Selected as ZIP…"), systemImage: "archivebox", tone: .secondary, height: 30, horizontalPadding: 12)
    private let exportFolderBtn = LeafTactileButton(title: L10n.t("导出所选到文件夹…", "Export to Folder…"), systemImage: "folder.badge.plus", tone: .prominent, height: 32, horizontalPadding: 12)

    // Right full-height gallery workspace with clickable format filter bar
    private let rightPanel = LeafFlippedView()
    private let filterBar = LeafFlippedView()
    private let filterDiv = LeafDivider(axis: .horizontal)
    private let filterChipsStack = NSStackView()
    private let galleryScroll = NSScrollView()
    private let galleryDoc = LeafFlippedView()
    private let galleryEmptyView = LeafEmptyStateView(style: .regular, symbolName: "photo.stack", title: L10n.t("打开 PDF 后可提取内嵌原图", "Open a PDF to Extract Embedded Images"))
    private var lastGalleryEmptyKey: String = ""

    init(vm: AppViewModel) {
        self.vm = vm
        self.minSizeSlider = LeafSliderRow(
            title: L10n.t("最小边长", "Min Size"),
            valueText: "\(vm.extMinSize) px",
            min: 0,
            max: 500,
            step: 10,
            value: Double(vm.extMinSize),
            defaultValue: 0,
            labelWidth: L10n.isChinese ? 62 : 70,
            valueWidth: 46,
            fontSize: LeafMetrics.fontCaption,
            onValueChanged: { _ in },
            onCommit: {}
        )
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        fillColor = LeafTheme.windowBg

        wireActions()
        setupLayout()
        bindViewModel()
        syncAll()
    }

    deinit {
        if let obs = scrollObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func filteredItems(from res: ImageExtractResult) -> [ExtractedImageItem] {
        switch activeFilter {
        case .all:  return res.items
        case .jpg:  return res.items.filter { $0.format == "JPG" }
        case .jp2:  return res.items.filter { $0.format == "JP2" }
        case .png:  return res.items.filter { $0.format == "PNG" }
        case .mono: return res.items.filter { $0.isMono }
        }
    }

    private func wireActions() {
        minSizeSlider.slider.onValueChanged = { [weak self] v in
            let iv = Int(v.rounded())
            self?.vm.extMinSize = iv
            self?.minSizeSlider.valueLabel.stringValue = "\(iv) px"
        }
        scanBtn.probeID = "tools_extract_cta"
        scanBtn.onClick = { [weak self] in
            self?.activeFilter = .all
            self?.vm.runImageExtractDialog()
        }
        stopBtn.onClick = { [weak self] in self?.vm.cancelImageExtract() }

        toggleSelectAllBtn.probeID = "tools_extract_toggle_all_btn"
        toggleSelectAllBtn.onClick = { [weak self] in
            guard let self, let res = self.vm.extResult else { return }
            let visible = self.filteredItems(from: res)
            let visiblePaths = Set(visible.map(\.path))
            let allVisibleSelected = !visiblePaths.isEmpty && visiblePaths.isSubset(of: self.vm.selectedExtractedPaths)
            if allVisibleSelected {
                self.vm.selectedExtractedPaths.subtract(visiblePaths)
            } else {
                self.vm.selectedExtractedPaths.formUnion(visiblePaths)
            }
        }
        exportFolderBtn.onClick = { [weak self] in self?.vm.exportSelectedExtractedImagesDialog() }
        exportZipBtn.onClick = { [weak self] in self?.vm.zipSelectedExtractedImagesDialog() }
    }

    private func setupLayout() {
        leftPanel.translatesAutoresizingMaskIntoConstraints = false
        leftPanel.fillColor = LeafTheme.surface
        leftPanel.probeID = "tools_extract_card"

        let docCard = LeafCardView(spacing: 6)
        let docHeaderRow = NSStackView(views: [fileNameLabel, NSView(), statusPill])
        docHeaderRow.orientation = .horizontal
        docHeaderRow.alignment = .centerY
        docHeaderRow.spacing = 8
        fileNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        docCard.addContentRow(docHeaderRow)
        docCard.addContentRow(fileMetaLabel)

        let scanCard = LeafCardView(title: L10n.t("扫描设置", "Scan Settings"), spacing: 11)
        minSizeSlider.toolTip = L10n.t("跳过宽或高小于此值的微小图标或装饰块", "Skip tiny icons smaller than this pixel size")

        progressBox.orientation = .vertical
        progressBox.alignment = .leading
        progressBox.spacing = 6
        progressBox.addArrangedSubview(progressBar)
        progressBox.addArrangedSubview(progressMsg)
        progressBar.widthAnchor.constraint(equalTo: progressBox.widthAnchor).isActive = true

        scanCard.addContentRow(minSizeSlider)
        scanCard.addContentRow(scanBtn)
        scanCard.addContentRow(stopBtn)
        scanCard.addContentRow(progressBox)

        let exportCard = LeafCardView(title: L10n.t("批量导出", "Batch Export"), spacing: 10)
        selectionSummaryLabel.maximumNumberOfLines = 2
        selectionSummaryLabel.lineBreakMode = .byWordWrapping
        exportCard.addContentRow(selectionSummaryLabel)
        exportCard.addContentRow(toggleSelectAllBtn)
        exportCard.addContentRow(exportZipBtn)
        exportCard.addContentRow(exportFolderBtn)

        let leftStack = NSStackView(views: [docCard, scanCard, exportCard])
        leftStack.orientation = .vertical
        leftStack.alignment = .leading
        leftStack.spacing = 12
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        leftPanel.addSubview(leftStack)

        for v in [docCard, scanCard, exportCard] {
            v.widthAnchor.constraint(equalTo: leftStack.widthAnchor).isActive = true
        }

        let splitDiv = LeafDivider(axis: .vertical)

        rightPanel.translatesAutoresizingMaskIntoConstraints = false
        rightPanel.fillColor = LeafTheme.windowBg

        filterBar.translatesAutoresizingMaskIntoConstraints = false
        filterBar.fillColor = LeafTheme.surface
        filterChipsStack.orientation = .horizontal
        filterChipsStack.alignment = .centerY
        filterChipsStack.spacing = 6
        filterChipsStack.translatesAutoresizingMaskIntoConstraints = false
        filterBar.addSubview(filterChipsStack)

        galleryScroll.translatesAutoresizingMaskIntoConstraints = false
        galleryScroll.drawsBackground = false
        galleryScroll.hasVerticalScroller = true
        galleryScroll.autohidesScrollers = true
        galleryScroll.scrollerStyle = .overlay
        galleryScroll.contentView.postsBoundsChangedNotifications = true

        galleryDoc.translatesAutoresizingMaskIntoConstraints = false
        galleryDoc.onLayout = { [weak self] in
            self?.layoutVisibleTiles()
        }
        galleryScroll.documentView = galleryDoc

        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: galleryScroll.contentView,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.layoutVisibleTiles()
            }
        }

        // galleryEmptyView is a unified LeafEmptyStateView configured dynamically in syncAll()

        rightPanel.addSubview(filterBar)
        rightPanel.addSubview(filterDiv)
        rightPanel.addSubview(galleryScroll)
        rightPanel.addSubview(galleryEmptyView)

        addSubview(leftPanel)
        addSubview(splitDiv)
        addSubview(rightPanel)

        let fbHeight = filterBar.heightAnchor.constraint(equalToConstant: 0)
        self.filterBarHeightConstraint = fbHeight
        let docHeight = galleryDoc.heightAnchor.constraint(equalToConstant: 1)
        self.galleryDocHeightConstraint = docHeight

        NSLayoutConstraint.activate([
            leftPanel.topAnchor.constraint(equalTo: topAnchor),
            leftPanel.leadingAnchor.constraint(equalTo: leadingAnchor),
            leftPanel.bottomAnchor.constraint(equalTo: bottomAnchor),
            leftPanel.widthAnchor.constraint(equalToConstant: 280),

            leftStack.topAnchor.constraint(equalTo: leftPanel.topAnchor, constant: 16),
            leftStack.leadingAnchor.constraint(equalTo: leftPanel.leadingAnchor, constant: 14),
            leftStack.trailingAnchor.constraint(equalTo: leftPanel.trailingAnchor, constant: -14),

            splitDiv.topAnchor.constraint(equalTo: topAnchor),
            splitDiv.leadingAnchor.constraint(equalTo: leftPanel.trailingAnchor),
            splitDiv.bottomAnchor.constraint(equalTo: bottomAnchor),

            rightPanel.topAnchor.constraint(equalTo: topAnchor),
            rightPanel.leadingAnchor.constraint(equalTo: splitDiv.trailingAnchor),
            rightPanel.trailingAnchor.constraint(equalTo: trailingAnchor),
            rightPanel.bottomAnchor.constraint(equalTo: bottomAnchor),

            filterBar.topAnchor.constraint(equalTo: rightPanel.topAnchor),
            filterBar.leadingAnchor.constraint(equalTo: rightPanel.leadingAnchor),
            filterBar.trailingAnchor.constraint(equalTo: rightPanel.trailingAnchor),
            fbHeight,

            filterChipsStack.leadingAnchor.constraint(equalTo: filterBar.leadingAnchor, constant: 16),
            filterChipsStack.trailingAnchor.constraint(lessThanOrEqualTo: filterBar.trailingAnchor, constant: -16),
            filterChipsStack.centerYAnchor.constraint(equalTo: filterBar.centerYAnchor),

            filterDiv.topAnchor.constraint(equalTo: filterBar.bottomAnchor),
            filterDiv.leadingAnchor.constraint(equalTo: rightPanel.leadingAnchor),
            filterDiv.trailingAnchor.constraint(equalTo: rightPanel.trailingAnchor),

            galleryScroll.topAnchor.constraint(equalTo: filterDiv.bottomAnchor),
            galleryScroll.leadingAnchor.constraint(equalTo: rightPanel.leadingAnchor),
            galleryScroll.trailingAnchor.constraint(equalTo: rightPanel.trailingAnchor),
            galleryScroll.bottomAnchor.constraint(equalTo: rightPanel.bottomAnchor),

            galleryDoc.topAnchor.constraint(equalTo: galleryScroll.contentView.topAnchor),
            galleryDoc.leadingAnchor.constraint(equalTo: galleryScroll.contentView.leadingAnchor),
            galleryDoc.trailingAnchor.constraint(equalTo: galleryScroll.contentView.trailingAnchor),
            galleryDoc.widthAnchor.constraint(equalTo: galleryScroll.contentView.widthAnchor),
            docHeight,

            galleryEmptyView.topAnchor.constraint(equalTo: filterDiv.bottomAnchor),
            galleryEmptyView.leadingAnchor.constraint(equalTo: rightPanel.leadingAnchor),
            galleryEmptyView.trailingAnchor.constraint(equalTo: rightPanel.trailingAnchor),
            galleryEmptyView.bottomAnchor.constraint(equalTo: rightPanel.bottomAnchor)
        ])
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

    private func unmountAllTiles() {
        for (_, tile) in mountedTiles {
            tile.removeFromSuperview()
        }
        mountedTiles.removeAll()
    }

    private func layoutVisibleTiles() {
        guard !galleryScroll.isHidden, !currentVisibleItems.isEmpty else { return }
        let docW = galleryScroll.contentView.bounds.width
        guard docW > 40 else { return }

        let pad: CGFloat = 16
        let gap: CGFloat = 12
        let cols = 4
        let tileH: CGFloat = 220
        let tileW = floor((docW - pad * 2 - gap * CGFloat(cols - 1)) / CGFloat(cols))
        guard tileW > 20 else { return }

        let totalRows = (currentVisibleItems.count + cols - 1) / cols
        let contentH = max(galleryScroll.contentView.bounds.height, pad + CGFloat(totalRows) * (tileH + gap) - gap + 20)
        if abs((galleryDocHeightConstraint?.constant ?? 0) - contentH) > 0.5 {
            galleryDocHeightConstraint?.constant = contentH
        }

        let visRect = galleryScroll.documentVisibleRect
        let rowStride = tileH + gap
        let firstRow = max(0, Int(floor((visRect.minY - pad) / rowStride)) - 1)
        let lastRow = min(totalRows - 1, Int(ceil((visRect.maxY - pad) / rowStride)) + 1)

        let firstIdx = firstRow * cols
        let lastIdx = min(currentVisibleItems.count - 1, (lastRow + 1) * cols - 1)
        guard firstIdx <= lastIdx else { return }

        let wantedRange = firstIdx...lastIdx
        for (idx, tile) in mountedTiles where !wantedRange.contains(idx) {
            tile.removeFromSuperview()
            mountedTiles.removeValue(forKey: idx)
        }

        for idx in wantedRange {
            let item = currentVisibleItems[idx]
            let row = idx / cols
            let col = idx % cols
            let frame = CGRect(
                x: pad + CGFloat(col) * (tileW + gap),
                y: pad + CGFloat(row) * rowStride,
                width: tileW,
                height: tileH
            )
            let tile: LeafExtractedImageTile
            if let existing = mountedTiles[idx] {
                tile = existing
            } else {
                if let cached = tileCache[item.path] {
                    tile = cached
                } else {
                    let created = LeafExtractedImageTile(
                        item: item,
                        thumb: vm.extThumbCache[item.path],
                        isSelected: vm.selectedExtractedPaths.contains(item.path),
                        onToggle: { [weak self] in self?.vm.toggleExtractedSelection(item.path) },
                        onSaveSingle: { [weak self] in self?.vm.saveSingleExtractedImage(item) }
                    )
                    created.translatesAutoresizingMaskIntoConstraints = true
                    tileCache[item.path] = created
                    tile = created
                }
                galleryDoc.addSubview(tile)
                mountedTiles[idx] = tile
            }
            if tile.frame != frame {
                tile.frame = frame
            }
            if let img = vm.extThumbCache[item.path] {
                tile.updateThumb(img)
            } else {
                vm.requestExtractedThumbnail(for: item.path)
            }
            tile.updateSelected(vm.selectedExtractedPaths.contains(item.path))
        }
    }

    func syncAll() {
        let hasDoc = vm.docInfo != nil
        if let info = vm.docInfo {
            fileNameLabel.stringValue = info.name
            fileMetaLabel.stringValue = L10n.t("\(info.pageCount) 页 · \(formatByteCount(info.fileSize))", "\(info.pageCount) pages · \(formatByteCount(info.fileSize))")
            fileMetaLabel.isHidden = false
            if vm.extRunning {
                statusPill.update(text: L10n.t("扫描中…", "Scanning…"), tone: .amber)
            } else if let res = vm.extResult {
                statusPill.update(text: res.wasCancelled ? L10n.t("已停止", "Stopped") : L10n.t("共 \(res.items.count) 张", "\(res.items.count) images"), tone: res.wasCancelled ? .amber : .accent)
            } else {
                statusPill.update(text: L10n.t("就绪", "Ready"), tone: .neutral)
            }
        } else {
            fileNameLabel.stringValue = L10n.t("未打开文档", "No Document")
            fileMetaLabel.stringValue = ""
            fileMetaLabel.isHidden = true
            statusPill.update(text: L10n.t("等待文档", "Idle"), tone: .neutral)
        }

        minSizeSlider.update(value: Double(vm.extMinSize), text: "\(vm.extMinSize) px")
        scanBtn.isEnabled = hasDoc && !vm.extRunning
        scanBtn.isHidden = vm.extRunning
        stopBtn.isHidden = !vm.extRunning
        progressBox.isHidden = !vm.extRunning
        progressBar.progress = vm.extProgress
        progressMsg.stringValue = vm.extProgressMsg

        guard let res = vm.extResult, !res.items.isEmpty else {
            unmountAllTiles()
            currentVisibleItems = []
            if !tileCache.isEmpty {
                tileCache.removeAll()
                cachedResultSig = ""
                lastGridLayoutSig = ""
            }
            galleryScroll.isHidden = true
            galleryEmptyView.isHidden = false
            let emptyKey = hasDoc ? "ready" : "nodoc"
            if lastGalleryEmptyKey != emptyKey {
                lastGalleryEmptyKey = emptyKey
                if hasDoc {
                    galleryEmptyView.configure(
                        symbolName: "photo.stack",
                        title: L10n.t("扫描内嵌原图", "Scan Embedded Images"),
                        subtitle: L10n.t("无损提取 JPG / JP2 / PNG 与 1-bit 单色图", "Losslessly extract JPG, JP2, PNG, and 1-bit monochrome images"),
                        actionTitle: L10n.t("开始扫描", "Scan Images"),
                        actionSymbol: "photo.on.rectangle.angled",
                        actionTone: .prominent
                    ) { [weak self] in
                        self?.activeFilter = .all
                        self?.vm.runImageExtractDialog()
                    }
                } else {
                    galleryEmptyView.configure(
                        symbolName: "doc.badge.plus",
                        title: L10n.t("打开 PDF 后可提取内嵌原图", "Open a PDF to Extract Images"),
                        subtitle: L10n.t("无损提取 JPG / JP2 / PNG 与 1-bit 单色图", "Losslessly extract JPG, JP2, PNG, and 1-bit monochrome images"),
                        actionTitle: L10n.t("选择 PDF 文件…", "Choose PDF File…"),
                        actionSymbol: "doc.badge.plus",
                        actionTone: .prominent
                    ) { [weak self] in
                        self?.vm.openDocumentDialog()
                    }
                }
            }
            selectionSummaryLabel.isHidden = true
            toggleSelectAllBtn.isEnabled = false
            toggleSelectAllBtn.titleText = L10n.t("全选", "Select All")
            exportFolderBtn.isEnabled = false
            exportZipBtn.isEnabled = false
            rebuildFilterBarIfNeeded(result: nil, resultSig: "empty")
            return
        }

        let curDocId = vm.docInfo?.docId
        if curDocId != lastDocId {
            lastDocId = curDocId
            activeFilter = .all
        }

        let resSig = "\(curDocId ?? "")|\(res.items.count)|\(res.items.first?.path ?? "")|\(res.items.last?.path ?? "")"
        if resSig != cachedResultSig {
            cachedResultSig = resSig
            unmountAllTiles()
            tileCache.removeAll()
            lastGridLayoutSig = ""
        }

        let visibleItems = filteredItems(from: res)
        let visiblePaths = Set(visibleItems.map(\.path))
        let selCount = vm.selectedExtractedPaths.count
        let allVisibleSelected = !visiblePaths.isEmpty && visiblePaths.isSubset(of: vm.selectedExtractedPaths)
        let totalBytes = visibleItems.reduce(Int64(0)) { $0 + Int64($1.bytes) }

        toggleSelectAllBtn.isEnabled = !visibleItems.isEmpty
        toggleSelectAllBtn.titleText = allVisibleSelected ? L10n.t("取消全选", "Deselect All") : L10n.t("全选", "Select All")
        selectionSummaryLabel.isHidden = false
        selectionSummaryLabel.stringValue = L10n.t("已选 \(selCount) / \(res.items.count) 张 · \(formatByteCount(totalBytes))", "\(selCount) / \(res.items.count) selected · \(formatByteCount(totalBytes))")
        exportFolderBtn.isEnabled = selCount > 0
        exportZipBtn.isEnabled = selCount > 0

        rebuildFilterBarIfNeeded(result: res, resultSig: resSig)

        if visibleItems.isEmpty {
            unmountAllTiles()
            currentVisibleItems = []
            galleryScroll.isHidden = true
            galleryEmptyView.isHidden = false
            if lastGalleryEmptyKey != "filter_empty" {
                lastGalleryEmptyKey = "filter_empty"
                galleryEmptyView.configure(
                    symbolName: "line.3.horizontal.decrease.circle",
                    title: L10n.t("当前格式下无图片", "No images in this format"),
                    actionTitle: L10n.t("查看全部", "Show All"),
                    actionTone: .secondary
                ) { [weak self] in
                    self?.activeFilter = .all
                    self?.syncAll()
                }
            }
            return
        }

        galleryScroll.isHidden = false
        galleryEmptyView.isHidden = true
        lastGalleryEmptyKey = ""

        let layoutSig = "\(resSig)|\(activeFilter.rawValue)"
        if layoutSig != lastGridLayoutSig {
            lastGridLayoutSig = layoutSig
            unmountAllTiles()
            currentVisibleItems = visibleItems
            galleryScroll.contentView.scroll(to: .zero)
            galleryScroll.reflectScrolledClipView(galleryScroll.contentView)
        }

        layoutVisibleTiles()
    }

    private func rebuildFilterBarIfNeeded(result: ImageExtractResult?, resultSig: String) {
        let hasResult = (result != nil)
        filterBar.isHidden = !hasResult
        filterDiv.isHidden = !hasResult
        filterBarHeightConstraint?.constant = hasResult ? 44 : 0

        let barSig = "\(resultSig)|\(activeFilter.rawValue)"
        guard barSig != lastFilterBarSig else { return }
        lastFilterBarSig = barSig

        for v in filterChipsStack.arrangedSubviews {
            filterChipsStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        guard let res = result else { return }

        var defs: [(FormatFilter, String)] = [(.all, L10n.t("全部 \(res.items.count)", "All \(res.items.count)"))]
        if res.jpegCount > 0 { defs.append((.jpg, "JPG \(res.jpegCount)")) }
        if res.jp2Count > 0  { defs.append((.jp2, "JP2 \(res.jp2Count)")) }
        if res.pngCount > 0  { defs.append((.png, "PNG \(res.pngCount)")) }
        if res.monoCount > 0 { defs.append((.mono, L10n.t("单色 1-bit \(res.monoCount)", "1-bit \(res.monoCount)"))) }

        for (filter, label) in defs {
            let isActive = (activeFilter == filter)
            let chip = LeafTactileButton(
                title: label,
                tone: isActive ? .active : .secondary,
                height: 26,
                horizontalPadding: 11
            ) { [weak self] in
                guard let self, self.activeFilter != filter else { return }
                self.activeFilter = filter
                self.syncAll()
            }
            filterChipsStack.addArrangedSubview(chip)
        }

        if res.skippedSmall > 0 {
            let skipped = LeafTheme.makeLabel(L10n.t("已忽略小图 \(res.skippedSmall) 张", "Skipped \(res.skippedSmall) small"), size: LeafMetrics.fontMicro, color: LeafTheme.textTertiary)
            filterChipsStack.addArrangedSubview(skipped)
        }
    }
}

// MARK: - Shared Status Pill Badge

private final class LeafStatusPill: LeafFlippedView {
    enum Tone { case neutral, accent, amber }
    private let label: NSTextField

    init(text: String, tone: Tone) {
        self.label = LeafTheme.makeLabel(text, size: LeafMetrics.fontMicro, weight: .medium, color: LeafTheme.textSecondary, monospacedDigits: true)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        cornerRadius = 11
        borderWidth = 0.5
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        update(text: text, tone: tone)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(text: String, tone: Tone) {
        label.stringValue = text
        switch tone {
        case .neutral:
            fillColor = LeafTheme.surfaceMuted
            borderColor = LeafTheme.border.withAlphaComponent(0.7)
            label.textColor = LeafTheme.textSecondary
        case .accent:
            fillColor = LeafTheme.accentSoft
            borderColor = LeafTheme.accent.withAlphaComponent(0.35)
            label.textColor = LeafTheme.accent
        case .amber:
            fillColor = LeafTheme.amber.withAlphaComponent(0.14)
            borderColor = LeafTheme.amber.withAlphaComponent(0.35)
            label.textColor = LeafTheme.amber
        }
    }
}

// MARK: - Extracted Image Card (Reusable In-Place Updates for Instant Filtering)

private final class LeafExtractedImageTile: LeafFlippedView {
    private let onToggle: () -> Void
    private let imgView = NSImageView()
    private let checkBg = LeafFlippedView()
    private let checkIcon = NSImageView()
    private var currentSelected: Bool

    init(
        item: ExtractedImageItem,
        thumb: NSImage?,
        isSelected: Bool,
        onToggle: @escaping () -> Void,
        onSaveSingle: @escaping () -> Void
    ) {
        self.onToggle = onToggle
        self.currentSelected = isSelected
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        cornerRadius = LeafMetrics.radiusCard
        borderWidth = isSelected ? 1.5 : 0.75
        fillColor = LeafTheme.cardBg
        borderColor = isSelected ? LeafTheme.accent : LeafTheme.border

        let previewBox = LeafCheckeredView()
        previewBox.translatesAutoresizingMaskIntoConstraints = false
        previewBox.wantsLayer = true
        previewBox.layer?.cornerRadius = LeafMetrics.radiusControl
        previewBox.layer?.masksToBounds = true

        imgView.image = thumb
        imgView.imageScaling = .scaleProportionallyDown
        imgView.translatesAutoresizingMaskIntoConstraints = false
        previewBox.addSubview(imgView)

        let badgeText = item.isMono ? L10n.t("\(item.format) · 单色", "\(item.format) · 1-bit") : item.format
        let fmtBadge = LeafFlippedView()
        fmtBadge.translatesAutoresizingMaskIntoConstraints = false
        fmtBadge.cornerRadius = 5
        fmtBadge.fillColor = item.isMono
            ? LeafTheme.accentFill.withAlphaComponent(0.90)
            : NSColor.black.withAlphaComponent(0.65)
        let fmtLbl = LeafTheme.makeLabel(badgeText, size: 10.5, weight: .semibold, color: .white)
        fmtBadge.addSubview(fmtLbl)
        previewBox.addSubview(fmtBadge)

        checkBg.translatesAutoresizingMaskIntoConstraints = false
        checkBg.cornerRadius = 10
        checkBg.fillColor = isSelected ? LeafTheme.accentFill : NSColor.black.withAlphaComponent(0.35)
        checkIcon.translatesAutoresizingMaskIntoConstraints = false
        checkIcon.image = LeafTheme.symbolImage(isSelected ? "checkmark" : "circle", pointSize: 10, weight: .bold)
        checkIcon.contentTintColor = .white
        checkBg.addSubview(checkIcon)
        previewBox.addSubview(checkBg)

        let nameLbl = LeafTheme.makeLabel(item.name, size: LeafMetrics.fontMicro, weight: .medium, color: LeafTheme.textPrimary)
        let dimLbl = LeafTheme.makeLabel(
            "\(item.width) × \(item.height) · \(formatByteCount(Int64(item.bytes)))",
            size: LeafMetrics.fontMicro,
            color: LeafTheme.textSecondary,
            monospacedDigits: true
        )

        let saveBtn = LeafTactileButton(title: L10n.t("另存", "Save As"), tone: .secondary, height: 24, horizontalPadding: 8, onClick: onSaveSingle)

        addSubview(previewBox)
        addSubview(nameLbl)
        addSubview(dimLbl)
        addSubview(saveBtn)

        NSLayoutConstraint.activate([
            previewBox.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            previewBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            previewBox.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            previewBox.heightAnchor.constraint(equalToConstant: 132),

            imgView.topAnchor.constraint(equalTo: previewBox.topAnchor, constant: 4),
            imgView.leadingAnchor.constraint(equalTo: previewBox.leadingAnchor, constant: 4),
            imgView.trailingAnchor.constraint(equalTo: previewBox.trailingAnchor, constant: -4),
            imgView.bottomAnchor.constraint(equalTo: previewBox.bottomAnchor, constant: -4),

            fmtBadge.topAnchor.constraint(equalTo: previewBox.topAnchor, constant: 6),
            fmtBadge.leadingAnchor.constraint(equalTo: previewBox.leadingAnchor, constant: 6),
            fmtBadge.heightAnchor.constraint(equalToConstant: 18),
            fmtLbl.leadingAnchor.constraint(equalTo: fmtBadge.leadingAnchor, constant: 6),
            fmtLbl.trailingAnchor.constraint(equalTo: fmtBadge.trailingAnchor, constant: -6),
            fmtLbl.centerYAnchor.constraint(equalTo: fmtBadge.centerYAnchor),

            checkBg.topAnchor.constraint(equalTo: previewBox.topAnchor, constant: 6),
            checkBg.trailingAnchor.constraint(equalTo: previewBox.trailingAnchor, constant: -6),
            checkBg.widthAnchor.constraint(equalToConstant: 20),
            checkBg.heightAnchor.constraint(equalToConstant: 20),
            checkIcon.centerXAnchor.constraint(equalTo: checkBg.centerXAnchor),
            checkIcon.centerYAnchor.constraint(equalTo: checkBg.centerYAnchor),

            nameLbl.topAnchor.constraint(equalTo: previewBox.bottomAnchor, constant: 7),
            nameLbl.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            nameLbl.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),

            dimLbl.topAnchor.constraint(equalTo: nameLbl.bottomAnchor, constant: 2),
            dimLbl.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            dimLbl.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),

            saveBtn.topAnchor.constraint(equalTo: dimLbl.bottomAnchor, constant: 7),
            saveBtn.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            saveBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            saveBtn.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func updateThumb(_ thumb: NSImage?) {
        if imgView.image !== thumb {
            imgView.image = thumb
        }
    }

    func updateSelected(_ isSelected: Bool) {
        guard currentSelected != isSelected else { return }
        currentSelected = isSelected
        borderWidth = isSelected ? 1.5 : 0.75
        borderColor = isSelected ? LeafTheme.accent : LeafTheme.border
        checkBg.fillColor = isSelected ? LeafTheme.accentFill : NSColor.black.withAlphaComponent(0.35)
        checkIcon.image = LeafTheme.symbolImage(isSelected ? "checkmark" : "circle", pointSize: 10, weight: .bold)
    }

    override func mouseDown(with event: NSEvent) {
        onToggle()
    }
}
