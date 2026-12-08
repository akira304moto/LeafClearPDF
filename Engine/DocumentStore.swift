import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import UniformTypeIdentifiers

struct BookmarkItem: Codable, Identifiable, Equatable, Hashable {
    var id: String
    var title: String
    var page: Int
    var level: Int
}

struct DocumentInfo: Codable {
    let docId: String
    let name: String
    let path: String
    let pageCount: Int
    let fileSize: Int64
    let bookmarkCount: Int
}

final class DocumentStore {
    static let shared = DocumentStore()

    final class Entry {
        let id: String
        let url: URL
        let cgDoc: CGPDFDocument
        let pdfDoc: PDFDocument?
        let pageCount: Int
        let fileSize: Int64
        let creationDate: Date?
        var bookmarks: [BookmarkItem]

        init(id: String, url: URL, cgDoc: CGPDFDocument, pdfDoc: PDFDocument?, fileSize: Int64, creationDate: Date?, bookmarks: [BookmarkItem]) {
            self.id = id
            self.url = url
            self.cgDoc = cgDoc
            self.pdfDoc = pdfDoc
            self.pageCount = cgDoc.numberOfPages
            self.fileSize = fileSize
            self.creationDate = creationDate
            self.bookmarks = bookmarks
        }
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private let imageCache = NSCache<NSString, CGImage>()
    private var cacheKeysByDoc: [String: Set<String>] = [:]

    private init() {
        imageCache.countLimit = 48
        imageCache.totalCostLimit = 96 * 1024 * 1024
    }

    func open(url: URL) throws -> DocumentInfo {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        guard let cgDoc = CGPDFDocument(url as CFURL) else {
            throw NSError(domain: "LeafClearPDF", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法打开 PDF 文件：\(url.lastPathComponent)"])
        }
        let pdfDoc = PDFDocument(url: url)
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let creationDate = attrs?[.creationDate] as? Date
        let bookmarks = Self.extractBookmarks(from: pdfDoc)

        let id = UUID().uuidString
        let entry = Entry(
            id: id,
            url: url,
            cgDoc: cgDoc,
            pdfDoc: pdfDoc,
            fileSize: fileSize,
            creationDate: creationDate,
            bookmarks: bookmarks
        )
        lock.lock()
        entries[id] = entry
        lock.unlock()

        return DocumentInfo(
            docId: id,
            name: url.lastPathComponent,
            path: url.path,
            pageCount: entry.pageCount,
            fileSize: fileSize,
            bookmarkCount: bookmarks.count
        )
    }

    func close(docId: String) {
        lock.lock()
        entries.removeValue(forKey: docId)
        let keys = cacheKeysByDoc.removeValue(forKey: docId) ?? []
        lock.unlock()
        for key in keys {
            imageCache.removeObject(forKey: key as NSString)
        }
    }

    func entry(for docId: String) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return entries[docId]
    }

    func bookmarks(for docId: String) -> [BookmarkItem] {
        lock.lock()
        defer { lock.unlock() }
        return entries[docId]?.bookmarks ?? []
    }

    func setBookmarks(_ items: [BookmarkItem], for docId: String) {
        lock.lock()
        entries[docId]?.bookmarks = items
        lock.unlock()
    }

    private func cacheImage(_ img: CGImage, forKey sig: String, docId: String) {
        let cost = img.bytesPerRow * img.height
        imageCache.setObject(img, forKey: sig as NSString, cost: cost)
        lock.lock()
        if entries[docId] != nil {
            cacheKeysByDoc[docId, default: []].insert(sig)
        }
        lock.unlock()
    }

