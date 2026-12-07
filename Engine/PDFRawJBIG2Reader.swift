import Foundation
import CoreGraphics
import Compression

/// Lightweight raw PDF object/xref reader dedicated to zero-reencode IA `/JBIG2Decode` mask pass-through
/// (1:1 port of v35.html `LR` + `IA.canPass` + `IA.pass` + `IA.verify`).
/// Reads classic `xref` tables, `/Prev` chains, `/XRefStm`, PDF 1.5+ `/XRef` streams (with Flate + PNG predictors),
/// and `/ObjStm` compressed object streams directly from the PDF file bytes without decoding `/JBIG2Decode` streams.
final class PDFRawJBIG2Reader {
    struct RawJBIG2Mask {
        let data: Data
        let globals: Data?
        let width: Int
        let height: Int
        let isStencil: Bool
        let decode: [Double]?
    }

    private enum XRefEntry {
        case raw(offset: Int)
        case compressed(objStmNum: Int, indexInStm: Int)
    }

    private let sourceURL: URL
    private let mappedData: NSData
    private let bytes: UnsafePointer<UInt8>
    private let byteCount: Int
    private var xref: [Int: XRefEntry] = [:]
    private var rootObjNum: Int?
    private var pageObjNums: [Int] = []
    private var objStmCache: [Int: [Int: String]] = [:]
    private let cacheLock = NSLock()

    init?(url: URL) {
        guard let nsData = try? NSData(contentsOf: url, options: .mappedIfSafe),
              nsData.length > 32 else { return nil }
        self.sourceURL = url
        self.mappedData = nsData
        self.bytes = nsData.bytes.assumingMemoryBound(to: UInt8.self)
        self.byteCount = nsData.length
        guard parseXRefChain() else { return nil }
        guard let rootNum = rootObjNum else { return nil }
        guard let rootText = readObjectText(objNum: rootNum),
              let pagesRef = extractRef(in: rootText, key: "/Pages") else { return nil }
        var pages: [Int] = []
        collectPages(objNum: pagesRef, out: &pages, depth: 0)
        guard !pages.isEmpty else { return nil }
        self.pageObjNums = pages
    }

    var pageCount: Int { pageObjNums.count }

    /// Extracts raw undecoded `/JBIG2Decode` mask stream from `/Mask` or `/SMask` of 1-based `pageNumber`,
    /// descending up to 3 levels into `/Form` XObjects and checking <= 4% aspect ratio match with the page.
    func extractRawJBIG2Mask(pageNumber: Int, visW: CGFloat, visH: CGFloat) -> RawJBIG2Mask? {
        guard pageNumber >= 1, pageNumber <= pageObjNums.count else { return nil }
        let pageObjNum = pageObjNums[pageNumber - 1]
        guard let pageText = readObjectText(objNum: pageObjNum) else { return nil }

        let pageAspect = max(0.01, Double(visW) / max(1.0, Double(visH)))
        var best: RawJBIG2Mask? = nil
        var bestArea = 0

        func inspectDict(_ dictText: String, depth: Int) {
            guard depth <= 3 else { return }
            guard let resText = resolveSubDict(in: dictText, key: "/Resources") else { return }
            guard let xobjText = resolveSubDict(in: resText, key: "/XObject") else { return }

            let refs = extractAllNamedRefs(in: xobjText)
            for refObjNum in refs {
                guard let (objDict, _) = readObjectDictAndStream(objNum: refObjNum) else { continue }
                let subtype = extractName(in: objDict, key: "/Subtype")
                if subtype == "Form" {
                    inspectDict(objDict, depth: depth + 1)
                    continue
                }
                guard subtype == "Image" else { continue }

                for maskKey in ["/Mask", "/SMask"] {
                    guard let maskRef = extractRef(in: objDict, key: maskKey) else { continue }
                    guard let (maskDict, maskStream) = readObjectDictAndStream(objNum: maskRef),
                          let maskStream, !maskStream.isEmpty else { continue }
                    guard isJBIG2Filter(in: maskDict) else { continue }
                    guard let mw = extractInt(in: maskDict, key: "/Width"),
                          let mh = extractInt(in: maskDict, key: "/Height"),
                          mw >= 64, mh >= 64 else { continue }

                    // 1:1 v35.html IA.plan: aspect ratio within 4% (checking both upright and 90-deg rotated)
                    let ma1 = Double(mw) / Double(mh)
                    let ma2 = Double(mh) / Double(mw)
                    let diff1 = abs(ma1 - pageAspect) / pageAspect
                    let diff2 = abs(ma2 - pageAspect) / pageAspect
                    guard min(diff1, diff2) <= 0.04 else { continue }

                    let area = mw * mh
                    if area > bestArea {
                        bestArea = area
                        let isStencil = extractBool(in: maskDict, key: "/ImageMask") ?? false
                        let decodeArr = extractNumberArray(in: maskDict, key: "/Decode")
                        let globalsData = extractJBIG2Globals(in: maskDict)
                        best = RawJBIG2Mask(
                            data: maskStream,
                            globals: globalsData,
                            width: mw,
                            height: mh,
                            isStencil: isStencil,
                            decode: (decodeArr?.count == 2) ? decodeArr : nil
                        )
                    }
                }
            }
        }

        inspectDict(pageText, depth: 0)
        return best
    }

