import AppKit
import UniformTypeIdentifiers

/// Native AppKit utility window for downloading, importing, revealing, and removing optional CoreML models.
@MainActor
final class ModelManagerWindowController: NSWindowController, NSOpenSavePanelDelegate {
    static let shared = ModelManagerWindowController()

    private let statusBadge = LeafTheme.makeLabel("", size: LeafMetrics.fontCaption, weight: .semibold, color: LeafTheme.textSecondary)
    private let descLabel = LeafTheme.makeLabel(
        L10n.t(
            "用于图文混排自动识别插图、图表与印章区域（Apache 2.0，来源 Hugging Face hugging-mac/pp-doclayout-v3-coreml）。未安装时自动使用内置传统检测算法。",
            "Detects illustrations, charts, and seals in mixed-layout pages (Apache 2.0, from Hugging Face hugging-mac/pp-doclayout-v3-coreml). Falls back to built-in detector if not installed."
        ),
        size: LeafMetrics.fontCaption,
        color: LeafTheme.textSecondary
    )
    private let importHintLabel = LeafTheme.makeLabel(
        L10n.t(
            "本地导入支持 .mlmodelc、.mlpackage 模型文件夹或对应的 .zip 压缩包。",
            "Local import supports .mlmodelc, .mlpackage model folders, or a .zip archive."
        ),
        size: LeafMetrics.fontMicro,
        color: LeafTheme.textTertiary
    )
    private let urlLabel = LeafTheme.makeLabel("", size: LeafMetrics.fontMicro, color: LeafTheme.textSecondary)
    private let copyUrlBtn = LeafTactileButton(title: L10n.t("复制链接", "Copy URL"), systemImage: "doc.on.doc", tone: .secondary, horizontalPadding: 10)

    private let progressBar = LeafProgressBar()
    private let progressLabel = LeafTheme.makeLabel("", size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary, monospacedDigits: true)
    private let pathLabel = LeafTheme.makeLabel("", size: LeafMetrics.fontMicro, color: LeafTheme.textTertiary)

    private let primaryBtn = LeafTactileButton(title: L10n.t("下载模型", "Download"), systemImage: "arrow.down.circle", tone: .prominent, horizontalPadding: 14)
    private let importBtn = LeafTactileButton(title: L10n.t("本地导入…", "Import…"), systemImage: "folder", tone: .secondary, horizontalPadding: 14)
    private let cancelBtn = LeafTactileButton(title: L10n.t("取消下载", "Cancel"), tone: .danger, horizontalPadding: 14)
    private let revealBtn = LeafTactileButton(title: L10n.t("在访达中显示", "Reveal in Finder"), systemImage: "folder", tone: .secondary, horizontalPadding: 14)
    private let removeBtn = LeafTactileButton(title: L10n.t("移除模型", "Remove"), systemImage: "trash", tone: .danger, horizontalPadding: 14)

    private var observer: NSObjectProtocol?

