import Foundation
import Combine
import AppKit
import UniformTypeIdentifiers

enum AppMode: String, CaseIterable, Identifiable {
    case scan      = "扫描优化"
    case bookmarks = "书签编辑"
    case optimize  = "结构优化"
    case extract   = "图片提取"
    var id: String { rawValue }
    var localizedTitle: String {
        switch self {
        case .scan:      return L10n.t("扫描优化", "Scan")
        case .bookmarks: return L10n.t("书签编辑", "Bookmarks")
        case .optimize:  return L10n.t("结构优化", "Optimize")
        case .extract:   return L10n.t("图片提取", "Extract")
        }
    }
}

enum SidebarTab: String, CaseIterable, Identifiable {
    case thumbs    = "缩略图"
    case bookmarks = "书签"
    var id: String { rawValue }
}

enum ThumbFilter: String, CaseIterable, Identifiable {
    case all       = "全部"
    case withImage = "含图"
    case noImage   = "无图"
    var id: String { rawValue }
}

enum StageDrawMode: Equatable {
    case none
    case crop
    case manualRegion
}

enum ToastKind: Equatable {
    case success
    case info
    case warning
    case error
}

enum OptLogLevel: String, Codable {
    case dim
    case ok
    case warn
    case err
}

struct OptLogEntry: Identifiable, Codable, Equatable {
    let id: UUID
    let time: String
    let message: String
    let level: OptLogLevel

    init(time: String, message: String, level: OptLogLevel = .dim) {
        self.id = UUID()
        self.time = time
        self.message = message
        self.level = level
    }
}

struct StudioSnapshot: Codable, Equatable {
    var defaultOptions: ScanExportOptions
    var pageOverrides: [Int: ScanExportOptions]
    var bookmarks: [BookmarkItem]
}

struct DocumentSession: Identifiable {
    let id: String
    let info: DocumentInfo
    var currentPage: Int
    var selectedPages: Set<Int>
    var defaultOptions: ScanExportOptions
    var pageOverrides: [Int: ScanExportOptions]
    var bookmarks: [BookmarkItem]
    var pagesWithImages: Set<Int>
    var hasBatchAnalyzed: Bool
    var showFilterBar: Bool
    var thumbnails: [Int: CGImage]
    var undoStack: [StudioSnapshot]
    var redoStack: [StudioSnapshot]
    var studioResult: ExportSummary?
    var optResult: ExportSummary?
    var optLogs: [OptLogEntry]
    var extResult: ImageExtractResult?
    var extThumbCache: [String: NSImage]
    var selectedExtractedPaths: Set<String>
    var isIAMaskDetected: Bool
}

@MainActor
final class AppViewModel: ObservableObject {
    // Navigation & Global UI
    @Published var activeMode: AppMode = .scan
    @Published var sidebarTab: SidebarTab = .thumbs
    @Published var sidebarWidth: CGFloat = 248
    @Published var isDropTargeted: Bool = false
    @Published var dropOverlayTitle: String = L10n.t("打开 PDF", "Open PDF")
    @Published var dropOverlayIcon: String = "doc.badge.plus"
    @Published var toastMessage: String? = nil
    @Published var toastKind: ToastKind = .success
    @Published var showAdvancedParams: Bool = false
    @Published var isIAMaskDetected: Bool = false
    @Published var showFilterBar: Bool = false

    // Multi-Document Tabs
    @Published var sessions: [DocumentSession] = []
    @Published var activeSessionID: String? = nil

    // Active Document state
    @Published var docInfo: DocumentInfo? = nil
    @Published var currentPage: Int = 1
    @Published var selectedPages: Set<Int> = [1]
    var lastClickedThumbPage: Int = 1

    // Thumbnail image-filter & batch pre-scan
    @Published var thumbFilter: ThumbFilter = .all
    @Published var pagesWithImages: Set<Int> = []
    @Published var hasBatchAnalyzed: Bool = false
    @Published var isBatchAnalyzing: Bool = false
    @Published var batchAnalyzeProgress: Double = 0
    var batchAnalyzeToken: TaskCancelToken? = nil
    var batchAnalyzeDocId: String? = nil
    var isBatchAnalyzingCurrentDoc: Bool { isBatchAnalyzing && batchAnalyzeDocId == docInfo?.docId }

    // Scan optimization parameters (default + per-page overrides)
    @Published var defaultOptions: ScanExportOptions = ScanExportOptions()
    @Published var pageOverrides: [Int: ScanExportOptions] = [:]
    @Published var activeOptions: ScanExportOptions = ScanExportOptions()
    var optionsRevision: Int = 0
    @Published var applyRangeText: String = ""
    @Published var activeRangePreset: String? = nil

    // Preview & Canvas state
    @Published var previewImage: CGImage? = nil
    @Published var isRenderingPreview: Bool = false
    @Published var compareOriginal: Bool = false
    @Published var drawMode: StageDrawMode = .none
    @Published var zoomScale: CGFloat = 1.0
    @Published var panOffset: CGSize = .zero
    @Published var detectedAngleText: String = ""
    @Published var currentPageNativeDimText: String = ""
    var currentPageExpectedUpscale: Double = 1.0
    @Published var thumbnails: [Int: CGImage] = [:]
    var thumbInFlight: Set<Int> = []
    var renderTicket: Int = 0

