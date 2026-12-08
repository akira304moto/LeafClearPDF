import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

struct ExtractedImageItem: Codable {
    let name: String
    let path: String
    let format: String
    let width: Int
    let height: Int
    let bytes: Int
    let isMono: Bool
}

struct ImageExtractResult: Codable {
    let totalExtracted: Int
    let skippedSmall: Int
    let jpegCount: Int
    let jp2Count: Int
    let pngCount: Int
    let monoCount: Int
    let outputDir: String
    let elapsedMs: Double
    let wasCancelled: Bool
    let items: [ExtractedImageItem]
}

enum ImageExtractor {
    private struct IndexedPalette {
        let baseComponents: Int // 1 (Gray), 3 (RGB), 4 (CMYK)
        let hival: Int
        let lookup: Data
    }

    private struct RawPNGJob {
        let index: Int
        let fname: String
        let outURL: URL
        let data: Data
        let width: Int
        let height: Int
        let bpc: Int
        let csName: String
        let palette: IndexedPalette?
        let invert1Bit: Bool
        let isImageMask: Bool
        let is1BitMono: Bool
    }

    static func extract(
        from pdfURL: URL,
        to outputDir: URL,
        minSize: Int = 100,
        cancelCheck: (() -> Bool)? = nil,
        progress: ((Int, Int, String) -> Void)? = nil
    ) throws -> ImageExtractResult {
        let t0 = DispatchTime.now().uptimeNanoseconds
        guard let doc = CGPDFDocument(pdfURL as CFURL) else {
            throw NSError(domain: "LeafClearPDF", code: 40, userInfo: [NSLocalizedDescriptionKey: "无法打开 PDF 文件"])
        }
        let pageCount = doc.numberOfPages
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        var skippedSmall = 0
        var wasCancelled = false
        var seenStreams = Set<UInt>()

        // Stream raw/1-bit PNG encodings onto bounded worker threads immediately so large books
        // never hold hundreds of uncompressed raw buffers in RAM while keeping deterministic order.
        let resultsLock = NSLock()
        var orderedResults: [ExtractedImageItem?] = []
        let maxWorkers = max(1, min(ProcessInfo.processInfo.activeProcessorCount, 8))
        let pngSem = DispatchSemaphore(value: maxWorkers)
        let pngGroup = DispatchGroup()
        let pngQueue = DispatchQueue(label: "com.local.LeafClearPDF.pngextract", qos: .userInitiated, attributes: .concurrent)

        for pageIdx in 1...max(1, pageCount) {
            if cancelCheck?() == true {
                if orderedResults.isEmpty {
                    pngGroup.wait()
                    throw NSError(domain: "LeafClearPDF", code: 999, userInfo: [NSLocalizedDescriptionKey: "已取消提取"])
                }
                wasCancelled = true
                break
            }
            progress?(pageIdx, pageCount, "正在扫描第 \(pageIdx)/\(pageCount) 页…")
            autoreleasepool {
                guard let page = doc.page(at: pageIdx),
                      let pageDict = page.dictionary else { return }

                var imgIndexOnPage = 0

                func extractImageStream(_ stream: CGPDFStreamRef, forcedMask: Bool = false) {
                    if cancelCheck?() == true {
                        wasCancelled = true
                        return
                    }
                    let ptrKey = unsafeBitCast(stream, to: UInt.self)
                    if seenStreams.contains(ptrKey) { return }
                    seenStreams.insert(ptrKey)

                    guard let sDict = CGPDFStreamGetDictionary(stream) else { return }

                    var wInt: CGPDFInteger = 0
                    var hInt: CGPDFInteger = 0
                    CGPDFDictionaryGetInteger(sDict, "Width", &wInt)
                    CGPDFDictionaryGetInteger(sDict, "Height", &hInt)
                    guard wInt > 0, hInt > 0 else { return }

                    var isMaskFlag: CGPDFBoolean = 0
                    let isImageMask = forcedMask || (CGPDFDictionaryGetBoolean(sDict, "ImageMask", &isMaskFlag) && isMaskFlag != 0)
                    var bpcInt: CGPDFInteger = isImageMask ? 1 : 8
                    CGPDFDictionaryGetInteger(sDict, "BitsPerComponent", &bpcInt)
                    let bpc = isImageMask ? 1 : max(1, Int(bpcInt))
                    let is1BitMono = isImageMask || bpc == 1

                    if minSize > 0 && min(wInt, hInt) < minSize {
                        skippedSmall += 1
                    } else {
                        var format = CGPDFDataFormat.raw
                        if let cfData = CGPDFStreamCopyData(stream, &format) {
                            let data = cfData as Data
                            imgIndexOnPage += 1
                            let baseName = String(format: "p%04d_img%02d_%dx%d", pageIdx, imgIndexOnPage, Int(wInt), Int(hInt))

                            switch format {
                            case .jpegEncoded:
                                let fname = "\(baseName).jpg"
                                let outURL = outputDir.appendingPathComponent(fname)
                                if (try? data.write(to: outURL)) != nil {
                                    resultsLock.lock()
                                    orderedResults.append(ExtractedImageItem(name: fname, path: outURL.path, format: "JPG", width: Int(wInt), height: Int(hInt), bytes: data.count, isMono: false))
                                    resultsLock.unlock()
                                }
                            case .JPEG2000:
                                let fname = "\(baseName).jp2"
                                let outURL = outputDir.appendingPathComponent(fname)
                                if (try? data.write(to: outURL)) != nil {
                                    resultsLock.lock()
                                    orderedResults.append(ExtractedImageItem(name: fname, path: outURL.path, format: "JP2", width: Int(wInt), height: Int(hInt), bytes: data.count, isMono: false))
                                    resultsLock.unlock()
                                }
                            case .raw:
                                resultsLock.lock()
                                let slotIdx = orderedResults.count
                                orderedResults.append(nil)
                                resultsLock.unlock()
                                let fname = "\(baseName).png"
                                let outURL = outputDir.appendingPathComponent(fname)
                                let (csName, palette, invert1Bit) = Self.parseRawStreamMeta(dict: sDict)
                                let job = RawPNGJob(
                                    index: slotIdx,
                                    fname: fname,
                                    outURL: outURL,
                                    data: data,
                                    width: Int(wInt),
                                    height: Int(hInt),
                                    bpc: bpc,
                                    csName: csName,
                                    palette: palette,
                                    invert1Bit: invert1Bit,
                                    isImageMask: isImageMask,
                                    is1BitMono: is1BitMono && palette == nil
                                )
                                pngSem.wait()
                                pngGroup.enter()
                                pngQueue.async {
                                    defer { pngSem.signal(); pngGroup.leave() }
                                    autoreleasepool {
                                        if let png = Self.encodeRawJobToPNG(job), (try? png.write(to: job.outURL)) != nil {
                                            let item = ExtractedImageItem(
                                                name: job.fname,
                                                path: job.outURL.path,
                                                format: "PNG",
                                                width: job.width,
                                                height: job.height,
                                                bytes: png.count,
                                                isMono: job.is1BitMono
                                            )
                                            resultsLock.lock()
                                            orderedResults[job.index] = item
                                            resultsLock.unlock()
                                        }
                                    }
                                }
                            @unknown default:
                                break
                            }
                        }
                    }

                    // Recursively extract attached /Mask and /SMask image streams (e.g. IA 1-bit text masks)
                    var maskStream: CGPDFStreamRef?
                    if CGPDFDictionaryGetStream(sDict, "Mask", &maskStream), let maskStream {
                        extractImageStream(maskStream, forcedMask: true)
                    }
                    var smaskStream: CGPDFStreamRef?
                    if CGPDFDictionaryGetStream(sDict, "SMask", &smaskStream), let smaskStream {
                        extractImageStream(smaskStream, forcedMask: false)
                    }
                }

                func scanResources(_ dict: CGPDFDictionaryRef, depth: Int) {
                    guard depth < 8 else { return }
                    var resObj: CGPDFObjectRef?
                    guard CGPDFDictionaryGetObject(dict, "Resources", &resObj),
                          let resObj,
                          CGPDFObjectGetType(resObj) == .dictionary else { return }
                    var resDict: CGPDFDictionaryRef?
                    guard CGPDFObjectGetValue(resObj, .dictionary, &resDict), let resDict else { return }

                    var xobjDict: CGPDFDictionaryRef?
                    guard CGPDFDictionaryGetDictionary(resDict, "XObject", &xobjDict), let xobjDict else { return }

                    final class ContextBox {
                        var streams: [(String, CGPDFStreamRef)] = []
                    }
                    let box = ContextBox()
                    let ptr = Unmanaged.passUnretained(box).toOpaque()

                    CGPDFDictionaryApplyFunction(xobjDict, { key, value, info in
                        guard let info else { return }
                        let ctx = Unmanaged<ContextBox>.fromOpaque(info).takeUnretainedValue()
                        if CGPDFObjectGetType(value) == .stream {
                            var stream: CGPDFStreamRef?
                            if CGPDFObjectGetValue(value, .stream, &stream), let stream {
                                ctx.streams.append((String(cString: key), stream))
                            }
                        }
                    }, ptr)

                    for (_, stream) in box.streams {
                        if cancelCheck?() == true {
                            wasCancelled = true
                            return
                        }
                        guard let sDict = CGPDFStreamGetDictionary(stream) else { continue }
                        var subtype: UnsafePointer<Int8>?
                        guard CGPDFDictionaryGetName(sDict, "Subtype", &subtype), let subtype else { continue }
                        let subtypeStr = String(cString: subtype)

                        if subtypeStr == "Form" {
                            scanResources(sDict, depth: depth + 1)
                            continue
                        }
                        guard subtypeStr == "Image" else { continue }
                        extractImageStream(stream, forcedMask: false)
                    }
                }

                scanResources(pageDict, depth: 0)
            }
            if wasCancelled { break }
        }

        pngGroup.wait()

        resultsLock.lock()
        let items = orderedResults.compactMap { $0 }
        resultsLock.unlock()
        var jpegCount = 0
        var jp2Count = 0
        var pngCount = 0
        var monoCount = 0
        for item in items {
            switch item.format {
            case "JPG": jpegCount += 1
            case "JP2": jp2Count += 1
            case "PNG":
                pngCount += 1
                if item.isMono { monoCount += 1 }
            default: break
            }
        }

        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
        return ImageExtractResult(
            totalExtracted: items.count,
            skippedSmall: skippedSmall,
            jpegCount: jpegCount,
            jp2Count: jp2Count,
            pngCount: pngCount,
            monoCount: monoCount,
            outputDir: outputDir.path,
            elapsedMs: elapsedMs,
            wasCancelled: wasCancelled,
            items: items
        )
    }