    /// Renders a PDF page directly to a cost-bounded cached CGImage for zero-copy native AppKit display.
    /// Pass `dpi <= 0` for native-resolution preview (1:1 v35.html pgBase + scl capped at 25M px).
    func renderCGImage(
        docId: String,
        page: Int,
        dpi: CGFloat,
        options: ScanExportOptions,
        compareOriginal: Bool = false
    ) -> CGImage? {
        let sig: String
        if compareOriginal {
            sig = "\(docId):\(page):\(Int(dpi.rounded())):raw"
        } else {
            let regSig = options.mixedLayout
                ? options.protectedRegions.map { r in
                    r.quadPoints.map { String(format: "%.3f,%.3f", $0.x, $0.y) }.joined(separator: ",")
                }.joined(separator: ";")
                : ""
            sig = "\(docId):\(page):\(Int(dpi.rounded())):\(options.mode):al\(options.autoLevel):\(options.autoRotate ? 1 : 0):\(String(format: "%.2f", options.manualAngle)):\(options.removeBorder ? 1 : 0):\(options.thrMode):\(options.fixedThr):\(options.adaptWin):\(options.adaptOff):\(Int(options.brightness)):\(Int(options.contrast)):\(String(format: "%.2f", options.smoothRadius)):\(String(format: "%.2f", options.sharpen)):\(String(format: "%.1f", options.sharpRadius)):de\(String(format: "%.1f", options.detailEnhance)):bl\(String(format: "%.2f", options.blur)):dn\(options.denoise):\(options.invert ? 1 : 0):\(String(format: "%.1f", options.upscale)):cup\(String(format: "%.1f", options.colorUpscale)):\(options.iaMaskMode ? 1 : 0):mx\(options.mixedLayout ? 1 : 0):hw\(options.hardwareAccel):\(regSig)"
        }
        if let cached = imageCache.object(forKey: sig as NSString) {
            return cached
        }

        return autoreleasepool { () -> CGImage? in
            guard let entry = entry(for: docId), page >= 1, page <= entry.pageCount,
                  let localDoc = CGPDFDocument(entry.url as CFURL),
                  let cgPage = localDoc.page(at: page) else { return nil }

            // Fast path 1: Native 1-bit JBIG2 / CCITT / ImageMask lossless pixel extraction
            let isPure1Bit = ScanPipeline.isPureSingle1BitPage(cgPage: cgPage)
            let rot = ((cgPage.rotationAngle % 360) + 360) % 360
            let media = cgPage.getBoxRect(.mediaBox)
            let crop = cgPage.getBoxRect(.cropBox)
            let isUncroppedUpright = (rot == 0) &&
                abs(crop.origin.x - media.origin.x) < 2.0 &&
                abs(crop.origin.y - media.origin.y) < 2.0 &&
                abs(crop.width - media.width) < 2.0 &&
                abs(crop.height - media.height) < 2.0

            if dpi <= 0 && compareOriginal && isPure1Bit && isUncroppedUpright,
               let (maskGray, mw, mh) = ScanPipeline.extractStandalone1BitImage(from: cgPage),
               let img = ScanPipeline.makeGrayCGImage(pixels: maskGray, width: mw, height: mh) {
                cacheImage(img, forKey: sig, docId: docId)
                return img
            }

            // Fast path 2: 1:1 v35.html IA mask layer direct extraction for mono pages
            if !compareOriginal && options.iaMaskMode && options.mode == "mono",
               let (maskGray, mw, mh) = ScanPipeline.extractIAMaskLayer(from: cgPage) {
                let mn = mw * mh
                var processed = [UInt8](repeating: 255, count: mn)
                var cParams = ScanPipeline.iaMaskCParams(from: options)
                var appliedAngle: Float = 0
                maskGray.withUnsafeBufferPointer { s in
                    processed.withUnsafeMutableBufferPointer { d in
                        lc_process_gray_pipeline(s.baseAddress, d.baseAddress, Int32(mw), Int32(mh), &cParams, &appliedAngle)
                    }
                }
                if let img = ScanPipeline.makeGrayCGImage(pixels: processed, width: mw, height: mh) {
                    cacheImage(img, forKey: sig, docId: docId)
                    return img
                }
            }

            let w: Int
            let h: Int
            let effectiveU: Float
            let crisp1Bit: Bool
            let isIAColorScale = (!compareOriginal && options.iaMaskMode && options.mode != "mono")
            let activeUp = compareOriginal ? 1.0 : (isIAColorScale ? max(0.1, min(2.0, options.colorUpscale)) : max(1.0, min(3.0, options.upscale)))
            if dpi <= 0 {
                // 1:1 v35.html native preview scale (pgBase + scl, capped at 25M px)
                let (visW, visH) = ScanPipeline.visiblePageSize(cgPage: cgPage)
                let baseScale = ScanPipeline.nativeScaleForPage(cgPage: cgPage)
                let rs = ScanPipeline.renderScale(visW: visW, visH: visH, baseScale: baseScale, upscale: activeUp, isPreview: true, minUpscale: isIAColorScale ? 0.1 : 1.0)
                w = rs.width
                h = rs.height
                effectiveU = rs.u
                crisp1Bit = isPure1Bit && activeUp <= 1.01
            } else {
                let (visW, visH) = ScanPipeline.visiblePageSize(cgPage: cgPage)
                let upMult = (dpi <= 50) ? 1.0 : activeUp
                let scale = (dpi / 72.0) * CGFloat(upMult)
                let maxDim: CGFloat = dpi <= 50 ? 320 : 2800
                let rawW = max(1, visW * scale)
                let rawH = max(1, visH * scale)
                let clampScale = min(1.0, maxDim / max(rawW, rawH))
                w = max(1, Int((rawW * clampScale).rounded()))
                h = max(1, Int((rawH * clampScale).rounded()))
                effectiveU = Float(upMult * Double(clampScale))
                crisp1Bit = false
            }

            let n = w * h
            let activeRegions = (!compareOriginal && options.mode == "mono" && options.mixedLayout) ? options.protectedRegions : []
            let needsRGBA = compareOriginal || options.mode == "orig" || !activeRegions.isEmpty

            var rgba: [UInt32] = []
            var gray: [UInt8] = []

            if needsRGBA {
                guard let renderedRGBA = rasterizePageToRGBA(cgPage: cgPage, width: w, height: h, crisp1Bit: crisp1Bit) else { return nil }
                rgba = renderedRGBA
            } else {
                // Pure 1-bit upright native 1x mono/gray: read raw 1-bit pixels directly (zero CG blur!)
                if dpi <= 0 && isPure1Bit && isUncroppedUpright && activeUp <= 1.01,
                   let (maskGray, mw, mh) = ScanPipeline.extractStandalone1BitImage(from: cgPage),
                   mw == w && mh == h {
                    gray = maskGray
                } else {
                    guard let renderedGray = rasterizePageToGray(cgPage: cgPage, width: w, height: h, crisp1Bit: crisp1Bit) else { return nil }
                    gray = renderedGray
                }
            }

            let cgImage: CGImage?
            if compareOriginal {
                cgImage = ScanPipeline.makeRGBACGImage(rgba: rgba, width: w, height: h)
            } else if options.mode == "orig" {
                gray = [UInt8](repeating: 255, count: n)
                rgba.withUnsafeBufferPointer { s in
                    gray.withUnsafeMutableBufferPointer { o in
                        lc_gray_rgba(s.baseAddress, o.baseAddress, Int32(n))
                    }
                }
                let curRGBA = ScanPipeline.processOrigRGBA(rgba: rgba, gray: gray, w: w, h: h, options: options)
                cgImage = ScanPipeline.makeRGBACGImage(rgba: curRGBA, width: w, height: h)
            } else {
                if gray.isEmpty {
                    gray = [UInt8](repeating: 255, count: n)
                    rgba.withUnsafeBufferPointer { s in
                        gray.withUnsafeMutableBufferPointer { o in
                            lc_gray_rgba(s.baseAddress, o.baseAddress, Int32(n))
                        }
                    }
                }
                var appliedAngle: Float = 0
                let processed = ScanPipeline.processGrayWithHardware(
                    gray: gray, w: w, h: h,
                    options: options,
                    effectiveUpscale: effectiveU,
                    appliedAngle: &appliedAngle
                )
                if options.mode == "mono" && !activeRegions.isEmpty {
                    let colorBuf = ScanPipeline.prepareMixedColorBuffer(
                        rgba: rgba,
                        gray: gray,
                        w: w,
                        h: h,
                        appliedAngle: appliedAngle,
                        options: options,
                        effectiveUpscale: effectiveU
                    )
                    var compRGBA = [UInt32](repeating: 0xFFFFFFFF, count: n)
                    for i in 0..<n {
                        compRGBA[i] = (processed[i] == 0) ? 0xFF000000 : 0xFFFFFFFF
                    }
                    for r in activeRegions {
                        if r.isAxisAlignedRect {
                            let x0 = max(0, min(w - 1, Int((r.x * Double(w)).rounded(.down))))
                            let y0 = max(0, min(h - 1, Int((r.y * Double(h)).rounded(.down))))
                            let x1 = max(x0, min(w, Int(((r.x + r.w) * Double(w)).rounded(.up))))
                            let y1 = max(y0, min(h, Int(((r.y + r.h) * Double(h)).rounded(.up))))
                            for y in y0..<y1 {
                                let row = y * w
                                for x in x0..<x1 {
                                    compRGBA[row + x] = colorBuf[row + x]
                                }
                            }
                        } else {
                            ScanPipeline.compositePolygonRGBA(dest: &compRGBA, src: colorBuf, width: w, height: h, points: r.quadPoints)
                        }
                    }
                    cgImage = ScanPipeline.makeRGBACGImage(rgba: compRGBA, width: w, height: h)
                } else {
                    cgImage = ScanPipeline.makeGrayCGImage(pixels: processed, width: w, height: h)
                }
            }

            if let img = cgImage {
                cacheImage(img, forKey: sig, docId: docId)
            }
            return cgImage
        }
    }

