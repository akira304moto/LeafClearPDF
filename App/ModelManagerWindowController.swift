import AppKit
import UniformTypeIdentifiers

/// Native AppKit utility window for downloading, importing, revealing, and removing optional CoreML models.
@MainActor
final class ModelManagerWindowController: NSWindowController, NSOpenSavePanelDelegate {
    static let shared = ModelManagerWindowController()

    private let titleLabel = LeafTheme.makeLabel("PP-DocLayoutV4", size: 14, weight: .semibold, color: LeafTheme.textPrimary)
    private let descLabel = LeafTheme.makeLabel(
        L10n.t(
            "图文混排 AI 版面识别模型，精准框选插图、图表与底色框（默认使用内置启发式算法）。",
            "AI layout model for illustrations, charts, and shaded boxes (heuristic detector is used by default)."
        ),
        size: LeafMetrics.fontCaption,
        color: LeafTheme.textSecondary
    )

    private let statusPill = LeafFlippedView()
    private let statusBadge = LeafTheme.makeLabel("", size: LeafMetrics.fontMicro, weight: .semibold, color: LeafTheme.textSecondary)

    private let urlLabel = LeafTheme.makeLabel("", size: LeafMetrics.fontMicro, color: LeafTheme.textSecondary)
    private let copyUrlBtn = LeafTactileButton(title: L10n.t("复制链接", "Copy"), systemImage: "doc.on.doc", tone: .secondary, horizontalPadding: 10)

    private let progressStack = NSStackView()
    private let progressBar = LeafProgressBar()
    private let progressLabel = LeafTheme.makeLabel("", size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary, monospacedDigits: true)

    private let downloadBtn = LeafTactileButton(title: L10n.t("下载模型", "Download"), systemImage: "arrow.down.circle", tone: .prominent, horizontalPadding: 14)
    private let importBtn = LeafTactileButton(title: L10n.t("本地导入…", "Import…"), systemImage: "square.and.arrow.down", tone: .secondary, horizontalPadding: 12)
    private let revealBtn = LeafTactileButton(title: L10n.t("访达中显示", "Reveal"), systemImage: "folder", tone: .secondary, horizontalPadding: 12)
    private let cancelBtn = LeafTactileButton(title: L10n.t("取消下载", "Cancel"), tone: .danger, horizontalPadding: 14)
    private let removeBtn = LeafTactileButton(title: L10n.t("移除", "Remove"), systemImage: "trash", tone: .danger, horizontalPadding: 12)

    private let pathLabel = LeafTheme.makeLabel("", size: LeafMetrics.fontMicro, color: LeafTheme.textTertiary)

    private var observer: NSObjectProtocol?

