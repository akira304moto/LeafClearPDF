import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class TaskCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

struct NormalizedPoint: Codable, Equatable {
    var x: Double
    var y: Double
}

struct NormalizedRect: Codable, Equatable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    /// Optional 4-vertex freeform polygon in normalized [0..1] top-left coords (TL, TR, BR, BL).
    /// When nil, the region is an axis-aligned rectangle defined by (x, y, w, h).
    var points: [NormalizedPoint]? = nil

    init(x: Double, y: Double, w: Double, h: Double, points: [NormalizedPoint]? = nil) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.points = (points?.count == 4) ? points : nil
    }

    init(points: [NormalizedPoint]) {
        let clamped = points.map { NormalizedPoint(x: max(0.0, min(1.0, $0.x)), y: max(0.0, min(1.0, $0.y))) }
        let xs = clamped.map(\.x)
        let ys = clamped.map(\.y)
        let minX = xs.min() ?? 0, maxX = xs.max() ?? 0
        let minY = ys.min() ?? 0, maxY = ys.max() ?? 0
        self.x = minX
        self.y = minY
        self.w = max(0.0, maxX - minX)
        self.h = max(0.0, maxY - minY)
        self.points = (clamped.count == 4) ? clamped : nil
    }

    var quadPoints: [NormalizedPoint] {
        if let pts = points, pts.count == 4 { return pts }
        return [
            NormalizedPoint(x: x, y: y),
            NormalizedPoint(x: x + w, y: y),
            NormalizedPoint(x: x + w, y: y + h),
            NormalizedPoint(x: x, y: y + h)
        ]
    }

    var isAxisAlignedRect: Bool {
        guard let pts = points, pts.count == 4 else { return true }
        let eps = 1e-4
        return abs(pts[0].x - x) < eps && abs(pts[0].y - y) < eps &&
               abs(pts[1].x - (x + w)) < eps && abs(pts[1].y - y) < eps &&
               abs(pts[2].x - (x + w)) < eps && abs(pts[2].y - (y + h)) < eps &&
               abs(pts[3].x - x) < eps && abs(pts[3].y - (y + h)) < eps
    }
}

struct ScanExportOptions: Codable, Equatable {
    var mode: String = "mono"          // "mono" | "gray" | "orig"
    var autoLevel: Int = 1             // 0=无, 1=色阶, 2=对比度, 3=亮度 (v35 DEF: al=1)
    var autoRotate: Bool = false
    var manualAngle: Float = 0.0
    var removeBorder: Bool = false
    var mixedLayout: Bool = false      // 图文混排独立总开关
    var mixedMode: String = "auto"     // "auto" | "manual"
    var thrMode: String = "otsu"       // "otsu" | "fixed" | "adaptive"
    var fixedThr: Int = 128            // 0..255 (v35 DEF: t=128)
    var adaptWin: Int = 20             // 3..80 (v35 DEF: ar=20)
    var adaptOff: Int = 10             // -20..40 (v35 DEF: ac=10)
    var brightness: Float = 0.0        // -100..100
    var contrast: Float = 0.0          // -100..100
    var smoothRadius: Float = 0.0      // base px radius at 1x (v35: sm * 0.075)
    var sharpen: Float = 0.0           // 0..4
    var sharpRadius: Float = 0.0       // 0..6 (v35 DEF: sr=0)
    var detailEnhance: Float = 0.0     // 0..10 multi-scale DoG detail enhancement
    var blur: Float = 0.0              // 0..0.5 stroke softening/bolding (v35 DEF: blur=0)
    var denoise: Int = 0               // 0..5 connected-component despeckle (v35 DEF: dn=0)
    var invert: Bool = false
    var upscale: Double = 1.0          // 1.0 .. 3.0 (v35: 放大倍数)
    var colorUpscale: Double = 1.0     // 0.1 .. 2.0 (v35: IA 模式下彩页/灰度缩放 cup)
    var savedAutoLevel: Int? = nil     // v35: alb（进入 IA 自动清零黑白页色阶时暂存）
    var iaMaskMode: Bool = false       // Direct IA /Mask or /SMask extraction
    var crop: NormalizedRect? = nil
    var protectedRegions: [NormalizedRect] = []

    // Hardware Acceleration & ANE Intelligence
    var hardwareAccel: String = "auto" // "auto" | "metal" | "cpu"
    var aiLayoutDetect: Bool = false   // 默认使用内置启发式算法，可选切换 PP-DocLayoutV4 (ANE) 模型
    var embedOCRText: Bool = false     // ANE Vision OCR 透明可搜索文字层（零模型体积）

    // Export settings: dpi == 0 means native embedded image resolution (zero downsampling, matching v35.html)
    var dpi: Double = 0.0
    var monoCodec: String = "jbig2_lossless" // "jbig2_lossless" | "jbig2_lossy" | "ccitt_g4"
    var jpegQuality: Double = 0.60
    var uniformWidth: Bool = true
    var writeBookmarks: Bool = true
    var pageRange: String = ""

    enum CodingKeys: String, CodingKey {
        case mode, autoLevel, autoRotate, manualAngle, removeBorder, mixedLayout, mixedMode
        case thrMode, fixedThr, adaptWin, adaptOff
        case brightness, contrast, smoothRadius, sharpen, sharpRadius, detailEnhance, blur, denoise, invert, upscale, colorUpscale, savedAutoLevel, iaMaskMode, crop, protectedRegions
        case hardwareAccel, aiLayoutDetect, embedOCRText
        case dpi, monoCodec, jpegQuality, uniformWidth, writeBookmarks, pageRange
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? "mono"
        autoLevel = try c.decodeIfPresent(Int.self, forKey: .autoLevel) ?? 1
        autoRotate = try c.decodeIfPresent(Bool.self, forKey: .autoRotate) ?? false
        manualAngle = try c.decodeIfPresent(Float.self, forKey: .manualAngle) ?? 0
        removeBorder = try c.decodeIfPresent(Bool.self, forKey: .removeBorder) ?? false
        mixedLayout = try c.decodeIfPresent(Bool.self, forKey: .mixedLayout) ?? false
        mixedMode = try c.decodeIfPresent(String.self, forKey: .mixedMode) ?? "auto"
        thrMode = try c.decodeIfPresent(String.self, forKey: .thrMode) ?? "otsu"
        fixedThr = try c.decodeIfPresent(Int.self, forKey: .fixedThr) ?? 128
        adaptWin = try c.decodeIfPresent(Int.self, forKey: .adaptWin) ?? 20
        adaptOff = try c.decodeIfPresent(Int.self, forKey: .adaptOff) ?? 10
        brightness = try c.decodeIfPresent(Float.self, forKey: .brightness) ?? 0
        contrast = try c.decodeIfPresent(Float.self, forKey: .contrast) ?? 0
        smoothRadius = try c.decodeIfPresent(Float.self, forKey: .smoothRadius) ?? 0
        sharpen = try c.decodeIfPresent(Float.self, forKey: .sharpen) ?? 0
        sharpRadius = try c.decodeIfPresent(Float.self, forKey: .sharpRadius) ?? 0.0
        detailEnhance = try c.decodeIfPresent(Float.self, forKey: .detailEnhance) ?? 0.0
        blur = try c.decodeIfPresent(Float.self, forKey: .blur) ?? 0.0
        if let dnInt = try? c.decodeIfPresent(Int.self, forKey: .denoise) {
            denoise = max(0, min(5, dnInt))
        } else if let dnBool = try? c.decodeIfPresent(Bool.self, forKey: .denoise) {
            denoise = dnBool ? 1 : 0
        } else {
            denoise = 0
        }
        invert = try c.decodeIfPresent(Bool.self, forKey: .invert) ?? false
        upscale = try c.decodeIfPresent(Double.self, forKey: .upscale) ?? 1.0
        colorUpscale = max(0.1, min(2.0, try c.decodeIfPresent(Double.self, forKey: .colorUpscale) ?? 1.0))
        savedAutoLevel = try c.decodeIfPresent(Int.self, forKey: .savedAutoLevel)
        iaMaskMode = try c.decodeIfPresent(Bool.self, forKey: .iaMaskMode) ?? false
        crop = try c.decodeIfPresent(NormalizedRect.self, forKey: .crop)
        protectedRegions = try c.decodeIfPresent([NormalizedRect].self, forKey: .protectedRegions) ?? []
        hardwareAccel = try c.decodeIfPresent(String.self, forKey: .hardwareAccel) ?? "auto"
        aiLayoutDetect = try c.decodeIfPresent(Bool.self, forKey: .aiLayoutDetect) ?? false
        embedOCRText = try c.decodeIfPresent(Bool.self, forKey: .embedOCRText) ?? false
        dpi = try c.decodeIfPresent(Double.self, forKey: .dpi) ?? 0.0
        monoCodec = try c.decodeIfPresent(String.self, forKey: .monoCodec) ?? "jbig2_lossless"
        jpegQuality = try c.decodeIfPresent(Double.self, forKey: .jpegQuality) ?? 0.60
        uniformWidth = try c.decodeIfPresent(Bool.self, forKey: .uniformWidth) ?? true
        writeBookmarks = try c.decodeIfPresent(Bool.self, forKey: .writeBookmarks) ?? true
        pageRange = try c.decodeIfPresent(String.self, forKey: .pageRange) ?? ""
    }