    /// 1:1 v35.html `IA.verify`: samples up to 5 pages across targetPages and verifies that CoreGraphics-decoded
    /// mask polarity matches `!isStencil` (i.e. standard PDF stencil/SMask convention), so zero-reencode pass-through
    /// is guaranteed to match preview polarity identically.
    func verifyPolarity(cgDoc: CGPDFDocument, targetPages: [Int]) -> Bool {
        guard !targetPages.isEmpty else { return false }
        let sampleFracs: [Double] = targetPages.count <= 5
            ? (0..<targetPages.count).map { Double($0) / Double(max(1, targetPages.count - 1)) }
            : [0.0, 0.25, 0.5, 0.75, 1.0]

        var sampledPages: [Int] = []
        for f in sampleFracs {
            let idx = min(targetPages.count - 1, max(0, Int((f * Double(targetPages.count - 1)).rounded())))
            let p = targetPages[idx]
            if !sampledPages.contains(p) { sampledPages.append(p) }
        }

        func checkSinglePage(_ p: Int, on doc: CGPDFDocument) -> Int {
            guard let cgPage = doc.page(at: p) else { return 0 }
            let (visW, visH) = ScanPipeline.visiblePageSize(cgPage: cgPage)
            guard let raw = extractRawJBIG2Mask(pageNumber: p, visW: visW, visH: visH) else { return 0 }
            guard let plan = ScanPipeline.planIAMask(for: cgPage) else { return -1 }
            if plan.width != raw.width || plan.height != raw.height { return -1 }
            if plan.isStencil != raw.isStencil { return -1 }
            guard let decoded = ScanPipeline.detectIAMaskPolarityFast(from: cgPage) else { return -1 }
            if decoded.width != raw.width || decoded.height != raw.height { return -1 }
            let decodeInverted = (raw.decode?.count == 2) ? (raw.decode![0] > raw.decode![1]) : false
            let expectedHi = (!raw.isStencil) != decodeInverted
            return (decoded.hi == expectedHi) ? 1 : -1
        }

        if sampledPages.count == 1 {
            return checkSinglePage(sampledPages[0], on: cgDoc) > 0
        }

        var statuses = [Int](repeating: 0, count: sampledPages.count)
        let statusLock = NSLock()
        DispatchQueue.concurrentPerform(iterations: sampledPages.count) { idx in
            autoreleasepool {
                guard let localDoc = CGPDFDocument(self.sourceURL as CFURL) else { return }
                let st = checkSinglePage(sampledPages[idx], on: localDoc)
                statusLock.lock()
                statuses[idx] = st
                statusLock.unlock()
            }
        }
        return !statuses.contains(-1) && statuses.contains(1)
    }

    // MARK: - XRef & Trailer Parsing

    private func parseXRefChain() -> Bool {
        guard let startOffset = findStartXRef() else { return false }
        var visited = Set<Int>()
        var queue = [startOffset]
        while !queue.isEmpty {
            let off = queue.removeFirst()
            guard off >= 0, off < byteCount, !visited.contains(off) else { continue }
            visited.insert(off)

            let pos = skipWS(off)
            if matchesASCII(at: pos, "xref") {
                let (prev, xrefStm) = parseClassicXRef(at: pos)
                if let xs = xrefStm { queue.append(xs) }
                if let pr = prev { queue.append(pr) }
            } else {
                if let prev = parseXRefStream(at: pos) {
                    queue.append(prev)
                }
            }
        }
        return !xref.isEmpty && rootObjNum != nil
    }

