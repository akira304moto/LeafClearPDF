import Foundation
import CoreGraphics
import CoreImage
import Vision
import CoreML

/// Recognized OCR line in normalized top-left coordinates [0..1] for PDF invisible text layer (`3 Tr`).
struct OCRTextBox: Codable, Equatable {
    let x: Double
    let y: Double
    let w: Double
    let h: Double
    let text: String
}

/// Apple Neural Engine (ANE) intelligence:
/// 1. `PP-DocLayoutV3` CoreML FP16 model (bundled, zero runtime download) for true document layout
///    detection (`image`, `chart`, `seal`, `header_image`, `footer_image` vs `text`/`title`/`footnote`).
/// 2. Native macOS Vision `VNRecognizeTextRequest` for CJK + English OCR (PDF invisible text layer & TXT export).
enum VisionIntelligence {
    private static let modelLock = NSLock()
    private static var cachedLayoutModel: MLModel?
    private static var didAttemptLoadModel = false

    // PP-DocLayoutV3 25-class visual/graphic indices to protect as image regions in mixed-layout mode:
    // 3: chart, 14: image, 20: seal (excludes header_image/footer_image decorative marks)
    private static let graphicClassIDs: Set<Int> = [3, 14, 20]

    private static let byteToFloat16LUT: [Float16] = (0..<256).map { Float16(Float($0) / 255.0) }
    private static let byteToFloat32LUT: [Float] = (0..<256).map { Float($0) / 255.0 }
    private static let ocrCIContext = CIContext(options: [.useSoftwareRenderer: false])

    private static func projectRootURL() -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    private static func loadLayoutModel() -> MLModel? {
        modelLock.lock()
        defer { modelLock.unlock() }
        if didAttemptLoadModel { return cachedLayoutModel }
        didAttemptLoadModel = true

        let root = projectRootURL()
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let candidates: [URL?] = [
            Bundle.main.url(forResource: "PPDocLayoutV3", withExtension: "mlmodelc"),
            Bundle.main.url(forResource: "PPDocLayoutV3", withExtension: "mlpackage"),
            root.appendingPathComponent("App/Models/PPDocLayoutV3.mlmodelc"),
            root.appendingPathComponent("App/Models/PPDocLayoutV3.mlpackage"),
            cwd.appendingPathComponent("App/Models/PPDocLayoutV3.mlmodelc"),
            cwd.appendingPathComponent("App/Models/PPDocLayoutV3.mlpackage")
        ]

        for candidate in candidates.compactMap({ $0 }) {
            guard FileManager.default.fileExists(atPath: candidate.path) else { continue }
            do {
                let modelURL: URL
                if candidate.pathExtension == "mlpackage" {
                    modelURL = try MLModel.compileModel(at: candidate)
                } else {
                    modelURL = candidate
                }
                let cfg = MLModelConfiguration()
                cfg.computeUnits = .all
                cachedLayoutModel = try MLModel(contentsOf: modelURL, configuration: cfg)
                return cachedLayoutModel
            } catch {
                continue
            }
        }
        return nil
    }

    /// Pre-loads the bundled PP-DocLayoutV3 CoreML model on a background queue at app launch.
    static func warmUpInBackground() {
        DispatchQueue.global(qos: .utility).async {
            _ = loadLayoutModel()
        }
    }

    static var isDocLayoutModelAvailable: Bool {
        if Bundle.main.url(forResource: "PPDocLayoutV3", withExtension: "mlmodelc") != nil {
            return true
        }
        let rootPath = projectRootURL().appendingPathComponent("App/Models/PPDocLayoutV3.mlmodelc").path
        if FileManager.default.fileExists(atPath: rootPath) { return true }
        let cwdPath = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("App/Models/PPDocLayoutV3.mlmodelc").path
        return FileManager.default.fileExists(atPath: cwdPath)
    }