    // Undo / Redo
    @Published var undoStack: [StudioSnapshot] = []
    @Published var redoStack: [StudioSnapshot] = []
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    // Bookmarks (dedicated Bookmark Editor mode + read-only jump sidebar)
    @Published var bookmarks: [BookmarkItem] = []
    @Published var selectedBookmarkIDs: Set<String> = []
    @Published var bookmarkOffset: Int = 0
    @Published var editingBookmarkID: String? = nil
    @Published var editingBookmarkTitle: String = ""
    @Published var editingBookmarkPage: String = ""
    @Published var showJumpPopover: Bool = false
    @Published var jumpText: String = ""
    var bookmarkClipboard: [BookmarkItem] = []
    var lastClickedBookmarkIdx: Int? = nil

    // Studio Export Task
    @Published var studioRunning: Bool = false
    @Published var studioProgress: Double = 0
    @Published var studioDonePages: Int = 0
    @Published var studioTotalPages: Int = 0
    @Published var studioProgressMsg: String = ""
    @Published var studioResult: ExportSummary? = nil
    var studioCancelToken: TaskCancelToken? = nil

    // Structure Optimize (结构优化 — defaults match PDF结构优化器.html)
    @Published var optCodec: String = "jbig2_lossless"
    @Published var optDpi: Double = 0.0
    @Published var optDenoise: Bool = true
    @Published var optUniformWidth: Bool = true
    @Published var optKeepBookmarks: Bool = true
    @Published var optPassThrough: Bool = true
    @Published var optRunning: Bool = false
    @Published var optProgress: Double = 0
    @Published var optProgressMsg: String = ""
    @Published var optLogs: [OptLogEntry] = []
    @Published var optResult: ExportSummary? = nil
    var optCancelToken: TaskCancelToken? = nil

    // Image Extract (图片提取)
    @Published var extMinSize: Int = 0
    @Published var extRunning: Bool = false
    @Published var extProgress: Double = 0
    @Published var extProgressMsg: String = ""
    @Published var extResult: ImageExtractResult? = nil
    @Published var extThumbCache: [String: NSImage] = [:]
    @Published var selectedExtractedPaths: Set<String> = []
    var extThumbInFlight: Set<String> = []
    var extCancelToken: TaskCancelToken? = nil