    private func findStartXRef() -> Int? {
        let tailLen = min(byteCount, 4096)
        let tailStart = byteCount - tailLen
        let tailStr = asciiString(from: tailStart, length: tailLen)
        guard let range = tailStr.range(of: "startxref", options: .backwards) else { return nil }
        let after = tailStr[range.upperBound...]
        let tokens = after.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        guard let first = tokens.first, let offset = Int(first) else { return nil }
        return offset
    }

    private func parseClassicXRef(at start: Int) -> (prev: Int?, xrefStm: Int?) {
        var pos = skipWS(start + 4) // past "xref"
        while pos < byteCount {
            pos = skipWS(pos)
            if matchesASCII(at: pos, "trailer") {
                pos += 7
                break
            }
            guard let (firstObj, p1) = readIntToken(at: pos),
                  let (count, p2) = readIntToken(at: p1) else { break }
            pos = skipWS(p2)
            for i in 0..<count {
                guard pos + 18 <= byteCount else { break }
                let entryStr = asciiString(from: pos, length: min(20, byteCount - pos))
                let parts = entryStr.split(whereSeparator: { $0 == " " || $0 == "\r" || $0 == "\n" })
                if parts.count >= 3, let offset = Int(parts[0]), parts[2].hasPrefix("n") {
                    let objNum = firstObj + i
                    if xref[objNum] == nil {
                        xref[objNum] = .raw(offset: offset)
                    }
                }
                // Advance to next line (standard xref entry is 20 bytes, tolerate variable line endings)
                while pos < byteCount && bytes[pos] != 10 && bytes[pos] != 13 { pos += 1 }
                while pos < byteCount && (bytes[pos] == 10 || bytes[pos] == 13) { pos += 1 }
            }
        }
        guard let (trailerDict, _) = readBalancedDict(at: skipWS(pos)) else { return (nil, nil) }
        if rootObjNum == nil {
            rootObjNum = extractRef(in: trailerDict, key: "/Root")
        }
        let prev = extractInt(in: trailerDict, key: "/Prev")
        let xrefStm = extractInt(in: trailerDict, key: "/XRefStm")
        return (prev, xrefStm)
    }

    private func parseXRefStream(at start: Int) -> Int? {
        guard let (dictStr, rawStream) = readIndirectObject(at: start), let rawStream else { return nil }
        if rootObjNum == nil {
            rootObjNum = extractRef(in: dictStr, key: "/Root")
        }
        let prev = extractInt(in: dictStr, key: "/Prev")
        guard let wArr = extractIntArray(in: dictStr, key: "/W"), wArr.count == 3 else { return prev }
        let w0 = wArr[0], w1 = wArr[1], w2 = wArr[2]
        let rowBytes = w0 + w1 + w2
        guard rowBytes > 0 else { return prev }

        guard let decoded = decodeStream(dictStr: dictStr, rawStream: rawStream) else { return prev }
        let size = extractInt(in: dictStr, key: "/Size") ?? 0
        let indexArr = extractIntArray(in: dictStr, key: "/Index") ?? [0, size]

        let dBytes = [UInt8](decoded)
        var offset = 0
        var pairIdx = 0
        while pairIdx + 1 < indexArr.count {
            let firstObj = indexArr[pairIdx]
            let count = indexArr[pairIdx + 1]
            pairIdx += 2
            for i in 0..<count {
                guard offset + rowBytes <= dBytes.count else { break }
                let fType = (w0 == 0) ? 1 : readBigEndianInt(dBytes, offset: offset, length: w0)
                let f2 = readBigEndianInt(dBytes, offset: offset + w0, length: w1)
                let f3 = readBigEndianInt(dBytes, offset: offset + w0 + w1, length: w2)
                offset += rowBytes
                let objNum = firstObj + i
                if xref[objNum] == nil {
                    if fType == 1 {
                        xref[objNum] = .raw(offset: f2)
                    } else if fType == 2 {
                        xref[objNum] = .compressed(objStmNum: f2, indexInStm: f3)
                    }
                }
            }
        }
        return prev
    }