    /// Transitive reading-order sort (strict weak ordering -> row bucketing -> left-to-right per row).
    static func sortBoxesReadingOrder<T>(
        _ items: [T],
        xOf: (T) -> Double,
        yOf: (T) -> Double,
        hOf: (T) -> Double,
        rowFactor: Double = 0.5,
        minRowTol: Double = 0.0
    ) -> [T] {
        guard items.count > 1 else { return items }
        let sortedY = items.sorted { a, b in
            let ya = yOf(a), yb = yOf(b)
            if ya != yb { return ya < yb }
            return xOf(a) < xOf(b)
        }
        var out: [T] = []
        out.reserveCapacity(sortedY.count)
        var row: [T] = [sortedY[0]]
        var rowY = yOf(sortedY[0])
        var rowH = hOf(sortedY[0])

        for item in sortedY.dropFirst() {
            let y = yOf(item)
            let h = hOf(item)
            let tol = max(minRowTol, max(rowH, h) * rowFactor)
            if abs(y - rowY) <= tol {
                row.append(item)
                rowH = max(rowH, h)
            } else {
                row.sort { xOf($0) < xOf($1) }
                out.append(contentsOf: row)
                row.removeAll(keepingCapacity: true)
                row.append(item)
                rowY = y
                rowH = h
            }
        }
        row.sort { xOf($0) < xOf($1) }
        out.append(contentsOf: row)
        return out
    }