    /// Fast skew-angle estimation for the current page without running full illustration region detection.
    func estimateSkewAngle(docId: String, page: Int) -> Float? {
        guard let entry = entry(for: docId),
              let localDoc = CGPDFDocument(entry.url as CFURL),
              let cgPage = localDoc.page(at: page) else { return nil }
        let (visW, visH) = ScanPipeline.visiblePageSize(cgPage: cgPage)
        let baseScale = ScanPipeline.nativeScaleForPage(cgPage: cgPage)
        let rawW = max(1, visW * baseScale)
        let rawH = max(1, visH * baseScale)
        let cap: CGFloat = 1600.0
        let clamp = min(1.0, cap / max(rawW, rawH))
        let w = max(1, Int((rawW * clamp).rounded()))
        let h = max(1, Int((rawH * clamp).rounded()))
        guard let gray = rasterizePageToGray(cgPage: cgPage, width: w, height: h, crisp1Bit: false) else { return nil }
        return gray.withUnsafeBufferPointer { lc_estimate_skew($0.baseAddress, Int32(w), Int32(h)) }
    }

    /// Analyzes a single page for skew angle and illustration/image regions (returned in normalized 0..1 coordinates).
    /// Unified native-scale analysis (matching v35.html RD) across both single-page and batch detection.
    func analyzePage(docId: String, page: Int, useANE: Bool = false, includeSkew: Bool = true) -> PageAnalysisResult? {
        guard let entry = entry(for: docId),
              let localDoc = CGPDFDocument(entry.url as CFURL) else { return nil }
        return analyzePage(cgDoc: localDoc, page: page, useANE: useANE, includeSkew: includeSkew)
    }