    // MARK: - Object Reading (Raw + ObjStm)

    private func readObjectText(objNum: Int) -> String? {
        readObjectDictAndStream(objNum: objNum)?.0
    }

    private func readObjectDictAndStream(objNum: Int) -> (String, Data?)? {
        guard let entry = xref[objNum] else { return nil }
        switch entry {
        case .raw(let off):
            return readIndirectObject(at: off)
        case .compressed(let stmNum, _):
            if let text = readFromObjStm(stmNum: stmNum, targetObjNum: objNum) {
                return (text, nil)
            }
            return nil
        }
    }

    private func readFromObjStm(stmNum: Int, targetObjNum: Int) -> String? {
        cacheLock.lock()
        if let cached = objStmCache[stmNum] {
            cacheLock.unlock()
            return cached[targetObjNum]
        }
        cacheLock.unlock()

        guard case .raw(let off)? = xref[stmNum],
              let (dictStr, rawStream) = readIndirectObject(at: off),
              let rawStream,
              let decoded = decodeStream(dictStr: dictStr, rawStream: rawStream),
              let n = extractInt(in: dictStr, key: "/N"),
              let first = extractInt(in: dictStr, key: "/First"),
              first <= decoded.count else { return nil }

        let headerStr = String(decoding: decoded[0..<first], as: UTF8.self)
        let nums = headerStr.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).compactMap { Int($0) }
        guard nums.count >= n * 2 else { return nil }

        var map: [Int: String] = [:]
        map.reserveCapacity(n)
        for i in 0..<n {
            let oNum = nums[i * 2]
            let relOff = nums[i * 2 + 1]
            let start = first + relOff
            let end = (i + 1 < n) ? (first + nums[(i + 1) * 2 + 1]) : decoded.count
            guard start >= first, end >= start, end <= decoded.count else { continue }
            map[oNum] = String(decoding: decoded[start..<end], as: UTF8.self)
        }

