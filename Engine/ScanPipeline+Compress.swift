import Foundation
import CoreGraphics
import ImageIO

extension ScanPipeline {
    /// Detects whether an embedded JPEG image XObject is 1-channel grayscale
    /// (handles DeviceGray, CalGray, ICCBased N=1, and JPEG SOF header).
    static func isJPEGStreamGrayscale(dict: CGPDFDictionaryRef, data: Data) -> Bool {
        var csName: UnsafePointer<CChar>?
        if CGPDFDictionaryGetName(dict, "ColorSpace", &csName), let csName {
            let s = String(cString: csName)
            if s == "DeviceGray" || s == "CalGray" || s == "G" { return true }
            if s == "DeviceRGB" || s == "CalRGB" || s == "RGB" || s == "DeviceCMYK" || s == "CMYK" { return false }
        }
        var csArr: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(dict, "ColorSpace", &csArr), let csArr {
            var nm: UnsafePointer<CChar>?
            if CGPDFArrayGetName(csArr, 0, &nm), let nm, String(cString: nm) == "ICCBased" {
                var iccSt: CGPDFStreamRef?
                if CGPDFArrayGetStream(csArr, 1, &iccSt), let iccSt, let id = CGPDFStreamGetDictionary(iccSt) {
                    var nComp: CGPDFInteger = 0
                    if CGPDFDictionaryGetInteger(id, "N", &nComp) {
                        return nComp == 1
                    }
                }
            }
        }
        let bytes = [UInt8](data)
        var i = 0
        while i + 9 < bytes.count {
            if bytes[i] == 0xFF {
                let m = bytes[i + 1]
                if m == 0xD8 || m == 0x01 || (m >= 0xD0 && m <= 0xD7) { i += 2; continue }
                if m == 0xD9 || m == 0xDA { break }
                if m == 0xC0 || m == 0xC1 || m == 0xC2 || m == 0xC3 {
                    return bytes[i + 9] == 1
                }
                if i + 3 < bytes.count {
                    let segLen = (Int(bytes[i + 2]) << 8) | Int(bytes[i + 3])
                    i += max(2, segLen + 2)
                    continue
                }
            }
            i += 1
        }
        return false
    }

    struct IAMaskPlan {
        let stream: CGPDFStreamRef
        let dict: CGPDFDictionaryRef
        let width: Int
        let height: Int
        let bpc: Int
        let isStencil: Bool
        let decode: (Double, Double)?
    }

    /// 1:1 v35.html hasMaskKey(f): 8 MB chunked byte scan for literal `/Mask` or `/SMask`
    /// before doing any per-page PDF object traversal.
    static func hasMaskKey(in url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        let chunkSize = 8 * 1024 * 1024
        var tail = Data()
        while true {
            let chunk = (try? fh.read(upToCount: chunkSize)) ?? Data()
            if chunk.isEmpty { break }
            var buf = Data()
            buf.reserveCapacity(tail.count + chunk.count)
            buf.append(tail)
            buf.append(chunk)
            let found = buf.withUnsafeBytes { raw -> Bool in
                guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
                let n = buf.count
                var i = 2
                while i + 3 < n {
                    if p[i] == 0x4D && p[i + 1] == 0x61 && p[i + 2] == 0x73 && p[i + 3] == 0x6B { // "Mask"
                        if p[i - 1] == 0x2F || (p[i - 1] == 0x53 && p[i - 2] == 0x2F) { // "/Mask" or "/SMask"
                            return true
                        }
                    }
                    i += 1
                }
                return false
            }
            if found { return true }
            if buf.count >= 8 {
                tail = buf.suffix(8)
            } else {
                tail = buf
            }
        }
        return false
    }

