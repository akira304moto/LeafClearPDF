import Foundation
import Combine
import AppKit
import ImageIO
import UniformTypeIdentifiers

extension AppViewModel {
    // MARK: - Batch Apply

    /// Returns the compact mono page range string for the current document (or nil if none).
    func currentMonoPageRangeText() -> String? {
        guard let total = docInfo?.pageCount, total > 0 else { return nil }
        var monoPages: [Int] = []
        for p in 1...total where effectiveOptions(for: p).mode == "mono" {
            monoPages.append(p)
        }
        return monoPages.isEmpty ? nil : Self.compactPageRange(monoPages)
    }

    /// Single source of truth for `#3 应用设置` target resolution (shared by live status badge and `batchApply`).
    func resolvedApplyTarget() -> (pages: [Int], isFromText: Bool, isValid: Bool) {
        guard let info = docInfo, info.pageCount > 0 else {
            return ([], false, false)
        }
        let trimmed = applyRangeText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let sel = selectedPages.sorted()
            return (sel, false, !sel.isEmpty)
        }
        if let parsed = ScanPipeline.parsePageRangeStrict(trimmed, totalPages: info.pageCount) {
            return (parsed, true, true)
        }
        return ([], true, false)
    }

    /// Selects or clears a range preset from the Segmented Picker and keeps `applyRangeText` in lockstep.
    func selectApplyRangePreset(_ preset: String?) {
        guard let preset else {
            activeRangePreset = nil
            applyRangeText = ""
            return
        }
        guard let total = docInfo?.pageCount, total > 0 else {
            activeRangePreset = nil
            return
        }
        switch preset {
        case "all":
            activeRangePreset = "all"
            applyRangeText = "1-\(total)"
        case "mono":
            if let range = currentMonoPageRangeText() {
                activeRangePreset = "mono"
                applyRangeText = range
            } else {
                activeRangePreset = nil
                showToast(L10n.t("当前文档没有黑白页面", "No mono pages in this document"), kind: .warning)
            }
        case "odd":
            activeRangePreset = "odd"
            applyRangeText = "odd"
        case "even":
            if total < 2 {
                activeRangePreset = nil
                showToast(L10n.t("当前文档仅有 1 页，没有偶数页", "Document has only 1 page"), kind: .warning)
            } else {
                activeRangePreset = "even"
                applyRangeText = "even"
            }
        default:
            activeRangePreset = nil
        }
    }

    /// Bidirectional sync: whenever the user edits `applyRangeText`, update `activeRangePreset` automatically.
    func syncApplyRangePresetFromText() {
        let trimmed = applyRangeText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, let total = docInfo?.pageCount, total > 0 else {
            if activeRangePreset != nil { activeRangePreset = nil }
            return
        }
        let monoLower = currentMonoPageRangeText()?.lowercased()
        let matched: String?
        if activeRangePreset == "mono", let monoLower, trimmed == monoLower {
            matched = "mono"
        } else if trimmed == "all" || trimmed == "全部" || trimmed == "1-\(total)" || (total == 1 && trimmed == "1") {
            matched = "all"
        } else if trimmed == "odd" || trimmed == "奇数" {
            matched = "odd"
        } else if trimmed == "even" || trimmed == "偶数" {
            matched = "even"
        } else if let monoLower, trimmed == monoLower {
            matched = "mono"
        } else {
            matched = nil
        }
        if activeRangePreset != matched {
            activeRangePreset = matched
        }
    }


    static func compactPageRange(_ pages: [Int]) -> String {
        let sorted = Array(Set(pages)).sorted()
        guard !sorted.isEmpty else { return "" }
        var parts: [String] = []
        var i = 0
        while i < sorted.count {
            var j = i
            while j + 1 < sorted.count && sorted[j + 1] == sorted[j] + 1 { j += 1 }
            parts.append(j > i ? "\(sorted[i])-\(sorted[j])" : "\(sorted[i])")
            i = j + 1
        }
        return parts.joined(separator: ",")
    }

    enum BatchApplyScope { case pageAdjust, toneParams, all }

    func batchApply(scope: BatchApplyScope) {
        guard let info = docInfo else { return }
        let resolved = resolvedApplyTarget()
        if resolved.isFromText && !resolved.isValid {
            let trimmed = applyRangeText.trimmingCharacters(in: .whitespacesAndNewlines)
            showToast(L10n.t("页码范围无效：「\(trimmed)」（支持如 1-5,8 / odd / even / all）", "Invalid page range: \(trimmed)"), kind: .error)
            return
        }
        let targetPages = resolved.pages
        guard !targetPages.isEmpty else {
            showToast(L10n.t("请先在侧栏选择目标页面或输入页码范围", "Select pages or enter a page range first"), kind: .warning)
            return
        }

        pushUndoSnapshot()
        let src = activeOptions
        let isIA = src.iaMaskMode
        for p in targetPages {
            var dst = pageOverrides[p] ?? defaultOptions
            let dstUsesSmooth = (dst.mode != "mono" || dst.mixedLayout)
            switch scope {
            case .pageAdjust:
                dst.autoLevel = src.autoLevel
                dst.autoRotate = src.autoRotate
                dst.manualAngle = src.manualAngle
                dst.removeBorder = src.removeBorder
                dst.mixedLayout = src.mixedLayout
                dst.mixedMode = src.mixedMode
                dst.aiLayoutDetect = src.aiLayoutDetect
                dst.crop = src.crop
            case .toneParams:
                if isIA {
                    dst.invert = src.invert
                    dst.colorUpscale = src.colorUpscale
                    if dstUsesSmooth { dst.smoothRadius = src.smoothRadius }
                } else {
                    dst.thrMode = src.thrMode
                    dst.fixedThr = src.fixedThr
                    dst.adaptWin = src.adaptWin
                    dst.adaptOff = src.adaptOff
                    dst.brightness = src.brightness
                    dst.contrast = src.contrast
                    if dstUsesSmooth { dst.smoothRadius = src.smoothRadius }
                    dst.sharpen = src.sharpen
                    dst.sharpRadius = src.sharpRadius
                    dst.detailEnhance = src.detailEnhance
                    dst.blur = src.blur
                    dst.denoise = src.denoise
                    dst.invert = src.invert
                    dst.upscale = src.upscale
                }
            case .all:
                let keepSavedAL = dst.savedAutoLevel
                let keepSmooth = dst.smoothRadius
                let keepRegions = dst.protectedRegions
                dst = src
                dst.savedAutoLevel = keepSavedAL
                if p != currentPage {
                    dst.protectedRegions = keepRegions
                }
                if !(src.mode != "mono" || src.mixedLayout) {
                    dst.smoothRadius = keepSmooth
                }
            }
            pageOverrides[p] = dst
        }
        if targetPages.count == info.pageCount && scope == .all {
            var newDef = src
            newDef.protectedRegions = []
            defaultOptions = newDef
        }
        optionsRevision &+= 1
        let label = scope == .pageAdjust ? L10n.t("页面调节", "Page Adjust") : (scope == .toneParams ? L10n.t("参数调节", "Parameters") : L10n.t("全部设置", "All Settings"))
        showToast(L10n.t("已将\(label)应用到 \(targetPages.count) 页", "Applied \(label) to \(targetPages.count) pages"))
    }

    // MARK: - Config JSON Import / Export (1:1 cleanS sanitization + v35.html JSON compatibility)

    struct ConfigFilePayload: Codable {
        var defaultOptions: ScanExportOptions
        var pageOverrides: [String: ScanExportOptions]
    }

    private static func sanitizeOptions(_ raw: ScanExportOptions) -> ScanExportOptions {
        var o = raw
        if !["mono", "gray", "orig"].contains(o.mode) { o.mode = "mono" }
        if !["otsu", "fixed", "adaptive"].contains(o.thrMode) { o.thrMode = "otsu" }
        if !["auto", "manual"].contains(o.mixedMode) { o.mixedMode = "auto" }
        if !["jbig2_lossless", "jbig2_lossy", "ccitt_g4"].contains(o.monoCodec) { o.monoCodec = "jbig2_lossless" }
        if !["auto", "metal", "cpu"].contains(o.hardwareAccel) { o.hardwareAccel = "auto" }
        o.autoLevel = max(0, min(3, o.autoLevel))
        o.fixedThr = max(0, min(255, o.fixedThr))
        o.adaptWin = max(3, min(80, o.adaptWin))
        o.adaptOff = max(-20, min(40, o.adaptOff))
        o.brightness = max(-100, min(100, o.brightness.isFinite ? o.brightness : 0))
        o.contrast = max(-100, min(100, o.contrast.isFinite ? o.contrast : 0))
        o.smoothRadius = max(0, min(1.5, o.smoothRadius.isFinite ? o.smoothRadius : 0))
        o.sharpen = max(0, min(4.0, o.sharpen.isFinite ? o.sharpen : 0))
        o.sharpRadius = max(0, min(6.0, o.sharpRadius.isFinite ? o.sharpRadius : 0))
        o.detailEnhance = max(0, min(10.0, o.detailEnhance.isFinite ? o.detailEnhance : 0))
        o.blur = max(0, min(0.5, o.blur.isFinite ? o.blur : 0))
        o.manualAngle = max(-8, min(8, o.manualAngle.isFinite ? o.manualAngle : 0))
        o.denoise = max(0, min(5, o.denoise))
        o.upscale = max(1.0, min(3.0, o.upscale.isFinite ? o.upscale : 1.0))
        o.colorUpscale = max(0.1, min(2.0, o.colorUpscale.isFinite ? o.colorUpscale : 1.0))
        o.jpegQuality = max(0.30, min(0.95, o.jpegQuality.isFinite ? o.jpegQuality : 0.60))
        if let c = o.crop {
            if !(c.x >= 0 && c.y >= 0 && c.w > 0 && c.h > 0 && c.x + c.w <= 1.001 && c.y + c.h <= 1.001) {
                o.crop = nil
            }
        }
        return o
    }

    /// Truncates long PDF base names safely to <= maxUTF8Bytes so NSSavePanel & APFS never choke on >220B names.
    static func safeExportBaseName(from url: URL, maxUTF8Bytes: Int = 120) -> String {
        let raw = url.deletingPathExtension().lastPathComponent
        if raw.utf8.count <= maxUTF8Bytes { return raw }
        var out = ""
        var bytes = 0
        for ch in raw {
            let cBytes = String(ch).utf8.count
            if bytes + cBytes > maxUTF8Bytes { break }
            out.append(ch)
            bytes += cBytes
        }
        let trimmed = out.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-._")))
        return trimmed.isEmpty ? "LeafClear_Export" : trimmed
    }

    /// Presents an NSSavePanel asynchronously as a window sheet so it never deadlocks inside button mouseUp / timers.
    func presentSavePanel(_ panel: NSSavePanel, onConfirm: @escaping (URL) -> Void) {
        let targetDir = preferredDirectoryURL
        if let dir = targetDir {
            panel.directoryURL = dir
        }
        DispatchQueue.main.async { [weak self] in
            guard self != nil else { return }
            if let dir = targetDir {
                panel.directoryURL = dir
            }
            let handler: (NSApplication.ModalResponse) -> Void = { response in
                guard response == .OK, let url = panel.url else { return }
                self?.rememberDirectory(from: url)
                onConfirm(url)
            }
            if let win = NSApp.keyWindow ?? NSApp.mainWindow {
                panel.beginSheetModal(for: win, completionHandler: handler)
            } else {
                panel.begin(completionHandler: handler)
            }
        }
    }

    /// Presents an NSOpenPanel asynchronously as a window sheet.
    func presentOpenPanel(_ panel: NSOpenPanel, onConfirm: @escaping (URL) -> Void) {
        let targetDir = preferredDirectoryURL
        if let dir = targetDir {
            panel.directoryURL = dir
        }
        DispatchQueue.main.async { [weak self] in
            guard self != nil else { return }
            if let dir = targetDir {
                panel.directoryURL = dir
            }
            let handler: (NSApplication.ModalResponse) -> Void = { response in
                guard response == .OK, let url = panel.url else { return }
                self?.rememberDirectory(from: url)
                onConfirm(url)
            }
            if let win = NSApp.keyWindow ?? NSApp.mainWindow {
                panel.beginSheetModal(for: win, completionHandler: handler)
            } else {
                panel.begin(completionHandler: handler)
            }
        }
    }

    /// Thread-safe throttle for high-frequency background progress callbacks (e.g. 538-page IA pass-through in 115ms).
    private final class ProgressThrottle: @unchecked Sendable {
        private let lock = NSLock()
        private var lastEmit: CFAbsoluteTime = 0
        private let minInterval: CFAbsoluteTime
        init(minInterval: CFAbsoluteTime = 0.05) { self.minInterval = minInterval }
        func shouldEmit(done: Int, total: Int) -> Bool {
            if done <= 1 || done >= total { return true }
            let now = CFAbsoluteTimeGetCurrent()
            lock.lock()
            defer { lock.unlock() }
            if now - lastEmit >= minInterval {
                lastEmit = now
                return true
            }
            return false
        }
    }

    func exportConfigJSON() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "leafclear-config.json"
        panel.title = L10n.t("导出扫描优化配置", "Export Scan Config")
        presentSavePanel(panel) { [weak self] url in
            guard let self else { return }
            let strMap = Dictionary(uniqueKeysWithValues: self.pageOverrides.map { (String($0.key), $0.value) })
            let payload = ConfigFilePayload(defaultOptions: self.defaultOptions, pageOverrides: strMap)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            do {
                let data = try enc.encode(payload)
                try data.write(to: url)
                self.showToast(L10n.t("配置已导出至 \(url.lastPathComponent)", "Exported config to \(url.lastPathComponent)"))
            } catch {
                self.showToast(L10n.t("导出配置失败：\(error.localizedDescription)", "Failed to export config: \(error.localizedDescription)"), kind: .error)
            }
        }
    }

    func importConfigJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.title = L10n.t("导入扫描优化配置", "Import Scan Config")
        presentOpenPanel(panel) { [weak self] url in
            self?.importConfigFromURL(url)
        }
    }

    func importConfigFromURL(_ url: URL) {
        do {
            let data = try Data(contentsOf: url)
            if let payload = try? JSONDecoder().decode(ConfigFilePayload.self, from: data) {
                pushUndoSnapshot()
                defaultOptions = Self.sanitizeOptions(payload.defaultOptions)
                pageOverrides = [:]
                let maxPages = docInfo?.pageCount ?? Int.max
                for (k, v) in payload.pageOverrides {
                    if let p = Int(k), p >= 1, p <= maxPages {
                        pageOverrides[p] = Self.sanitizeOptions(v)
                    }
                }
                optionsRevision &+= 1
                activeOptions = effectiveOptions(for: currentPage)
                updateCurrentPageNativeDim()
                refreshPreview()
                showToast(L10n.t("已导入配置（含 \(pageOverrides.count) 页独立覆盖）", "Imported config (\(pageOverrides.count) page overrides)"))
                return
            }

            // Fallback: 1:1 compatibility with legacy v35.html JSON ({ v: 1, pages: N, ia: 0|1, S: [...], opt: { m, q } })
            guard let jsonObj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sArr = jsonObj["S"] as? [[String: Any]] else {
                throw NSError(domain: "LeafClearPDF", code: 71, userInfo: [NSLocalizedDescriptionKey: "不是有效的配置文件"])
            }
            if let total = docInfo?.pageCount, sArr.count != total {
                throw NSError(domain: "LeafClearPDF", code: 72, userInfo: [NSLocalizedDescriptionKey: "页数不一致（配置 \(sArr.count) 页，当前 \(total) 页）"])
            }
            pushUndoSnapshot()
            var baseOpt = defaultOptions
            if let optDict = jsonObj["opt"] as? [String: Any] {
                if let m = optDict["m"] as? String {
                    baseOpt.monoCodec = (m == "jb2l") ? "jbig2_lossy" : (m == "g4" ? "ccitt_g4" : "jbig2_lossless")
                }
                if let q = optDict["q"] as? Double {
                    baseOpt.jpegQuality = max(0.30, min(0.95, q / 100.0))
                }
            }
            let iaFlag = ((jsonObj["ia"] as? Int) ?? 0) != 0
            baseOpt.iaMaskMode = iaFlag
            var importedOverrides: [Int: ScanExportOptions] = [:]
            var seen = Set<Int>()
            for (idx, item) in sArr.enumerated() {
                let pg0 = (item["pg"] as? Int) ?? idx
                let pg1 = pg0 + 1
                guard pg1 >= 1 && pg1 <= sArr.count && !seen.contains(pg1) else {
                    throw NSError(domain: "LeafClearPDF", code: 73, userInfo: [NSLocalizedDescriptionKey: "第 \(idx + 1) 项的页码无效或重复"])
                }
                seen.insert(pg1)
                var o = baseOpt
                if let m = item["mode"] as? String {
                    o.mode = (m == "keep") ? "orig" : (m == "gray" ? "gray" : "mono")
                }
                if let al = item["al"] as? Int { o.autoLevel = al }
                if let rot = item["rot"] as? Bool { o.autoRotate = rot }
                if let eg = item["eg"] as? Bool { o.removeBorder = eg }
                if let mx = item["mx"] as? Bool { o.mixedLayout = mx }
                if let mxm = item["mxm"] as? String { o.mixedMode = (mxm == "man") ? "manual" : "auto" }
                if let thr = item["thr"] as? String {
                    o.thrMode = (thr == "fix") ? "fixed" : (thr == "ad" ? "adaptive" : "otsu")
                }
                if let t = item["t"] as? Int { o.fixedThr = t }
                if let ar = item["ar"] as? Int { o.adaptWin = ar }
                if let ac = item["ac"] as? Int { o.adaptOff = ac }
                if let br = item["br"] as? Double { o.brightness = Float(br) }
                if let ct = item["ct"] as? Double { o.contrast = Float(ct) }
                if let sm = item["sm"] as? Double { o.smoothRadius = Float(sm * 0.075) }
                if let sh = item["sh"] as? Double { o.sharpen = Float(sh) }
                if let sr = item["sr"] as? Double { o.sharpRadius = Float(sr) }
                if let de = item["de"] as? Double { o.detailEnhance = Float(de) }
                if let bl = item["blur"] as? Double { o.blur = Float(bl) }
                if let dn = item["dn"] as? Int { o.denoise = dn }
                if let ang = item["ang"] as? Double { o.manualAngle = Float(ang) }
                if let inv = item["inv"] as? Bool { o.invert = inv }
                if let up = item["up"] as? Double { o.upscale = up }
                if let cup = item["cup"] as? Double { o.colorUpscale = cup }
                if let cr = item["cr"] as? [Double], cr.count == 4, cr[2] > cr[0], cr[3] > cr[1] {
                    o.crop = NormalizedRect(x: cr[0], y: cr[1], w: cr[2] - cr[0], h: cr[3] - cr[1])
                }
                if let mr = item["mr"] as? [Any] {
                    var parsedRegions: [NormalizedRect] = []
                    for entry in mr {
                        if let poly = entry as? [[Double]], poly.count == 4 {
                            let pts = poly.compactMap { pair -> NormalizedPoint? in
                                guard pair.count >= 2 else { return nil }
                                return NormalizedPoint(x: pair[0], y: pair[1])
                            }
                            if pts.count == 4 {
                                let r = NormalizedRect(points: pts)
                                if r.w >= 0.01 && r.h >= 0.01 { parsedRegions.append(r) }
                            }
                        } else if let box = entry as? [Double], box.count == 4, box[2] > box[0], box[3] > box[1] {
                            parsedRegions.append(NormalizedRect(x: box[0], y: box[1], w: box[2] - box[0], h: box[3] - box[1]))
                        }
                    }
                    if !parsedRegions.isEmpty {
                        o.protectedRegions = parsedRegions
                    }
                }
                importedOverrides[pg1] = Self.sanitizeOptions(o)
            }
            defaultOptions = Self.sanitizeOptions(baseOpt)
            pageOverrides = importedOverrides
            optionsRevision &+= 1
            activeOptions = effectiveOptions(for: currentPage)
            updateCurrentPageNativeDim()
            refreshPreview()
            showToast(L10n.t("已导入 v35 配置并清洗应用到 \(importedOverrides.count) 页", "Imported legacy v35 config for \(importedOverrides.count) pages"))
        } catch {
            showToast(L10n.t("导入配置失败：\(error.localizedDescription)", "Failed to import config: \(error.localizedDescription)"), kind: .error)
        }
    }

    // MARK: - Studio Export

    /// Matches v35.html `exportPDF(part)`:
    /// - `part == false` (top-right `导出 PDF` / ⌘E): exports the entire document.
    /// - `part == true` (`#4 导出设置` → `导出`): exports `activeOptions.pageRange` if specified,
    ///   or falls back to currently selected pages in the left sidebar.
    func exportStudioPDFDialog(part: Bool = false) {
        guard !studioRunning else { return }
        guard let docId = docInfo?.docId, let entry = DocumentStore.shared.entry(for: docId) else { return }
        let resolvedRange: String
        let targetCount: Int
        if part {
            let trimmedRange = activeOptions.pageRange.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedRange.isEmpty {
                guard let parsed = ScanPipeline.parsePageRangeStrict(trimmedRange, totalPages: entry.pageCount) else {
                    showToast(L10n.t("导出页码无效：「\(trimmedRange)」（支持如 1-10,12 / odd / even / all）", "Invalid page range: \"\(trimmedRange)\" (e.g. 1-10,12 / odd / even / all)"), kind: .error)
                    return
                }
                resolvedRange = trimmedRange
                targetCount = parsed.count
            } else {
                let sel = selectedPages.sorted()
                guard !sel.isEmpty else {
                    showToast(L10n.t("请先输入导出页码或在侧栏选择页面", "Enter a page range or select pages first"), kind: .warning)
                    return
                }
                resolvedRange = Self.compactPageRange(sel)
                targetCount = sel.count
            }
        } else {
            resolvedRange = ""
            targetCount = entry.pageCount
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let base = Self.safeExportBaseName(from: entry.url)
        panel.nameFieldStringValue = part ? L10n.t("\(base)_部分优化.pdf", "\(base)_partial.pdf") : L10n.t("\(base)_优化.pdf", "\(base)_optimized.pdf")
        panel.title = part ? L10n.t("导出指定页面 PDF（共 \(targetCount) 页）", "Export Selected Pages (\(targetCount) pages)") : L10n.t("导出优化后的 PDF", "Export Optimized PDF")
        panel.prompt = L10n.t("开始导出", "Export")

        presentSavePanel(panel) { [weak self] dest in
            guard let self, !self.studioRunning else { return }
            var opts = self.defaultOptions
            opts.dpi = self.activeOptions.dpi
            opts.monoCodec = self.activeOptions.monoCodec
            opts.jpegQuality = self.activeOptions.jpegQuality
            opts.uniformWidth = self.activeOptions.uniformWidth
            opts.writeBookmarks = self.activeOptions.writeBookmarks
            opts.pageRange = resolvedRange
            opts.hardwareAccel = self.activeOptions.hardwareAccel
            opts.embedOCRText = self.activeOptions.embedOCRText
            var overrides = self.pageOverrides
            overrides[self.currentPage] = self.activeOptions

            let bms = self.bookmarks
            let src = entry.url
            let cdate = entry.creationDate
            let ownerDocId = docId
            let token = TaskCancelToken()
            let throttle = ProgressThrottle()
            self.studioCancelToken = token
            self.studioRunning = true
            self.studioProgress = 0
            self.studioDonePages = 0
            self.studioTotalPages = targetCount
            self.studioProgressMsg = L10n.t("正在启动多核渲染…", "Starting multi-core rendering…")
            self.studioResult = nil

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                do {
                    let summary = try ScanPipeline.exportProcessedPDF(
                        sourceURL: src,
                        outputURL: dest,
                        options: opts,
                        perPageOptions: overrides,
                        bookmarks: bms,
                        preserveCreationDate: cdate,
                        cancelToken: token,
                        allowPartialOnCancel: true
                    ) { done, total, msg in
                        guard throttle.shouldEmit(done: done, total: total) else { return }
                        DispatchQueue.main.async { [weak self] in
                            self?.studioDonePages = done
                            self?.studioTotalPages = total
                            self?.studioProgress = total > 0 ? Double(done) / Double(total) : 0
                            self?.studioProgressMsg = msg
                        }
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.studioRunning = false
                        if self.docInfo?.docId == ownerDocId {
                            self.studioResult = summary
                        } else if let idx = self.sessions.firstIndex(where: { $0.id == ownerDocId }) {
                            self.sessions[idx].studioResult = summary
                        }
                        if summary.wasPartial {
                            self.showToast(L10n.t("已停止，已保存前 \(summary.pageCount) 页至 _partial.pdf", "Stopped — saved first \(summary.pageCount) pages"), kind: .warning)
                        } else {
                            self.showToast(L10n.t("导出完成：节省 \(String(format: "%.1f%%", summary.savedPercent))", "Export complete: saved \(String(format: "%.1f%%", summary.savedPercent))"))
                        }
                    }
                } catch {
                    DispatchQueue.main.async { [weak self] in
                        self?.studioRunning = false
                        self?.showToast(error.localizedDescription, kind: .warning)
                    }
                }
            }
        }
    }

    func cancelStudioExport() {
        studioCancelToken?.cancel()
        studioProgressMsg = L10n.t("正在停止并保存已完成页…", "Stopping and saving completed pages…")
    }

    /// Exports Vision ANE OCR text across all pages (or `activeOptions.pageRange`) to a UTF-8 `.txt` file.
    func exportOCRTextDialog() {
        guard !studioRunning else { return }
        guard let docId = docInfo?.docId, let entry = DocumentStore.shared.entry(for: docId) else { return }
        let trimmedRange = activeOptions.pageRange.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRange.isEmpty && ScanPipeline.parsePageRangeStrict(trimmedRange, totalPages: entry.pageCount) == nil {
            showToast(L10n.t("导出页码无效：「\(trimmedRange)」（支持如 1-10,12 / odd / even / all）", "Invalid page range: \"\(trimmedRange)\" (e.g. 1-10,12 / odd / even / all)"), kind: .error)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        let base = Self.safeExportBaseName(from: entry.url)
        panel.nameFieldStringValue = "\(base)_OCR.txt"
        panel.title = L10n.t("导出全部 OCR 识别文本", "Export All OCR Text")
        panel.prompt = L10n.t("开始识别并导出", "Export Text")

        presentSavePanel(panel) { [weak self] dest in
            guard let self, !self.studioRunning else { return }
            let rangeStr = self.activeOptions.pageRange
            let defOpts = self.defaultOptions
            var overrides = self.pageOverrides
            overrides[self.currentPage] = self.activeOptions
            let src = entry.url
            let token = TaskCancelToken()
            let throttle = ProgressThrottle()
            self.studioCancelToken = token
            self.studioRunning = true
            self.studioProgress = 0
            self.studioProgressMsg = L10n.t("正在启动 ANE 文字识别…", "Starting ANE OCR…")

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                do {
                    let res = try ScanPipeline.exportOCRText(
                        sourceURL: src,
                        outputURL: dest,
                        pageRange: rangeStr,
                        perPageOptions: overrides,
                        defaultOptions: defOpts,
                        cancelToken: token
                    ) { done, total, msg in
                        guard throttle.shouldEmit(done: done, total: total) else { return }
                        DispatchQueue.main.async { [weak self] in
                            self?.studioProgress = total > 0 ? Double(done) / Double(total) : 0
                            self?.studioProgressMsg = msg
                        }
                    }
                    DispatchQueue.main.async { [weak self] in
                        self?.studioRunning = false
                        let sec = String(format: "%.1f", res.elapsedMs / 1000.0)
                        if res.wasPartial {
                            self?.showToast(L10n.t("OCR 已停止，已导出前 \(res.pageCount) 页（\(res.totalChars) 字）", "OCR stopped — exported \(res.pageCount) pages (\(res.totalChars) chars)"), kind: .warning)
                        } else {
                            self?.showToast(L10n.t("OCR 文本已导出：\(res.pageCount) 页 · \(res.totalChars) 字 · \(sec)s", "OCR exported: \(res.pageCount) pages · \(res.totalChars) chars · \(sec)s"))
                        }
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: res.outputPath)])
                    }
                } catch {
                    DispatchQueue.main.async { [weak self] in
                        self?.studioRunning = false
                        self?.showToast(error.localizedDescription, kind: .warning)
                    }
                }
            }
        }
    }

    // MARK: - Structure Optimize (结构优化)

    func copyOptLogs() {
        let text = optLogs.map { "[\($0.time)] \($0.message)" }.joined(separator: "\n")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast(L10n.t("已复制运行日志", "Copied log to clipboard"), kind: .info)
    }

    func runStructureOptimizeDialog() {
        guard !optRunning else { return }
        guard let docId = docInfo?.docId, let entry = DocumentStore.shared.entry(for: docId) else { return }

        // Stage-first optimization (matching PDF结构优化器.html): optimize to temp file first, show KPIs, then save!
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LeafClearPDF-opt", isDirectory: true)
            .appendingPathComponent(docId, isDirectory: true)
        try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        let base = Self.safeExportBaseName(from: entry.url)
        let dest = stagingDir.appendingPathComponent("\(base)_结构优化.pdf")
        try? FileManager.default.removeItem(at: dest)

        var opts = CompressOptions()
        opts.codec = optCodec
        opts.dpi = optDpi
        opts.denoise = optDenoise
        opts.uniformWidth = optUniformWidth
        opts.keepBookmarks = optKeepBookmarks
        opts.passThroughLossless = optPassThrough

        let bms = bookmarks
        let src = entry.url
        let cdate = entry.creationDate
        let ownerDocId = docId
        let token = TaskCancelToken()
        let throttle = ProgressThrottle()
        optCancelToken = token
        optRunning = true
        optProgress = 0
        optProgressMsg = L10n.t("准备中…", "Preparing…")
        optResult = nil
        let codecName: String = (optCodec == "jbig2_lossy")
            ? L10n.t("JBIG2 有损符号字典", "JBIG2 Lossy")
            : (optCodec == "ccitt_g4" ? "CCITT G4" : L10n.t("JBIG2 无损", "JBIG2 Lossless"))
        let resDesc = optDpi <= 0 ? L10n.t("原分辨率", "Native DPI") : "\(Int(optDpi)) DPI"
        let modeDesc = optPassThrough
            ? L10n.t("原生图片流无损直通（不重采样像素，1-bit 流按 \(codecName) 重封）", "Lossless stream pass-through (no resampling; 1-bit encoded as \(codecName))")
            : "\(codecName) · \(resDesc)"
        let widthDesc = optUniformWidth ? L10n.t("统一页宽", "Uniform width") : L10n.t("保留原页宽", "Original width")
        optLogs = [
            OptLogEntry(time: Self.timeStamp(), message: L10n.t("开始结构优化：\(entry.url.lastPathComponent)（\(entry.pageCount) 页，\(formatByteCount(entry.fileSize))）", "Starting optimization: \(entry.url.lastPathComponent) (\(entry.pageCount) pages, \(formatByteCount(entry.fileSize)))"), level: .dim),
            OptLogEntry(time: Self.timeStamp(), message: L10n.t("优化模式：\(modeDesc)", "Mode: \(modeDesc)"), level: .dim),
            OptLogEntry(time: Self.timeStamp(), message: L10n.t("输出规范：/PageLayout /OneColumn · /OpenAction /FitH · \(widthDesc)", "Viewer hints: /PageLayout /OneColumn · /OpenAction /FitH · \(widthDesc)"), level: .dim)
        ]

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let summary = try ScanPipeline.quickCompressPDF(
                    sourceURL: src,
                    outputURL: dest,
                    options: opts,
                    bookmarks: bms,
                    preserveCreationDate: cdate,
                    cancelToken: token,
                    allowPartialOnCancel: true
                ) { done, total, msg in
                    let shouldLog = (total <= 30 || done == 1 || done == total || done % 5 == 0)
                    let shouldProgress = throttle.shouldEmit(done: done, total: total)
                    guard shouldLog || shouldProgress else { return }
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        if shouldProgress {
                            self.optProgress = total > 0 ? Double(done) / Double(total) : 0
                            self.optProgressMsg = msg
                        }
                        if shouldLog {
                            let lvl: OptLogLevel = msg.contains("原生") ? .ok : (msg.contains("回退") ? .warn : .dim)
                            let logItem = OptLogEntry(time: Self.timeStamp(), message: msg, level: lvl)
                            if self.docInfo?.docId == ownerDocId {
                                self.optLogs.append(logItem)
                            } else if let idx = self.sessions.firstIndex(where: { $0.id == ownerDocId }) {
                                self.sessions[idx].optLogs.append(logItem)
                            }
                        }
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.optRunning = false
                    let prefix = summary.wasPartial
                        ? L10n.t("已停止并暂存前 \(summary.pageCount) 页", "Stopped — staged first \(summary.pageCount) pages")
                        : L10n.t("优化完成（点击「保存 PDF…」导出）", "Optimization complete (click Save PDF…)")
                    let finishLog = OptLogEntry(
                        time: Self.timeStamp(),
                        message: L10n.t(
                            "\(prefix)：\(formatByteCount(summary.inputBytes)) → \(formatByteCount(summary.outputBytes))（节省 \(String(format: "%.1f%%", summary.savedPercent))，耗时 \(String(format: "%.2f", summary.elapsedMs / 1000.0))s）",
                            "\(prefix): \(formatByteCount(summary.inputBytes)) → \(formatByteCount(summary.outputBytes)) (saved \(String(format: "%.1f%%", summary.savedPercent)), \(String(format: "%.2f", summary.elapsedMs / 1000.0))s)"
                        ),
                        level: summary.wasPartial ? .warn : .ok
                    )
                    if self.docInfo?.docId == ownerDocId {
                        self.optResult = summary
                        self.optLogs.append(finishLog)
                    } else if let idx = self.sessions.firstIndex(where: { $0.id == ownerDocId }) {
                        self.sessions[idx].optResult = summary
                        self.sessions[idx].optLogs.append(finishLog)
                    }
                    self.showToast(summary.wasPartial ? L10n.t("已停止并暂存部分页面，可点击保存", "Stopped — partial result ready to save") : L10n.t("结构优化完成，可点击「保存 PDF…」导出", "Optimization complete — click Save PDF…"), kind: summary.wasPartial ? .warning : .success)
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.optRunning = false
                    let errLog = OptLogEntry(time: Self.timeStamp(), message: L10n.t("优化中止：\(error.localizedDescription)", "Optimization aborted: \(error.localizedDescription)"), level: .err)
                    if self.docInfo?.docId == ownerDocId {
                        self.optLogs.append(errLog)
                    } else if let idx = self.sessions.firstIndex(where: { $0.id == ownerDocId }) {
                        self.sessions[idx].optLogs.append(errLog)
                    }
                    self.showToast(error.localizedDescription, kind: .warning)
                }
            }
        }
    }

    /// Saves the staged optimized PDF produced by `runStructureOptimizeDialog()` to a user-chosen destination.
    func saveOptimizedPDFDialog() {
        guard let res = optResult else { return }
        let srcURL = URL(fileURLWithPath: res.outputPath)
        guard FileManager.default.fileExists(atPath: srcURL.path) else {
            showToast(L10n.t("暂存文件已失效，请重新点击开始优化", "Staged file expired — please run Optimize again"), kind: .warning)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let base = docInfo.map { Self.safeExportBaseName(from: URL(fileURLWithPath: $0.path)) } ?? "optimized"
        panel.nameFieldStringValue = res.wasPartial
            ? L10n.t("\(base)_结构优化_partial.pdf", "\(base)_optimized_partial.pdf")
            : L10n.t("\(base)_结构优化.pdf", "\(base)_optimized.pdf")
        panel.title = L10n.t("保存结构优化后的 PDF", "Save Optimized PDF")
        panel.prompt = L10n.t("保存", "Save")

        presentSavePanel(panel) { [weak self] dest in
            do {
                try Self.safeAtomicCopyFile(from: srcURL, to: dest)
                self?.showToast(L10n.t("已保存至 \(dest.lastPathComponent)", "Saved to \(dest.lastPathComponent)"))
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } catch {
                self?.showToast(L10n.t("保存失败：\(error.localizedDescription)", "Save failed: \(error.localizedDescription)"), kind: .error)
            }
        }
    }

    func cancelStructureOptimize() {
        optCancelToken?.cancel()
        optProgressMsg = L10n.t("正在停止并保存已完成页…", "Stopping and saving completed pages…")
        optLogs.append(OptLogEntry(time: Self.timeStamp(), message: L10n.t("已请求停止，正在收尾…", "Stop requested, finishing…"), level: .warn))
    }

    // MARK: - Image Extract (图片提取 + 多选打包 ZIP)

    func runImageExtractDialog() {
        guard !extRunning else { return }
        guard let docId = docInfo?.docId, let entry = DocumentStore.shared.entry(for: docId) else { return }
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LeafClearPDF-extract", isDirectory: true)
            .appendingPathComponent(docId, isDirectory: true)
        try? FileManager.default.removeItem(at: stagingDir)

        let minSz = extMinSize
        let src = entry.url
        let ownerDocId = docId
        let token = TaskCancelToken()
        let throttle = ProgressThrottle()
        extCancelToken = token
        extRunning = true
        extProgress = 0
        extProgressMsg = L10n.t("正在扫描图片对象…", "Scanning embedded images…")
        extResult = nil
        extThumbCache = [:]
        selectedExtractedPaths = []

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let res = try ImageExtractor.extract(
                    from: src,
                    to: stagingDir,
                    minSize: minSz,
                    cancelCheck: { token.isCancelled },
                    progress: { cur, total, msg in
                        guard throttle.shouldEmit(done: cur, total: total) else { return }
                        DispatchQueue.main.async { [weak self] in
                            self?.extProgress = total > 0 ? Double(cur) / Double(total) : 0
                            self?.extProgressMsg = msg
                        }
                    }
                )
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.extRunning = false
                    if self.docInfo?.docId == ownerDocId {
                        self.extResult = res
                        self.selectedExtractedPaths = []
                    } else if let idx = self.sessions.firstIndex(where: { $0.id == ownerDocId }) {
                        self.sessions[idx].extResult = res
                        self.sessions[idx].selectedExtractedPaths = []
                        self.sessions[idx].extThumbCache = [:]
                    }
                    self.showToast(L10n.t("已扫描 \(res.totalExtracted) 张原图，请勾选后导出", "Found \(res.totalExtracted) images — select to export"))
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.extRunning = false
                    self?.showToast(error.localizedDescription, kind: .warning)
                }
            }
        }
    }

    func exportSelectedExtractedImagesDialog() {
        let paths = selectedExtractedPaths.sorted()
        guard !paths.isEmpty else {
            showToast(L10n.t("请先勾选要导出的图片", "Select images to export first"), kind: .warning)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.title = L10n.t("选择原图导出目录", "Choose Export Folder")
        panel.prompt = L10n.t("导出 \(paths.count) 张原图", "Export \(paths.count) Images")
        let base = docInfo.map { Self.safeExportBaseName(from: URL(fileURLWithPath: $0.path)) } ?? "extracted"

        presentOpenPanel(panel) { [weak self] dir in
            let outDir = dir.appendingPathComponent(L10n.t("\(base)_原图", "\(base)_images"), isDirectory: true)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                do {
                    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
                    var copied = 0
                    for p in paths {
                        let srcURL = URL(fileURLWithPath: p)
                        let dstURL = outDir.appendingPathComponent(srcURL.lastPathComponent)
                        try Self.safeAtomicCopyFile(from: srcURL, to: dstURL)
                        copied += 1
                    }
                    DispatchQueue.main.async { [weak self] in
                        self?.showToast(L10n.t("已导出 \(copied) 张原图至 \(outDir.lastPathComponent)", "Exported \(copied) images to \(outDir.lastPathComponent)"))
                        NSWorkspace.shared.activateFileViewerSelecting([outDir])
                    }
                } catch {
                    DispatchQueue.main.async { [weak self] in
                        self?.showToast(L10n.t("导出失败：\(error.localizedDescription)", "Export failed: \(error.localizedDescription)"), kind: .error)
                    }
                }
            }
        }
    }

    func toggleExtractedSelection(_ path: String) {
        if selectedExtractedPaths.contains(path) {
            selectedExtractedPaths.remove(path)
        } else {
            selectedExtractedPaths.insert(path)
        }
    }

    func selectAllExtracted() {
        guard let items = extResult?.items else { return }
        selectedExtractedPaths = Set(items.map(\.path))
    }

    func clearExtractedSelection() {
        selectedExtractedPaths.removeAll()
    }

    func zipSelectedExtractedImagesDialog() {
        let paths = selectedExtractedPaths.sorted()
        guard !paths.isEmpty else {
            showToast(L10n.t("请先勾选要打包的图片", "Select images to zip first"), kind: .warning)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        let base = docInfo.map { Self.safeExportBaseName(from: URL(fileURLWithPath: $0.path)) } ?? "extracted"
        panel.nameFieldStringValue = L10n.t("\(base)_原图(\(paths.count)张).zip", "\(base)_images(\(paths.count)).zip")
        panel.title = L10n.t("将所选原图打包为 ZIP", "Export Selected Images as ZIP")
        panel.prompt = L10n.t("导出 ZIP", "Export ZIP")

        presentSavePanel(panel) { [weak self] dest in
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                do {
                    let fm = FileManager.default
                    let parentDir = dest.deletingLastPathComponent()
                    try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
                    let tmpZip = parentDir.appendingPathComponent(".leafclear_tmp_\(UUID().uuidString).zip")
                    defer { try? fm.removeItem(at: tmpZip) }

                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
                    proc.arguments = ["-j", "-q", "-@", tmpZip.path]
                    let stdinPipe = Pipe()
                    proc.standardInput = stdinPipe
                    try proc.run()
                    let listData = Data((paths.joined(separator: "\n") + "\n").utf8)
                    try stdinPipe.fileHandleForWriting.write(contentsOf: listData)
                    try stdinPipe.fileHandleForWriting.close()
                    proc.waitUntilExit()
                    guard proc.terminationStatus == 0 else {
                        throw NSError(domain: "LeafClearPDF", code: 88, userInfo: [NSLocalizedDescriptionKey: L10n.t("ZIP 打包失败 (code \(proc.terminationStatus))", "ZIP failed (code \(proc.terminationStatus))")])
                    }
                    if fm.fileExists(atPath: dest.path) {
                        _ = try fm.replaceItemAt(dest, withItemAt: tmpZip)
                    } else {
                        try fm.moveItem(at: tmpZip, to: dest)
                    }
                    DispatchQueue.main.async { [weak self] in
                        self?.showToast(L10n.t("已打包 \(paths.count) 张图片至 \(dest.lastPathComponent)", "Zipped \(paths.count) images to \(dest.lastPathComponent)"))
                        NSWorkspace.shared.activateFileViewerSelecting([dest])
                    }
                } catch {
                    DispatchQueue.main.async { [weak self] in
                        self?.showToast(L10n.t("打包失败：\(error.localizedDescription)", "ZIP failed: \(error.localizedDescription)"), kind: .error)
                    }
                }
            }
        }
    }

    func cancelImageExtract() {
        extCancelToken?.cancel()
        extProgressMsg = L10n.t("正在停止，保留已提取结果…", "Stopping and keeping extracted images…")
    }

    func requestExtractedThumbnail(for path: String) {
        guard let ownerDocId = docInfo?.docId else { return }
        if extThumbCache[path] != nil || extThumbInFlight.contains(path) { return }
        extThumbInFlight.insert(path)
        thumbOperationQueue.addOperation { [weak self] in
            let img: NSImage? = autoreleasepool {
                let url = URL(fileURLWithPath: path)
                if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
                    let opts: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceShouldCacheImmediately: true,
                        kCGImageSourceThumbnailMaxPixelSize: 320
                    ]
                    if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    }
                }
                return NSImage(contentsOfFile: path)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.docInfo?.docId == ownerDocId else { return }
                self.extThumbInFlight.remove(path)
                if let img { self.extThumbCache[path] = img }
            }
        }
    }

    func saveSingleExtractedImage(_ item: ExtractedImageItem) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = item.name
        panel.title = L10n.t("另存原图", "Save Image As")
        presentSavePanel(panel) { [weak self] dest in
            do {
                try Self.safeAtomicCopyFile(from: URL(fileURLWithPath: item.path), to: dest)
                self?.showToast(L10n.t("已保存 \(dest.lastPathComponent)", "Saved \(dest.lastPathComponent)"))
            } catch {
                self?.showToast(L10n.t("保存失败：\(error.localizedDescription)", "Save failed: \(error.localizedDescription)"), kind: .error)
            }
        }
    }

    nonisolated private static func safeAtomicCopyFile(from srcURL: URL, to destURL: URL) throws {
        let fm = FileManager.default
        let srcStd = srcURL.standardizedFileURL
        let dstStd = destURL.standardizedFileURL
        if srcStd == dstStd { return }
        let parent = dstStd.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let tmpURL = parent.appendingPathComponent(".leafclear_tmp_\(UUID().uuidString)_\(dstStd.lastPathComponent)")
        defer { try? fm.removeItem(at: tmpURL) }
        try fm.copyItem(at: srcStd, to: tmpURL)
        if fm.fileExists(atPath: dstStd.path) {
            _ = try fm.replaceItemAt(dstStd, withItemAt: tmpURL)
        } else {
            try fm.moveItem(at: tmpURL, to: dstStd)
        }
    }

    func revealInFinder(_ path: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private static let logTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static func timeStamp() -> String {
        logTimeFormatter.string(from: Date())
    }
}