    private static func resolveColorSpaceComponents(_ obj: CGPDFObjectRef) -> (name: String, components: Int) {
        if CGPDFObjectGetType(obj) == .name {
            var nPtr: UnsafePointer<Int8>?
            if CGPDFObjectGetValue(obj, .name, &nPtr), let nPtr {
                let n = String(cString: nPtr)
                switch n {
                case "DeviceRGB", "CalRGB", "RGB": return ("DeviceRGB", 3)
                case "DeviceCMYK", "CMYK": return ("DeviceCMYK", 4)
                default: return ("DeviceGray", 1)
                }
            }
        } else if CGPDFObjectGetType(obj) == .array {
            var arr: CGPDFArrayRef?
            if CGPDFObjectGetValue(obj, .array, &arr), let arr, CGPDFArrayGetCount(arr) > 0 {
                var firstName: UnsafePointer<Int8>?
                if CGPDFArrayGetName(arr, 0, &firstName), let firstName {
                    let name = String(cString: firstName)
                    if name == "ICCBased", CGPDFArrayGetCount(arr) >= 2 {
                        var iccStream: CGPDFStreamRef?
                        if CGPDFArrayGetStream(arr, 1, &iccStream), let iccStream,
                           let iccDict = CGPDFStreamGetDictionary(iccStream) {
                            var nComp: CGPDFInteger = 0
                            if CGPDFDictionaryGetInteger(iccDict, "N", &nComp) {
                                switch nComp {
                                case 3: return ("DeviceRGB", 3)
                                case 4: return ("DeviceCMYK", 4)
                                default: return ("DeviceGray", 1)
                                }
                            }
                        }
                    }
                    switch name {
                    case "CalRGB", "Lab": return ("DeviceRGB", 3)
                    case "DeviceCMYK": return ("DeviceCMYK", 4)
                    default: return (name, 1)
                    }
                }
            }
        }
        return ("DeviceGray", 1)
    }