    /// 1:1 v35.html IA.walk + IA.plan:
    /// Walks XObjects (up to depth 3 inside /Form) looking ONLY for grayscale /Mask or /SMask
    /// sub-streams attached to /Image XObjects, picks the largest-area mask, and validates
    /// aspect ratio <= 4% vs page and total pixels <= 4.5e7.
    static func planIAMask(for cgPage: CGPDFPage) -> IAMaskPlan? {
        guard let pageDict = cgPage.dictionary else { return nil }
        let (visW, visH) = visiblePageSize(cgPage: cgPage)
        guard visW > 0, visH > 0 else { return nil }
        let pageAspect = Double(visW) / Double(visH)

        var candidates: [IAMaskPlan] = []

        walkImageXObjects(in: pageDict, maxDepth: 3) { _, imgDict in
            final class MaskHolder {
                var masks: [(CGPDFStreamRef, CGPDFDictionaryRef)] = []
            }
            let mh = MaskHolder()
            let ptr = Unmanaged.passUnretained(mh).toOpaque()
            CGPDFDictionaryApplyFunction(imgDict, { keyPtr, obj, info in
                guard let info else { return }
                let keyName = String(cString: keyPtr)
                guard keyName.contains("Mask") else { return }
                var mst: CGPDFStreamRef?
                guard CGPDFObjectGetValue(obj, .stream, &mst), let mst,
                      let mdict = CGPDFStreamGetDictionary(mst) else { return }
                var csObj: CGPDFObjectRef?
                if CGPDFDictionaryGetObject(mdict, "ColorSpace", &csObj), let csObj {
                    var csName: UnsafePointer<CChar>?
                    if CGPDFObjectGetValue(csObj, .name, &csName), let csName {
                        let cs = String(cString: csName)
                        guard cs == "DeviceGray" || cs == "G" else { return }
                    } else {
                        return
                    }
                }
                let holder = Unmanaged<MaskHolder>.fromOpaque(info).takeUnretainedValue()
                holder.masks.append((mst, mdict))
            }, ptr)

            for (mst, mdict) in mh.masks {
                var wInt: CGPDFInteger = 0
                var hInt: CGPDFInteger = 0
                guard CGPDFDictionaryGetInteger(mdict, "Width", &wInt),
                      CGPDFDictionaryGetInteger(mdict, "Height", &hInt),
                      wInt > 0, hInt > 0 else { continue }
                var isMaskBool: CGPDFBoolean = 0
                let isStencil = CGPDFDictionaryGetBoolean(mdict, "ImageMask", &isMaskBool) && isMaskBool != 0
                var bpcInt: CGPDFInteger = 8
                if isStencil {
                    bpcInt = 1
                } else {
                    _ = CGPDFDictionaryGetInteger(mdict, "BitsPerComponent", &bpcInt)
                    if bpcInt <= 0 { bpcInt = 8 }
                }
                var dec: (Double, Double)? = nil
                var decArr: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(mdict, "Decode", &decArr), let decArr, CGPDFArrayGetCount(decArr) >= 2 {
                    var d0: CGPDFReal = 0, d1: CGPDFReal = 1
                    CGPDFArrayGetNumber(decArr, 0, &d0)
                    CGPDFArrayGetNumber(decArr, 1, &d1)
                    dec = (Double(d0), Double(d1))
                }
                candidates.append(IAMaskPlan(
                    stream: mst,
                    dict: mdict,
                    width: Int(wInt),
                    height: Int(hInt),
                    bpc: Int(bpcInt),
                    isStencil: isStencil,
                    decode: dec
                ))
            }
        }

        guard let pick = candidates.max(by: { $0.width * $0.height < $1.width * $1.height }) else {
            return nil
        }
        let maskAspect = Double(pick.width) / Double(pick.height)
        guard abs(maskAspect / pageAspect - 1.0) <= 0.04,
              Double(pick.width) * Double(pick.height) <= 4.5e7 else {
            return nil
        }
        return pick
    }