    private init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 280),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = L10n.t("模型管理", "Model Manager")
        win.isReleasedWhenClosed = false
        win.contentMinSize = NSSize(width: 560, height: 260)
        win.contentMaxSize = NSSize(width: 560, height: 330)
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
        ModelManager.shared.refreshState()
        syncUI()
        showWindow(nil)
        centerRelativeToMainWindow(parent: parent)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildUI(in win: NSWindow) {
        let root = LeafFlippedView()
        root.fillColor = LeafTheme.surface
        root.autoresizingMask = [.width, .height]

        descLabel.maximumNumberOfLines = 0
        descLabel.lineBreakMode = .byWordWrapping
        descLabel.preferredMaxLayoutWidth = 500
        importHintLabel.maximumNumberOfLines = 0
        importHintLabel.lineBreakMode = .byWordWrapping
        importHintLabel.preferredMaxLayoutWidth = 500
        urlLabel.usesSingleLineMode = true
        urlLabel.lineBreakMode = .byTruncatingMiddle
        urlLabel.isSelectable = true
        urlLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        urlLabel.setContentHuggingPriority(.init(1), for: .horizontal)
        pathLabel.usesSingleLineMode = true
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        let card = LeafCardView(spacing: 10)
        let titleLbl = LeafTheme.makeLabel(L10n.t("PP-DocLayoutV3 版面识别模型", "PP-DocLayoutV3 Layout Model"), size: LeafMetrics.fontTitle, weight: .semibold, color: LeafTheme.textPrimary)
        let headerRow = NSStackView(views: [titleLbl, NSView(), statusBadge])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        card.addContentRow(headerRow)
        card.addContentRow(descLabel)

        let urlRow = NSStackView(views: [urlLabel, copyUrlBtn])
        urlRow.orientation = .horizontal
        urlRow.alignment = .centerY
        urlRow.spacing = 8
        copyUrlBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        card.addContentRow(urlRow)

        progressBar.heightAnchor.constraint(equalToConstant: 6).isActive = true
        card.addContentRow(progressBar)
        card.addContentRow(progressLabel)

        let btnRow = NSStackView(views: [primaryBtn, importBtn, revealBtn, NSView(), cancelBtn, removeBtn])
        btnRow.orientation = .horizontal
        btnRow.alignment = .centerY
        btnRow.spacing = 8
        card.addContentRow(btnRow)
        card.addContentRow(importHintLabel)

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
        primaryBtn.onClick = {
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
                self?.copyUrlBtn.titleText = L10n.t("复制链接", "Copy URL")
            }
        }
        revealBtn.onClick = {
            let url = ModelManager.layoutModelURL
            if FileManager.default.fileExists(atPath: url.path) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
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
        let urlStr = ModelManager.layoutModelDownloadURL.absoluteString
        urlLabel.stringValue = urlStr
        urlLabel.toolTip = urlStr
        pathLabel.stringValue = L10n.t("存储目录：", "Location: ") + ModelManager.modelsDirectory.path

        switch ModelManager.shared.state {
        case .notInstalled:
            statusBadge.stringValue = L10n.t("未安装", "Not Installed")
            statusBadge.textColor = LeafTheme.textSecondary
            progressBar.isHidden = true
            progressLabel.isHidden = true
            primaryBtn.isHidden = false
            primaryBtn.titleText = L10n.t("下载模型", "Download")
            importBtn.isHidden = false
            cancelBtn.isHidden = true
            revealBtn.isHidden = true
            removeBtn.isHidden = true

        case .downloading(let progress, let received, let total):
            let pct = Int((progress * 100.0).rounded())
            statusBadge.stringValue = total > 0 ? L10n.t("下载中 \(pct)%", "Downloading \(pct)%") : L10n.t("下载中…", "Downloading…")
            statusBadge.textColor = LeafTheme.accent
            progressBar.isHidden = false
            progressBar.progress = progress
            progressLabel.isHidden = false
            if total > 0 {
                progressLabel.stringValue = "\(ModelManager.formatBytes(received)) / \(ModelManager.formatBytes(total))"
            } else {
                progressLabel.stringValue = ModelManager.formatBytes(received)
            }
            progressLabel.textColor = LeafTheme.textSecondary
            primaryBtn.isHidden = true
            importBtn.isHidden = true
            cancelBtn.isHidden = false
            revealBtn.isHidden = true
            removeBtn.isHidden = true

        case .installing:
            statusBadge.stringValue = L10n.t("安装中…", "Installing…")
            statusBadge.textColor = LeafTheme.accent
            progressBar.isHidden = false
            progressBar.progress = 1.0
            progressLabel.isHidden = false
            progressLabel.stringValue = L10n.t("正在校验并安装模型文件…", "Verifying and installing model files…")
            progressLabel.textColor = LeafTheme.textSecondary
            primaryBtn.isHidden = true
            importBtn.isHidden = true
            cancelBtn.isHidden = true
            revealBtn.isHidden = true
            removeBtn.isHidden = true

        case .installed(let sizeBytes):
            statusBadge.stringValue = L10n.t("已安装（\(ModelManager.formatBytes(sizeBytes))）", "Installed (\(ModelManager.formatBytes(sizeBytes)))")
            statusBadge.textColor = LeafTheme.accent
            progressBar.isHidden = true
            progressLabel.isHidden = true
            primaryBtn.isHidden = true
            importBtn.isHidden = true
            cancelBtn.isHidden = true
            revealBtn.isHidden = false
            removeBtn.isHidden = false

        case .failed(let message):
            statusBadge.stringValue = L10n.t("下载失败", "Failed")
            statusBadge.textColor = LeafTheme.danger
            progressBar.isHidden = true
            progressLabel.isHidden = false
            progressLabel.stringValue = message
            progressLabel.textColor = LeafTheme.danger
            primaryBtn.isHidden = false
            primaryBtn.titleText = L10n.t("重试下载", "Retry")
            importBtn.isHidden = false
            cancelBtn.isHidden = true
            revealBtn.isHidden = true
            removeBtn.isHidden = true
        }
    }
}