    private static func parseRawStreamMeta(dict: CGPDFDictionaryRef) -> (csName: String, palette: IndexedPalette?, invert1Bit: Bool) {
        var csName = "DeviceGray"
        var palette: IndexedPalette? = nil
        var csObj: CGPDFObjectRef?
        if CGPDFDictionaryGetObject(dict, "ColorSpace", &csObj), let csObj {
            if CGPDFObjectGetType(csObj) == .array {
                var arr: CGPDFArrayRef?
                if CGPDFObjectGetValue(csObj, .array, &arr), let arr, CGPDFArrayGetCount(arr) >= 4 {
                    var firstName: UnsafePointer<Int8>?
                    if CGPDFArrayGetName(arr, 0, &firstName), let firstName,
                       String(cString: firstName) == "Indexed" || String(cString: firstName) == "I" {
                        var baseObj: CGPDFObjectRef?
                        var hivalInt: CGPDFInteger = 255
                        var lookupObj: CGPDFObjectRef?
                        if CGPDFArrayGetObject(arr, 1, &baseObj), let baseObj,
                           CGPDFArrayGetInteger(arr, 2, &hivalInt),
                           CGPDFArrayGetObject(arr, 3, &lookupObj), let lookupObj {
                            let (_, baseComp) = resolveColorSpaceComponents(baseObj)
                            var lookupData: Data?
                            if CGPDFObjectGetType(lookupObj) == .string {
                                var pdfStr: CGPDFStringRef?
                                if CGPDFObjectGetValue(lookupObj, .string, &pdfStr), let pdfStr,
                                   let ptr = CGPDFStringGetBytePtr(pdfStr) {
                                    let len = CGPDFStringGetLength(pdfStr)
                                    lookupData = Data(bytes: ptr, count: len)
                                }
                            } else if CGPDFObjectGetType(lookupObj) == .stream {
                                var lStream: CGPDFStreamRef?
                                if CGPDFObjectGetValue(lookupObj, .stream, &lStream), let lStream {
                                    var fmt = CGPDFDataFormat.raw
                                    if let cf = CGPDFStreamCopyData(lStream, &fmt) {
                                        lookupData = cf as Data
                                    }
                                }
                            }
                            if let lData = lookupData, !lData.isEmpty {
                                csName = "Indexed"
                                palette = IndexedPalette(baseComponents: baseComp, hival: max(0, min(255, Int(hivalInt))), lookup: lData)
                            }
                        }
                    }
                }
            }
            if palette == nil {
                csName = resolveColorSpaceComponents(csObj).name
            }
        }

        var invert1Bit = false
        var decodeArr: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(dict, "Decode", &decodeArr), let decodeArr, CGPDFArrayGetCount(decodeArr) >= 2 {
            var d0: CGPDFReal = 0
            var d1: CGPDFReal = 1
            CGPDFArrayGetNumber(decodeArr, 0, &d0)
            CGPDFArrayGetNumber(decodeArr, 1, &d1)
            if d0 > d1 { invert1Bit = true }
        }
        return (csName, palette, invert1Bit)
    }