    /// 1:1 v35.html iaDec.binarize: Otsu threshold + 6% page-border polarity detection
    /// (page border is always background) -> always outputs white background (255) / black ink (0).
    static func binarizeIAMaskGray(_ g: [UInt8], width w: Int, height h: Int) -> (bin: [UInt8], hi: Bool) {
        let n = w * h
        guard n > 0 else { return ([], false) }
        var hist = [UInt32](repeating: 0, count: 256)
        for i in 0..<n { hist[Int(g[i])] &+= 1 }
        var sum: Double = 0
        for i in 0..<256 { sum += Double(i) * Double(hist[i]) }
        var sB: Double = 0
        var wB: Double = 0
        var mx: Double = -1
        var t = 127
        let nD = Double(n)
        for i in 0..<256 {
            wB += Double(hist[i])
            if wB == 0 { continue }
            let wF = nD - wB
            if wF == 0 { break }
            sB += Double(i) * Double(hist[i])
            let a = sB / wB
            let b = (sum - sB) / wF
            let v = wB * wF * (a - b) * (a - b)
            if v > mx { mx = v; t = i }
        }
        let bx = max(2, Int((Double(w) * 0.06).rounded()))
        let by = max(2, Int((Double(h) * 0.06).rounded()))
        var bh = 0
        var bn = 0
        for y in 0..<h {
            let o = y * w
            if y < by || y >= h - by {
                for x in 0..<w {
                    bn += 1
                    if Int(g[o + x]) > t { bh += 1 }
                }
            } else {
                for x in 0..<min(bx, w) {
                    bn += 1
                    if Int(g[o + x]) > t { bh += 1 }
                }
                for x in max(0, w - bx)..<w {
                    bn += 1
                    if Int(g[o + x]) > t { bh += 1 }
                }
            }
        }
        let hi = (bh * 2 < bn)
        var bin = [UInt8](repeating: 255, count: n)
        if hi {
            for i in 0..<n { bin[i] = Int(g[i]) > t ? 0 : 255 }
        } else {
            for i in 0..<n { bin[i] = Int(g[i]) <= t ? 0 : 255 }
        }
        return (bin, hi)
    }

    /// Decodes a JPEG / JP2 encoded mask stream to 8-bit grayscale via ImageIO.
    private static func decodeEncodedMaskToGray(data: Data) -> (gray: [UInt8], width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = cgImg.width
        let h = cgImg.height
        guard w > 0, h > 0 else { return nil }
        var gray = [UInt8](repeating: 255, count: w * h)
        let cs = CGColorSpaceCreateDeviceGray()
        let ok: Bool = gray.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: w, height: h,
                bitsPerComponent: 8,
                bytesPerRow: w,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (gray, w, h) : nil
    }