    private static func configureCPUOnlyIfNeeded(_ request: VNRequest, cpuOnly: Bool) {
        guard cpuOnly else { return }
        if #available(macOS 14.0, *) {
            if let supported = try? request.supportedComputeStageDevices,
               let mainDevices = supported[.main],
               let cpuDev = mainDevices.first(where: {
                   if case .cpu = $0 { return true }
                   return false
               }) {
                request.setComputeDevice(cpuDev, for: .main)
            }
        }
    }

    private static func makeAntiAliasedCopy(_ cgImage: CGImage) -> CGImage? {
        let extent = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let blurred = CIImage(cgImage: cgImage)
            .applyingGaussianBlur(sigma: 0.7)
            .cropped(to: extent)
        return ocrCIContext.createCGImage(blurred, from: extent)
    }

    /// Recognizes text lines on a page using macOS Vision (`VNRecognizeTextRequest`, ANE-accelerated).
    static func recognizeText(
        cgImage: CGImage,
        accurate: Bool = true,
        languages: [String] = ["zh-Hans", "zh-Hant", "en-US"]
    ) -> [OCRTextBox] {
        func runOCR(image: CGImage, cpuOnly: Bool) -> [VNRecognizedTextObservation] {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = accurate ? .accurate : .fast
            request.usesLanguageCorrection = accurate
            request.recognitionLanguages = languages
            request.automaticallyDetectsLanguage = false
            configureCPUOnlyIfNeeded(request, cpuOnly: cpuOnly)
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try handler.perform([request])
                return request.results ?? []
            } catch {
                return []
            }
        }

        let preferCPU = !HardwareAccel.shared.metalAvailable
        var observations = runOCR(image: cgImage, cpuOnly: preferCPU)
        var aaImage: CGImage?
        if observations.isEmpty, let aa = makeAntiAliasedCopy(cgImage) {
            aaImage = aa
            observations = runOCR(image: aa, cpuOnly: preferCPU)
        }
        if observations.isEmpty && HardwareAccel.shared.metalAvailable {
            observations = runOCR(image: aaImage ?? cgImage, cpuOnly: true)
        }
        guard !observations.isEmpty else { return [] }
        var lines: [OCRTextBox] = []
        lines.reserveCapacity(observations.count)

        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let str = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !str.isEmpty else { continue }
            // Vision boundingBox is normalized bottom-left; convert to top-left [0..1]
            let bb = obs.boundingBox
            let x = max(0.0, min(1.0, Double(bb.minX)))
            let w = max(0.002, min(1.0 - x, Double(bb.width)))
            let h = max(0.002, min(1.0, Double(bb.height)))
            let y = max(0.0, min(1.0 - h, 1.0 - Double(bb.maxY)))
            lines.append(OCRTextBox(x: x, y: y, w: w, h: h, text: str))
        }

        // Sort top-to-bottom, left-to-right for natural reading order (strict weak ordering)
        return sortBoxesReadingOrder(lines, xOf: \.x, yOf: \.y, hOf: \.h, rowFactor: 0.5)
    }

    /// Formats recognized OCR boxes on a single page into readable plain text,
    /// joining same-row segments with spaces and separating lines with newlines.
    static func formatPageText(_ boxes: [OCRTextBox]) -> String {
        guard !boxes.isEmpty else { return "" }
        var outputLines: [String] = []
        var currentLine: [OCRTextBox] = []
        var currentY: Double = boxes[0].y
        var currentH: Double = boxes[0].h

        func flushLine() {
            guard !currentLine.isEmpty else { return }
            let sorted = currentLine.sorted { $0.x < $1.x }
            outputLines.append(sorted.map(\.text).joined(separator: " "))
            currentLine.removeAll(keepingCapacity: true)
        }

        for box in boxes {
            if abs(box.y - currentY) <= max(currentH, box.h) * 0.55 {
                currentLine.append(box)
                currentY = (currentY + box.y) * 0.5
                currentH = max(currentH, box.h)
            } else {
                flushLine()
                currentLine.append(box)
                currentY = box.y
                currentH = box.h
            }
        }
        flushLine()
        return outputLines.joined(separator: "\n")
    }

    /// Runs PP-DocLayoutV3 CoreML (ANE + GPU) directly on a page image to detect graphic/illustration regions
    /// (`image`, `chart`, `seal`, `header_image`, `footer_image`).
    private static func detectWithPPDocLayoutV3(cgImage: CGImage, scoreThreshold: Float = 0.50) -> [NormalizedRect]? {
        guard let model = loadLayoutModel() else { return nil }

        let sz = 800
        var rgba = [UInt8](repeating: 255, count: sz * sz * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: sz,
            height: sz,
            bitsPerComponent: 8,
            bytesPerRow: sz * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sz, height: sz))

        guard let arr = try? MLMultiArray(shape: [1, 3, 800, 800], dataType: .float16) else { return nil }
        let inStrides = arr.strides.map(\.intValue)
        let chStride = inStrides.count >= 2 ? inStrides[1] : (sz * sz)
        let rowStride = inStrides.count >= 3 ? inStrides[2] : sz
        let colStride = inStrides.count >= 4 ? inStrides[3] : 1
        let plane = sz * sz

        rgba.withUnsafeBufferPointer { rgbaBuf in
            guard let src = rgbaBuf.baseAddress else { return }
            if arr.dataType == .float16 {
                let ptr = arr.dataPointer.bindMemory(to: Float16.self, capacity: max(3 * plane, inStrides[0]))
                byteToFloat16LUT.withUnsafeBufferPointer { lutBuf in
                    let lut = lutBuf.baseAddress!
                    if colStride == 1 && rowStride == sz {
                        let p0 = ptr
                        let p1 = ptr + chStride
                        let p2 = ptr + chStride * 2
                        for i in 0..<plane {
                            let b = i * 4
                            p0[i] = lut[Int(src[b])]
                            p1[i] = lut[Int(src[b + 1])]
                            p2[i] = lut[Int(src[b + 2])]
                        }
                    } else {
                        for y in 0..<sz {
                            let yOff = y * rowStride
                            let srcRow = y * sz * 4
                            for x in 0..<sz {
                                let b = srcRow + x * 4
                                let xy = yOff + x * colStride
                                ptr[xy] = lut[Int(src[b])]
                                ptr[chStride + xy] = lut[Int(src[b + 1])]
                                ptr[chStride * 2 + xy] = lut[Int(src[b + 2])]
                            }
                        }
                    }
                }
            } else {
                let ptr = arr.dataPointer.bindMemory(to: Float.self, capacity: max(3 * plane, inStrides[0]))
                byteToFloat32LUT.withUnsafeBufferPointer { lutBuf in
                    let lut = lutBuf.baseAddress!
                    for y in 0..<sz {
                        let yOff = y * rowStride
                        let srcRow = y * sz * 4
                        for x in 0..<sz {
                            let b = srcRow + x * 4
                            let xy = yOff + x * colStride
                            ptr[xy] = lut[Int(src[b])]
                            ptr[chStride + xy] = lut[Int(src[b + 1])]
                            ptr[chStride * 2 + xy] = lut[Int(src[b + 2])]
                        }
                    }
                }
            }
        }

        guard let input = try? MLDictionaryFeatureProvider(dictionary: ["pixel_values": MLFeatureValue(multiArray: arr)]),
              let out = try? model.prediction(from: input),
              let logits = out.featureValue(for: "logits")?.multiArrayValue,
              let boxes = out.featureValue(for: "pred_boxes")?.multiArrayValue else {
            return nil
        }

        let numQueries = logits.shape.count >= 2 ? logits.shape[1].intValue : 300
        let numClasses = logits.shape.count >= 3 ? logits.shape[2].intValue : 25
        let lStrides = logits.strides.map(\.intValue)
        let lsQ = lStrides.count >= 2 ? lStrides[1] : numClasses
        let lsC = lStrides.count >= 3 ? lStrides[2] : 1
        let bStrides = boxes.strides.map(\.intValue)
        let bsQ = bStrides.count >= 2 ? bStrides[1] : 4
        let bsC = bStrides.count >= 3 ? bStrides[2] : 1

        let lIsF16 = (logits.dataType == .float16)
        let bIsF16 = (boxes.dataType == .float16)
        let lF16 = lIsF16 ? UnsafePointer(logits.dataPointer.bindMemory(to: Float16.self, capacity: numQueries * lsQ)) : nil
        let lF32 = !lIsF16 ? UnsafePointer(logits.dataPointer.bindMemory(to: Float.self, capacity: numQueries * lsQ)) : nil
        let bF16 = bIsF16 ? UnsafePointer(boxes.dataPointer.bindMemory(to: Float16.self, capacity: numQueries * bsQ)) : nil
        let bF32 = !bIsF16 ? UnsafePointer(boxes.dataPointer.bindMemory(to: Float.self, capacity: numQueries * bsQ)) : nil

        var detections: [(rect: NormalizedRect, score: Float)] = []
        for q in 0..<numQueries {
            var bestC = 0
            var bestLogit: Float = -1e9
            let row = q * lsQ
            for c in 0..<numClasses {
                let v = lIsF16 ? Float(lF16![row + c * lsC]) : lF32![row + c * lsC]
                if v > bestLogit {
                    bestLogit = v
                    bestC = c
                }
            }
            guard graphicClassIDs.contains(bestC) else { continue }
            let prob = 1.0 / (1.0 + exp(-bestLogit))
            guard prob >= scoreThreshold else { continue }

            let bRow = q * bsQ
            let cx = Double(bIsF16 ? Float(bF16![bRow]) : bF32![bRow])
            let cy = Double(bIsF16 ? Float(bF16![bRow + bsC]) : bF32![bRow + bsC])
            let bw = Double(bIsF16 ? Float(bF16![bRow + 2 * bsC]) : bF32![bRow + 2 * bsC])
            let bh = Double(bIsF16 ? Float(bF16![bRow + 3 * bsC]) : bF32![bRow + 3 * bsC])

            let x0 = max(0.0, min(1.0, cx - bw * 0.5))
            let y0 = max(0.0, min(1.0, cy - bh * 0.5))
            let x1 = max(0.0, min(1.0, cx + bw * 0.5))
            let y1 = max(0.0, min(1.0, cy + bh * 0.5))
            let rw = x1 - x0
            let rh = y1 - y0
            guard rw >= 0.025 && rh >= 0.025 && (rw * rh) >= 0.0015 else { continue }
            detections.append((NormalizedRect(x: x0, y: y0, w: rw, h: rh), prob))
        }

        // Deduplicate heavily overlapping / contained detections (keep larger or higher-confidence box)
        detections.sort { $0.score > $1.score }
        var kept: [NormalizedRect] = []
        for det in detections {
            let r = det.rect
            var mergedIntoExisting = false
            for i in 0..<kept.count {
                let k = kept[i]
                let ix0 = max(r.x, k.x)
                let iy0 = max(r.y, k.y)
                let ix1 = min(r.x + r.w, k.x + k.w)
                let iy1 = min(r.y + r.h, k.y + k.h)
                if ix1 > ix0 && iy1 > iy0 {
                    let inter = (ix1 - ix0) * (iy1 - iy0)
                    let areaR = max(1e-6, r.w * r.h)
                    let areaK = max(1e-6, k.w * k.h)
                    let iou = inter / (areaR + areaK - inter)
                    let contain = inter / min(areaR, areaK)
                    if iou >= 0.35 || contain >= 0.72 {
                        let ux0 = min(r.x, k.x)
                        let uy0 = min(r.y, k.y)
                        let ux1 = max(r.x + r.w, k.x + k.w)
                        let uy1 = max(r.y + r.h, k.y + k.h)
                        kept[i] = NormalizedRect(x: ux0, y: uy0, w: ux1 - ux0, h: uy1 - uy0)
                        mergedIntoExisting = true
                        break
                    }
                }
            }
            if !mergedIntoExisting {
                kept.append(r)
            }
        }

        // Snap each ANE box tightly to actual pixel content edges (matching RegionDetector's exact border tightness)
        let refined = kept.map { snapBoxToPixelEdges($0, rgba: rgba, width: sz, height: sz) }

        // Sort top-to-bottom, left-to-right (strict weak ordering)
        return sortBoxesReadingOrder(refined, xOf: \.x, yOf: \.y, hOf: \.h, rowFactor: 0.0, minRowTol: 0.05)
    }

    /// Snaps a coarse neural bounding box tightly onto the actual illustration pixel edges
    /// (same paper-luminance & chroma criteria and 0.002 margin as `RegionDetector`).
    private static func snapBoxToPixelEdges(_ box: NormalizedRect, rgba: [UInt8], width w: Int, height h: Int) -> NormalizedRect {
        guard w >= 32, h >= 32, rgba.count >= w * h * 4 else { return box }

        // Estimate paper luminance peak P (5-bin mode on 100..255, sampled every 2px)
        var hist = [Int](repeating: 0, count: 256)
        var y = 0
        while y < h {
            var idx = y * w * 4
            var x = 0
            while x < w {
                let lum = (Int(rgba[idx]) * 77 + Int(rgba[idx + 1]) * 150 + Int(rgba[idx + 2]) * 29) >> 8
                hist[lum] += 1
                x += 2; idx += 8
            }
            y += 2
        }
        var P = 255
        var bestM = -1
        for k in 100..<256 {
            var m = 0
            for j in -2...2 { m += hist[min(255, k + j)] }
            if m > bestM { bestM = m; P = k }
        }
        let thr = P - 22

        @inline(__always)
        func isContent(_ px: Int, _ py: Int) -> Bool {
            let idx = (py * w + px) * 4
            let r = Int(rgba[idx]), g = Int(rgba[idx + 1]), b = Int(rgba[idx + 2])
            let lum = (r * 77 + g * 150 + b * 29) >> 8
            if lum < thr { return true }
            let chroma = abs(r - g) + abs(g - b)
            return chroma > 40
        }

        var x0 = max(0, min(w - 2, Int((box.x * Double(w)).rounded(.down))))
        var y0 = max(0, min(h - 2, Int((box.y * Double(h)).rounded(.down))))
        var x1 = max(x0 + 1, min(w - 1, Int(((box.x + box.w) * Double(w)).rounded(.up))))
        var y1 = max(y0 + 1, min(h - 1, Int(((box.y + box.h) * Double(h)).rounded(.up))))

        let bw = x1 - x0 + 1
        let bh = y1 - y0 + 1
        let maxTrimX = max(2, min(bw / 6, w / 25))
        let maxTrimY = max(2, min(bh / 6, h / 25))
        let maxExpX = max(2, w / 60)
        let maxExpY = max(2, h / 60)

        func rowCount(_ py: Int, _ lx: Int, _ rx: Int) -> Int {
            var c = 0
            for px in lx...rx where isContent(px, py) { c += 1 }
            return c
        }
        func colCount(_ px: Int, _ ty: Int, _ by: Int) -> Int {
            var c = 0
            for py in ty...by where isContent(px, py) { c += 1 }
            return c
        }

        let needRow = max(2, bw / 60)
        let needCol = max(2, bh / 60)
        let denseRow = max(3, Int(Double(bw) * 0.12))
        let denseCol = max(3, Int(Double(bh) * 0.12))

        // 1. Trim loose paper whitespace inward (up to maxTrim)
        var t = 0
        while t < maxTrimY && y0 < y1 - 4 && rowCount(y0, x0, x1) < needRow { y0 += 1; t += 1 }
        t = 0
        while t < maxTrimY && y1 > y0 + 4 && rowCount(y1, x0, x1) < needRow { y1 -= 1; t += 1 }
        t = 0
        while t < maxTrimX && x0 < x1 - 4 && colCount(x0, y0, y1) < needCol { x0 += 1; t += 1 }
        t = 0
        while t < maxTrimX && x1 > x0 + 4 && colCount(x1, y0, y1) < needCol { x1 -= 1; t += 1 }

        // 2. If an edge still sits on dense illustration pixels, expand gently until hitting paper
        if rowCount(y0, x0, x1) >= denseRow {
            var e = 0
            while e < maxExpY && y0 > 0 && rowCount(y0 - 1, x0, x1) >= needRow { y0 -= 1; e += 1 }
        }
        if rowCount(y1, x0, x1) >= denseRow {
            var e = 0
            while e < maxExpY && y1 < h - 1 && rowCount(y1 + 1, x0, x1) >= needRow { y1 += 1; e += 1 }
        }
        if colCount(x0, y0, y1) >= denseCol {
            var e = 0
            while e < maxExpX && x0 > 0 && colCount(x0 - 1, y0, y1) >= needCol { x0 -= 1; e += 1 }
        }
        if colCount(x1, y0, y1) >= denseCol {
            var e = 0
            while e < maxExpX && x1 < w - 1 && colCount(x1 + 1, y0, y1) >= needCol { x1 += 1; e += 1 }
        }

        // Apply the exact same tight 0.2% margin as RegionDetector
        let pad = max(1, Int((Double(min(w, h)) * 0.002).rounded()))
        let fx0 = Double(max(0, x0 - pad)) / Double(w)
        let fy0 = Double(max(0, y0 - pad)) / Double(h)
        let fx1 = Double(min(w, x1 + pad + 1)) / Double(w)
        let fy1 = Double(min(h, y1 + pad + 1)) / Double(h)
        return NormalizedRect(x: fx0, y: fy0, w: max(0.01, fx1 - fx0), h: max(0.01, fy1 - fy0))
    }

    /// ANE document layout detection:
    /// Primarily runs the bundled `PP-DocLayoutV3` CoreML model on ANE/GPU for accurate figure/chart/seal detection,
    /// avoiding unnecessary fallback heuristic work when CoreML succeeds.
    static func detectImageRegionsANE(
        cgImage: CGImage,
        cRegions: @autoclosure () -> [NormalizedRect]
    ) -> [NormalizedRect] {
        if let docLayoutRegions = detectWithPPDocLayoutV3(cgImage: cgImage) {
            return docLayoutRegions
        }

        // Fallback if CoreML model is unavailable
        let fallback = cRegions()
        guard !fallback.isEmpty else { return [] }

        let textReq = VNRecognizeTextRequest()
        textReq.recognitionLevel = .fast
        textReq.usesLanguageCorrection = false
        textReq.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        configureCPUOnlyIfNeeded(textReq, cpuOnly: !HardwareAccel.shared.metalAvailable)

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([textReq])
        } catch {
            configureCPUOnlyIfNeeded(textReq, cpuOnly: true)
            do {
                try handler.perform([textReq])
            } catch {
                return fallback
            }
        }

        let textBoxes: [NormalizedRect] = (textReq.results ?? []).compactMap { obs in
            guard let cand = obs.topCandidates(1).first,
                  cand.confidence >= 0.45,
                  !cand.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let bb = obs.boundingBox
            return NormalizedRect(
                x: Double(bb.minX),
                y: 1.0 - Double(bb.maxY),
                w: Double(bb.width),
                h: Double(bb.height)
            )
        }

        func textCoverageRatio(of box: NormalizedRect) -> Double {
            let area = max(1e-6, box.w * box.h)
            var covered = 0.0
            for tb in textBoxes {
                let ix0 = max(box.x, tb.x)
                let iy0 = max(box.y, tb.y)
                let ix1 = min(box.x + box.w, tb.x + tb.w)
                let iy1 = min(box.y + box.h, tb.y + tb.h)
                if ix1 > ix0 && iy1 > iy0 {
                    covered += (ix1 - ix0) * (iy1 - iy0)
                }
            }
            return min(1.0, covered / area)
        }

        return fallback.filter { r in
            let area = r.w * r.h
            if area >= 0.12 { return true }
            return textCoverageRatio(of: r) < 0.78
        }
    }
}