    private init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 246),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = L10n.t("模型管理", "Model Manager")
        win.isReleasedWhenClosed = false
        win.contentMinSize = NSSize(width: 560, height: 236)
        win.contentMaxSize = NSSize(width: 560, height: 280)
        win.center()
        super.init(window: win)

        buildUI(in: win)
        wireActions()
        observer = NotificationCenter.default.addObserver(
            forName: ModelManager.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.syncUI() }
        }
        ModelManager.shared.refreshState()
        syncUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let obs = observer { NotificationCenter.default.removeObserver(obs) }
    }

    static func centeredOrigin(windowSize wf: CGSize, parentFrame pf: CGRect, visibleFrame vf: CGRect?) -> NSPoint {
        var x = pf.midX - wf.width * 0.5
        var y = pf.midY - wf.height * 0.5
        if let vf {
            x = max(vf.minX, min(vf.maxX - wf.width, x))
            y = max(vf.minY, min(vf.maxY - wf.height, y))
        }
        return NSPoint(x: round(x), y: round(y))
    }

    func centerRelativeToMainWindow(parent explicitParent: NSWindow? = nil) {
        guard let win = window else { return }
        win.layoutIfNeeded()
        let targetParent = explicitParent
            ?? NSApp.mainWindow
            ?? NSApp.keyWindow.flatMap({ $0 !== win ? $0 : nil })
            ?? NSApp.windows.first(where: { $0 !== win && $0.isVisible && $0.canBecomeMain })
        if let parent = targetParent {
            let origin = Self.centeredOrigin(
                windowSize: win.frame.size,
                parentFrame: parent.frame,
                visibleFrame: (parent.screen ?? NSScreen.main)?.visibleFrame
            )
            win.setFrameOrigin(origin)
        } else {
            win.center()
        }
    }

    func show(relativeTo parent: NSWindow? = nil) {
        let resolvedParent = parent
            ?? NSApp.mainWindow
            ?? NSApp.keyWindow.flatMap({ $0 !== window ? $0 : nil })
            ?? NSApp.windows.first(where: { $0 !== window && $0.isVisible && $0.canBecomeMain })
        ModelManager.shared.refreshState()
        syncUI()
        centerRelativeToMainWindow(parent: resolvedParent)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildUI(in win: NSWindow) {
        let root = LeafFlippedView()
        root.fillColor = LeafTheme.surface
        root.autoresizingMask = [.width, .height]

        // 1. Model Header: Icon + Title/Description + Status Pill
        let iconBox = LeafFlippedView()
        iconBox.translatesAutoresizingMaskIntoConstraints = false
        iconBox.fillColor = LeafTheme.accentSoft
        iconBox.cornerRadius = 9
        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = LeafTheme.symbolImage("cpu", pointSize: 16, weight: .medium)
        iconView.contentTintColor = LeafTheme.accent
        iconBox.addSubview(iconView)
        NSLayoutConstraint.activate([
            iconBox.widthAnchor.constraint(equalToConstant: 36),
            iconBox.heightAnchor.constraint(equalToConstant: 36),
            iconView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor)
        ])

        descLabel.maximumNumberOfLines = 2
        descLabel.lineBreakMode = .byWordWrapping
        descLabel.preferredMaxLayoutWidth = 300
        descLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleCol = NSStackView(views: [titleLabel, descLabel])
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 3
        titleCol.translatesAutoresizingMaskIntoConstraints = false
        titleCol.setContentHuggingPriority(.init(1), for: .horizontal)
        titleCol.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        descLabel.widthAnchor.constraint(equalTo: titleCol.widthAnchor).isActive = true

        statusPill.translatesAutoresizingMaskIntoConstraints = false
        statusPill.cornerRadius = 10
        statusPill.fillColor = LeafTheme.surfaceMuted
        statusBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusBadge.setContentHuggingPriority(.required, for: .horizontal)
        statusPill.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusPill.setContentHuggingPriority(.required, for: .horizontal)
        statusPill.addSubview(statusBadge)
        NSLayoutConstraint.activate([
            statusBadge.topAnchor.constraint(equalTo: statusPill.topAnchor, constant: 3),
            statusBadge.bottomAnchor.constraint(equalTo: statusPill.bottomAnchor, constant: -3),
            statusBadge.leadingAnchor.constraint(equalTo: statusPill.leadingAnchor, constant: 9),
            statusBadge.trailingAnchor.constraint(equalTo: statusPill.trailingAnchor, constant: -9)
        ])

        let headerRow = LeafFlippedView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(iconBox)
        headerRow.addSubview(titleCol)
        headerRow.addSubview(statusPill)
        NSLayoutConstraint.activate([
            iconBox.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            iconBox.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            iconBox.topAnchor.constraint(greaterThanOrEqualTo: headerRow.topAnchor),
            iconBox.bottomAnchor.constraint(lessThanOrEqualTo: headerRow.bottomAnchor),

            titleCol.leadingAnchor.constraint(equalTo: iconBox.trailingAnchor, constant: 12),
            titleCol.trailingAnchor.constraint(equalTo: statusPill.leadingAnchor, constant: -12),
            titleCol.topAnchor.constraint(equalTo: headerRow.topAnchor),
            titleCol.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),

            statusPill.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            statusPill.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor)
        ])

        // 2. Source URL Box
        let urlBox = LeafFlippedView()
        urlBox.translatesAutoresizingMaskIntoConstraints = false
        urlBox.fillColor = LeafTheme.surfaceMuted
        urlBox.cornerRadius = 8

        let linkIcon = NSImageView()
        linkIcon.translatesAutoresizingMaskIntoConstraints = false
        linkIcon.image = LeafTheme.symbolImage("link", pointSize: 11, weight: .medium)
        linkIcon.contentTintColor = LeafTheme.textTertiary
        linkIcon.setContentHuggingPriority(.required, for: .horizontal)

        urlLabel.usesSingleLineMode = true
        urlLabel.lineBreakMode = .byTruncatingMiddle
        urlLabel.isSelectable = true
        urlLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        urlLabel.setContentHuggingPriority(.init(1), for: .horizontal)

        copyUrlBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        let urlRow = NSStackView(views: [linkIcon, urlLabel, copyUrlBtn])
        urlRow.orientation = .horizontal
        urlRow.alignment = .centerY
        urlRow.spacing = 8
        urlRow.translatesAutoresizingMaskIntoConstraints = false
        urlBox.addSubview(urlRow)
        NSLayoutConstraint.activate([
            urlRow.topAnchor.constraint(equalTo: urlBox.topAnchor, constant: 6),
            urlRow.bottomAnchor.constraint(equalTo: urlBox.bottomAnchor, constant: -6),
            urlRow.leadingAnchor.constraint(equalTo: urlBox.leadingAnchor, constant: 10),
            urlRow.trailingAnchor.constraint(equalTo: urlBox.trailingAnchor, constant: -6)
        ])

        // 3. Progress Section (auto-collapses when idle)
        progressBar.heightAnchor.constraint(equalToConstant: 6).isActive = true
        progressStack.orientation = .vertical
        progressStack.alignment = .leading
        progressStack.spacing = 5
        progressStack.addArrangedSubview(progressBar)
        progressStack.addArrangedSubview(progressLabel)
        progressBar.widthAnchor.constraint(equalTo: progressStack.widthAnchor).isActive = true

        // 4. Action Bar
        importBtn.toolTip = L10n.t("支持导入 .mlmodelc、.mlpackage 模型文件夹或 .zip 压缩包", "Import .mlmodelc, .mlpackage folder, or .zip archive")
        let btnRow = NSStackView(views: [downloadBtn, importBtn, revealBtn, NSView(), cancelBtn, removeBtn])
        btnRow.orientation = .horizontal
        btnRow.alignment = .centerY
        btnRow.spacing = 8

        // Assemble Card
        let card = LeafCardView(spacing: 12)
        card.addContentRow(headerRow)
        card.addContentRow(LeafDivider(axis: .horizontal))
        card.addContentRow(urlBox)
        card.addContentRow(progressStack)
        card.addContentRow(btnRow)

        // 5. Footer Path
        pathLabel.usesSingleLineMode = true
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        let stack = NSStackView(views: [card, pathLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        pathLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        root.addSubview(stack)
        win.contentView = root

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -14)
        ])
    }

    private func wireActions() {
        downloadBtn.onClick = {
            ModelManager.shared.startDownload()
        }
        cancelBtn.onClick = {
            ModelManager.shared.cancelDownload()
        }
        importBtn.onClick = { [weak self] in
            self?.openImportPanel()
        }
        copyUrlBtn.onClick = { [weak self] in
            let urlStr = ModelManager.layoutModelDownloadURL.absoluteString
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(urlStr, forType: .string)
            self?.copyUrlBtn.titleText = L10n.t("已复制", "Copied")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.copyUrlBtn.titleText = L10n.t("复制链接", "Copy")
            }
        }
        revealBtn.onClick = {
            if let active = ModelManager.activeInstalledModelURL ?? VisionIntelligence.activeLayoutModelURL,
               FileManager.default.fileExists(atPath: active.path) {
                NSWorkspace.shared.activateFileViewerSelecting([active])
            } else {
                NSWorkspace.shared.open(ModelManager.modelsDirectory)
            }
        }
        removeBtn.onClick = {
            ModelManager.shared.removeInstalledModel()
        }
    }

    // Allow navigating into folders AND selecting `.zip`, `.mlmodelc`, or `.mlpackage`
    nonisolated func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return false }
        if isDir.boolValue { return true }
        return url.pathExtension.lowercased() == "zip"
    }

    private func openImportPanel() {
        let panel = NSOpenPanel()
        panel.title = L10n.t("选择模型文件夹（.mlmodelc / .mlpackage）或 .zip 压缩包", "Select .mlmodelc, .mlpackage, or .zip")
        panel.prompt = L10n.t("导入", "Import")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.delegate = self
        guard let win = window else { return }
        panel.beginSheetModal(for: win) { response in
            guard response == .OK, let url = panel.url else { return }
            ModelManager.shared.importLocalModel(from: url)
        }
    }

    private func syncUI() {
        let activeLabel = VisionIntelligence.activeLayoutModelLabel ?? "PP-DocLayoutV4"
        titleLabel.stringValue = L10n.t("\(activeLabel) 版面识别模型", "\(activeLabel) Layout Model")

        let urlStr = ModelManager.layoutModelDownloadURL.absoluteString
        urlLabel.stringValue = urlStr
        urlLabel.toolTip = urlStr

        if let activeURL = VisionIntelligence.activeLayoutModelURL {
            pathLabel.stringValue = L10n.t("当前模型：", "Active: ") + activeURL.path
        } else {
            pathLabel.stringValue = L10n.t("安装目录：", "Location: ") + ModelManager.modelsDirectory.path
        }

        switch ModelManager.shared.state {
        case .notInstalled:
            progressStack.isHidden = true
            cancelBtn.isHidden = true
            removeBtn.isHidden = true
            importBtn.isHidden = false
            downloadBtn.isHidden = false
            downloadBtn.titleText = L10n.t("下载模型", "Download")
            downloadBtn.tone = .prominent

            if let activeURL = VisionIntelligence.activeLayoutModelURL {
                let bytes = ModelManager.directorySize(at: activeURL)
                statusBadge.stringValue = L10n.t("已就绪 · \(ModelManager.formatBytes(bytes))", "Ready · \(ModelManager.formatBytes(bytes))")
                statusBadge.textColor = LeafTheme.accent
                statusPill.fillColor = LeafTheme.accentSoft
                revealBtn.isHidden = false
            } else {
                statusBadge.stringValue = L10n.t("未安装", "Not Installed")
                statusBadge.textColor = LeafTheme.textSecondary
                statusPill.fillColor = LeafTheme.surfaceMuted
                revealBtn.isHidden = true
            }

        case .downloading(let progress, let received, let total):
            let pct = Int((progress * 100.0).rounded())
            statusBadge.stringValue = total > 0 ? L10n.t("下载中 \(pct)%", "Downloading \(pct)%") : L10n.t("下载中…", "Downloading…")
            statusBadge.textColor = LeafTheme.accent
            statusPill.fillColor = LeafTheme.accentSoft

            progressStack.isHidden = false
            progressBar.isHidden = false
            progressBar.progress = progress
            progressLabel.isHidden = false
            progressLabel.textColor = LeafTheme.textSecondary
            progressLabel.stringValue = total > 0
                ? "\(ModelManager.formatBytes(received)) / \(ModelManager.formatBytes(total))"
                : ModelManager.formatBytes(received)

            downloadBtn.isHidden = true
            importBtn.isHidden = true
            revealBtn.isHidden = true
            cancelBtn.isHidden = false
            removeBtn.isHidden = true

        case .installing:
            statusBadge.stringValue = L10n.t("安装中…", "Installing…")
            statusBadge.textColor = LeafTheme.accent
            statusPill.fillColor = LeafTheme.accentSoft

            progressStack.isHidden = false
            progressBar.isHidden = false
            progressBar.progress = 1.0
            progressLabel.isHidden = false
            progressLabel.textColor = LeafTheme.textSecondary
            progressLabel.stringValue = L10n.t("正在校验并解压模型文件…", "Verifying and extracting model…")

            downloadBtn.isHidden = true
            importBtn.isHidden = true
            revealBtn.isHidden = true
            cancelBtn.isHidden = true
            removeBtn.isHidden = true

        case .installed(let sizeBytes):
            statusBadge.stringValue = L10n.t("已安装 · \(ModelManager.formatBytes(sizeBytes))", "Installed · \(ModelManager.formatBytes(sizeBytes))")
            statusBadge.textColor = LeafTheme.accent
            statusPill.fillColor = LeafTheme.accentSoft

            progressStack.isHidden = true
            downloadBtn.isHidden = false
            downloadBtn.titleText = L10n.t("重新下载", "Re-download")
            downloadBtn.tone = .secondary
            importBtn.isHidden = false
            revealBtn.isHidden = false
            cancelBtn.isHidden = true
            removeBtn.isHidden = false

        case .failed(let message):
            statusBadge.stringValue = L10n.t("操作失败", "Failed")
            statusBadge.textColor = LeafTheme.danger
            statusPill.fillColor = LeafTheme.danger.withAlphaComponent(0.12)

            progressStack.isHidden = false
            progressBar.isHidden = true
            progressLabel.isHidden = false
            progressLabel.textColor = LeafTheme.danger
            progressLabel.stringValue = message

            downloadBtn.isHidden = false
            downloadBtn.titleText = L10n.t("重试下载", "Retry")
            downloadBtn.tone = .prominent
            importBtn.isHidden = false
            revealBtn.isHidden = (VisionIntelligence.activeLayoutModelURL == nil)
            cancelBtn.isHidden = true
            removeBtn.isHidden = !ModelManager.shared.isInstalledInAppSupport
        }
    }
}
