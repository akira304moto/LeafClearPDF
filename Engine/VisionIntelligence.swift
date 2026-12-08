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
/// 1. `PP-DocLayoutV4` CoreML FP16 model for document layout detection
///    (`image`, `chart`, `seal`, plus shaded callout boxes vs `text`/`title`/`caption`).
/// 2. Native macOS Vision `VNRecognizeTextRequest` for CJK + English OCR (PDF invisible text layer & TXT export).
enum VisionIntelligence {
    private static let modelLock = NSLock()
    private static let predictionLock = NSLock()
    private static var cachedLayoutModel: MLModel?
    private static var didAttemptLoadModel = false

    // PP-DocLayoutV4 25-class visual/graphic indices to protect as image regions in mixed-layout mode:
    // 3: chart, 14: image, 20: seal (excludes header_image/footer_image decorative marks)
    private static let graphicClassIDs: Set<Int> = [3, 14, 20]

    private static let byteToFloat16LUT: [Float16] = (0..<256).map { Float16(Float($0) / 255.0) }
    private static let byteToFloat32LUT: [Float] = (0..<256).map { Float($0) / 255.0 }
    private static let ocrCIContext = CIContext(options: [.useSoftwareRenderer: false])

    private static func projectRootURL() -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    private static func layoutModelCandidates() -> [URL] {
        let root = projectRootURL()
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let raw: [URL?] = [
            ModelManager.layoutModelURL,
            Bundle.main.url(forResource: "PPDocLayoutV4", withExtension: "mlmodelc"),
            Bundle.main.url(forResource: "PPDocLayoutV4", withExtension: "mlpackage"),
            root.appendingPathComponent("App/Models/PPDocLayoutV4.mlmodelc"),
            root.appendingPathComponent("App/Models/PPDocLayoutV4.mlpackage"),
            cwd.appendingPathComponent("App/Models/PPDocLayoutV4.mlmodelc"),
            cwd.appendingPathComponent("App/Models/PPDocLayoutV4.mlpackage")
        ]
        return raw.compactMap { $0 }
    }

    /// Returns the URL of the available PP-DocLayoutV4 model if installed and valid.
    static var activeLayoutModelURL: URL? {
        for candidate in layoutModelCandidates() {
            let ext = candidate.pathExtension.lowercased()
            if ext == "mlpackage" {
                if ModelManager.isValidMLPackageDirectory(candidate) { return candidate }
            } else if ModelManager.isValidModelDirectory(candidate) {
                return candidate
            }
        }
        return nil
    }

    /// Human-readable version label of the active layout model (`PP-DocLayoutV4`).
    static var activeLayoutModelLabel: String? {
        guard activeLayoutModelURL != nil else { return nil }
        return "PP-DocLayoutV4"
    }