    func toCParams(effectiveUpscale: Float = 1.0) -> LCScanParams {
        let modeInt: Int32 = (mode == "orig") ? 0 : (mode == "gray" ? 1 : 2)
        let thrInt: Int32 = (thrMode == "fixed") ? 1 : (thrMode == "adaptive" ? 2 : 0)
        return LCScanParams(
            mode: modeInt,
            auto_level: Int32(autoLevel),
            auto_rotate: autoRotate ? 1 : 0,
            manual_angle: manualAngle,
            remove_border: removeBorder ? 1 : 0,
            thr_mode: thrInt,
            fixed_thr: Int32(fixedThr),
            adapt_win: Int32(adaptWin),
            adapt_off: Int32(adaptOff),
            brightness: brightness,
            contrast: contrast,
            sharpen: sharpen,
            sharp_radius: sharpRadius,
            smooth_radius: smoothRadius,
            detail_enhance: detailEnhance,
            blur: blur,
            upscale: effectiveUpscale,
            denoise: Int32(max(0, min(5, denoise))),
            invert: invert ? 1 : 0
        )
    }
}

struct CompressOptions: Codable {
    var codec: String = "jbig2_lossless" // "jbig2_lossless" | "jbig2_lossy" | "ccitt_g4"
    var dpi: Double = 0.0                // 0 = native resolution (no downsampling)
    var denoise: Bool = true
    var uniformWidth: Bool = true
    var keepBookmarks: Bool = true
    var passThroughLossless: Bool = true
}

struct ExportSummary: Codable {
    let outputPath: String
    let pageCount: Int
    let inputBytes: Int64
    let outputBytes: Int64
    let savedPercent: Double
    let elapsedMs: Double
    let wasPartial: Bool

    init(
        outputPath: String,
        pageCount: Int,
        inputBytes: Int64,
        outputBytes: Int64,
        savedPercent: Double,
        elapsedMs: Double,
        wasPartial: Bool = false
    ) {
        self.outputPath = outputPath
        self.pageCount = pageCount
        self.inputBytes = inputBytes
        self.outputBytes = outputBytes
        self.savedPercent = savedPercent
        self.elapsedMs = elapsedMs
        self.wasPartial = wasPartial
    }
}

struct PageAnalysisResult: Codable {
    struct Box: Codable {
        let x: Double
        let y: Double
        let w: Double
        let h: Double
    }
    let page: Int
    let detectedAngle: Float
    let regions: [Box]
}

enum ScanPipeline {
    /// Strict page-range parser supporting `all`/`全部`, `odd`/`奇数`, `even`/`偶数`,
    /// comma/space separated pages and `-`/`~` ranges. Returns `nil` for invalid syntax.
    static func parsePageRangeStrict(_ rangeStr: String, totalPages: Int) -> [Int]? {
        let total = max(1, totalPages)
        let trimmed = rangeStr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty || trimmed == "all" || trimmed == "全部" {
            return Array(1...total)
        }
        if trimmed == "odd" || trimmed == "奇数" {
            return Array(stride(from: 1, through: total, by: 2))
        }
        if trimmed == "even" || trimmed == "偶数" {
            let evens = Array(stride(from: 2, through: total, by: 2))
            return evens.isEmpty ? nil : evens
        }
        var pages: [Int] = []
        var seen = Set<Int>()
        for part in trimmed.split(whereSeparator: { $0 == "," || $0 == "，" || $0 == " " }) {
            let token = String(part).trimmingCharacters(in: .whitespaces)
            if token.isEmpty { continue }
            if let sepIdx = token.firstIndex(where: { $0 == "-" || $0 == "~" }) {
                let leftStr = String(token[..<sepIdx]).trimmingCharacters(in: .whitespaces)
                let rightStr = String(token[token.index(after: sepIdx)...]).trimmingCharacters(in: .whitespaces)
                guard let a = Int(leftStr), let b = Int(rightStr) else { return nil }
                let lo = max(1, min(a, b))
                let hi = min(total, max(a, b))
                if lo <= hi {
                    for p in lo...hi where !seen.contains(p) {
                        seen.insert(p)
                        pages.append(p)
                    }
                }
            } else if let p = Int(token) {
                if p >= 1 && p <= total && !seen.contains(p) {
                    seen.insert(p)
                    pages.append(p)
                }
            } else {
                return nil
            }
        }
        return pages.isEmpty ? nil : pages
    }

    static func parsePageRange(_ rangeStr: String, totalPages: Int) -> [Int] {
        parsePageRangeStrict(rangeStr, totalPages: totalPages) ?? Array(1...max(1, totalPages))
    }

    static func cropBuffer<T>(_ src: [T], w: Int, h: Int, rect: NormalizedRect, fill: T) -> ([T], Int, Int) {
        let x0 = max(0, min(w - 1, Int((rect.x * Double(w)).rounded())))
        let y0 = max(0, min(h - 1, Int((rect.y * Double(h)).rounded())))
        let cw = max(8, min(w - x0, Int((rect.w * Double(w)).rounded())))
        let ch = max(8, min(h - y0, Int((rect.h * Double(h)).rounded())))
        if x0 == 0 && y0 == 0 && cw == w && ch == h { return (src, w, h) }
        var out = [T](repeating: fill, count: cw * ch)
        for y in 0..<ch {
            let srcOff = (y0 + y) * w + x0
            let dstOff = y * cw
            out[dstOff..<(dstOff + cw)] = src[srcOff..<(srcOff + cw)]
        }
        return (out, cw, ch)
    }