    private func analyzePage(cgDoc: CGPDFDocument, page: Int, useANE: Bool = false, includeSkew: Bool = true) -> PageAnalysisResult? {
        guard let cgPage = cgDoc.page(at: page) else { return nil }
        let useANEFast = useANE && VisionIntelligence.isDocLayoutModelAvailable

        // Batch-scan fast path (includeSkew == false): rasterize directly to 800×800 RGBA in a single PDF draw,
        // avoiding a 2400px RGBA buffer, CGImage wrapper, and second downscale.
        if useANEFast && !includeSkew {
            let sz = 800
            var rgba800 = [UInt8](repeating: 255, count: sz * sz * 4)
            let cs = CGColorSpaceCreateDeviceRGB()
            let rendered: Bool = rgba800.withUnsafeMutableBytes { buf in
                guard let ctx = CGContext(
                    data: buf.baseAddress,
                    width: sz, height: sz,
                    bitsPerComponent: 8,
                    bytesPerRow: sz * 4,
                    space: cs,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                ) else { return false }
                ScanPipeline.drawPDFPage(cgPage, into: ctx, pixelWidth: sz, pixelHeight: sz, crisp1Bit: false)
                return true
            }
            if rendered, let normRegions = VisionIntelligence.detectImageRegionsANE(rgba800: rgba800) {
                let boxes = normRegions.map { PageAnalysisResult.Box(x: $0.x, y: $0.y, w: $0.w, h: $0.h) }
                return PageAnalysisResult(page: page, detectedAngle: 0.0, regions: boxes)
            }
        }

        let (visW, visH) = ScanPipeline.visiblePageSize(cgPage: cgPage)
        let baseScale = ScanPipeline.nativeScaleForPage(cgPage: cgPage)
        let rawW = max(1, visW * baseScale)
        let rawH = max(1, visH * baseScale)
        let cap: CGFloat = 2400.0
        let clamp = min(1.0, cap / max(rawW, rawH))
        let w = max(1, Int((rawW * clamp).rounded()))
        let h = max(1, Int((rawH * clamp).rounded()))
        let scaleFactor = Double(w) / max(1.0, Double(rawW))

        guard let rgba = rasterizePageToRGBA(cgPage: cgPage, width: w, height: h, crisp1Bit: false) else { return nil }
        var angle: Float = 0.0
        if includeSkew {
            let n = w * h
            var gray = [UInt8](repeating: 255, count: n)
            rgba.withUnsafeBufferPointer { s in
                gray.withUnsafeMutableBufferPointer { o in
                    lc_gray_rgba(s.baseAddress, o.baseAddress, Int32(n))
                }
            }
            angle = gray.withUnsafeBufferPointer { lc_estimate_skew($0.baseAddress, Int32(w), Int32(h)) }
        }
        let normRegions: [NormalizedRect]
        if useANE, let cgImg = ScanPipeline.makeRGBACGImage(rgba: rgba, width: w, height: h) {
            normRegions = VisionIntelligence.detectImageRegionsANE(
                cgImage: cgImg,
                cRegions: RegionDetector.detectNormalized(rgba: rgba, width: w, height: h, scaleFactor: scaleFactor)
            )
        } else {
            normRegions = RegionDetector.detectNormalized(rgba: rgba, width: w, height: h, scaleFactor: scaleFactor)
        }
        let boxes = normRegions.map { PageAnalysisResult.Box(x: $0.x, y: $0.y, w: $0.w, h: $0.h) }
        return PageAnalysisResult(page: page, detectedAngle: angle, regions: boxes)
    }