    private static func compiledCacheURL(for packageURL: URL) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let baseDir = caches.appendingPathComponent("LeafClearPDF/CompiledModels", isDirectory: true)
        let attrs = try? FileManager.default.attributesOfItem(atPath: packageURL.appendingPathComponent("Manifest.json").path)
        let mtime = Int((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
        let stem = packageURL.deletingPathExtension().lastPathComponent
        return baseDir.appendingPathComponent("\(stem)_\(mtime).mlmodelc", isDirectory: true)
    }

    private static func loadLayoutModel() -> MLModel? {
        modelLock.lock()
        defer { modelLock.unlock() }
        if didAttemptLoadModel { return cachedLayoutModel }
        didAttemptLoadModel = true

        let fm = FileManager.default
        for candidate in layoutModelCandidates() {
            let isPackage = candidate.pathExtension.lowercased() == "mlpackage"
            let valid = isPackage
                ? ModelManager.isValidMLPackageDirectory(candidate)
                : ModelManager.isValidModelDirectory(candidate)
            guard valid else { continue }
            do {
                let modelURL: URL
                if isPackage {
                    let cachedURL = compiledCacheURL(for: candidate)
                    if ModelManager.isValidModelDirectory(cachedURL) {
                        modelURL = cachedURL
                    } else {
                        let compiled = try MLModel.compileModel(at: candidate)
                        try? fm.createDirectory(at: cachedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                        if fm.fileExists(atPath: cachedURL.path) {
                            _ = try? fm.replaceItemAt(cachedURL, withItemAt: compiled)
                            try? fm.removeItem(at: compiled)
                        } else {
                            do {
                                try fm.moveItem(at: compiled, to: cachedURL)
                            } catch {
                                try? fm.removeItem(at: compiled)
                                throw error
                            }
                        }
                        modelURL = ModelManager.isValidModelDirectory(cachedURL) ? cachedURL : compiled
                    }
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

    /// Clears cached CoreML model so newly downloaded or removed models take effect immediately.
    static func reloadLayoutModel() {
        modelLock.lock()
        cachedLayoutModel = nil
        didAttemptLoadModel = false
        modelLock.unlock()
    }

    /// Pre-loads the PP-DocLayoutV4 CoreML model on a background queue at app launch if installed.
    static func warmUpInBackground() {
        guard isDocLayoutModelAvailable else { return }
        DispatchQueue.global(qos: .utility).async {
            _ = loadLayoutModel()
        }
    }

    static var isDocLayoutModelAvailable: Bool {
        activeLayoutModelURL != nil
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

    /// Runs PP-DocLayoutV4 CoreML on ANE/GPU from a `CGImage` by resampling once to `800×800` RGBA.
    private static func detectWithPPDocLayout(cgImage: CGImage, scoreThreshold: Float = 0.50) -> [NormalizedRect]? {
        guard loadLayoutModel() != nil else { return nil }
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
        return detectWithPPDocLayout(rgba800: rgba, scoreThreshold: scoreThreshold)
    }

    /// Runs PP-DocLayoutV4 CoreML on ANE/GPU directly from an `800×800` `[UInt8]` RGBA (`noneSkipLast`) buffer.
    /// Post-processing: 1) class & min-size filter, 2) text-blocker edge clip, 3) pixel edge snap, 4) NMS dedup.
    private static func detectWithPPDocLayout(rgba800 rgba: [UInt8], scoreThreshold: Float = 0.50) -> [NormalizedRect]? {
        let sz = 800
        guard rgba.count >= sz * sz * 4, let model = loadLayoutModel() else { return nil }

        let preferredType = model.modelDescription.inputDescriptionsByName["pixel_values"]?.multiArrayConstraint?.dataType ?? .float32
        let arrType: MLMultiArrayDataType = (preferredType == .float16) ? .float16 : .float32
        guard let arr = try? MLMultiArray(shape: [1, 3, 800, 800], dataType: arrType) else { return nil }
        let inStrides = arr.strides.map(\.intValue)
        let chStride = inStrides.count >= 2 ? inStrides[1] : (sz * sz)
        let rowStride = inStrides.count >= 3 ? inStrides[2] : sz
        let colStride = inStrides.count >= 4 ? inStrides[3] : 1
        let plane = sz * sz

        rgba.withUnsafeBufferPointer { rgbaBuf in
            guard let src = rgbaBuf.baseAddress else { return }
            arr.withUnsafeMutableBytes { rawBuf, _ in
                guard let base = rawBuf.baseAddress else { return }
                let minElems = chStride * 2 + (sz - 1) * rowStride + (sz - 1) * colStride + 1
                if arr.dataType == .float16 {
                    guard rawBuf.count >= minElems * MemoryLayout<Float16>.stride else { return }
                    let ptr = base.bindMemory(to: Float16.self, capacity: rawBuf.count / MemoryLayout<Float16>.stride)
                    byteToFloat16LUT.withUnsafeBufferPointer { lutBuf in
                        guard let lut = lutBuf.baseAddress else { return }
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
                } else if arr.dataType == .float32 {
                    guard rawBuf.count >= minElems * MemoryLayout<Float>.stride else { return }
                    let ptr = base.bindMemory(to: Float.self, capacity: rawBuf.count / MemoryLayout<Float>.stride)
                    byteToFloat32LUT.withUnsafeBufferPointer { lutBuf in
                        guard let lut = lutBuf.baseAddress else { return }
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
                }
            }
        }

        guard let input = try? MLDictionaryFeatureProvider(dictionary: ["pixel_values": MLFeatureValue(multiArray: arr)]) else {
            return nil
        }

        predictionLock.lock()
        let predictionOut = try? model.prediction(from: input)
        predictionLock.unlock()

        guard let out = predictionOut,
              let logits = out.featureValue(for: "logits")?.multiArrayValue,
              let boxes = out.featureValue(for: "pred_boxes")?.multiArrayValue else {
            return nil
        }

        let numQueries = logits.shape.count >= 2 ? logits.shape[1].intValue : 300
        let numClasses = logits.shape.count >= 3 ? logits.shape[2].intValue : 25
        guard numQueries > 0 && numClasses > 0 else { return nil }

        // PP-DocLayoutV4 25-class taxonomy:
        //   Graphic: 3 (chart), 14 (image), 20 (seal)
        //   Shaded-callout-capable classes: 0 (abstract), 2 (aside_text), 4 (content),
        //     17 (paragraph_title), 21 (table), 22 (text)
        //   Text/caption blockers: 0 (abstract), 2 (aside_text), 4 (content), 6 (doc_title),
        //     7 (figure_title), 8 (footer), 10 (footnote), 12 (header), 17 (paragraph_title),
        //     18 (reference), 19 (reference_content), 22 (text), 23 (vertical_text), 24 (vision_footnote)
        let textBlockerIDs: Set<Int> = [0, 2, 4, 6, 7, 8, 10, 12, 17, 18, 19, 22, 23, 24]
        let shadedCandidateIDs: Set<Int> = [0, 2, 4, 17, 21, 22]

        // Estimate paper luminance peak P (5-bin mode on 100..255, sampled every 2px)
        var hist = [Int](repeating: 0, count: 256)
        var pySample = 0
        while pySample < sz {
            var idx = pySample * sz * 4
            var pxSample = 0
            while pxSample < sz {
                let lum = (Int(rgba[idx]) * 77 + Int(rgba[idx + 1]) * 150 + Int(rgba[idx + 2]) * 29) >> 8
                hist[lum] += 1
                pxSample += 2; idx += 8
            }
            pySample += 2
        }
        var paperPeak = 255
        var bestMode = -1
        for k in 100..<256 {
            var m = 0
            for j in -2...2 { m += hist[min(255, k + j)] }
            if m > bestMode { bestMode = m; paperPeak = k }
        }

        // Checks whether a box sits on a genuinely shaded / tinted background (e.g., gray/colored callout card
        // or shaded table) rather than white paper text, matching RegionDetector's shaded-box protection.
        func isShadedBackground(_ rect: NormalizedRect) -> Bool {
            let x0 = max(0, min(sz - 1, Int((rect.x * Double(sz)).rounded(.down))))
            let y0 = max(0, min(sz - 1, Int((rect.y * Double(sz)).rounded(.down))))
            let x1 = max(x0 + 1, min(sz, Int(((rect.x + rect.w) * Double(sz)).rounded(.up))))
            let y1 = max(y0 + 1, min(sz, Int(((rect.y + rect.h) * Double(sz)).rounded(.up))))
            let shadeThr = paperPeak - 16
            var shaded = 0
            var total = 0
            let step = max(1, min(3, min(x1 - x0, y1 - y0) / 12))
            var py = y0
            while py < y1 {
                var px = x0
                while px < x1 {
                    let idx = (py * sz + px) * 4
                    let r = Int(rgba[idx]), g = Int(rgba[idx + 1]), b = Int(rgba[idx + 2])
                    let lum = (r * 77 + g * 150 + b * 29) >> 8
                    let chroma = abs(r - g) + abs(g - b)
                    if lum < shadeThr || chroma > 35 { shaded += 1 }
                    total += 1
                    px += step
                }
                py += step
            }
            return total > 0 && Double(shaded) / Double(total) >= 0.55
        }

        // Safely read ANE/IOSurface-backed MLMultiArrays via withUnsafeBytes (never raw dataPointer)
        var detections: [(rect: NormalizedRect, score: Float, isShaded: Bool)] = []
        var textBlockers: [NormalizedRect] = []

        logits.withUnsafeBytes { lRaw in
            boxes.withUnsafeBytes { bRaw in
                guard let lBase = lRaw.baseAddress, let bBase = bRaw.baseAddress else { return }
                let lStrides = logits.strides.map(\.intValue)
                let lsQ = lStrides.count >= 2 ? lStrides[1] : numClasses
                let lsC = lStrides.count >= 3 ? lStrides[2] : 1
                let bStrides = boxes.strides.map(\.intValue)
                let bsQ = bStrides.count >= 2 ? bStrides[1] : 4
                let bsC = bStrides.count >= 3 ? bStrides[2] : 1

                let lType = logits.dataType
                let bType = boxes.dataType
                let lMaxElems: Int = {
                    switch lType {
                    case .float16: return lRaw.count / MemoryLayout<Float16>.stride
                    case .float32: return lRaw.count / MemoryLayout<Float>.stride
                    case .double:  return lRaw.count / MemoryLayout<Double>.stride
                    default:       return 0
                    }
                }()
                let bMaxElems: Int = {
                    switch bType {
                    case .float16: return bRaw.count / MemoryLayout<Float16>.stride
                    case .float32: return bRaw.count / MemoryLayout<Float>.stride
                    case .double:  return bRaw.count / MemoryLayout<Double>.stride
                    default:       return 0
                    }
                }()
                guard lMaxElems > 0 && bMaxElems > 0 else { return }

                let lF16 = (lType == .float16) ? lBase.bindMemory(to: Float16.self, capacity: lMaxElems) : nil
                let lF32 = (lType == .float32) ? lBase.bindMemory(to: Float.self, capacity: lMaxElems) : nil
                let lF64 = (lType == .double)  ? lBase.bindMemory(to: Double.self, capacity: lMaxElems) : nil
                let bF16 = (bType == .float16) ? bBase.bindMemory(to: Float16.self, capacity: bMaxElems) : nil
                let bF32 = (bType == .float32) ? bBase.bindMemory(to: Float.self, capacity: bMaxElems) : nil
                let bF64 = (bType == .double)  ? bBase.bindMemory(to: Double.self, capacity: bMaxElems) : nil

                @inline(__always)
                func readLogit(_ idx: Int) -> Float {
                    guard idx >= 0 && idx < lMaxElems else { return -1e9 }
                    if let p = lF16 { return Float(p[idx]) }
                    if let p = lF32 { return p[idx] }
                    if let p = lF64 { return Float(p[idx]) }
                    return -1e9
                }

                @inline(__always)
                func readBox(_ idx: Int) -> Double {
                    guard idx >= 0 && idx < bMaxElems else { return 0.0 }
                    if let p = bF16 { return Double(Float(p[idx])) }
                    if let p = bF32 { return Double(p[idx]) }
                    if let p = bF64 { return p[idx] }
                    return 0.0
                }

                for q in 0..<numQueries {
                    var bestC = 0
                    var bestLogit: Float = -1e9
                    let row = q * lsQ
                    for c in 0..<numClasses {
                        let v = readLogit(row + c * lsC)
                        if v > bestLogit {
                            bestLogit = v
                            bestC = c
                        }
                    }
                    let prob = 1.0 / (1.0 + exp(-bestLogit))
                    let bRow = q * bsQ
                    let cx = readBox(bRow)
                    let cy = readBox(bRow + bsC)
                    let bw = readBox(bRow + 2 * bsC)
                    let bh = readBox(bRow + 3 * bsC)

                    let x0 = max(0.0, min(1.0, cx - bw * 0.5))
                    let y0 = max(0.0, min(1.0, cy - bh * 0.5))
                    let x1 = max(0.0, min(1.0, cx + bw * 0.5))
                    let y1 = max(0.0, min(1.0, cy + bh * 0.5))
                    let rw = x1 - x0
                    let rh = y1 - y0
                    let rect = NormalizedRect(x: x0, y: y0, w: rw, h: rh)

                    if shadedCandidateIDs.contains(bestC) && prob >= 0.45 && rw >= 0.05 && rh >= 0.015 {
                        if isShadedBackground(rect) {
                            detections.append((rect, prob, true))
                            continue
                        }
                    }

                    if textBlockerIDs.contains(bestC) && prob >= 0.45 && rw >= 0.02 && rh >= 0.01 {
                        textBlockers.append(rect)
                        continue
                    }

                    guard graphicClassIDs.contains(bestC) && prob >= scoreThreshold else { continue }
                    guard rw >= 0.025 && rh >= 0.025 && (rw * rh) >= 0.0015 else { continue }
                    detections.append((rect, prob, false))
                }
            }
        }

        // 1. Snap/expand shaded callout boxes to their full background card boundary, and clip/snap graphic boxes
        detections.sort { $0.score > $1.score }
        var refinedCandidates: [(rect: NormalizedRect, isShaded: Bool)] = []
        refinedCandidates.reserveCapacity(detections.count)
        for det in detections {
            if det.isShaded {
                let snapped = snapBoxToPixelEdges(
                    det.rect,
                    rgba: rgba,
                    width: sz,
                    height: sz,
                    paperPeak: paperPeak,
                    textBlockers: textBlockers,
                    shadedExpand: true
                )
                if snapped.w >= 0.05 && snapped.h >= 0.02 && (snapped.w * snapped.h) >= 0.002 {
                    refinedCandidates.append((snapped, true))
                }
            } else {
                let clipped = clipBoxAgainstTextBlockers(det.rect, textBlockers: textBlockers)
                let snapped = snapBoxToPixelEdges(
                    clipped,
                    rgba: rgba,
                    width: sz,
                    height: sz,
                    paperPeak: paperPeak,
                    textBlockers: textBlockers,
                    shadedExpand: false
                )
                refinedCandidates.append((snapped, false))
            }
        }

        // 2. Deduplicate overlapping/contained regions (and merge overlapping/touching shaded sub-blocks in one card)
        var kept: [(rect: NormalizedRect, isShaded: Bool)] = []
        for cand in refinedCandidates {
            var r = cand.rect
            var rShaded = cand.isShaded
            var merged = true
            while merged {
                merged = false
                for i in 0..<kept.count {
                    let k = kept[i].rect
                    let bothShaded = rShaded && kept[i].isShaded
                    let pad = bothShaded ? 0.008 : 0.0
                    let ix0 = max(r.x - pad, k.x)
                    let iy0 = max(r.y - pad, k.y)
                    let ix1 = min(r.x + r.w + pad, k.x + k.w)
                    let iy1 = min(r.y + r.h + pad, k.y + k.h)
                    if ix1 > ix0 && iy1 > iy0 {
                        let inter = (ix1 - ix0) * (iy1 - iy0)
                        let areaR = max(1e-6, r.w * r.h)
                        let areaK = max(1e-6, k.w * k.h)
                        let iou = inter / (areaR + areaK - inter)
                        let contain = inter / min(areaR, areaK)
                        if bothShaded || iou >= 0.35 || contain >= 0.72 {
                            let ux0 = min(r.x, k.x)
                            let uy0 = min(r.y, k.y)
                            let ux1 = max(r.x + r.w, k.x + k.w)
                            let uy1 = max(r.y + r.h, k.y + k.h)
                            r = NormalizedRect(x: ux0, y: uy0, w: ux1 - ux0, h: uy1 - uy0)
                            rShaded = rShaded && kept[i].isShaded
                            kept.remove(at: i)
                            merged = true
                            break
                        }
                    }
                }
            }
            kept.append((r, rShaded))
        }

        // Sort top-to-bottom, left-to-right (strict weak ordering)
        return sortBoxesReadingOrder(kept.map(\.rect), xOf: \.x, yOf: \.y, hOf: \.h, rowFactor: 0.0, minRowTol: 0.05)
    }

    /// Trims a graphic box's top or bottom edge if ANE FP16 quantization causes it to encroach onto an adjacent
    /// caption or body text block sitting outside the figure (while leaving internal chart labels untouched).
    private static func clipBoxAgainstTextBlockers(_ box: NormalizedRect, textBlockers: [NormalizedRect]) -> NormalizedRect {
        guard !textBlockers.isEmpty else { return box }
        var topY = box.y
        var botY = box.y + box.h
        let origTop = topY
        let origBot = botY
        let origH = max(0.02, box.h)

        for tb in textBlockers {
            let ox0 = max(box.x, tb.x)
            let ox1 = min(box.x + box.w, tb.x + tb.w)
            guard ox1 > ox0 else { continue }
            let overlapRatioX = (ox1 - ox0) / max(1e-6, min(box.w, tb.w))
            guard overlapRatioX >= 0.25 else { continue }

            let tbTop = tb.y
            let tbBot = tb.y + tb.h

            // Bottom edge encroaches downward into a caption/text block below the figure
            if tbTop < botY && tbBot > origBot - 0.015 && tbTop > origTop + origH * 0.72 {
                botY = min(botY, max(origTop + 0.02, tbTop - 0.002))
            }
            // Top edge encroaches upward into a caption/text block above the figure
            if tbBot > topY && tbTop < origTop + 0.015 && tbBot < origBot - origH * 0.72 {
                topY = max(topY, min(origBot - 0.02, tbBot + 0.002))
            }
        }
        guard botY - topY >= 0.025 else { return box }
        return NormalizedRect(x: box.x, y: topY, w: box.w, h: botY - topY)
    }

    /// Snaps a coarse neural bounding box tightly onto the actual illustration or shaded-card pixel edges
    /// (same paper-luminance & chroma criteria and 0.002 margin as `RegionDetector`).
    static func snapBoxToPixelEdges(
        _ box: NormalizedRect,
        rgba: [UInt8],
        width w: Int,
        height h: Int,
        paperPeak P: Int,
        textBlockers: [NormalizedRect] = [],
        shadedExpand: Bool = false
    ) -> NormalizedRect {
        guard w >= 32, h >= 32, rgba.count >= w * h * 4 else { return box }
        let thr = shadedExpand ? (P - 16) : (P - 22)
        let chromaThr = shadedExpand ? 35 : 40

        @inline(__always)
        func isContent(_ px: Int, _ py: Int) -> Bool {
            let idx = (py * w + px) * 4
            let r = Int(rgba[idx]), g = Int(rgba[idx + 1]), b = Int(rgba[idx + 2])
            let lum = (r * 77 + g * 150 + b * 29) >> 8
            if lum < thr { return true }
            let chroma = abs(r - g) + abs(g - b)
            return chroma > chromaThr
        }

        var x0 = max(0, min(w - 2, Int((box.x * Double(w)).rounded(.down))))
        var y0 = max(0, min(h - 2, Int((box.y * Double(h)).rounded(.down))))
        var x1 = max(x0 + 1, min(w - 1, Int(((box.x + box.w) * Double(w)).rounded(.up)) - 1))
        var y1 = max(y0 + 1, min(h - 1, Int(((box.y + box.h) * Double(h)).rounded(.up)) - 1))

        // Hard vertical bounds from adjacent text/caption blockers so outward expansion never crosses text
        var minAllowedY0 = 0
        var maxAllowedY1 = h - 1
        for tb in textBlockers {
            let ox0 = max(box.x, tb.x)
            let ox1 = min(box.x + box.w, tb.x + tb.w)
            guard ox1 > ox0, (ox1 - ox0) / max(1e-6, min(box.w, tb.w)) >= 0.25 else { continue }
            let tbTopPx = Int((tb.y * Double(h)).rounded(.down))
            let tbBotPx = Int(((tb.y + tb.h) * Double(h)).rounded(.up))
            if tbBotPx <= y0 + 2 {
                minAllowedY0 = max(minAllowedY0, min(y0, tbBotPx + 1))
            }
            if tbTopPx >= y1 - 2 {
                maxAllowedY1 = min(maxAllowedY1, max(y1, tbTopPx - 1))
            }
        }

        let bw = x1 - x0 + 1
        let bh = y1 - y0 + 1
        let maxExpX = shadedExpand ? max(8, w / 5) : max(2, w / 45)
        let maxExpY = shadedExpand ? max(8, h / 5) : max(2, h / 45)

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

        let needRow = shadedExpand ? max(3, Int(Double(bw) * 0.15)) : max(2, bw / 60)
        let needCol = shadedExpand ? max(3, Int(Double(bh) * 0.15)) : max(2, bh / 60)
        let denseRow = shadedExpand ? max(3, Int(Double(bw) * 0.25)) : max(3, Int(Double(bw) * 0.12))
        let denseCol = shadedExpand ? max(3, Int(Double(bh) * 0.25)) : max(3, Int(Double(bh) * 0.12))
        let shrinkNeedRow = max(2, bw / 100)
        let shrinkNeedCol = max(2, bh / 100)
        let maxShrinkX = max(2, min(bw / 4, w / 12))
        let maxShrinkY = max(2, min(bh / 4, h / 12))
        let gapBridge = shadedExpand ? 3 : 0

        var adjTop = false, adjBot = false, adjLeft = false, adjRight = false
        var expTop = false, expBot = false, expLeft = false, expRight = false
        // Expand gently outward if an edge sits on dense illustration/shaded pixels;
        // shrink inward if an edge sits on empty white paper so no white border remains outside the figure.
        if rowCount(y0, x0, x1) >= denseRow {
            expTop = true; adjTop = true
            var e = 0; var whiteRun = 0
            while e < maxExpY && y0 > minAllowedY0 {
                if rowCount(y0 - 1, x0, x1) >= needRow { y0 -= 1; e += 1; whiteRun = 0 }
                else if whiteRun < gapBridge && y0 - 1 > minAllowedY0 { y0 -= 1; e += 1; whiteRun += 1 }
                else { y0 += whiteRun; whiteRun = 0; break }
            }
            if whiteRun > 0 { y0 += whiteRun }
        } else {
            var s = 0
            while s < maxShrinkY && y0 + 1 < y1 && rowCount(y0, x0, x1) < shrinkNeedRow {
                y0 += 1; s += 1; adjTop = true
            }
        }
        if rowCount(y1, x0, x1) >= denseRow {
            expBot = true; adjBot = true
            var e = 0; var whiteRun = 0
            while e < maxExpY && y1 < maxAllowedY1 {
                if rowCount(y1 + 1, x0, x1) >= needRow { y1 += 1; e += 1; whiteRun = 0 }
                else if whiteRun < gapBridge && y1 + 1 < maxAllowedY1 { y1 += 1; e += 1; whiteRun += 1 }
                else { y1 -= whiteRun; whiteRun = 0; break }
            }
            if whiteRun > 0 { y1 -= whiteRun }
        } else {
            var s = 0
            while s < maxShrinkY && y1 - 1 > y0 && rowCount(y1, x0, x1) < shrinkNeedRow {
                y1 -= 1; s += 1; adjBot = true
            }
        }
        if colCount(x0, y0, y1) >= denseCol {
            expLeft = true; adjLeft = true
            var e = 0; var whiteRun = 0
            while e < maxExpX && x0 > 0 {
                if colCount(x0 - 1, y0, y1) >= needCol { x0 -= 1; e += 1; whiteRun = 0 }
                else if whiteRun < gapBridge && x0 - 1 > 0 { x0 -= 1; e += 1; whiteRun += 1 }
                else { x0 += whiteRun; whiteRun = 0; break }
            }
            if whiteRun > 0 { x0 += whiteRun }
        } else {
            var s = 0
            while s < maxShrinkX && x0 + 1 < x1 && colCount(x0, y0, y1) < shrinkNeedCol {
                x0 += 1; s += 1; adjLeft = true
            }
        }
        if colCount(x1, y0, y1) >= denseCol {
            expRight = true; adjRight = true
            var e = 0; var whiteRun = 0
            while e < maxExpX && x1 < w - 1 {
                if colCount(x1 + 1, y0, y1) >= needCol { x1 += 1; e += 1; whiteRun = 0 }
                else if whiteRun < gapBridge && x1 + 1 < w - 1 { x1 += 1; e += 1; whiteRun += 1 }
                else { x1 -= whiteRun; whiteRun = 0; break }
            }
            if whiteRun > 0 { x1 -= whiteRun }
        } else {
            var s = 0
            while s < maxShrinkX && x1 - 1 > x0 && colCount(x1, y0, y1) < shrinkNeedCol {
                x1 -= 1; s += 1; adjRight = true
            }
        }

        let expPad = 1
        let fx0 = adjLeft  ? Double(max(0, x0 - (expLeft ? expPad : 0))) / Double(w) : box.x
        let fy0 = adjTop   ? Double(max(minAllowedY0, y0 - (expTop ? expPad : 0))) / Double(h) : box.y
        let fx1 = adjRight ? Double(min(w, x1 + (expRight ? expPad : 0) + 1)) / Double(w) : (box.x + box.w)
        let fy1 = adjBot   ? Double(min(maxAllowedY1 + 1, y1 + (expBot ? expPad : 0) + 1)) / Double(h) : (box.y + box.h)
        return NormalizedRect(x: fx0, y: fy0, w: max(0.01, fx1 - fx0), h: max(0.01, fy1 - fy0))
    }

    /// Direct ANE layout detection from a pre-rasterized `800×800` RGBA buffer (skips 2400px intermediate buffer).
    /// Returns `nil` if the `PP-DocLayoutV4` CoreML model is unavailable.
    static func detectImageRegionsANE(rgba800: [UInt8]) -> [NormalizedRect]? {
        detectWithPPDocLayout(rgba800: rgba800)
    }

    /// ANE document layout detection:
    /// Primarily runs the `PP-DocLayoutV4` CoreML model on ANE/GPU for accurate figure/chart/seal detection,
    /// avoiding unnecessary fallback heuristic work when CoreML succeeds.
    static func detectImageRegionsANE(
        cgImage: CGImage,
        cRegions: @autoclosure () -> [NormalizedRect]
    ) -> [NormalizedRect] {
        if let docLayoutRegions = detectWithPPDocLayout(cgImage: cgImage) {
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
                        let needsRotate = effOpts.autoRotate || abs(effOpts.manualAngle) > 0.02
                        var ocrCGImg: CGImage?
                        if needsRotate {
                            var rgba = [UInt32](repeating: 0xFFFFFFFF, count: w * h)
                            let drew = rgba.withUnsafeMutableBytes { buf -> Bool in
                                guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info) else { return false }
                                drawPDFPage(cgPage, into: ctx, pixelWidth: w, pixelHeight: h, crisp1Bit: false)
                                return true
                            }
                            if drew {
                                var angle = Float(effOpts.manualAngle)
                                if effOpts.autoRotate {
                                    var gray = [UInt8](repeating: 255, count: w * h)
                                    rgba.withUnsafeBufferPointer { s in
                                        gray.withUnsafeMutableBufferPointer { d in
                                            lc_gray_rgba(s.baseAddress, d.baseAddress, Int32(w * h))
                                        }
                                    }
                                    angle += gray.withUnsafeBufferPointer { lc_estimate_skew($0.baseAddress, Int32(w), Int32(h)) }
                                }
                                if abs(angle) > 0.02 {
                                    var rotated = [UInt32](repeating: 0xFFFFFFFF, count: w * h)
                                    rgba.withUnsafeBufferPointer { s in
                                        rotated.withUnsafeMutableBufferPointer { d in
                                            lc_rotate_rgba(s.baseAddress, d.baseAddress, Int32(w), Int32(h), angle, 0xFFFFFFFF)
                                        }
                                    }
                                    rgba = rotated
                                }
                                ocrCGImg = makeRGBACGImage(rgba: rgba, width: w, height: h)
                            }
                        } else if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info) {
                            drawPDFPage(cgPage, into: ctx, pixelWidth: w, pixelHeight: h, crisp1Bit: false)
                            ocrCGImg = ctx.makeImage()
                        }

                        if var cgImg = ocrCGImg {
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