    /// Counts 1-bits in the 6% page border directly on packed MSB-first 1-bit raster data (zero pixel-buffer allocation).
    private static func detectPacked1BitBorderPolarity(data: Data, width w: Int, height h: Int) -> Bool {
        guard w > 0, h > 0 else { return false }
        let rowBytes = (w + 7) >> 3
        let maxRows = min(h, data.count / max(1, rowBytes))
        let bx = max(2, Int((Double(w) * 0.06).rounded()))
        let by = max(2, Int((Double(h) * 0.06).rounded()))
        let leftEnd = min(bx, w)
        let rightStart = max(0, w - bx)
        var bh = 0
        var bn = 0

        @inline(__always)
        func countSetBits(_ row: UnsafePointer<UInt8>, from x0: Int, to x1: Int) -> Int {
            guard x0 < x1 else { return 0 }
            let b0 = x0 >> 3
            let b1 = (x1 - 1) >> 3
            let firstMask = UInt8(0xFF >> (x0 & 7))
            let lastMask = UInt8(truncatingIfNeeded: 0xFF << (7 - ((x1 - 1) & 7)))
            if b0 == b1 {
                return Int((row[b0] & firstMask & lastMask).nonzeroBitCount)
            }
            var c = Int((row[b0] & firstMask).nonzeroBitCount)
            for b in (b0 + 1)..<b1 {
                c += Int(row[b].nonzeroBitCount)
            }
            c += Int((row[b1] & lastMask).nonzeroBitCount)
            return c
        }

        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            for y in 0..<h {
                if y < by || y >= h - by {
                    bn += w
                    if y < maxRows {
                        bh += countSetBits(base + y * rowBytes, from: 0, to: w)
                    }
                } else {
                    bn += leftEnd + (w - rightStart)
                    if y < maxRows {
                        let srcRow = base + y * rowBytes
                        bh += countSetBits(srcRow, from: 0, to: leftEnd)
                        bh += countSetBits(srcRow, from: rightStart, to: w)
                    }
                }
            }
        }
        return bh * 2 < bn
    }

    /// Fast IA mask polarity check: avoids 21MP unpack + Otsu when the mask stream is 1-bit packed.
    static func detectIAMaskPolarityFast(from cgPage: CGPDFPage) -> (width: Int, height: Int, hi: Bool)? {
        guard let plan = planIAMask(for: cgPage) else { return nil }
        var fmt: CGPDFDataFormat = .raw
        guard let cfData = CGPDFStreamCopyData(plan.stream, &fmt) else { return nil }
        let data = cfData as Data
        if fmt != .jpegEncoded && fmt != .JPEG2000 && plan.bpc == 1 {
            let hi = detectPacked1BitBorderPolarity(data: data, width: plan.width, height: plan.height)
            return (plan.width, plan.height, hi)
        }
        guard let decoded = extractIAMaskLayerWithPolarity(from: cgPage) else { return nil }
        return (decoded.width, decoded.height, decoded.hi)
    }

    static func extractIAMaskLayer(from cgPage: CGPDFPage) -> (gray: [UInt8], width: Int, height: Int)? {
        guard let res = extractIAMaskLayerWithPolarity(from: cgPage) else { return nil }
        return (res.gray, res.width, res.height)
    }

    /// 1:1 v35.html IA.mask: extracts the page's grayscale /Mask or /SMask sub-stream,
    /// decodes 1-bit/8-bit Flate, DCT, JP2, or CG-decoded JBIG2/CCITT, and binarizes with
    /// Otsu + 6% border polarity detection (white background 255, black ink 0).
    static func extractIAMaskLayerWithPolarity(from cgPage: CGPDFPage) -> (gray: [UInt8], width: Int, height: Int, hi: Bool)? {
        guard let plan = planIAMask(for: cgPage) else { return nil }
        var fmt: CGPDFDataFormat = .raw
        guard let cfData = CGPDFStreamCopyData(plan.stream, &fmt) else { return nil }
        let data = cfData as Data

        var g: [UInt8]
        var w = plan.width
        var h = plan.height

        if fmt == .jpegEncoded || fmt == .JPEG2000 {
            guard let dec = decodeEncodedMaskToGray(data: data) else { return nil }
            g = dec.gray
            w = dec.width
            h = dec.height
        } else if plan.bpc == 1 {
            // Fast single-pass 1-bit polarity check + direct 0/255 unpack (no Otsu or duplicate 21MB buffer).
            let hi = detectPacked1BitBorderPolarity(data: data, width: w, height: h)
            let zeroVal: UInt8 = hi ? 255 : 0
            let oneVal: UInt8 = hi ? 0 : 255
            let rowBytes = (w + 7) >> 3
            let n = w * h
            g = [UInt8](repeating: zeroVal, count: n)
            data.withUnsafeBytes { raw in
                g.withUnsafeMutableBufferPointer { dstBuf in
                    guard let base = raw.bindMemory(to: UInt8.self).baseAddress,
                          let dst = dstBuf.baseAddress else { return }
                    let maxRows = min(h, data.count / max(1, rowBytes))
                    let fullBytes = w >> 3
                    let remBits = w & 7
                    for y in 0..<maxRows {
                        let srcRow = base + y * rowBytes
                        let dstRow = dst + y * w
                        for bx in 0..<fullBytes {
                            let byte = srcRow[bx]
                            let out = dstRow + (bx << 3)
                            if byte == 0x00 {
                                // buffer already zeroVal
                            } else if byte == 0xFF {
                                out[0] = oneVal; out[1] = oneVal; out[2] = oneVal; out[3] = oneVal
                                out[4] = oneVal; out[5] = oneVal; out[6] = oneVal; out[7] = oneVal
                            } else {
                                out[0] = (byte & 0x80) != 0 ? oneVal : zeroVal
                                out[1] = (byte & 0x40) != 0 ? oneVal : zeroVal
                                out[2] = (byte & 0x20) != 0 ? oneVal : zeroVal
                                out[3] = (byte & 0x10) != 0 ? oneVal : zeroVal
                                out[4] = (byte & 0x08) != 0 ? oneVal : zeroVal
                                out[5] = (byte & 0x04) != 0 ? oneVal : zeroVal
                                out[6] = (byte & 0x02) != 0 ? oneVal : zeroVal
                                out[7] = (byte & 0x01) != 0 ? oneVal : zeroVal
                            }
                        }
                        if remBits > 0 {
                            let byte = srcRow[fullBytes]
                            let out = dstRow + (fullBytes << 3)
                            for k in 0..<remBits {
                                out[k] = ((byte >> (7 - k)) & 1) != 0 ? oneVal : zeroVal
                            }
                        }
                    }
                }
            }
            return (g, w, h, hi)
        } else if plan.bpc == 8 {
            let n = w * h
            if data.count >= n {
                g = [UInt8](data.prefix(n))
            } else {
                g = [UInt8](repeating: 0, count: n)
                data.copyBytes(to: &g, count: data.count)
            }
        } else {
            return nil
        }

        let (bin, hi) = binarizeIAMaskGray(g, width: w, height: h)
        return (bin, w, h, hi)
    }

    /// Reads a standalone 1-bit monochrome scan image directly (for pure 1-bit lossless preview & quickCompress).
    static func extractStandalone1BitImage(from cgPage: CGPDFPage) -> (gray: [UInt8], width: Int, height: Int)? {
        guard let pageDict = cgPage.dictionary else { return nil }
        var bestStream: CGPDFStreamRef?
        var bestW = 0
        var bestH = 0
        var bestInvert = false

        walkImageXObjects(in: pageDict, maxDepth: 2) { st, sdict in
            var wInt: CGPDFInteger = 0
            var hInt: CGPDFInteger = 0
            guard CGPDFDictionaryGetInteger(sdict, "Width", &wInt),
                  CGPDFDictionaryGetInteger(sdict, "Height", &hInt),
                  wInt >= 64, hInt >= 64 else { return }
            var isMask: CGPDFBoolean = 0
            let hasMask = CGPDFDictionaryGetBoolean(sdict, "ImageMask", &isMask) && isMask != 0
            var bpc: CGPDFInteger = 0
            let is1Bit = CGPDFDictionaryGetInteger(sdict, "BitsPerComponent", &bpc) && bpc == 1
            guard hasMask || is1Bit else { return }
            let area = Int(wInt) * Int(hInt)
            if area > bestW * bestH {
                bestW = Int(wInt)
                bestH = Int(hInt)
                bestStream = st
                var inv = false
                var decArr: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(sdict, "Decode", &decArr), let decArr, CGPDFArrayGetCount(decArr) >= 2 {
                    var d0: CGPDFReal = 0, d1: CGPDFReal = 1
                    CGPDFArrayGetNumber(decArr, 0, &d0)
                    CGPDFArrayGetNumber(decArr, 1, &d1)
                    inv = (d0 > d1)
                }
                bestInvert = inv
            }
        }
        guard let st = bestStream, bestW > 0, bestH > 0 else { return nil }
        var fmt: CGPDFDataFormat = .raw
        guard let cfData = CGPDFStreamCopyData(st, &fmt), fmt == .raw else { return nil }
        let data = cfData as Data
        let rowBytes = (bestW + 7) / 8
        guard data.count >= rowBytes * bestH else { return nil }

        var gray = [UInt8](repeating: 255, count: bestW * bestH)
        let zeroFill: UInt8 = bestInvert ? 255 : 0
        let ffFill: UInt8 = bestInvert ? 0 : 255
        let fullBytes = bestW >> 3
        let remBits = bestW & 7
        data.withUnsafeBytes { raw in
            gray.withUnsafeMutableBufferPointer { dstBuf in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress,
                      let dst = dstBuf.baseAddress else { return }
                for y in 0..<bestH {
                    let srcRow = base + y * rowBytes
                    let dstRow = dst + y * bestW
                    for bx in 0..<fullBytes {
                        let byte = srcRow[bx]
                        let out = dstRow + (bx << 3)
                        if byte == 0x00 {
                            out[0] = zeroFill; out[1] = zeroFill; out[2] = zeroFill; out[3] = zeroFill
                            out[4] = zeroFill; out[5] = zeroFill; out[6] = zeroFill; out[7] = zeroFill
                        } else if byte == 0xFF {
                            out[0] = ffFill; out[1] = ffFill; out[2] = ffFill; out[3] = ffFill
                            out[4] = ffFill; out[5] = ffFill; out[6] = ffFill; out[7] = ffFill
                        } else {
                            for k in 0..<8 {
                                let bit = (byte >> (7 - k)) & 1
                                out[k] = (bestInvert ? (bit == 0) : (bit != 0)) ? 255 : 0
                            }
                        }
                    }
                    if remBits > 0 {
                        let byte = srcRow[fullBytes]
                        let out = dstRow + (fullBytes << 3)
                        for k in 0..<remBits {
                            let bit = (byte >> (7 - k)) & 1
                            out[k] = (bestInvert ? (bit == 0) : (bit != 0)) ? 255 : 0
                        }
                    }
                }
            }
        }
        return (gray, bestW, bestH)
    }

    /// Attempts lossless pass-through of a page's dominant native image stream
    /// (raw JPEG DCT stream or native 1-bit monochrome stream -> JBIG2/G4) without rasterizing.
    private static func extractPassThroughPage(cgPage: CGPDFPage, codec: String, denoise: Bool) -> (page: PDFOutputPage, note: String)? {
        guard let pageDict = cgPage.dictionary else { return nil }
        let (visW, visH) = visiblePageSize(cgPage: cgPage)
        let outW = Double(visW)
        let outH = Double(visH)
        let rot = ((cgPage.rotationAngle % 360) + 360) % 360
        let media = cgPage.getBoxRect(.mediaBox)
        let crop = cgPage.getBoxRect(.cropBox)
        let isUncroppedUpright = (rot == 0) &&
            abs(crop.origin.x - media.origin.x) < 2.0 &&
            abs(crop.origin.y - media.origin.y) < 2.0 &&
            abs(crop.width - media.width) < 2.0 &&
            abs(crop.height - media.height) < 2.0

        var best: (CGPDFStreamRef, CGPDFDictionaryRef, Int, Int)? = nil
        var imageCount = 0
        walkImageXObjects(in: pageDict, maxDepth: 2) { st, sdict in
            imageCount += 1
            var w: CGPDFInteger = 0, h: CGPDFInteger = 0
            if CGPDFDictionaryGetInteger(sdict, "Width", &w), CGPDFDictionaryGetInteger(sdict, "Height", &h), w >= 64, h >= 64 {
                let iw = Int(w), ih = Int(h)
                if best == nil || iw * ih > best!.2 * best!.3 {
                    best = (st, sdict, iw, ih)
                }
            }
        }
        guard imageCount == 1, let best else { return nil }
        let (st, sdict, iw, ih) = best
        var maskCheck: CGPDFObjectRef?
        if CGPDFDictionaryGetObject(sdict, "Mask", &maskCheck) || CGPDFDictionaryGetObject(sdict, "SMask", &maskCheck) {
            return nil
        }
        var fmt: CGPDFDataFormat = .raw
        guard let cfData = CGPDFStreamCopyData(st, &fmt) else { return nil }
        let rawData = cfData as Data

        if fmt == .jpegEncoded && isUncroppedUpright {
            let isGray = isJPEGStreamGrayscale(dict: sdict, data: rawData)
            if isGray {
                return (PDFOutputPage(pageWidthPt: outW, pageHeightPt: outH, image: .jpegGray(data: rawData, width: iw, height: ih)), "原生 JPEG 直通 (灰度)")
            } else {
                return (PDFOutputPage(pageWidthPt: outW, pageHeightPt: outH, image: .jpegRGB(data: rawData, width: iw, height: ih)), "原生 JPEG 直通")
            }
        }

        if isUncroppedUpright, let (rawMaskGray, mw, mh) = extractStandalone1BitImage(from: cgPage) {
            var maskGray = rawMaskGray
            if denoise && mw > 2 && mh > 2 {
                var denoised = [UInt8](repeating: 255, count: mw * mh)
                maskGray.withUnsafeBufferPointer { s in
                    denoised.withUnsafeMutableBufferPointer { d in
                        lc_denoise(s.baseAddress, d.baseAddress, Int32(mw), Int32(mh))
                    }
                }
                maskGray = denoised
            }
            if codec == "ccitt_g4" {
                let g4 = encodeCCITTG4(binarized: maskGray, width: mw, height: mh)
                return (PDFOutputPage(pageWidthPt: outW, pageHeightPt: outH, image: .ccittG4(data: g4, width: mw, height: mh)), "原生 1-bit 流无损重封 (G4 \(g4.count / 1024) KB)")
            }
            if let jb2 = try? encodeJBIG2(binarized: maskGray, width: mw, height: mh, lossy: codec == "jbig2_lossy") {
                return (PDFOutputPage(pageWidthPt: outW, pageHeightPt: outH, image: .jbig2(data: jb2, width: mw, height: mh)), "原生 1-bit 流无损重封 (\(jb2.count / 1024) KB)")
            }
        }
        return nil
    }

    static func quickCompressPDF(
        sourceURL: URL,
        outputURL: URL,
        options: CompressOptions,
        bookmarks: [BookmarkItem],
        preserveCreationDate: Date? = nil,
        cancelToken: TaskCancelToken? = nil,
        allowPartialOnCancel: Bool = false,
        progress: ((Int, Int, String) -> Void)? = nil
    ) throws -> ExportSummary {
        if options.passThroughLossless {
            let t0 = DispatchTime.now().uptimeNanoseconds
            guard let probeDoc = CGPDFDocument(sourceURL as CFURL) else {
                throw NSError(domain: "LeafClearPDF", code: 50, userInfo: [NSLocalizedDescriptionKey: "无法打开源 PDF"])
            }
            let count = probeDoc.numberOfPages
            guard count > 0 else {
                throw NSError(domain: "LeafClearPDF", code: 51, userInfo: [NSLocalizedDescriptionKey: "PDF 没有页面"])
            }
            let inputAttrs = try? FileManager.default.attributesOfItem(atPath: sourceURL.path)
            let inputBytes = (inputAttrs?[.size] as? NSNumber)?.int64Value ?? 0

            var uniformTargetPt: Double? = nil
            if options.uniformWidth {
                var widths: [Double] = []
                for p in 1...count {
                    if let cgPage = probeDoc.page(at: p) {
                        widths.append(Double(visiblePageSize(cgPage: cgPage).width))
                    }
                }
                widths.sort()
                if !widths.isEmpty {
                    uniformTargetPt = widths[widths.count / 2]
                }
            }

            var fallbackOpts = ScanExportOptions()
            fallbackOpts.mode = "mono"
            fallbackOpts.thrMode = "otsu"
            fallbackOpts.denoise = options.denoise ? 1 : 0
            fallbackOpts.dpi = options.dpi
            fallbackOpts.monoCodec = options.codec

            var results = [PDFOutputPage?](repeating: nil, count: count)
            let lock = NSLock()
            var nextIdx = 0
            var completed = 0
            var firstError: Error?
            let workerCount = max(1, min(min(ProcessInfo.processInfo.activeProcessorCount, 8), count))
            let group = DispatchGroup()
            let queue = DispatchQueue(label: "com.local.LeafClearPDF.passthrough", qos: .userInitiated, attributes: .concurrent)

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
                        guard let docRef = workerDoc else { break }
                        pagesOnDoc += 1
                        let pageNum = idx + 1
                        autoreleasepool {
                            do {
                                let outPage: PDFOutputPage
                                let note: String
                                if let cgPage = docRef.page(at: pageNum),
                                   let direct = Self.extractPassThroughPage(cgPage: cgPage, codec: options.codec, denoise: options.denoise) {
                                    outPage = direct.page
                                    note = direct.note
                                } else {
                                    outPage = try Self.processSinglePage(cgDoc: docRef, pageNumber: pageNum, options: fallbackOpts)
                                    note = "回退重采样"
                                }
                                lock.lock()
                                results[idx] = outPage
                                completed += 1
                                let done = completed
                                lock.unlock()
                                progress?(done, count, "第 \(pageNum) 页：\(note) (\(done)/\(count))")
                            } catch {
                                lock.lock()
                                if firstError == nil { firstError = error }
                                lock.unlock()
                            }
                        }
                    }
                }
            }
            group.wait()
            let cancelled = (cancelToken?.isCancelled == true)
            if let err = firstError, !cancelled { throw err }
            var finalPages: [PDFOutputPage] = []
            var keptMap: [Int: Int] = [:]
            for idx in 0..<count {
                if let pg = results[idx] {
                    finalPages.append(pg)
                    keptMap[idx + 1] = finalPages.count
                }
            }
            if cancelled {
                if !allowPartialOnCancel || finalPages.isEmpty {
                    throw NSError(domain: "LeafClearPDF", code: 999, userInfo: [NSLocalizedDescriptionKey: "导出已取消"])
                }
            } else if finalPages.count != count {
                throw NSError(domain: "LeafClearPDF", code: 52, userInfo: [NSLocalizedDescriptionKey: "部分页面直通失败"])
            }
            let actualOutputURL: URL
            if cancelled {
                let dir = outputURL.deletingLastPathComponent()
                let base = outputURL.deletingPathExtension().lastPathComponent
                actualOutputURL = dir.appendingPathComponent("\(base)_partial.pdf")
                progress?(finalPages.count, count, "已停止，正在输出已完成的 \(finalPages.count) 页…")
            } else {
                actualOutputURL = outputURL
                progress?(count, count, "正在无损重组 PDF 交叉引用表…")
            }
            let finalBMs: [BookmarkItem] = options.keepBookmarks
                ? (cancelled ? bookmarks.compactMap { bm in keptMap[bm.page].map { BookmarkItem(id: bm.id, title: bm.title, page: $0, level: bm.level) } } : bookmarks)
                : []
            try NativePDFWriter.write(
                pages: finalPages,
                bookmarks: finalBMs,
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

        var scanOpts = ScanExportOptions()
        scanOpts.mode = "mono"
        scanOpts.thrMode = "otsu"
        scanOpts.denoise = options.denoise ? 1 : 0
        scanOpts.dpi = options.dpi
        scanOpts.monoCodec = options.codec
        scanOpts.uniformWidth = options.uniformWidth
        scanOpts.writeBookmarks = options.keepBookmarks
        return try exportProcessedPDF(
            sourceURL: sourceURL,
            outputURL: outputURL,
            options: scanOpts,
            bookmarks: bookmarks,
            preserveCreationDate: preserveCreationDate,
            cancelToken: cancelToken,
            allowPartialOnCancel: allowPartialOnCancel,
            progress: progress
        )
    }
}