    static func cropGray(_ src: [UInt8], w: Int, h: Int, rect: NormalizedRect) -> ([UInt8], Int, Int) {
        cropBuffer(src, w: w, h: h, rect: rect, fill: 255)
    }

    static func cropRGBA(_ src: [UInt32], w: Int, h: Int, rect: NormalizedRect) -> ([UInt32], Int, Int) {
        cropBuffer(src, w: w, h: h, rect: rect, fill: 0xFFFFFFFF)
    }

    /// Shared scanline polygon rasterizer for erasing or compositing 4-vertex freeform regions.
    private static func rasterizePolygonSpans(
        width w: Int,
        height h: Int,
        points: [NormalizedPoint],
        spanHandler: (_ rowOffset: Int, _ lx: Int, _ rx: Int) -> Void
    ) {
        guard points.count >= 3, w > 0, h > 0 else { return }
        let px = points.map { $0.x * Double(w) }
        let py = points.map { $0.y * Double(h) }
        let y0 = max(0, Int(floor(py.min() ?? 0)))
        let y1 = min(h - 1, Int(ceil(py.max() ?? Double(h - 1))))
        guard y0 <= y1 else { return }
        var xs: [Double] = []
        xs.reserveCapacity(points.count)
        let m = points.count
        for y in y0...y1 {
            let fy = Double(y) + 0.5
            xs.removeAll(keepingCapacity: true)
            var j = m - 1
            for i in 0..<m {
                let yi = py[i], yj = py[j]
                if (yi > fy) != (yj > fy) {
                    xs.append(px[i] + (fy - yi) * (px[j] - px[i]) / (yj - yi))
                }
                j = i
            }
            xs.sort()
            let row = y * w
            var k = 0
            while k + 1 < xs.count {
                let lx = max(0, Int(floor(xs[k])))
                let rx = min(w - 1, Int(ceil(xs[k + 1])))
                if lx <= rx {
                    spanHandler(row, lx, rx)
                }
                k += 2
            }
        }
    }