    /// 1:1 v35.html iaAuto: Step ① byte scan for /Mask or /SMask; Step ② sample up to 8 evenly-spaced pages
    /// with IA.plan (grayscale /Mask or /SMask sub-stream with <=4% page aspect ratio match), require >= half.
    func detectIAMaskDocument(docId: String) -> Bool {
        guard let entry = entry(for: docId), entry.pageCount > 0 else { return false }
        guard ScanPipeline.hasMaskKey(in: entry.url) else { return false }
        guard let localDoc = CGPDFDocument(entry.url as CFURL) else { return false }
        let n = min(entry.pageCount, 8)
        var samples: [Int] = []
        for k in 0..<n {
            let p = n == 1 ? 1 : 1 + Int(round(Double(k) * Double(entry.pageCount - 1) / Double(n - 1)))
            if !samples.contains(p) { samples.append(p) }
        }
        var hits = 0
        for p in samples {
            if let cgPage = localDoc.page(at: p), ScanPipeline.planIAMask(for: cgPage) != nil {
                hits += 1
            }
        }
        return hits >= max(1, (samples.count + 1) / 2)
    }

    /// Batch-scans all pages in parallel using 1 CGPDFDocument per worker thread.
    func detectPagesWithImages(
        docId: String,
        useANE: Bool = false,
        cancelToken: TaskCancelToken? = nil,
        progress: ((Int, Int) -> Void)? = nil
    ) -> [Int: [NormalizedRect]] {
        guard let entry = entry(for: docId), entry.pageCount > 0 else { return [:] }
        let total = entry.pageCount
        let url = entry.url
        var result: [Int: [NormalizedRect]] = [:]
        let rLock = NSLock()
        var nextPage = 1
        var completed = 0

        let maxWorkers = useANE ? 4 : 8
        let workerCount = max(1, min(min(ProcessInfo.processInfo.activeProcessorCount, maxWorkers), total))
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "com.local.LeafClearPDF.batchAnalyze", qos: .userInitiated, attributes: .concurrent)