extension ScanPipeline {
    struct OCRExportSummary {
        let outputPath: String
        let pageCount: Int
        let totalChars: Int
        let elapsedMs: Double
        let wasPartial: Bool
    }

    /// Exports Vision ANE OCR results for all (or selected `pageRange`) pages into a clean UTF-8 plain text file.
    static func exportOCRText(
        sourceURL: URL,
        outputURL: URL,
        pageRange: String = "",
        perPageOptions: [Int: ScanExportOptions] = [:],
        defaultOptions: ScanExportOptions = ScanExportOptions(),
        cancelToken: TaskCancelToken? = nil,
        progress: ((Int, Int, String) -> Void)? = nil
    ) throws -> OCRExportSummary {
        let t0 = DispatchTime.now().uptimeNanoseconds
        guard let probeDoc = CGPDFDocument(sourceURL as CFURL) else {
            throw NSError(domain: "LeafClearPDF", code: 60, userInfo: [NSLocalizedDescriptionKey: "无法打开源 PDF"])
        }
        let totalPages = probeDoc.numberOfPages
        guard totalPages > 0 else {
            throw NSError(domain: "LeafClearPDF", code: 61, userInfo: [NSLocalizedDescriptionKey: "PDF 没有页面"])
        }

        let targetPages = parsePageRange(pageRange, totalPages: totalPages)
        let count = targetPages.count
        var pageTexts = [String?](repeating: nil, count: count)

        let lock = NSLock()
        var nextIdx = 0
        var completed = 0
        let workerCount = max(1, min(min(ProcessInfo.processInfo.activeProcessorCount, 4), count))
        progress?(0, count, "正在启动 ANE 文字识别（\(workerCount) 线程，共 \(count) 页）…")

        let group = DispatchGroup()
        let queue = DispatchQueue(label: "com.local.LeafClearPDF.ocrtext", qos: .userInitiated, attributes: .concurrent)

        for _ in 0..<workerCount {
            group.enter()
            queue.async {
                defer { group.leave() }
                var workerDoc: CGPDFDocument? = CGPDFDocument(sourceURL as CFURL)
                var pagesOnDoc = 0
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
                    guard let docRef = workerDoc, let cgPage = docRef.page(at: targetPages[idx]) else { continue }
                    pagesOnDoc += 1

                    let pageNum = targetPages[idx]
                    let effOpts = perPageOptions[pageNum] ?? defaultOptions

                    autoreleasepool {
                        let (visW, visH) = visiblePageSize(cgPage: cgPage)
                        let targetScale = min(220.0 / 72.0, 2600.0 / max(1.0, max(visW, visH)))
                        let w = max(64, Int((visW * targetScale).rounded()))
                        let h = max(64, Int((visH * targetScale).rounded()))
                        let cs = CGColorSpaceCreateDeviceRGB()
                        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                        if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info) {
                            drawPDFPage(cgPage, into: ctx, pixelWidth: w, pixelHeight: h, crisp1Bit: false)
                            if var cgImg = ctx.makeImage() {
                                if let crop = effOpts.crop {
                                    let cx = max(0, min(w - 1, Int((crop.x * Double(w)).rounded())))
                                    let cy = max(0, min(h - 1, Int((crop.y * Double(h)).rounded())))
                                    let cw = max(16, min(w - cx, Int((crop.w * Double(w)).rounded())))
                                    let ch = max(16, min(h - cy, Int((crop.h * Double(h)).rounded())))
                                    if let cropped = cgImg.cropping(to: CGRect(x: cx, y: cy, width: cw, height: ch)) {
                                        cgImg = cropped
                                    }
                                }
                                let boxes = VisionIntelligence.recognizeText(cgImage: cgImg, accurate: true)
                                let formatted = VisionIntelligence.formatPageText(boxes)
                                lock.lock()
                                pageTexts[idx] = formatted
                                completed += 1
                                let done = completed
                                lock.unlock()
                                progress?(done, count, "第 \(pageNum) 页 OCR 完成 (\(done)/\(count))")
                            }
                        }
                    }
                }
                workerDoc = nil
            }
        }

        group.wait()
        let cancelled = (cancelToken?.isCancelled == true)

        var blocks: [String] = []
        var finishedPages = 0
        var totalChars = 0
        for idx in 0..<count {
            if let text = pageTexts[idx] {
                finishedPages += 1
                totalChars += text.count
                let header = "=== 第 \(targetPages[idx]) 页 ==="
                blocks.append(text.isEmpty ? "\(header)\n（本页未识别到文字）" : "\(header)\n\(text)")
            }
        }

        if cancelled && finishedPages == 0 {
            throw NSError(domain: "LeafClearPDF", code: 999, userInfo: [NSLocalizedDescriptionKey: "OCR 导出已取消"])
        }

        let actualOutputURL: URL
        if cancelled {
            let dir = outputURL.deletingLastPathComponent()
            let base = outputURL.deletingPathExtension().lastPathComponent
            actualOutputURL = dir.appendingPathComponent("\(base)_partial.txt")
        } else {
            actualOutputURL = outputURL
        }

        let finalContent = blocks.joined(separator: "\n\n") + "\n"
        try finalContent.write(to: actualOutputURL, atomically: true, encoding: .utf8)
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
        return OCRExportSummary(
            outputPath: actualOutputURL.path,
            pageCount: finishedPages,
            totalChars: totalChars,
            elapsedMs: elapsedMs,
            wasPartial: cancelled
        )
    }
}