        cacheLock.lock()
        objStmCache[stmNum] = map
        cacheLock.unlock()
        return map[targetObjNum]
    }

    private func readIndirectObject(at start: Int) -> (String, Data?)? {
        var pos = skipWS(start)
        // Skip "<num> <gen> obj"
        guard let (_, p1) = readIntToken(at: pos),
              let (_, p2) = readIntToken(at: p1) else { return nil }
        pos = skipWS(p2)
        guard matchesASCII(at: pos, "obj") else { return nil }
        pos = skipWS(pos + 3)

        if pos + 1 < byteCount && bytes[pos] == 60 && bytes[pos + 1] == 60 {
            guard let (dictStr, afterDict) = readBalancedDict(at: pos) else { return nil }
            let sPos = skipWS(afterDict)
            if matchesASCII(at: sPos, "stream") {
                var dataStart = sPos + 6
                if dataStart < byteCount && bytes[dataStart] == 13 { dataStart += 1 }
                if dataStart < byteCount && bytes[dataStart] == 10 { dataStart += 1 }

                let streamLen: Int?
                if let directLen = extractInt(in: dictStr, key: "/Length") {
                    streamLen = directLen
                } else if let lenRef = extractRef(in: dictStr, key: "/Length"),
                          let lenText = readObjectText(objNum: lenRef) {
                    streamLen = Int(lenText.trimmingCharacters(in: .whitespacesAndNewlines))
                } else {
                    streamLen = nil
                }

                if let len = streamLen, len >= 0, dataStart + len <= byteCount {
                    return (dictStr, Data(bytes: bytes + dataStart, count: len))
                }
                // Fallback: scan for endstream
                if let endIdx = findASCII("endstream", from: dataStart) {
                    var trimEnd = endIdx
                    if trimEnd > dataStart && bytes[trimEnd - 1] == 10 { trimEnd -= 1 }
                    if trimEnd > dataStart && bytes[trimEnd - 1] == 13 { trimEnd -= 1 }
                    return (dictStr, Data(bytes: bytes + dataStart, count: trimEnd - dataStart))
                }
            }
            return (dictStr, nil)
        } else {
            // Non-dict object (e.g. indirect integer for /Length or array)
            guard let endObj = findASCII("endobj", from: pos) else { return nil }
            return (asciiString(from: pos, length: endObj - pos), nil)
        }
    }

    // MARK: - Page Tree & JBIG2 Globals

    private func collectPages(objNum: Int, out: inout [Int], depth: Int) {
        guard depth <= 24, let text = readObjectText(objNum: objNum) else { return }
        let type = extractName(in: text, key: "/Type")
        if type == "Page" {
            out.append(objNum)
            return
        }
        guard let kidsStr = extractBalancedBracket(in: text, key: "/Kids") else { return }
        let kidRefs = extractAllRefs(in: kidsStr)
        for k in kidRefs {
            collectPages(objNum: k, out: &out, depth: depth + 1)
        }
    }

    private func extractJBIG2Globals(in maskDict: String) -> Data? {
        var dpDictText = resolveSubDict(in: maskDict, key: "/DecodeParms")
        if dpDictText == nil, let arrInner = extractBalancedBracket(in: maskDict, key: "/DecodeParms") {
            if let firstOpen = arrInner.range(of: "<<"),
               let firstClose = arrInner.range(of: ">>", range: firstOpen.upperBound..<arrInner.endIndex) {
                dpDictText = String(arrInner[firstOpen.lowerBound..<firstClose.upperBound])
            } else if let firstRef = extractAllRefs(in: arrInner).first {
                dpDictText = readObjectText(objNum: firstRef)
            }
        }
        guard let dpText = dpDictText else { return nil }
        guard let gRef = extractRef(in: dpText, key: "/JBIG2Globals") else { return nil }
        guard let (gDict, gStream) = readObjectDictAndStream(objNum: gRef), let gStream else { return nil }
        // If the JBIG2Globals stream itself is Flate-compressed in the source PDF, decompress it so
        // PDFWriter can embed it as a clean uncompressed JBIG2Globals stream.
        if gDict.contains("/FlateDecode") {
            return decodeStream(dictStr: gDict, rawStream: gStream) ?? gStream
        }
        return gStream
    }

    private func isJBIG2Filter(in dictStr: String) -> Bool {
        // Must have /Filter /JBIG2Decode or /Filter [/JBIG2Decode] (single filter, no outer Flate)
        if let name = extractName(in: dictStr, key: "/Filter") {
            return name == "JBIG2Decode"
        }
        if let arr = extractBalancedBracket(in: dictStr, key: "/Filter") {
            let names = arr.split(whereSeparator: { $0.isWhitespace || $0 == "/" }).map(String.init)
            return names.count == 1 && names[0] == "JBIG2Decode"
        }
        return false
    }

    // MARK: - Flate + PNG/TIFF Predictor Decoding (for /XRef and /ObjStm only)

    private func decodeStream(dictStr: String, rawStream: Data) -> Data? {
        var data = rawStream
        if dictStr.contains("/FlateDecode") {
            guard let inflated = Self.inflateZlib(rawStream) else { return nil }
            data = inflated
        }
        if let dp = resolveSubDict(in: dictStr, key: "/DecodeParms") {
            let predictor = extractInt(in: dp, key: "/Predictor") ?? 1
            if predictor >= 10 {
                let cols = extractInt(in: dp, key: "/Columns") ?? 1
                let colors = extractInt(in: dp, key: "/Colors") ?? 1
                let bpc = extractInt(in: dp, key: "/BitsPerComponent") ?? 8
                let bpp = max(1, (colors * bpc + 7) / 8)
                let stride = max(1, (cols * colors * bpc + 7) / 8)
                return Self.unpredictPNG(data: data, stride: stride, bpp: bpp)
            }
        }
        return data
    }

    private static func inflateZlib(_ input: Data) -> Data? {
        // Zlib stream has 2-byte header (CMF, FLG) before raw deflate payload
        let rawDeflate = (input.count > 2 && (input[0] & 0x0F) == 8) ? input.subdata(in: 2..<input.count) : input
        let chunkSize = 65536
        var output = Data()
        let ok: Bool = rawDeflate.withUnsafeBytes { srcBuf in
            guard let srcBase = srcBuf.bindMemory(to: UInt8.self).baseAddress else { return false }
            var stream = compression_stream(
                dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!,
                dst_size: 0,
                src_ptr: srcBase,
                src_size: rawDeflate.count,
                state: nil
            )
            let status = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
            guard status == COMPRESSION_STATUS_OK else { return false }
            defer { compression_stream_destroy(&stream) }

            let dstBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
            defer { dstBuf.deallocate() }

            stream.src_ptr = srcBase
            stream.src_size = rawDeflate.count

            while true {
                stream.dst_ptr = dstBuf
                stream.dst_size = chunkSize
                let res = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    output.append(dstBuf, count: produced)
                }
                if res == COMPRESSION_STATUS_END {
                    return true
                }
                if res != COMPRESSION_STATUS_OK {
                    return false
                }
            }
        }
        return ok ? output : nil
    }

    private static func unpredictPNG(data: Data, stride: Int, bpp: Int) -> Data {
        let src = [UInt8](data)
        let rowIn = stride + 1
        let rows = src.count / rowIn
        var out = [UInt8](repeating: 0, count: rows * stride)
        for r in 0..<rows {
            let filter = src[r * rowIn]
            let inBase = r * rowIn + 1
            let outBase = r * stride
            let prevBase = (r - 1) * stride
            for i in 0..<stride {
                let raw = Int(src[inBase + i])
                let left = (i >= bpp) ? Int(out[outBase + i - bpp]) : 0
                let up = (r > 0) ? Int(out[prevBase + i]) : 0
                let upLeft = (r > 0 && i >= bpp) ? Int(out[prevBase + i - bpp]) : 0
                let val: Int
                switch filter {
                case 0: val = raw
                case 1: val = raw + left
                case 2: val = raw + up
                case 3: val = raw + ((left + up) >> 1)
                case 4:
                    let p = left + up - upLeft
                    let pa = abs(p - left), pb = abs(p - up), pc = abs(p - upLeft)
                    let pr = (pa <= pb && pa <= pc) ? left : (pb <= pc ? up : upLeft)
                    val = raw + pr
                default: val = raw
                }
                out[outBase + i] = UInt8(val & 0xFF)
            }
        }
        return Data(out)
    }

    // MARK: - Low-Level Byte & Dictionary Scanners

    private func skipWS(_ i: Int) -> Int {
        var p = i
        while p < byteCount {
            let b = bytes[p]
            if b == 32 || b == 9 || b == 10 || b == 13 || b == 12 || b == 0 {
                p += 1
            } else if b == 37 { // % comment
                while p < byteCount && bytes[p] != 10 && bytes[p] != 13 { p += 1 }
            } else {
                break
            }
        }
        return p
    }

    private func matchesASCII(at pos: Int, _ s: String) -> Bool {
        let target = Array(s.utf8)
        guard pos >= 0, pos + target.count <= byteCount else { return false }
        for i in 0..<target.count {
            if bytes[pos + i] != target[i] { return false }
        }
        return true
    }

    private func findASCII(_ s: String, from start: Int) -> Int? {
        let target = Array(s.utf8)
        guard !target.isEmpty, start >= 0, start + target.count <= byteCount else { return nil }
        let limit = byteCount - target.count
        let first = target[0]
        var i = start
        while i <= limit {
            if bytes[i] == first {
                var ok = true
                for j in 1..<target.count {
                    if bytes[i + j] != target[j] { ok = false; break }
                }
                if ok { return i }
            }
            i += 1
        }
        return nil
    }

    private func asciiString(from start: Int, length: Int) -> String {
        let end = min(byteCount, start + length)
        guard start >= 0, end > start else { return "" }
        let buf = UnsafeBufferPointer(start: bytes + start, count: end - start)
        return String(decoding: buf, as: UTF8.self)
    }

    private func readIntToken(at start: Int) -> (Int, Int)? {
        var p = skipWS(start)
        var sign = 1
        if p < byteCount && bytes[p] == 45 { sign = -1; p += 1 }
        let numStart = p
        var val = 0
        while p < byteCount && bytes[p] >= 48 && bytes[p] <= 57 {
            val = val * 10 + Int(bytes[p] - 48)
            p += 1
        }
        guard p > numStart else { return nil }
        return (sign * val, p)
    }

    private func readBalancedDict(at start: Int) -> (String, Int)? {
        guard start + 1 < byteCount, bytes[start] == 60, bytes[start + 1] == 60 else { return nil }
        var depth = 0
        var p = start
        var inString = 0
        while p < byteCount {
            let b = bytes[p]
            if inString > 0 {
                if b == 92 { p += 2; continue } // backslash escape
                if b == 40 { inString += 1 }
                else if b == 41 { inString -= 1 }
                p += 1
                continue
            }
            if b == 40 { inString = 1; p += 1; continue }
            if b == 60 && p + 1 < byteCount && bytes[p + 1] == 60 {
                depth += 1
                p += 2
                continue
            }
            if b == 62 && p + 1 < byteCount && bytes[p + 1] == 62 {
                depth -= 1
                p += 2
                if depth == 0 {
                    return (asciiString(from: start, length: p - start), p)
                }
                continue
            }
            p += 1
        }
        return nil
    }

    private func readBigEndianInt(_ buf: [UInt8], offset: Int, length: Int) -> Int {
        var v = 0
        for i in 0..<length {
            v = (v << 8) | Int(buf[offset + i])
        }
        return v
    }

    // MARK: - Top-Level Key Extraction on PDF Dictionary Strings

    private func findTopLevelValueStart(in dictStr: String, key: String) -> String.Index? {
        let chars = Array(dictStr.utf8)
        let keyBytes = Array(key.utf8)
        guard chars.count >= 4, keyBytes.count >= 2 else { return nil }
        var depth = 0
        var bracketDepth = 0
        var inStr = 0
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inStr > 0 {
                if c == 92 { i += 2; continue }
                if c == 40 { inStr += 1 }
                else if c == 41 { inStr -= 1 }
                i += 1
                continue
            }
            if c == 40 { inStr = 1; i += 1; continue }
            if c == 60 && i + 1 < chars.count && chars[i + 1] == 60 { depth += 1; i += 2; continue }
            if c == 62 && i + 1 < chars.count && chars[i + 1] == 62 { depth -= 1; i += 2; continue }
            if c == 91 { bracketDepth += 1; i += 1; continue }
            if c == 93 { bracketDepth -= 1; i += 1; continue }

            if depth == 1 && bracketDepth == 0 && c == keyBytes[0] && i + keyBytes.count <= chars.count {
                var match = true
                for j in 1..<keyBytes.count {
                    if chars[i + j] != keyBytes[j] { match = false; break }
                }
                if match {
                    let nextIdx = i + keyBytes.count
                    // Ensure key boundary (not a prefix of a longer name like /Mask vs /Masked)
                    let isBoundary: Bool
                    if nextIdx >= chars.count {
                        isBoundary = true
                    } else {
                        let nc = chars[nextIdx]
                        isBoundary = nc == 32 || nc == 9 || nc == 10 || nc == 13 || nc == 47 || nc == 60 || nc == 91 || nc == 40
                    }
                    if isBoundary {
                        var vIdx = nextIdx
                        while vIdx < chars.count && (chars[vIdx] == 32 || chars[vIdx] == 9 || chars[vIdx] == 10 || chars[vIdx] == 13) {
                            vIdx += 1
                        }
                        return dictStr.utf8.index(dictStr.utf8.startIndex, offsetBy: vIdx)
                    }
                }
            }
            i += 1
        }
        return nil
    }

    private func extractRef(in dictStr: String, key: String) -> Int? {
        guard let idx = findTopLevelValueStart(in: dictStr, key: key) else { return nil }
        let sub = dictStr[idx...]
        let tokens = sub.split(whereSeparator: { $0.isWhitespace || $0.isNewline || $0 == "/" || $0 == ">" || $0 == "]" })
        guard tokens.count >= 3, let num = Int(tokens[0]), Int(tokens[1]) != nil, tokens[2] == "R" else { return nil }
        return num
    }

    private func extractInt(in dictStr: String, key: String) -> Int? {
        guard let idx = findTopLevelValueStart(in: dictStr, key: key) else { return nil }
        let sub = dictStr[idx...]
        let tokens = sub.split(whereSeparator: { $0.isWhitespace || $0.isNewline || $0 == "/" || $0 == ">" || $0 == "]" })
        guard let first = tokens.first, let val = Int(first) else { return nil }
        // Make sure it's not an indirect reference "<num> <gen> R"
        if tokens.count >= 3 && Int(tokens[1]) != nil && tokens[2] == "R" { return nil }
        return val
    }

    private func extractBool(in dictStr: String, key: String) -> Bool? {
        guard let idx = findTopLevelValueStart(in: dictStr, key: key) else { return nil }
        let sub = dictStr[idx...]
        if sub.hasPrefix("true") { return true }
        if sub.hasPrefix("false") { return false }
        return nil
    }

    private func extractName(in dictStr: String, key: String) -> String? {
        guard let idx = findTopLevelValueStart(in: dictStr, key: key) else { return nil }
        let sub = dictStr[idx...]
        guard sub.first == "/" else { return nil }
        let after = sub.dropFirst()
        let end = after.firstIndex(where: { $0.isWhitespace || $0.isNewline || $0 == "/" || $0 == "<" || $0 == ">" || $0 == "[" || $0 == "]" || $0 == "(" }) ?? after.endIndex
        return String(after[..<end])
    }

    private func extractBalancedBracket(in dictStr: String, key: String) -> String? {
        guard let idx = findTopLevelValueStart(in: dictStr, key: key) else { return nil }
        let sub = dictStr[idx...]
        guard sub.first == "[" else { return nil }
        var depth = 0
        var cur = idx
        while cur < dictStr.endIndex {
            let ch = dictStr[cur]
            if ch == "[" { depth += 1 }
            else if ch == "]" {
                depth -= 1
                if depth == 0 {
                    let innerStart = dictStr.index(after: idx)
                    return String(dictStr[innerStart..<cur])
                }
            }
            cur = dictStr.index(after: cur)
        }
        return nil
    }

    private func extractIntArray(in dictStr: String, key: String) -> [Int]? {
        guard let inner = extractBalancedBracket(in: dictStr, key: key) else { return nil }
        return inner.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).compactMap { Int($0) }
    }

    private func extractNumberArray(in dictStr: String, key: String) -> [Double]? {
        guard let inner = extractBalancedBracket(in: dictStr, key: key) else { return nil }
        return inner.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).compactMap { Double($0) }
    }

    private func resolveSubDict(in dictStr: String, key: String) -> String? {
        guard let idx = findTopLevelValueStart(in: dictStr, key: key) else { return nil }
        let sub = dictStr[idx...]
        if sub.hasPrefix("<<") {
            var depth = 0
            var cur = idx
            while cur < dictStr.endIndex {
                let next = dictStr.index(after: cur)
                if next < dictStr.endIndex && dictStr[cur] == "<" && dictStr[next] == "<" {
                    depth += 1
                    cur = dictStr.index(after: next)
                    continue
                }
                if next < dictStr.endIndex && dictStr[cur] == ">" && dictStr[next] == ">" {
                    depth -= 1
                    cur = dictStr.index(after: next)
                    if depth == 0 {
                        return String(dictStr[idx..<cur])
                    }
                    continue
                }
                cur = next
            }
            return nil
        }
        if let ref = extractRef(in: dictStr, key: key) {
            return readObjectText(objNum: ref)
        }
        return nil
    }

    private func extractAllRefs(in text: String) -> [Int] {
        let tokens = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline || $0 == "[" || $0 == "]" })
        var out: [Int] = []
        var i = 0
        while i + 2 < tokens.count {
            if tokens[i + 2] == "R", let num = Int(tokens[i]), Int(tokens[i + 1]) != nil {
                out.append(num)
                i += 3
            } else {
                i += 1
            }
        }
        return out
    }

    private func extractAllNamedRefs(in dictStr: String) -> [Int] {
        // Inside an XObject dictionary like << /Im0 12 0 R /Fm1 15 0 R >>, extract all target object numbers
        let tokens = dictStr.split(whereSeparator: { $0.isWhitespace || $0.isNewline || $0 == "<" || $0 == ">" })
        var out: [Int] = []
        var i = 0
        while i + 2 < tokens.count {
            if tokens[i + 2] == "R", let num = Int(tokens[i]), Int(tokens[i + 1]) != nil {
                out.append(num)
                i += 3
            } else {
                i += 1
            }
        }
        return out
    }
}