    /// 1:1 v35.html `fillPoly`: scanline polygon rasterizer to erase only the interior of a 4-vertex polygon.
    static func fillPolygonGray(_ pixels: inout [UInt8], width w: Int, height h: Int, points: [NormalizedPoint], value: UInt8 = 255) {
        guard pixels.count >= w * h else { return }
        pixels.withUnsafeMutableBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            rasterizePolygonSpans(width: w, height: h, points: points) { row, lx, rx in
                for x in lx...rx { ptr[row + x] = value }
            }
        }
    }

    /// Scanline polygon compositor for preview rendering (exact parity with PDF `h W n` clip path).
    static func compositePolygonRGBA(dest: inout [UInt32], src: [UInt32], width w: Int, height h: Int, points: [NormalizedPoint]) {
        guard dest.count >= w * h, src.count >= w * h else { return }
        src.withUnsafeBufferPointer { sBuf in
            dest.withUnsafeMutableBufferPointer { dBuf in
                guard let sp = sBuf.baseAddress, let dp = dBuf.baseAddress else { return }
                rasterizePolygonSpans(width: w, height: h, points: points) { row, lx, rx in
                    for x in lx...rx { dp[row + x] = sp[row + x] }
                }
            }
        }
    }

    /// Constructs clean C DSP params for IA 1-bit mask mode (only rotation, border removal, and invert).
    static func iaMaskCParams(from options: ScanExportOptions) -> LCScanParams {
        var p = ScanExportOptions().toCParams()
        p.mode = (options.mode == "gray") ? 1 : 2
        p.auto_rotate = options.autoRotate ? 1 : 0
        p.manual_angle = options.manualAngle
        p.remove_border = options.removeBorder ? 1 : 0
        p.denoise = 0
        p.invert = options.invert ? 1 : 0
        return p
    }

    /// Unified grayscale DSP pipeline (strict 1:1 v35.html C engine + Metal GPU fused Unsharp/DoG offload).
    static func processGrayWithHardware(
        gray: [UInt8],
        w: Int,
        h: Int,
        options: ScanExportOptions,
        effectiveUpscale: Float = 1.0,
        appliedAngle: inout Float
    ) -> [UInt8] {
        let n = w * h
        let useGPU = (options.hardwareAccel == "auto" || options.hardwareAccel == "metal") && HardwareAccel.shared.metalAvailable
        var working = gray
        var paramsCopy = options.toCParams(effectiveUpscale: effectiveUpscale)

        let hasHeavyTone = (options.detailEnhance > 0.01 || options.sharpen > 0.01)
        let shouldOffloadToneToGPU = useGPU && options.mode == "mono" && hasHeavyTone &&
            n >= 65_536 && options.blur < 0.005 && options.thrMode != "adaptive"
        if shouldOffloadToneToGPU {
            // Execute geometric/tone preprocessing in exact C order before Metal Unsharp + 3-scale DoG
            if options.removeBorder {
                working.withUnsafeMutableBufferPointer { buf in
                    lc_remove_borders_gray(buf.baseAddress, buf.baseAddress, Int32(w), Int32(h), 245)
                }
            }
            let angle: Float = options.autoRotate
                ? working.withUnsafeBufferPointer { lc_estimate_skew($0.baseAddress, Int32(w), Int32(h)) }
                : options.manualAngle
            appliedAngle = angle

            if options.autoLevel > 0 {
                working.withUnsafeMutableBufferPointer { buf in
                    lc_auto_level_gray(buf.baseAddress, Int32(n), Int32(options.autoLevel))
                }
            }
            if abs(angle) > 0.02 {
                let paper = working.withUnsafeBufferPointer { lc_paper_color_gray($0.baseAddress, Int32(w), Int32(h)) }
                var rotated = [UInt8](repeating: paper, count: n)
                working.withUnsafeBufferPointer { s in
                    rotated.withUnsafeMutableBufferPointer { d in
                        lc_rotate_gray(s.baseAddress, d.baseAddress, Int32(w), Int32(h), angle, paper)
                    }
                }
                working = rotated
            }

            if let gpuToned = HardwareAccel.shared.applyFusedToneDoGGray(
                working,
                width: w,
                height: h,
                detailEnhance: options.detailEnhance,
                sharpen: options.sharpen,
                sharpRadius: options.sharpRadius,
                brightness: 0,
                contrast: 0,
                upscale: effectiveUpscale
            ) {
                working = gpuToned
                paramsCopy.remove_border = 0
                paramsCopy.auto_rotate = 0
                paramsCopy.manual_angle = 0
                paramsCopy.auto_level = 0
                paramsCopy.detail_enhance = 0
                paramsCopy.sharpen = 0
                var dummyAngle: Float = 0
                var processed = [UInt8](repeating: 255, count: n)
                working.withUnsafeBufferPointer { s in
                    processed.withUnsafeMutableBufferPointer { d in
                        lc_process_gray_pipeline(s.baseAddress, d.baseAddress, Int32(w), Int32(h), &paramsCopy, &dummyAngle)
                    }
                }
                return processed
            }
        }

        var processed = [UInt8](repeating: 255, count: n)
        working.withUnsafeBufferPointer { s in
            processed.withUnsafeMutableBufferPointer { d in
                lc_process_gray_pipeline(s.baseAddress, d.baseAddress, Int32(w), Int32(h), &paramsCopy, &appliedAngle)
            }
        }
        return processed
    }

    static func makeGrayCGImage(pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width, height: height,
            bitsPerComponent: 8, bitsPerPixel: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    static func makeRGBACGImage(rgba: [UInt32], width: Int, height: Int) -> CGImage? {
        let data = rgba.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        return CGImage(
            width: width, height: height,
            bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: info,
            provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    /// Unified RGBA color buffer preparation for mixed-layout illustration overlays (shared by preview and PDF export).
    static func prepareMixedColorBuffer(
        rgba: [UInt32],
        gray: [UInt8],
        w: Int,
        h: Int,
        appliedAngle: Float,
        options: ScanExportOptions,
        effectiveUpscale: Float
    ) -> [UInt32] {
        let n = w * h
        var colorBuf = rgba
        if options.autoLevel > 0 {
            colorBuf.withUnsafeMutableBufferPointer { d in
                lc_auto_level_rgba(d.baseAddress, Int32(n), Int32(options.autoLevel))
            }
        }
        if abs(appliedAngle) > 0.02 {
            let paper = gray.withUnsafeBufferPointer { lc_paper_color_gray($0.baseAddress, Int32(w), Int32(h)) }
            var rot = [UInt32](repeating: 0xFFFFFFFF, count: n)
            let fillRGBA: UInt32 = 0xFF000000 | (UInt32(paper) << 16) | (UInt32(paper) << 8) | UInt32(paper)
            colorBuf.withUnsafeBufferPointer { s in
                rot.withUnsafeMutableBufferPointer { d in
                    lc_rotate_rgba(s.baseAddress, d.baseAddress, Int32(w), Int32(h), appliedAngle, fillRGBA)
                }
            }
            colorBuf = rot
        }
        if options.smoothRadius > 0.05 {
            colorBuf.withUnsafeMutableBufferPointer { d in
                lc_adjust_rgba(d.baseAddress, Int32(w), Int32(h), 0, 0, options.smoothRadius * effectiveUpscale)
            }
        }
        return colorBuf
    }

    /// Shared RGBA processing for "orig" color pages (exact parity between preview and export):
    /// border removal -> skew/rotation (opaque paper fill) -> auto-level -> brightness/contrast/smooth.
    static func processOrigRGBA(
        rgba: [UInt32],
        gray: [UInt8],
        w: Int,
        h: Int,
        options: ScanExportOptions
    ) -> [UInt32] {
        let n = w * h
        var curRGBA = rgba
        var curGray = gray
        let paper = curGray.withUnsafeBufferPointer { lc_paper_color_gray($0.baseAddress, Int32(w), Int32(h)) }
        if options.removeBorder {
            var nb = [UInt32](repeating: 0xFFFFFFFF, count: n)
            curRGBA.withUnsafeBufferPointer { s in
                nb.withUnsafeMutableBufferPointer { d in
                    lc_remove_borders_rgba(s.baseAddress, d.baseAddress, Int32(w), Int32(h), paper)
                }
            }
            curRGBA = nb
            if options.autoRotate {
                curRGBA.withUnsafeBufferPointer { s in
                    curGray.withUnsafeMutableBufferPointer { o in
                        lc_gray_rgba(s.baseAddress, o.baseAddress, Int32(n))
                    }
                }
            }
        }
        let angle: Float = options.autoRotate
            ? curGray.withUnsafeBufferPointer { lc_estimate_skew($0.baseAddress, Int32(w), Int32(h)) }
            : options.manualAngle
        if abs(angle) > 0.02 {
            var rot = [UInt32](repeating: 0xFFFFFFFF, count: n)
            // Little-endian [R,G,B,A] => 0xAABBGGRR
            let fillRGBA: UInt32 = 0xFF000000 | (UInt32(paper) << 16) | (UInt32(paper) << 8) | UInt32(paper)
            curRGBA.withUnsafeBufferPointer { s in
                rot.withUnsafeMutableBufferPointer { d in
                    lc_rotate_rgba(s.baseAddress, d.baseAddress, Int32(w), Int32(h), angle, fillRGBA)
                }
            }
            curRGBA = rot
        }
        if options.autoLevel > 0 {
            curRGBA.withUnsafeMutableBufferPointer { d in
                lc_auto_level_rgba(d.baseAddress, Int32(n), Int32(options.autoLevel))
            }
        }
        if abs(options.brightness) > 0.01 || abs(options.contrast) > 0.01 || options.smoothRadius > 0.05 {
            curRGBA.withUnsafeMutableBufferPointer { d in
                lc_adjust_rgba(d.baseAddress, Int32(w), Int32(h), options.brightness, options.contrast, options.smoothRadius)
            }
        }
        return curRGBA
    }

    /// Shared recursive XObject walker for Image streams (optionally descending into Form XObjects).
    static func walkImageXObjects(
        in rootDict: CGPDFDictionaryRef,
        maxDepth: Int = 2,
        visitor: (CGPDFStreamRef, CGPDFDictionaryRef) -> Void
    ) {
        func scan(_ dict: CGPDFDictionaryRef, depth: Int) {
            guard depth <= maxDepth else { return }
            var res: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(dict, "Resources", &res), let res else { return }
            var xobjs: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(res, "XObject", &xobjs), let xobjs else { return }

            final class Holder {
                var images: [(CGPDFStreamRef, CGPDFDictionaryRef)] = []
                var forms: [CGPDFDictionaryRef] = []
            }
            let h = Holder()
            let ptr = Unmanaged.passUnretained(h).toOpaque()
            CGPDFDictionaryApplyFunction(xobjs, { _, obj, info in
                guard let info else { return }
                let box = Unmanaged<Holder>.fromOpaque(info).takeUnretainedValue()
                var st: CGPDFStreamRef?
                if CGPDFObjectGetValue(obj, .stream, &st), let st, let sd = CGPDFStreamGetDictionary(st) {
                    var sub: UnsafePointer<CChar>?
                    if CGPDFDictionaryGetName(sd, "Subtype", &sub), let sub {
                        let name = String(cString: sub)
                        if name == "Image" {
                            box.images.append((st, sd))
                        } else if name == "Form" {
                            box.forms.append(sd)
                        }
                    }
                }
            }, ptr)

            for (st, sd) in h.images { visitor(st, sd) }
            for f in h.forms { scan(f, depth: depth + 1) }
        }
        scan(rootDict, depth: 0)
    }

    /// Returns visible page dimensions in points, accounting for `/CropBox` (falling back to `/MediaBox`) and `/Rotate`.
    static func visiblePageSize(cgPage: CGPDFPage) -> (width: CGFloat, height: CGFloat) {
        let cb = cgPage.getBoxRect(.cropBox)
        let box = (cb.width > 0 && cb.height > 0) ? cb : cgPage.getBoxRect(.mediaBox)
        let rot = ((cgPage.rotationAngle % 360) + 360) % 360
        if rot == 90 || rot == 270 {
            return (max(1, box.height), max(1, box.width))
        }
        return (max(1, box.width), max(1, box.height))
    }

    /// Computes native pixels-per-point scale from the page's dominant embedded scan image (1:1 v35.html pgBase).
    /// Falls back to 150 DPI (150/72) when no dominant raster image is found.
    static func nativeScaleForPage(cgPage: CGPDFPage) -> CGFloat {
        let fallback: CGFloat = 150.0 / 72.0
        guard let pageDict = cgPage.dictionary else { return fallback }
        let media = cgPage.getBoxRect(.mediaBox)
        guard media.width > 1, media.height > 1 else { return fallback }

        var maxImgW: CGFloat = 0
        var maxImgH: CGFloat = 0

        walkImageXObjects(in: pageDict, maxDepth: 2) { _, sd in
            var iw: CGPDFInteger = 0, ih: CGPDFInteger = 0
            if CGPDFDictionaryGetInteger(sd, "Width", &iw), CGPDFDictionaryGetInteger(sd, "Height", &ih), iw >= 64, ih >= 64 {
                let w = CGFloat(iw), h = CGFloat(ih)
                if w * h > maxImgW * maxImgH {
                    maxImgW = w
                    maxImgH = h
                }
            }
        }
        guard maxImgW >= 64, maxImgH >= 64 else { return fallback }

        let mediaLong = max(media.width, media.height)
        let mediaShort = min(media.width, media.height)
        let imgLong = max(maxImgW, maxImgH)
        let imgShort = min(maxImgW, maxImgH)
        let baseScale = max(imgLong / mediaLong, imgShort / mediaShort)
        return max(1.0, min(12.0, baseScale))
    }

    /// 1:1 port of v35.html scl(pw, ph, up, pv, bs): returns (scale, width, height, u = renderedW / (pw * bs)).
    static func renderScale(
        visW: CGFloat,
        visH: CGFloat,
        baseScale: CGFloat,
        upscale: Double,
        isPreview: Bool,
        minUpscale: Double = 1.0
    ) -> (scale: CGFloat, width: Int, height: Int, u: Float) {
        let maxUp = (minUpscale < 1.0) ? 2.0 : 3.0
        let up = CGFloat(max(minUpscale, min(maxUp, upscale)))
        let maxPx: CGFloat = isPreview ? 25_000_000.0 : 36_000_000.0
        let capScale = sqrt(maxPx / max(1.0, visW * visH))
        let sc = min(baseScale * up, capScale)
        let w = max(1, Int((visW * sc).rounded()))
        let h = max(1, Int((visH * sc).rounded()))
        let u = Float(Double(w) / max(1.0, Double(visW * baseScale)))
        return (sc, w, h, max(0.1, u))
    }

    /// Returns true if the page's sole/dominant XObject is a 1-bit monochrome scan (JBIG2/CCITT/1-bit Flate).
    static func isPureSingle1BitPage(cgPage: CGPDFPage) -> Bool {
        guard let pageDict = cgPage.dictionary else { return false }
        var imageCount = 0
        var oneBitCount = 0
        walkImageXObjects(in: pageDict, maxDepth: 1) { _, sd in
            var iw: CGPDFInteger = 0, ih: CGPDFInteger = 0
            guard CGPDFDictionaryGetInteger(sd, "Width", &iw), CGPDFDictionaryGetInteger(sd, "Height", &ih), iw >= 64, ih >= 64 else { return }
            imageCount += 1
            var isMask: CGPDFBoolean = 0
            let hasMask = CGPDFDictionaryGetBoolean(sd, "ImageMask", &isMask) && isMask != 0
            var bpc: CGPDFInteger = 0
            let is1Bit = CGPDFDictionaryGetInteger(sd, "BitsPerComponent", &bpc) && bpc == 1
            if hasMask || is1Bit { oneBitCount += 1 }
        }
        return imageCount == 1 && oneBitCount == 1
    }

    /// Draws `cgPage` into `ctx` filling `(0, 0, pixelWidth, pixelHeight)` while honoring `/CropBox` and `/Rotate`.
    static func drawPDFPage(_ cgPage: CGPDFPage, into ctx: CGContext, pixelWidth: Int, pixelHeight: Int, crisp1Bit: Bool = false) {
        let (visW, visH) = visiblePageSize(cgPage: cgPage)
        ctx.interpolationQuality = crisp1Bit ? .none : .high
        ctx.setShouldAntialias(!crisp1Bit)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        ctx.scaleBy(x: CGFloat(pixelWidth) / visW, y: CGFloat(pixelHeight) / visH)
        let t1x = cgPage.getDrawingTransform(
            .cropBox,
            rect: CGRect(x: 0, y: 0, width: visW, height: visH),
            rotate: 0,
            preserveAspectRatio: false
        )
        ctx.concatenate(t1x)
        ctx.drawPDFPage(cgPage)
        ctx.restoreGState()
    }

    static func exportProcessedPDF(
        sourceURL: URL,
        outputURL: URL,
        options: ScanExportOptions,
        perPageOptions: [Int: ScanExportOptions] = [:],
        bookmarks: [BookmarkItem],
        preserveCreationDate: Date? = nil,
        cancelToken: TaskCancelToken? = nil,
        allowPartialOnCancel: Bool = false,
        forceDisableJBIG2PassThrough: Bool = false,
        progress: ((Int, Int, String) -> Void)? = nil
    ) throws -> ExportSummary {
        let t0 = DispatchTime.now().uptimeNanoseconds
        guard let probeDoc = CGPDFDocument(sourceURL as CFURL) else {
            throw NSError(domain: "LeafClearPDF", code: 50, userInfo: [NSLocalizedDescriptionKey: "无法打开源 PDF"])
        }
        let totalPages = probeDoc.numberOfPages
        guard totalPages > 0 else {
            throw NSError(domain: "LeafClearPDF", code: 51, userInfo: [NSLocalizedDescriptionKey: "PDF 没有页面"])
        }

        let inputAttrs = try? FileManager.default.attributesOfItem(atPath: sourceURL.path)
        let inputBytes = (inputAttrs?[.size] as? NSNumber)?.int64Value ?? 0

        let targetPages = parsePageRange(options.pageRange, totalPages: totalPages)
        let count = targetPages.count

        // 1:1 v35.html IA.verify: prepare raw zero-reencode JBIG2 pass-through reader when IA + jbig2_lossless is active
        var rawJBIG2Reader: PDFRawJBIG2Reader? = nil
        if !forceDisableJBIG2PassThrough && options.monoCodec == "jbig2_lossless" && !options.embedOCRText {
            let anyIAMono = targetPages.contains { p in
                let po = perPageOptions[p] ?? options
                return po.iaMaskMode && po.mode == "mono"
            }
            if anyIAMono, let reader = PDFRawJBIG2Reader(url: sourceURL),
               reader.verifyPolarity(cgDoc: probeDoc, targetPages: targetPages) {
                rawJBIG2Reader = reader
            }
        }

        var uniformTargetPt: Double? = nil
        if options.uniformWidth {
            if count > 20 {
                progress?(0, count, "正在读取 \(count) 页尺寸…")
            }
            var widths: [Double] = []
            widths.reserveCapacity(count)
            for p in targetPages {
                if let cgPage = probeDoc.page(at: p) {
                    let (visW, _) = visiblePageSize(cgPage: cgPage)
                    let effOpts = perPageOptions[p] ?? options
                    let cw = effOpts.crop.map { Double(visW) * $0.w } ?? Double(visW)
                    widths.append(cw)
                }
            }
            widths.sort()
            if !widths.isEmpty {
                uniformTargetPt = widths[widths.count / 2]
            }
        }

        var results = [PDFOutputPage?](repeating: nil, count: count)
        let lock = NSLock()
        var nextIdx = 0
        var completed = 0
        var firstError: Error?

        // Reuse 1 CGPDFDocument per worker thread (recycled every 16 pages so CoreGraphics releases internal XObject caches).
        let cpuLimit = max(1, min(ProcessInfo.processInfo.activeProcessorCount, 8))
        let highResCap = (options.dpi <= 0 || options.dpi >= 250) ? min(cpuLimit, 6) : cpuLimit
        let workerCount = max(1, min(highResCap, count))
        progress?(0, count, "多核处理中（\(workerCount) 线程，共 \(count) 页）…")
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "com.local.LeafClearPDF.export", qos: .userInitiated, attributes: .concurrent)

        for _ in 0..<workerCount {
            group.enter()
            queue.async {
                defer { group.leave() }
                var workerDoc: CGPDFDocument? = CGPDFDocument(sourceURL as CFURL)
                var pagesOnDoc = 0
                if workerDoc == nil {
                    lock.lock()
                    if firstError == nil {
                        firstError = NSError(domain: "LeafClearPDF", code: 53, userInfo: [NSLocalizedDescriptionKey: "无法打开源 PDF"])
                    }
                    lock.unlock()
                    return
                }
                while true {
                    if cancelToken?.isCancelled == true { break }
                    lock.lock()
                    let idx = nextIdx
                    if idx >= count {
                        lock.unlock()
                        break
                    }
                    nextIdx += 1
                    lock.unlock()

                    if pagesOnDoc >= 16 {
                        workerDoc = CGPDFDocument(sourceURL as CFURL)
                        pagesOnDoc = 0
                    }
                    guard let docRef = workerDoc else { break }
                    pagesOnDoc += 1

                    let pageNum = targetPages[idx]
                    var pageOpts = perPageOptions[pageNum] ?? options
                    pageOpts.dpi = options.dpi
                    pageOpts.monoCodec = options.monoCodec
                    pageOpts.jpegQuality = options.jpegQuality
                    pageOpts.hardwareAccel = options.hardwareAccel
                    pageOpts.embedOCRText = options.embedOCRText
                    autoreleasepool {
                        do {
                            let outPage = try Self.processSinglePage(
                                cgDoc: docRef,
                                pageNumber: pageNum,
                                options: pageOpts,
                                rawJBIG2Reader: rawJBIG2Reader
                            )
                            lock.lock()
                            results[idx] = outPage
                            completed += 1
                            let done = completed
                            lock.unlock()
                            progress?(done, count, "第 \(pageNum) 页处理完成 (\(done)/\(count))")
                        } catch {
                            lock.lock()
                            if firstError == nil { firstError = error }
                            lock.unlock()
                        }
                    }
                }
                workerDoc = nil
            }
        }

        group.wait()

        let cancelled = (cancelToken?.isCancelled == true)
        if let err = firstError, !cancelled { throw err }

        var finalPages: [PDFOutputPage] = []
        var keptTargetPages: [Int] = []
        for idx in 0..<count {
            if let pg = results[idx] {
                finalPages.append(pg)
                keptTargetPages.append(targetPages[idx])
            }
        }

        if cancelled {
            if !allowPartialOnCancel || finalPages.isEmpty {
                throw NSError(domain: "LeafClearPDF", code: 999, userInfo: [NSLocalizedDescriptionKey: "导出已取消"])
            }
        } else if finalPages.count != count {
            throw NSError(domain: "LeafClearPDF", code: 52, userInfo: [NSLocalizedDescriptionKey: "部分页面处理失败"])
        }

        let actualOutputURL: URL
        if cancelled {
            let dir = outputURL.deletingLastPathComponent()
            let base = outputURL.deletingPathExtension().lastPathComponent
            actualOutputURL = dir.appendingPathComponent("\(base)_partial.pdf")
            progress?(finalPages.count, count, "已停止，正在封装已完成的前 \(finalPages.count) 页…")
        } else {
            actualOutputURL = outputURL
            progress?(count, count, "正在封装 PDF 文件…")
        }

        let finalBookmarks: [BookmarkItem]
        if options.writeBookmarks && !bookmarks.isEmpty {
            if keptTargetPages.count == totalPages && !cancelled {
                finalBookmarks = bookmarks
            } else {
                var map: [Int: Int] = [:]
                for (newIdx, origPage) in keptTargetPages.enumerated() {
                    map[origPage] = newIdx + 1
                }
                finalBookmarks = bookmarks.compactMap { bm in
                    guard let newPage = map[bm.page] else { return nil }
                    return BookmarkItem(id: bm.id, title: bm.title, page: newPage, level: bm.level)
                }
            }
        } else {
            finalBookmarks = []
        }

        try NativePDFWriter.write(
            pages: finalPages,
            bookmarks: finalBookmarks,
            uniformWidthPt: uniformTargetPt,
            to: actualOutputURL,
            preserveCreationDate: preserveCreationDate
        )

        let outAttrs = try? FileManager.default.attributesOfItem(atPath: actualOutputURL.path)
        let outputBytes = (outAttrs?[.size] as? NSNumber)?.int64Value ?? 0
        let savedPct = inputBytes > 0 ? (1.0 - Double(outputBytes) / Double(inputBytes)) * 100.0 : 0.0
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0

        return ExportSummary(
            outputPath: actualOutputURL.path,
            pageCount: finalPages.count,
            inputBytes: inputBytes,
            outputBytes: outputBytes,
            savedPercent: savedPct,
            elapsedMs: elapsedMs,
            wasPartial: cancelled
        )
    }

    static func processSinglePage(
        pdfURL: URL,
        pageNumber: Int,
        options: ScanExportOptions
    ) throws -> PDFOutputPage {
        guard let localDoc = CGPDFDocument(pdfURL as CFURL) else {
            throw NSError(domain: "LeafClearPDF", code: 53, userInfo: [NSLocalizedDescriptionKey: "无法读取第 \(pageNumber) 页"])
        }
        return try processSinglePage(cgDoc: localDoc, pageNumber: pageNumber, options: options)
    }

    static func processSinglePage(
        cgDoc: CGPDFDocument,
        pageNumber: Int,
        options: ScanExportOptions,
        rawJBIG2Reader: PDFRawJBIG2Reader? = nil
    ) throws -> PDFOutputPage {
        guard let cgPage = cgDoc.page(at: pageNumber) else {
            throw NSError(domain: "LeafClearPDF", code: 53, userInfo: [NSLocalizedDescriptionKey: "无法读取第 \(pageNumber) 页"])
        }

        let (visW, visH) = visiblePageSize(cgPage: cgPage)
        let outPageW = options.crop.map { Double(visW) * $0.w } ?? Double(visW)
        let outPageH = options.crop.map { Double(visH) * $0.h } ?? Double(visH)

        // Fast path 0: 1:1 v35.html IA.canPass / IA.pass — true zero-reencode raw JBIG2 stream copy
        // Note: denoise is intentionally ignored in IA mask mode (see iaMaskCParams & hidden #2 card),
        // so a stale denoise value must NOT disable raw JBIG2 pass-through.
        let canPassRawJBIG2 = options.iaMaskMode && options.mode == "mono" &&
            options.monoCodec == "jbig2_lossless" &&
            !options.autoRotate && abs(options.manualAngle) < 0.02 &&
            !options.removeBorder &&
            !options.mixedLayout && options.crop == nil && !options.embedOCRText
        if canPassRawJBIG2, let reader = rawJBIG2Reader,
           let rawMask = reader.extractRawJBIG2Mask(pageNumber: pageNumber, visW: visW, visH: visH) {
            // 1:1 v35.html IA.pass decode polarity:
            // [a, b] = pick.decode ?? [0, 1]; if (pick.stencil == s.inv) { a = 1-a; b = 1-b }
            var a = rawMask.decode?[0] ?? 0.0
            var b = rawMask.decode?[1] ?? 1.0
            if rawMask.isStencil == options.invert {
                a = 1.0 - a
                b = 1.0 - b
            }
            let decodeParam: [Double]? = (abs(a - 0.0) < 1e-6 && abs(b - 1.0) < 1e-6) ? nil : [a, b]
            return PDFOutputPage(
                pageWidthPt: outPageW,
                pageHeightPt: outPageH,
                image: .jbig2(data: rawMask.data, width: rawMask.width, height: rawMask.height, globals: rawMask.globals, decode: decodeParam)
            )
        }

        // Fast path 1: 1:1 v35.html IA /Mask or /SMask direct extraction for mono pages
        if options.iaMaskMode && options.mode == "mono",
           let (maskGray, mw, mh) = extractIAMaskLayer(from: cgPage) {
            let mn = mw * mh
            var processed = [UInt8](repeating: 255, count: mn)
            var paramsCopy = iaMaskCParams(from: options)
            var appliedAngle: Float = 0
            maskGray.withUnsafeBufferPointer { s in
                processed.withUnsafeMutableBufferPointer { d in
                    lc_process_gray_pipeline(s.baseAddress, d.baseAddress, Int32(mw), Int32(mh), &paramsCopy, &appliedAngle)
                }
            }
            var finalW = mw, finalH = mh
            if let crop = options.crop {
                (processed, finalW, finalH) = cropGray(processed, w: mw, h: mh, rect: crop)
            }
            var ocrLines: [OCRTextBox] = []
            if options.embedOCRText, let cgImg = makeGrayCGImage(pixels: processed, width: finalW, height: finalH) {
                ocrLines = VisionIntelligence.recognizeText(cgImage: cgImg, accurate: true)
            }
            if options.monoCodec == "ccitt_g4" {
                let g4Data = Self.encodeCCITTG4(binarized: processed, width: finalW, height: finalH)
                return PDFOutputPage(pageWidthPt: outPageW, pageHeightPt: outPageH, image: .ccittG4(data: g4Data, width: finalW, height: finalH), ocrLines: ocrLines)
            }
            let jb2Data = try Self.encodeJBIG2(binarized: processed, width: finalW, height: finalH, lossy: options.monoCodec == "jbig2_lossy")
            return PDFOutputPage(pageWidthPt: outPageW, pageHeightPt: outPageH, image: .jbig2(data: jb2Data, width: finalW, height: finalH), ocrLines: ocrLines)
        }

        // Default dpi == 0 uses the page's native embedded image resolution (1:1 v35.html scl)
        let baseScale: CGFloat = (options.dpi <= 0)
            ? nativeScaleForPage(cgPage: cgPage)
            : CGFloat(options.dpi) / 72.0
        let isIAColorScale = (options.iaMaskMode && options.mode != "mono")
        let activeUp = isIAColorScale ? options.colorUpscale : options.upscale
        let rs = renderScale(visW: visW, visH: visH, baseScale: baseScale, upscale: activeUp, isPreview: false, minUpscale: isIAColorScale ? 0.1 : 1.0)
        let w = rs.width
        let h = rs.height
        let effectiveU = rs.u
        let crisp1Bit = isPureSingle1BitPage(cgPage: cgPage) && activeUp <= 1.01

        let n = w * h
        let activeRegions = (options.mode == "mono" && options.mixedLayout) ? options.protectedRegions : []
        let needsRGBA = (options.mode == "orig") || !activeRegions.isEmpty

        var rgba: [UInt32] = []
        var gray = [UInt8](repeating: 255, count: n)

        if needsRGBA {
            rgba = [UInt32](repeating: 0xFFFFFFFF, count: n)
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
                drawPDFPage(cgPage, into: ctx, pixelWidth: w, pixelHeight: h, crisp1Bit: crisp1Bit)
                return true
            }
            guard rendered else {
                throw NSError(domain: "LeafClearPDF", code: 54, userInfo: [NSLocalizedDescriptionKey: "渲染第 \(pageNumber) 页失败"])
            }
            rgba.withUnsafeBufferPointer { s in
                gray.withUnsafeMutableBufferPointer { o in
                    lc_gray_rgba(s.baseAddress, o.baseAddress, Int32(n))
                }
            }
        } else {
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
                drawPDFPage(cgPage, into: ctx, pixelWidth: w, pixelHeight: h, crisp1Bit: crisp1Bit)
                return true
            }
            guard rendered else {
                throw NSError(domain: "LeafClearPDF", code: 54, userInfo: [NSLocalizedDescriptionKey: "渲染第 \(pageNumber) 页失败"])
            }
        }

        if options.mode == "orig" {
            var curRGBA = processOrigRGBA(rgba: rgba, gray: gray, w: w, h: h, options: options)
            rgba = []
            gray = []
            var finalW = w, finalH = h
            if let crop = options.crop {
                (curRGBA, finalW, finalH) = cropRGBA(curRGBA, w: w, h: h, rect: crop)
            }
            var ocrLines: [OCRTextBox] = []
            if options.embedOCRText, let cgImg = makeRGBACGImage(rgba: curRGBA, width: finalW, height: finalH) {
                ocrLines = VisionIntelligence.recognizeText(cgImage: cgImg, accurate: true)
            }
            guard let jpeg = Self.encodeRGBAToJPEG(rgba: curRGBA, width: finalW, height: finalH, quality: options.jpegQuality) else {
                throw NSError(domain: "LeafClearPDF", code: 55, userInfo: [NSLocalizedDescriptionKey: "JPEG 编码失败"])
            }
            return PDFOutputPage(pageWidthPt: outPageW, pageHeightPt: outPageH, image: .jpegRGB(data: jpeg, width: finalW, height: finalH), ocrLines: ocrLines)
        }

        // Gray or Mono via 1:1 v35.html multi-core C DSP pipeline
        var appliedAngle: Float = 0
        var processed = processGrayWithHardware(gray: gray, w: w, h: h, options: options, effectiveUpscale: effectiveU, appliedAngle: &appliedAngle)

        // Mixed mode: composite crisp JPEG illustration overlays on top of monochrome JBIG2/G4 base (matching v35.html)
        var overlays: [PDFPageOverlay] = []
        if !activeRegions.isEmpty {
            let colorBuf = prepareMixedColorBuffer(
                rgba: rgba,
                gray: gray,
                w: w,
                h: h,
                appliedAngle: appliedAngle,
                options: options,
                effectiveUpscale: effectiveU
            )
            rgba = []

            let cropRect = options.crop ?? NormalizedRect(x: 0, y: 0, w: 1, h: 1)
            for r in activeRegions {
                let rx0 = max(0.0, min(1.0, r.x))
                let ry0 = max(0.0, min(1.0, r.y))
                let rx1 = max(rx0, min(1.0, r.x + r.w))
                let ry1 = max(ry0, min(1.0, r.y + r.h))
                let px0 = max(0, min(w - 1, Int((rx0 * Double(w)).rounded(.down))))
                let py0 = max(0, min(h - 1, Int((ry0 * Double(h)).rounded(.down))))
                let px1 = max(px0 + 1, min(w, Int((rx1 * Double(w)).rounded(.up))))
                let py1 = max(py0 + 1, min(h, Int((ry1 * Double(h)).rounded(.up))))
                let rw = px1 - px0
                let rh = py1 - py0
                guard rw >= 8, rh >= 8 else { continue }

                if r.isAxisAlignedRect {
                    for y in py0..<py1 {
                        let row = y * w
                        for x in px0..<px1 {
                            processed[row + x] = 255
                        }
                    }
                } else {
                    fillPolygonGray(&processed, width: w, height: h, points: r.quadPoints, value: 255)
                }

                let ix0 = max(rx0, cropRect.x)
                let iy0 = max(ry0, cropRect.y)
                let ix1 = min(rx1, cropRect.x + cropRect.w)
                let iy1 = min(ry1, cropRect.y + cropRect.h)
                guard ix1 > ix0 + 1e-4, iy1 > iy0 + 1e-4, cropRect.w > 1e-4, cropRect.h > 1e-4 else { continue }

                let subRect = NormalizedRect(x: ix0, y: iy0, w: ix1 - ix0, h: iy1 - iy0)
                let (patchRGBA, pw, ph) = cropRGBA(colorBuf, w: w, h: h, rect: subRect)
                // 1:1 v35.html sep/nat: when page is upscaled (> 1.01x), store illustration overlay at 1x native resolution
                // so PDF cm matrix handles scaling without bloating JPEG overlay size.
                var finalPatch = patchRGBA
                var finalPW = pw
                var finalPH = ph
                if effectiveU > 1.05 && pw > 16 && ph > 16 {
                    let nw = max(8, Int((Double(pw) / Double(effectiveU)).rounded()))
                    let nh = max(8, Int((Double(ph) / Double(effectiveU)).rounded()))
                    if nw < pw && nh < ph,
                       let srcImg = makeRGBACGImage(rgba: patchRGBA, width: pw, height: ph) {
                        var scaled = [UInt32](repeating: 0xFFFFFFFF, count: nw * nh)
                        let cs = CGColorSpaceCreateDeviceRGB()
                        let bi = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                        let ok: Bool = scaled.withUnsafeMutableBytes { buf in
                            guard let ctx = CGContext(data: buf.baseAddress, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: nw * 4, space: cs, bitmapInfo: bi) else { return false }
                            ctx.interpolationQuality = .high
                            ctx.draw(srcImg, in: CGRect(x: 0, y: 0, width: nw, height: nh))
                            return true
                        }
                        if ok {
                            finalPatch = scaled
                            finalPW = nw
                            finalPH = nh
                        }
                    }
                }
                if let jpeg = Self.encodeRGBAToJPEG(rgba: finalPatch, width: finalPW, height: finalPH, quality: options.jpegQuality) {
                    let mappedRect = NormalizedRect(
                        x: (ix0 - cropRect.x) / cropRect.w,
                        y: (iy0 - cropRect.y) / cropRect.h,
                        w: (ix1 - ix0) / cropRect.w,
                        h: (iy1 - iy0) / cropRect.h
                    )
                    let mappedPoly: [NormalizedPoint]? = r.isAxisAlignedRect ? nil : r.quadPoints.map {
                        NormalizedPoint(x: ($0.x - cropRect.x) / cropRect.w, y: ($0.y - cropRect.y) / cropRect.h)
                    }
                    overlays.append(PDFPageOverlay(rect: mappedRect, image: .jpegRGB(data: jpeg, width: finalPW, height: finalPH), points: mappedPoly))
                }
            }
        }

        var finalW = w, finalH = h
        if let crop = options.crop {
            (processed, finalW, finalH) = cropGray(processed, w: w, h: h, rect: crop)
        }

        var ocrLines: [OCRTextBox] = []
        if options.embedOCRText {
            var ocrGray: [UInt8]
            if options.mode == "mono" {
                ocrGray = gray
                if abs(appliedAngle) > 0.02 {
                    var rotated = [UInt8](repeating: 255, count: w * h)
                    ocrGray.withUnsafeBufferPointer { s in
                        rotated.withUnsafeMutableBufferPointer { d in
                            lc_rotate_gray(s.baseAddress, d.baseAddress, Int32(w), Int32(h), appliedAngle, 255)
                        }
                    }
                    ocrGray = rotated
                }
                if let crop = options.crop {
                    (ocrGray, _, _) = cropGray(ocrGray, w: w, h: h, rect: crop)
                }
            } else {
                ocrGray = processed
            }
            if let cgImg = makeGrayCGImage(pixels: ocrGray, width: finalW, height: finalH) {
                ocrLines = VisionIntelligence.recognizeText(cgImage: cgImg, accurate: true)
            }
        }

        if options.mode == "gray" {
            guard let jpeg = Self.encodeGrayToJPEG(gray: processed, width: finalW, height: finalH, quality: options.jpegQuality) else {
                throw NSError(domain: "LeafClearPDF", code: 56, userInfo: [NSLocalizedDescriptionKey: "灰度 JPEG 编码失败"])
            }
            return PDFOutputPage(pageWidthPt: outPageW, pageHeightPt: outPageH, image: .jpegGray(data: jpeg, width: finalW, height: finalH), ocrLines: ocrLines)
        }

        if options.monoCodec == "ccitt_g4" {
            let g4Data = Self.encodeCCITTG4(binarized: processed, width: finalW, height: finalH)
            return PDFOutputPage(pageWidthPt: outPageW, pageHeightPt: outPageH, image: .ccittG4(data: g4Data, width: finalW, height: finalH), overlays: overlays, ocrLines: ocrLines)
        }

        let jb2Data = try Self.encodeJBIG2(binarized: processed, width: finalW, height: finalH, lossy: options.monoCodec == "jbig2_lossy")
        return PDFOutputPage(pageWidthPt: outPageW, pageHeightPt: outPageH, image: .jbig2(data: jb2Data, width: finalW, height: finalH), overlays: overlays, ocrLines: ocrLines)
    }
}