    private static func encodeRawJobToPNG(_ job: RawPNGJob) -> Data? {
        let width = job.width
        let height = job.height
        guard width > 0, height > 0 else { return nil }

        // /Indexed palette decoding (1/2/4/8 bpc -> 8-bit RGB PNG, 1:1 with PDF图片原格式提取.html)
        if let pal = job.palette {
            let bpc = max(1, min(8, job.bpc))
            let mask = (1 << bpc) - 1
            let rowBytes = (width * bpc + 7) / 8
            guard job.data.count >= rowBytes * height else { return nil }
            var rgb = [UInt8](repeating: 255, count: width * height * 3)
            let maxIdx = min(pal.hival, max(0, pal.lookup.count / max(1, pal.baseComponents) - 1))
            job.data.withUnsafeBytes { srcRaw in
                pal.lookup.withUnsafeBytes { lutRaw in
                    guard let src = srcRaw.bindMemory(to: UInt8.self).baseAddress,
                          let lut = lutRaw.bindMemory(to: UInt8.self).baseAddress else { return }
                    for y in 0..<height {
                        let rowStart = y * rowBytes
                        let outRow = y * width * 3
                        for x in 0..<width {
                            let bitPos = x * bpc
                            let byteVal = Int(src[rowStart + (bitPos >> 3)])
                            let shift = 8 - bpc - (bitPos & 7)
                            let idx = min(maxIdx, (byteVal >> shift) & mask)
                            let o = outRow + x * 3
                            if pal.baseComponents == 3 {
                                let k = idx * 3
                                rgb[o] = lut[k]; rgb[o + 1] = lut[k + 1]; rgb[o + 2] = lut[k + 2]
                            } else if pal.baseComponents == 4 {
                                let k = idx * 4
                                let c = Double(lut[k]) / 255.0
                                let m = Double(lut[k + 1]) / 255.0
                                let yv = Double(lut[k + 2]) / 255.0
                                let kv = Double(lut[k + 3]) / 255.0
                                rgb[o] = UInt8(max(0, min(255, Int(round(255.0 * (1 - c) * (1 - kv))))))
                                rgb[o + 1] = UInt8(max(0, min(255, Int(round(255.0 * (1 - m) * (1 - kv))))))
                                rgb[o + 2] = UInt8(max(0, min(255, Int(round(255.0 * (1 - yv) * (1 - kv))))))
                            } else {
                                let v = lut[idx]
                                rgb[o] = v; rgb[o + 1] = v; rgb[o + 2] = v
                            }
                        }
                    }
                }
            }
            let rgbData = Data(rgb)
            guard let provider = CGDataProvider(data: rgbData as CFData),
                  let cgImg = CGImage(
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bitsPerPixel: 24,
                    bytesPerRow: width * 3,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                    provider: provider,
                    decode: nil,
                    shouldInterpolate: false,
                    intent: .defaultIntent
                  ) else { return nil }
            return encodeCGImagePNG(cgImg)
        }

        // Fast native 1-bit grayscale PNG path (zero bit-unpacking, 8x less data for zlib)
        // In CGImage 1-bit DeviceGray: bit=1 is white, bit=0 is black.
        // For PDF ImageMask: bit=0 paints (black) by default unless /Decode [1 0] flips it.
        if job.bpc == 1 {
            let rowBytes = (width + 7) / 8
            let needed = rowBytes * height
            guard job.data.count >= needed else { return nil }
            let flip = job.isImageMask ? !job.invert1Bit : job.invert1Bit
            let packedData: Data
            if flip {
                var inv = [UInt8](repeating: 0, count: needed)
                job.data.withUnsafeBytes { raw in
                    inv.withUnsafeMutableBytes { dstRaw in
                        guard let srcBase = raw.baseAddress, let dstBase = dstRaw.baseAddress else { return }
                        var off = 0
                        let limit64 = needed - 7
                        while off < limit64 {
                            let v = srcBase.loadUnaligned(fromByteOffset: off, as: UInt64.self)
                            dstBase.storeBytes(of: ~v, toByteOffset: off, as: UInt64.self)
                            off += 8
                        }
                        while off < needed {
                            dstBase.storeBytes(of: ~srcBase.load(fromByteOffset: off, as: UInt8.self), toByteOffset: off, as: UInt8.self)
                            off += 1
                        }
                    }
                }
                packedData = Data(inv)
            } else {
                packedData = job.data.count == needed ? job.data : job.data.prefix(needed)
            }
            guard let provider = CGDataProvider(data: packedData as CFData),
                  let cgImg = CGImage(
                    width: width,
                    height: height,
                    bitsPerComponent: 1,
                    bitsPerPixel: 1,
                    bytesPerRow: rowBytes,
                    space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                    provider: provider,
                    decode: nil,
                    shouldInterpolate: false,
                    intent: .defaultIntent
                  ) else { return nil }
            return encodeCGImagePNG(cgImg)
        }

        // 8-bit DeviceRGB / DeviceGray / DeviceCMYK
        let components: Int
        let colorSpace: CGColorSpace
        switch job.csName {
        case "DeviceRGB", "CalRGB":
            components = 3
            colorSpace = CGColorSpaceCreateDeviceRGB()
        case "DeviceCMYK":
            components = 4
            colorSpace = CGColorSpaceCreateDeviceCMYK()
        default:
            components = 1
            colorSpace = CGColorSpaceCreateDeviceGray()
        }

        let bpp = job.bpc * components
        let bytesPerRow = (width * bpp + 7) / 8
        guard job.data.count >= bytesPerRow * height else { return nil }
        guard let provider = CGDataProvider(data: job.data as CFData) else { return nil }
        guard let cgImg = CGImage(
            width: width,
            height: height,
            bitsPerComponent: job.bpc,
            bitsPerPixel: bpp,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) else { return nil }

        return encodeCGImagePNG(cgImg)
    }

    private static func encodeCGImagePNG(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