        for _ in 0..<workerCount {
            group.enter()
            queue.async {
                defer { group.leave() }
                var workerDoc: CGPDFDocument? = CGPDFDocument(url as CFURL)
                var pagesSinceRecycle = 0
                while true {
                    if cancelToken?.isCancelled == true { break }
                    rLock.lock()
                    let p = nextPage
                    if p > total {
                        rLock.unlock()
                        break
                    }
                    nextPage += 1
                    rLock.unlock()
                    autoreleasepool {
                        if pagesSinceRecycle >= 16 {
                            workerDoc = CGPDFDocument(url as CFURL)
                            pagesSinceRecycle = 0
                        }
                        guard let docRef = workerDoc else { return }
                        pagesSinceRecycle += 1
                        let analysis = self.analyzePage(cgDoc: docRef, page: p, useANE: useANE, includeSkew: false)
                        rLock.lock()
                        if let boxes = analysis?.regions, !boxes.isEmpty {
                            result[p] = boxes.map { NormalizedRect(x: $0.x, y: $0.y, w: $0.w, h: $0.h) }
                        }
                        completed += 1
                        let done = completed
                        rLock.unlock()
                        progress?(done, total)
                    }
                }
                workerDoc = nil
            }
        }
        group.wait()
        return result
    }

    // MARK: - Rasterization & Helpers

    private func rasterizePageToRGBA(cgPage: CGPDFPage, width w: Int, height h: Int, crisp1Bit: Bool) -> [UInt32]? {
        var rgba = [UInt32](repeating: 0xFFFFFFFF, count: w * h)
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let rendered: Bool = rgba.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: w, height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: cs,
                bitmapInfo: bitmapInfo
            ) else { return false }
            ScanPipeline.drawPDFPage(cgPage, into: ctx, pixelWidth: w, pixelHeight: h, crisp1Bit: crisp1Bit)
            return true
        }
        return rendered ? rgba : nil
    }

    private func rasterizePageToGray(cgPage: CGPDFPage, width w: Int, height h: Int, crisp1Bit: Bool) -> [UInt8]? {
        var gray = [UInt8](repeating: 255, count: w * h)
        let cs = CGColorSpaceCreateDeviceGray()
        let rendered: Bool = gray.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: w, height: h,
                bitsPerComponent: 8,
                bytesPerRow: w,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ScanPipeline.drawPDFPage(cgPage, into: ctx, pixelWidth: w, pixelHeight: h, crisp1Bit: crisp1Bit)
            return true
        }
        return rendered ? gray : nil
    }

    static func extractBookmarks(from pdfDoc: PDFDocument?) -> [BookmarkItem] {
        guard let pdfDoc, let root = pdfDoc.outlineRoot else { return [] }
        var list: [BookmarkItem] = []
        var counter = 0

        func walk(_ node: PDFOutline, level: Int) {
            for i in 0..<node.numberOfChildren {
                guard let child = node.child(at: i) else { continue }
                counter += 1
                let title = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                var pageNum = 1
                if let page = child.destination?.page {
                    let idx = pdfDoc.index(for: page)
                    if idx != NSNotFound { pageNum = idx + 1 }
                } else if let action = child.action as? PDFActionGoTo, let page = action.destination.page {
                    let idx = pdfDoc.index(for: page)
                    if idx != NSNotFound { pageNum = idx + 1 }
                }
                list.append(BookmarkItem(id: "bm_\(counter)", title: title.isEmpty ? "(未命名)" : title, page: pageNum, level: level))
                walk(child, level: level + 1)
            }
        }
        walk(root, level: 0)
        return list
    }
}