    private var toastWorkItem: DispatchWorkItem?
    let renderQueue = DispatchQueue(label: "com.local.LeafClearPDF.preview", qos: .userInitiated)
    let thumbOperationQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.local.LeafClearPDF.thumbs"
        q.qualityOfService = .utility
        q.maxConcurrentOperationCount = 4
        return q
    }()
    private let ticketLock = NSLock()
    private nonisolated(unsafe) var latestRenderTicket: Int = 0

    var filteredThumbnailPages: [Int] {
        guard let info = docInfo, info.pageCount > 0 else { return [] }
        let all = Array(1...info.pageCount)
        switch thumbFilter {
        case .all:
            return all
        case .withImage:
            return all.filter { pagesWithImages.contains($0) || !(pageOverrides[$0]?.protectedRegions.isEmpty ?? true) }
        case .noImage:
            return all.filter { !pagesWithImages.contains($0) && (pageOverrides[$0]?.protectedRegions.isEmpty ?? true) }
        }
    }

    // MARK: - Toast

    func showToast(_ message: String, kind: ToastKind = .success) {
        toastWorkItem?.cancel()
        toastKind = kind
        toastMessage = message
        let delay: Double = (kind == .error) ? 3.8 : 2.6
        let item = DispatchWorkItem { [weak self] in
            self?.toastMessage = nil
        }
        toastWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    // MARK: - Unified File Dialog Directory Persistence

    private static let lastDirectoryDefaultsKey = "LeafClearPDF.lastWorkingDirectory"

    /// Unified working directory shared across all Open & Export dialogs so open/save paths stay consistent.
    var preferredDirectoryURL: URL? {
        if let saved = UserDefaults.standard.string(forKey: Self.lastDirectoryDefaultsKey),
           !saved.isEmpty {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: saved, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: saved, isDirectory: true)
            }
        }
        if let docPath = docInfo?.path {
            let parent = URL(fileURLWithPath: docPath).deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: parent.path) {
                return parent
            }
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
    }

    func rememberDirectory(from url: URL) {
        var isDir: ObjCBool = false
        let dirURL: URL
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            dirURL = url
        } else {
            dirURL = url.deletingLastPathComponent()
        }
        guard !dirURL.path.isEmpty else { return }
        UserDefaults.standard.set(dirURL.path, forKey: Self.lastDirectoryDefaultsKey)
    }

    // MARK: - Multi-Document Tabs & Open Document

    func openDocumentDialog() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.title = L10n.t("选择要处理的 PDF 文件（可多选打开多标签）", "Select PDF Files")
        panel.directoryURL = preferredDirectoryURL
        DispatchQueue.main.async { [weak self] in
            guard self != nil else { return }
            let handler: (NSApplication.ModalResponse) -> Void = { response in
                guard response == .OK else { return }
                if let first = panel.urls.first {
                    self?.rememberDirectory(from: first)
                }
                for url in panel.urls {
                    self?.openPDF(url: url)
                }
            }
            if let win = NSApp.keyWindow ?? NSApp.mainWindow {
                panel.beginSheetModal(for: win, completionHandler: handler)
            } else {
                panel.begin(completionHandler: handler)
            }
        }
    }

    private func saveActiveSessionState() {
        guard let sid = activeSessionID, let idx = sessions.firstIndex(where: { $0.id == sid }) else { return }
        sessions[idx].currentPage = currentPage
        sessions[idx].selectedPages = selectedPages
        sessions[idx].defaultOptions = defaultOptions
        sessions[idx].pageOverrides = pageOverrides
        sessions[idx].bookmarks = bookmarks
        sessions[idx].pagesWithImages = pagesWithImages
        sessions[idx].hasBatchAnalyzed = hasBatchAnalyzed
        sessions[idx].showFilterBar = showFilterBar
        sessions[idx].thumbnails = thumbnails
        sessions[idx].undoStack = undoStack
        sessions[idx].redoStack = redoStack
        sessions[idx].studioResult = studioResult
        sessions[idx].optResult = optResult
        sessions[idx].optLogs = optLogs
        sessions[idx].extResult = extResult
        sessions[idx].extThumbCache = extThumbCache
        sessions[idx].selectedExtractedPaths = selectedExtractedPaths
        sessions[idx].isIAMaskDetected = isIAMaskDetected
    }

    private func loadSessionState(_ session: DocumentSession) {
        activeSessionID = session.id
        docInfo = session.info
        currentPage = session.currentPage
        selectedPages = session.selectedPages
        lastClickedThumbPage = session.currentPage
        defaultOptions = session.defaultOptions
        pageOverrides = session.pageOverrides
        optionsRevision &+= 1
        activeOptions = effectiveOptions(for: session.currentPage)
        bookmarks = session.bookmarks
        selectedBookmarkIDs = []
        editingBookmarkID = nil
        pagesWithImages = session.pagesWithImages
        hasBatchAnalyzed = session.hasBatchAnalyzed
        showFilterBar = session.showFilterBar
        thumbFilter = .all
        thumbnails = session.thumbnails
        thumbInFlight = []
        undoStack = session.undoStack
        redoStack = session.redoStack
        studioResult = session.studioResult
        optResult = session.optResult
        optLogs = session.optLogs
        extResult = session.extResult
        extThumbCache = session.extThumbCache
        extThumbInFlight = []
        selectedExtractedPaths = session.selectedExtractedPaths
        isIAMaskDetected = session.isIAMaskDetected
        applyRangeText = ""
        activeRangePreset = nil
        compareOriginal = false
        previewImage = nil
        zoomScale = 1.0
        panOffset = .zero
        drawMode = .none
        detectedAngleText = ""
        updateCurrentPageNativeDim()
        refreshPreview()
        updateAutoRotateAngleIfNeeded()
    }

    func switchToSession(_ sessionID: String) {
        guard sessionID != activeSessionID,
              let target = sessions.first(where: { $0.id == sessionID }) else { return }
        saveActiveSessionState()
        loadSessionState(target)
    }

    func switchSessionByOffset(_ delta: Int) {
        guard sessions.count > 1,
              let sid = activeSessionID,
              let idx = sessions.firstIndex(where: { $0.id == sid }) else { return }
        let nextIdx = (idx + delta % sessions.count + sessions.count) % sessions.count
        switchToSession(sessions[nextIdx].id)
    }

    func closeSession(_ sessionID: String) {
        guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        let removed = sessions.remove(at: idx)
        if batchAnalyzeDocId == removed.info.docId {
            batchAnalyzeToken?.cancel()
            batchAnalyzeToken = nil
            batchAnalyzeDocId = nil
            isBatchAnalyzing = false
            batchAnalyzeProgress = 0
        }
        DocumentStore.shared.close(docId: removed.info.docId)
        let tmpBase = FileManager.default.temporaryDirectory
        let extractStagingDir = tmpBase
            .appendingPathComponent("LeafClearPDF-extract", isDirectory: true)
            .appendingPathComponent(removed.info.docId, isDirectory: true)
        try? FileManager.default.removeItem(at: extractStagingDir)
        let optStagingDir = tmpBase
            .appendingPathComponent("LeafClearPDF-opt", isDirectory: true)
            .appendingPathComponent(removed.info.docId, isDirectory: true)
        try? FileManager.default.removeItem(at: optStagingDir)

        if activeSessionID == sessionID {
            if let next = sessions.indices.contains(idx) ? sessions[idx] : sessions.last {
                loadSessionState(next)
            } else {
                // Closing the last open PDF resets the entire app back to its exact initial launch state.
                activeMode = .scan
                sidebarTab = .thumbs
                showAdvancedParams = false
                isIAMaskDetected = false
                showFilterBar = false

                activeSessionID = nil
                docInfo = nil
                currentPage = 1
                selectedPages = [1]
                lastClickedThumbPage = 1

                thumbFilter = .all
                pagesWithImages = []
                hasBatchAnalyzed = false
                batchAnalyzeToken?.cancel()
                batchAnalyzeToken = nil
                isBatchAnalyzing = false
                batchAnalyzeProgress = 0

                defaultOptions = ScanExportOptions()
                pageOverrides = [:]
                optionsRevision &+= 1
                activeOptions = ScanExportOptions()
                applyRangeText = ""
                activeRangePreset = nil

                previewImage = nil
                isRenderingPreview = false
                compareOriginal = false
                drawMode = .none
                zoomScale = 1.0
                panOffset = .zero
                detectedAngleText = ""
                currentPageNativeDimText = ""
                currentPageExpectedUpscale = 1.0
                thumbnails = [:]
                thumbInFlight = []

                undoStack = []
                redoStack = []

                bookmarks = []
                selectedBookmarkIDs = []
                bookmarkOffset = 0
                editingBookmarkID = nil
                editingBookmarkTitle = ""
                editingBookmarkPage = ""
                showJumpPopover = false
                jumpText = ""
                lastClickedBookmarkIdx = nil

                studioResult = nil
                optResult = nil
                optLogs = []
                extResult = nil
                extThumbCache = [:]
                extThumbInFlight = []
                selectedExtractedPaths = []
            }
        }
    }

    func openPDF(url: URL) {
        let ext = url.pathExtension.lowercased()
        if ext == "json" {
            importConfigFromURL(url)
            return
        }
        guard ext == "pdf" else {
            showToast(L10n.t("仅支持 PDF 文件或配置 JSON：\(url.lastPathComponent)", "Only PDF or config JSON supported: \(url.lastPathComponent)"), kind: .warning)
            return
        }
        rememberDirectory(from: url)

        if let existing = sessions.first(where: { $0.info.path == url.path }) {
            switchToSession(existing.id)
            showToast(L10n.t("已切换到 \(existing.info.name)", "Switched to \(existing.info.name)"), kind: .info)
            return
        }

        saveActiveSessionState()

        do {
            let info = try DocumentStore.shared.open(url: url)
            let bms = DocumentStore.shared.bookmarks(for: info.docId)
            // Original first-page rule (1:1 parity with v35.html):
            // Page 1 (cover) defaults to 原色 ("orig") + 智能色阶 (autoLevel = 1);
            // Pages 2..N inherit defaultOptions (黑白 "mono" + 智能色阶 autoLevel = 1).
            var initialOverrides: [Int: ScanExportOptions] = [:]
            if info.pageCount >= 1 {
                var page1Opts = ScanExportOptions()
                page1Opts.mode = "orig"
                page1Opts.autoLevel = 1
                initialOverrides[1] = page1Opts
            }
            let session = DocumentSession(
                id: info.docId,
                info: info,
                currentPage: 1,
                selectedPages: [1],
                defaultOptions: ScanExportOptions(),
                pageOverrides: initialOverrides,
                bookmarks: bms,
                pagesWithImages: [],
                hasBatchAnalyzed: false,
                showFilterBar: false,
                thumbnails: [:],
                undoStack: [],
                redoStack: [],
                studioResult: nil,
                optResult: nil,
                optLogs: [],
                extResult: nil,
                extThumbCache: [:],
                selectedExtractedPaths: [],
                isIAMaskDetected: false
            )
            sessions.append(session)
            loadSessionState(session)
            showToast(L10n.t("已打开 \(info.name)（\(info.pageCount) 页）", "Opened \(info.name) (\(info.pageCount) pages)"))

            let probedDocId = info.docId
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let hasIA = DocumentStore.shared.detectIAMaskDocument(docId: probedDocId)
                guard hasIA else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if let idx = self.sessions.firstIndex(where: { $0.id == probedDocId }) {
                        self.sessions[idx].isIAMaskDetected = true
                        self.sessions[idx].defaultOptions.iaMaskMode = true
                        if self.sessions[idx].defaultOptions.mode == "mono" && self.sessions[idx].defaultOptions.autoLevel > 0 {
                            self.sessions[idx].defaultOptions.savedAutoLevel = self.sessions[idx].defaultOptions.autoLevel
                            self.sessions[idx].defaultOptions.autoLevel = 0
                        }
                        for k in self.sessions[idx].pageOverrides.keys {
                            self.sessions[idx].pageOverrides[k]?.iaMaskMode = true
                            if self.sessions[idx].pageOverrides[k]?.mode == "mono", let al = self.sessions[idx].pageOverrides[k]?.autoLevel, al > 0 {
                                self.sessions[idx].pageOverrides[k]?.savedAutoLevel = al
                                self.sessions[idx].pageOverrides[k]?.autoLevel = 0
                            }
                        }
                    }
                    if self.docInfo?.docId == probedDocId {
                        self.isIAMaskDetected = true
                        self.defaultOptions.iaMaskMode = true
                        if self.defaultOptions.mode == "mono" && self.defaultOptions.autoLevel > 0 {
                            self.defaultOptions.savedAutoLevel = self.defaultOptions.autoLevel
                            self.defaultOptions.autoLevel = 0
                        }
                        self.activeOptions.iaMaskMode = true
                        if self.activeOptions.mode == "mono" && self.activeOptions.autoLevel > 0 {
                            self.activeOptions.savedAutoLevel = self.activeOptions.autoLevel
                            self.activeOptions.autoLevel = 0
                        }
                        for k in self.pageOverrides.keys {
                            self.pageOverrides[k]?.iaMaskMode = true
                            if self.pageOverrides[k]?.mode == "mono", let al = self.pageOverrides[k]?.autoLevel, al > 0 {
                                self.pageOverrides[k]?.savedAutoLevel = al
                                self.pageOverrides[k]?.autoLevel = 0
                            }
                        }
                        self.optionsRevision &+= 1
                        self.updateCurrentPageNativeDim()
                        self.refreshPreview()
                        self.showToast(L10n.t("检测到 IA 文件，已自动开启 IA 模式：黑白页取 PDF 内的 Mask 文字层", "Internet Archive PDF detected — IA Mask Mode enabled"), kind: .info)
                    }
                }
            }
        } catch {
            showToast(L10n.t("打开失败：\(error.localizedDescription)", "Failed to open: \(error.localizedDescription)"), kind: .error)
        }
    }

    func toggleIAMode() {
        guard docInfo != nil else {
            showToast(L10n.t("IA 模式跟随文件：请先打开 PDF", "Open a PDF first to toggle IA Mode"), kind: .info)
            return
        }
        pushUndoSnapshot()
        let next = !activeOptions.iaMaskMode
        func applyIA(_ opts: inout ScanExportOptions) {
            opts.iaMaskMode = next
            if next {
                if opts.mode == "mono" && opts.autoLevel > 0 {
                    opts.savedAutoLevel = opts.autoLevel
                    opts.autoLevel = 0
                }
            } else if let saved = opts.savedAutoLevel {
                if opts.mode == "mono" && opts.autoLevel == 0 {
                    opts.autoLevel = saved
                }
                opts.savedAutoLevel = nil
            }
        }
        applyIA(&defaultOptions)
        applyIA(&activeOptions)
        for key in pageOverrides.keys {
            if var ov = pageOverrides[key] {
                applyIA(&ov)
                pageOverrides[key] = ov
            }
        }
        optionsRevision &+= 1
        updateCurrentPageNativeDim()
        refreshPreview()
        showToast(next ? L10n.t("IA 模式已开启：黑白页取 PDF 内的 Mask 文字层（无 Mask 的页自动按常规处理）", "IA Mode enabled: extracting embedded 1-bit text masks") : L10n.t("已退出 IA 模式", "IA Mode disabled"), kind: .info)
    }

    // MARK: - Snapshots & Undo / Redo

    func pushUndoSnapshot() {
        let snap = StudioSnapshot(
            defaultOptions: defaultOptions,
            pageOverrides: pageOverrides,
            bookmarks: bookmarks
        )
        if undoStack.last == snap { return }
        undoStack.append(snap)
        if undoStack.count > 40 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        guard let prev = undoStack.popLast() else { return }
        let current = StudioSnapshot(defaultOptions: defaultOptions, pageOverrides: pageOverrides, bookmarks: bookmarks)
        redoStack.append(current)
        restoreSnapshot(prev)
        showToast(L10n.t("已撤销", "Undone"))
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        let current = StudioSnapshot(defaultOptions: defaultOptions, pageOverrides: pageOverrides, bookmarks: bookmarks)
        undoStack.append(current)
        restoreSnapshot(next)
        showToast(L10n.t("已重做", "Redone"))
    }

    private func restoreSnapshot(_ snap: StudioSnapshot) {
        defaultOptions = snap.defaultOptions
        pageOverrides = snap.pageOverrides
        optionsRevision &+= 1
        bookmarks = snap.bookmarks
        let validIDs = Set(bookmarks.map(\.id))
        selectedBookmarkIDs = selectedBookmarkIDs.intersection(validIDs)
        if let eid = editingBookmarkID, !validIDs.contains(eid) {
            editingBookmarkID = nil
        }
        if let docId = docInfo?.docId {
            DocumentStore.shared.setBookmarks(bookmarks, for: docId)
        }
        activeOptions = effectiveOptions(for: currentPage)
        updateCurrentPageNativeDim()
        refreshPreview()
    }

    // MARK: - Per-Page Options & Editing

    /// Overlays document-global export settings (#4 card) onto page options so export settings are never per-page overrides.
    private func applyingGlobalExportSettings(to opts: ScanExportOptions) -> ScanExportOptions {
        var o = opts
        o.dpi = defaultOptions.dpi
        o.monoCodec = defaultOptions.monoCodec
        o.jpegQuality = defaultOptions.jpegQuality
        o.uniformWidth = defaultOptions.uniformWidth
        o.writeBookmarks = defaultOptions.writeBookmarks
        o.pageRange = defaultOptions.pageRange
        o.hardwareAccel = defaultOptions.hardwareAccel
        o.aiLayoutDetect = defaultOptions.aiLayoutDetect
        o.embedOCRText = defaultOptions.embedOCRText
        return o
    }

    func effectiveOptions(for page: Int) -> ScanExportOptions {
        applyingGlobalExportSettings(to: pageOverrides[page] ?? defaultOptions)
    }

    func hasPageOverride(_ page: Int) -> Bool {
        guard let ov = pageOverrides[page] else { return false }
        return applyingGlobalExportSettings(to: ov) != defaultOptions
    }

    func syncGlobalExportSettings(from source: ScanExportOptions) {
        defaultOptions.dpi = source.dpi
        defaultOptions.monoCodec = source.monoCodec
        defaultOptions.jpegQuality = source.jpegQuality
        defaultOptions.uniformWidth = source.uniformWidth
        defaultOptions.writeBookmarks = source.writeBookmarks
        defaultOptions.pageRange = source.pageRange
        defaultOptions.hardwareAccel = source.hardwareAccel
        defaultOptions.aiLayoutDetect = source.aiLayoutDetect
        defaultOptions.embedOCRText = source.embedOCRText
    }

    func setLayoutDetectionEngine(useAI: Bool, triggerAnalyze: Bool = true) {
        defaultOptions.aiLayoutDetect = useAI
        activeOptions.aiLayoutDetect = useAI
        for k in pageOverrides.keys {
            pageOverrides[k]?.aiLayoutDetect = useAI
        }
        optionsRevision &+= 1
        if triggerAnalyze && docInfo != nil && activeOptions.mode == "mono" && activeOptions.mixedLayout && activeOptions.mixedMode == "auto" {
            analyzeCurrentPage()
        }
    }

    func commitActiveOptionsChange(recordUndo: Bool = true) {
        if recordUndo { pushUndoSnapshot() }
        pageOverrides[currentPage] = activeOptions
        syncGlobalExportSettings(from: activeOptions)
        optionsRevision &+= 1
        updateCurrentPageNativeDim()
        refreshPreview()
    }

    func updateActiveOptions(_ mutate: (inout ScanExportOptions) -> Void, recordUndo: Bool = true) {
        if recordUndo { pushUndoSnapshot() }
        mutate(&activeOptions)
        pageOverrides[currentPage] = activeOptions
        syncGlobalExportSettings(from: activeOptions)
        optionsRevision &+= 1
        syncApplyRangePresetFromText()
        updateCurrentPageNativeDim()
        refreshPreview()
    }

    /// Updates document-global export settings (#4 card) without writing to per-page overrides or triggering preview re-render.
    func updateExportSetting(_ mutate: (inout ScanExportOptions) -> Void, affectsDimension: Bool = false) {
        mutate(&defaultOptions)
        mutate(&activeOptions)
        if affectsDimension {
            updateCurrentPageNativeDim()
        }
    }

    /// True when the current mono page's upscale & detailEnhance match the smart preset target.
    var isSmartPresetActive: Bool {
        guard docInfo != nil,
              activeOptions.mode == "mono",
              abs(activeOptions.detailEnhance - 5.0) < 0.01 else {
            return false
        }
        return abs(activeOptions.upscale - currentPageExpectedUpscale) < 0.05
    }

    /// 1:1 port of v35.html #spb smart preset:
    /// Only applies to selected mono pages; computes sh = min(pw, ph) * pgBase,
    /// r = 2500 / sh, sets upscale = clamp(round(r * 10) / 10, 1.0, 3.0) and detailEnhance = 5.0.
    func applySmartPreset() {
        guard let docId = docInfo?.docId,
              let entry = DocumentStore.shared.entry(for: docId) else { return }
        let targets = selectedPages.isEmpty ? [currentPage] : selectedPages.sorted()
        let monoTargets = targets.filter { effectiveOptions(for: $0).mode == "mono" }
        guard !monoTargets.isEmpty else {
            showToast(L10n.t("智能预设仅适用于黑白模式页面", "Smart Preset applies to Mono pages only"), kind: .warning)
            return
        }
        pushUndoSnapshot()
        var appliedUpscale: Double = 1.0
        for p in monoTargets {
            guard let cgPage = entry.cgDoc.page(at: p) else { continue }
            let (visW, visH) = ScanPipeline.visiblePageSize(cgPage: cgPage)
            let bs = ScanPipeline.nativeScaleForPage(cgPage: cgPage)
            let sh = Double(min(visW, visH) * bs)
            let r = 2500.0 / max(1.0, sh)
            let up = max(1.0, min(3.0, (r * 10.0).rounded() / 10.0))
            var opts = effectiveOptions(for: p)
            opts.upscale = up
            opts.detailEnhance = 5.0
            pageOverrides[p] = opts
            if p == currentPage { appliedUpscale = up }
        }
        optionsRevision &+= 1
        activeOptions = effectiveOptions(for: currentPage)
        updateCurrentPageNativeDim()
        refreshPreview()
        showToast(L10n.t(String(format: "智能预设已应用至 %d 页黑白页：放大倍数 %.1f×，细节增强 5", monoTargets.count, appliedUpscale), String(format: "Smart Preset applied to %d mono pages: %.1f× upscale, Detail 5", monoTargets.count, appliedUpscale)))
    }

    func resetCurrentPageParams() {
        updateActiveOptions { opts in
            let exportDpi = opts.dpi
            let codec = opts.monoCodec
            let jpgQ = opts.jpegQuality
            let uw = opts.uniformWidth
            let wb = opts.writeBookmarks
            let pr = opts.pageRange
            let hw = opts.hardwareAccel
            let aiLayout = opts.aiLayoutDetect
            let embedOCR = opts.embedOCRText
            let iaMode = opts.iaMaskMode
            let savedAL = opts.savedAutoLevel

            opts = ScanExportOptions()
            opts.dpi = exportDpi
            opts.monoCodec = codec
            opts.jpegQuality = jpgQ
            opts.uniformWidth = uw
            opts.writeBookmarks = wb
            opts.pageRange = pr
            opts.hardwareAccel = hw
            opts.aiLayoutDetect = aiLayout
            opts.embedOCRText = embedOCR
            opts.iaMaskMode = iaMode
            if iaMode {
                opts.savedAutoLevel = savedAL ?? opts.autoLevel
                opts.autoLevel = 0
            } else {
                opts.savedAutoLevel = nil
            }
        }
        detectedAngleText = ""
        showToast(L10n.t("已重置当前页参数", "Current page parameters reset"), kind: .info)
    }

    // MARK: - Navigation, Thumbnails & Preview

    func updateCurrentPageNativeDim() {
        guard let docId = docInfo?.docId,
              let entry = DocumentStore.shared.entry(for: docId),
              let cgPage = entry.cgDoc.page(at: currentPage) else {
            currentPageNativeDimText = ""
            currentPageExpectedUpscale = 1.0
            return
        }
        let (visW, visH) = ScanPipeline.visiblePageSize(cgPage: cgPage)
        let nativeScale = ScanPipeline.nativeScaleForPage(cgPage: cgPage)
        let sh = Double(min(visW, visH) * nativeScale)
        currentPageExpectedUpscale = max(1.0, min(3.0, ((2500.0 / max(1.0, sh)) * 10.0).rounded() / 10.0))

        let baseScale: CGFloat = (activeOptions.dpi <= 0)
            ? nativeScale
            : CGFloat(activeOptions.dpi) / 72.0
        let isIAColorScale = (activeOptions.iaMaskMode && activeOptions.mode != "mono")
        let upFactor = isIAColorScale ? max(0.1, min(2.0, activeOptions.colorUpscale)) : max(1.0, min(3.0, activeOptions.upscale))
        let rs = ScanPipeline.renderScale(visW: visW, visH: visH, baseScale: baseScale, upscale: upFactor, isPreview: false, minUpscale: isIAColorScale ? 0.1 : 1.0)
        let fullW = rs.width
        let fullH = rs.height
        let outW = activeOptions.crop.map { max(8, Int((Double(fullW) * $0.w).rounded())) } ?? fullW
        let outH = activeOptions.crop.map { max(8, Int((Double(fullH) * $0.h).rounded())) } ?? fullH
        let effDPI = Int((rs.scale * 72.0).rounded())
        let multSuffix = abs(upFactor - 1.0) > 0.01 ? String(format: " (%.1f×)", upFactor) : ""
        currentPageNativeDimText = L10n.t("输出 \(outW)×\(outH) · \(effDPI) DPI\(multSuffix)", "\(outW)×\(outH) · \(effDPI) DPI\(multSuffix)")
    }

    func goToPage(_ page: Int) {
        guard let info = docInfo else { return }
        let clamped = max(1, min(info.pageCount, page))
        guard clamped != currentPage || previewImage == nil else { return }
        currentPage = clamped
        selectedPages = [clamped]
        lastClickedThumbPage = clamped
        activeOptions = effectiveOptions(for: clamped)
        detectedAngleText = ""
        if zoomScale <= 1.02 { panOffset = .zero }
        updateCurrentPageNativeDim()
        refreshPreview()
        updateAutoRotateAngleIfNeeded()
    }

    func stepPage(_ delta: Int) {
        goToPage(currentPage + delta)
    }

    func handleThumbClick(page: Int, shift: Bool, command: Bool) {
        guard let info = docInfo else { return }
        let clamped = max(1, min(info.pageCount, page))
        if shift {
            let lo = min(lastClickedThumbPage, clamped)
            let hi = max(lastClickedThumbPage, clamped)
            for p in lo...hi { selectedPages.insert(p) }
        } else if command {
            if selectedPages.contains(clamped) && selectedPages.count > 1 {
                selectedPages.remove(clamped)
            } else {
                selectedPages.insert(clamped)
            }
            lastClickedThumbPage = clamped
        } else {
            selectedPages = [clamped]
            lastClickedThumbPage = clamped
        }
        currentPage = clamped
        activeOptions = effectiveOptions(for: clamped)
        detectedAngleText = ""
        updateCurrentPageNativeDim()
        refreshPreview()
        updateAutoRotateAngleIfNeeded()
    }

    func selectAllPages() {
        let pages = filteredThumbnailPages
        guard !pages.isEmpty else { return }
        selectedPages = Set(pages)
        showToast(L10n.t("已全选 \(pages.count) 页", "Selected all \(pages.count) pages"))
    }

    func requestThumbnail(for page: Int) {
        guard let docId = docInfo?.docId else { return }
        if thumbnails[page] != nil || thumbInFlight.contains(page) { return }
        thumbInFlight.insert(page)
        let opts = ScanExportOptions()
        thumbOperationQueue.addOperation { [weak self] in
            let img = autoreleasepool {
                DocumentStore.shared.renderCGImage(docId: docId, page: page, dpi: 36, options: opts, compareOriginal: true)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.docInfo?.docId == docId else { return }
                self.thumbInFlight.remove(page)
                if let img { self.thumbnails[page] = img }
            }
        }
    }

    func refreshPreview() {
        guard let docId = docInfo?.docId else {
            previewImage = nil
            return
        }
        renderTicket += 1
        let ticket = renderTicket
        ticketLock.lock()
        latestRenderTicket = ticket
        ticketLock.unlock()
        let page = currentPage
        let opts = activeOptions
        let compare = compareOriginal
        isRenderingPreview = true

        renderQueue.async { [weak self] in
            guard let self else { return }
            self.ticketLock.lock()
            let currentLatest = self.latestRenderTicket
            self.ticketLock.unlock()
            guard currentLatest == ticket else { return }
            let img = autoreleasepool {
                // dpi: 0 => native embedded resolution (1:1 v35.html pgBase + scl, capped at 25M px)
                DocumentStore.shared.renderCGImage(docId: docId, page: page, dpi: 0, options: opts, compareOriginal: compare)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.renderTicket == ticket else { return }
                self.isRenderingPreview = false
                if let img { self.previewImage = img }
            }
        }
    }

    func resetZoom() {
        zoomScale = 1.0
        panOffset = .zero
    }

    func zoomBy(_ factor: CGFloat) {
        guard docInfo != nil else { return }
        let next = max(0.25, min(8.0, zoomScale * factor))
        zoomScale = next
        if next <= 1.01 { panOffset = .zero }
    }

    func setCrop(_ rect: NormalizedRect?) {
        updateActiveOptions { $0.crop = rect }
        if rect == nil {
            showToast(L10n.t("已清除当前页裁切框", "Cleared page crop"))
        }
    }

    func addProtectedRegion(_ rect: NormalizedRect) {
        updateActiveOptions {
            $0.mixedLayout = true
            $0.protectedRegions.append(rect)
        }
        pagesWithImages.insert(currentPage)
        showToast(L10n.t("已添加插图保护区（共 \(activeOptions.protectedRegions.count) 个）", "Added protected region (\(activeOptions.protectedRegions.count) total)"))
    }

    func updateProtectedRegion(at index: Int, rect: NormalizedRect) {
        guard activeOptions.protectedRegions.indices.contains(index) else { return }
        updateActiveOptions { $0.protectedRegions[index] = rect }
    }

    func removeProtectedRegion(at index: Int) {
        guard activeOptions.protectedRegions.indices.contains(index) else { return }
        updateActiveOptions { $0.protectedRegions.remove(at: index) }
        if activeOptions.protectedRegions.isEmpty {
            pagesWithImages.remove(currentPage)
        }
        showToast(L10n.t("已删除插图保护区", "Removed protected region"))
    }

    func analyzeCurrentPage() {
        guard let docId = docInfo?.docId else { return }
        let page = currentPage
        let useANE = activeOptions.aiLayoutDetect
        let detectSkew = activeOptions.autoRotate
        showToast(useANE ? L10n.t("正在使用 ANE 智能检测第 \(page) 页图文区域…", "Detecting layout on page \(page) with ANE…") : L10n.t("正在检测第 \(page) 页图文区域…", "Detecting layout on page \(page)…"))
        renderQueue.async { [weak self] in
            let res = DocumentStore.shared.analyzePage(docId: docId, page: page, useANE: useANE, includeSkew: detectSkew)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.docInfo?.docId == docId, self.currentPage == page else { return }
                guard let res else {
                    self.showToast(L10n.t("分析失败", "Analysis failed"), kind: .error)
                    return
                }
                if self.activeOptions.autoRotate {
                    self.detectedAngleText = String(format: "%.2f°", res.detectedAngle)
                }
                let newRegions = res.regions.map { NormalizedRect(x: $0.x, y: $0.y, w: $0.w, h: $0.h) }
                if newRegions.isEmpty {
                    self.pagesWithImages.remove(page)
                } else {
                    self.pagesWithImages.insert(page)
                }
                self.updateActiveOptions { opts in
                    if !newRegions.isEmpty {
                        opts.mixedLayout = true
                    }
                    opts.protectedRegions = newRegions
                }
                if newRegions.isEmpty {
                    self.showToast(L10n.t("未检测到插图区（可切换手动框选或在重扫菜单切换识别引擎）", "No illustrations detected"), kind: .info)
                } else if self.activeOptions.autoRotate {
                    self.showToast(L10n.t("检测到 \(newRegions.count) 个插图区，偏斜 \(String(format: "%.2f°", res.detectedAngle))", "Found \(newRegions.count) regions, skew \(String(format: "%.2f°", res.detectedAngle))"))
                } else {
                    self.showToast(L10n.t("检测到 \(newRegions.count) 个插图区", "Found \(newRegions.count) illustration regions"))
                }
            }
        }
    }

    func updateAutoRotateAngleIfNeeded() {
        guard let docId = docInfo?.docId, activeOptions.autoRotate else {
            detectedAngleText = ""
            return
        }
        let page = currentPage
        renderQueue.async { [weak self] in
            let angle = DocumentStore.shared.estimateSkewAngle(docId: docId, page: page)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.docInfo?.docId == docId, self.currentPage == page, self.activeOptions.autoRotate else { return }
                if let angle {
                    self.detectedAngleText = String(format: "%.2f°", angle)
                }
            }
        }
    }

    func batchAnalyzeAllPages() {
        guard let docId = docInfo?.docId, let total = docInfo?.pageCount, total > 0 else { return }
        if isBatchAnalyzing {
            batchAnalyzeToken?.cancel()
            batchAnalyzeToken = nil
            batchAnalyzeDocId = nil
            isBatchAnalyzing = false
            batchAnalyzeProgress = 0
            showToast(L10n.t("已停止全书图文预检", "Stopped document layout scan"))
            return
        }
        let token = TaskCancelToken()
        batchAnalyzeToken = token
        batchAnalyzeDocId = docId
        isBatchAnalyzing = true
        batchAnalyzeProgress = 0
        showToast(L10n.t("正在全书批量检测插图页（共 \(total) 页）…", "Scanning \(total) pages for illustrations…"))

        let useANE = activeOptions.aiLayoutDetect
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = DocumentStore.shared.detectPagesWithImages(docId: docId, useANE: useANE, cancelToken: token) { done, tot in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.batchAnalyzeToken === token else { return }
                    self.batchAnalyzeProgress = tot > 0 ? Double(done) / Double(tot) : 0
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.batchAnalyzeToken === token {
                    self.batchAnalyzeToken = nil
                    self.batchAnalyzeDocId = nil
                    self.isBatchAnalyzing = false
                    self.batchAnalyzeProgress = 0
                }
                guard !token.isCancelled else { return }

                if self.docInfo?.docId == docId {
                    self.pushUndoSnapshot()
                    self.pagesWithImages = Set(found.keys)
                    self.hasBatchAnalyzed = true
                    self.showFilterBar = true
                    for p in 1...total {
                        if let regions = found[p], !regions.isEmpty {
                            var dst = self.pageOverrides[p] ?? self.defaultOptions
                            if dst.mixedMode != "manual" {
                                dst.mixedLayout = true
                                dst.protectedRegions = regions
                                self.pageOverrides[p] = dst
                            }
                        } else if var dst = self.pageOverrides[p], dst.mixedMode != "manual" {
                            dst.protectedRegions = []
                            self.pageOverrides[p] = dst
                        }
                    }
                    self.optionsRevision &+= 1
                    self.activeOptions = self.effectiveOptions(for: self.currentPage)
                    self.refreshPreview()
                    self.showToast(L10n.t("全书预检完成：发现 \(found.count) 页含插图（共 \(total) 页）", "Scan complete: \(found.count) of \(total) pages contain illustrations"))
                } else if let idx = self.sessions.firstIndex(where: { $0.info.docId == docId }) {
                    self.sessions[idx].pagesWithImages = Set(found.keys)
                    self.sessions[idx].hasBatchAnalyzed = true
                    self.sessions[idx].showFilterBar = true
                    let defOpts = self.sessions[idx].defaultOptions
                    for p in 1...total {
                        if let regions = found[p], !regions.isEmpty {
                            var dst = self.sessions[idx].pageOverrides[p] ?? defOpts
                            if dst.mixedMode != "manual" {
                                dst.mixedLayout = true
                                dst.protectedRegions = regions
                                self.sessions[idx].pageOverrides[p] = dst
                            }
                        } else if var dst = self.sessions[idx].pageOverrides[p], dst.mixedMode != "manual" {
                            dst.protectedRegions = []
                            self.sessions[idx].pageOverrides[p] = dst
                        }
                    }
                    self.showToast(L10n.t("后台标签页「\(self.sessions[idx].info.name)」全书预检完成：\(found.count) 页含插图", "Background scan complete for \(self.sessions[idx].info.name): \(found.count) illustration pages"))
                }
            }
        }
    }
}
