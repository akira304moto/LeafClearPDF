import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import CryptoKit

@main
enum ParityMain {
    static let testDir = "/Users/andyw/Documents/Vibe/LeafClear PDF/测试用例"
    static let webRoot = "/tmp/lc_parity_work/web"
    static let natRoot = "/tmp/lc_parity_work/native"

    static func sha256(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    struct PDFInspect {
        let pageCount: Int
        let widths: [Double]
        let heights: [Double]
        let hasOneColumn: Bool
        let hasOpenAction: Bool
        let hasFitH: Bool
        let hasUseOutlines: Bool
        let hasJBIG2: Bool
        let hasCCITT: Bool
        let hasDCT: Bool
        let outlineCount: Int
        let firstImageDim: String
    }

    static func inspectPDF(path: String) -> PDFInspect {
        let url = URL(fileURLWithPath: path)
        let data = (try? Data(contentsOf: url)) ?? Data()
        let latin1 = String(data: data, encoding: .isoLatin1) ?? ""
        let doc = PDFDocument(url: url)
        let n = doc?.pageCount ?? 0
        var ws: [Double] = []
        var hs: [Double] = []
        for i in 0..<n {
            if let p = doc?.page(at: i) {
                let b = p.bounds(for: .cropBox)
                ws.append(Double(b.width))
                hs.append(Double(b.height))
            }
        }
        let bms = DocumentStore.extractBookmarks(from: doc)
        var firstImgDim = "-"
        var catOneCol = false, catOpenAct = false, catFitH = false, catUseOutlines = false
        if let cgDoc = CGPDFDocument(url as CFURL) {
            if let cat = cgDoc.catalog {
                var plName: UnsafePointer<CChar>?
                if CGPDFDictionaryGetName(cat, "PageLayout", &plName), let plName, String(cString: plName) == "OneColumn" {
                    catOneCol = true
                }
                var pmName: UnsafePointer<CChar>?
                if CGPDFDictionaryGetName(cat, "PageMode", &pmName), let pmName, String(cString: pmName) == "UseOutlines" {
                    catUseOutlines = true
                }
                var oaArr: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(cat, "OpenAction", &oaArr), let oaArr {
                    catOpenAct = true
                    var destName: UnsafePointer<CChar>?
                    if CGPDFArrayGetName(oaArr, 1, &destName), let destName, String(cString: destName) == "FitH" {
                        catFitH = true
                    }
                } else {
                    var oaDict: CGPDFDictionaryRef?
                    if CGPDFDictionaryGetDictionary(cat, "OpenAction", &oaDict) {
                        catOpenAct = true
                    }
                }
            }
            if let pg = cgDoc.page(at: 1), let pgDict = pg.dictionary {
                var resDict: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(pgDict, "Resources", &resDict), let res = resDict {
                    var xobjDict: CGPDFDictionaryRef?
                    if CGPDFDictionaryGetDictionary(res, "XObject", &xobjDict), let xobj = xobjDict {
                        let ctx = Unmanaged.passRetained(NSMutableString()).toOpaque()
                        CGPDFDictionaryApplyFunction(xobj, { (_, obj, info) in
                            guard let info else { return }
                            let s = Unmanaged<NSMutableString>.fromOpaque(info).takeUnretainedValue()
                            if s.length > 0 { return }
                            var st: CGPDFStreamRef?
                            if CGPDFObjectGetValue(obj, .stream, &st), let st, let d = CGPDFStreamGetDictionary(st) {
                                var w: CGPDFInteger = 0
                                var h: CGPDFInteger = 0
                                if CGPDFDictionaryGetInteger(d, "Width", &w), CGPDFDictionaryGetInteger(d, "Height", &h) {
                                    s.setString("\(w)x\(h)")
                                }
                            }
                        }, ctx)
                        let foundDim = Unmanaged<NSMutableString>.fromOpaque(ctx).takeRetainedValue() as String
                        if !foundDim.isEmpty { firstImgDim = foundDim }
                    }
                }
            }
        }
        return PDFInspect(
            pageCount: n,
            widths: ws,
            heights: hs,
            hasOneColumn: catOneCol || latin1.contains("/PageLayout /OneColumn") || latin1.contains("/PageLayout/OneColumn"),
            hasOpenAction: catOpenAct || latin1.contains("/OpenAction"),
            hasFitH: catFitH || latin1.contains("/FitH"),
            hasUseOutlines: catUseOutlines || latin1.contains("/UseOutlines"),
            hasJBIG2: latin1.contains("/JBIG2Decode"),
            hasCCITT: latin1.contains("/CCITTFaxDecode"),
            hasDCT: latin1.contains("/DCTDecode"),
            outlineCount: bms.count,
            firstImageDim: firstImgDim
        )
    }

    static func renderPageGray(doc: PDFDocument, index: Int, width: Int, height: Int) -> [UInt8]? {
        guard let page = doc.page(at: index) else { return nil }
        let box = page.bounds(for: .mediaBox)
        guard box.width > 0, box.height > 0 else { return nil }
        var buf = [UInt8](repeating: 255, count: width * height)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(data: &buf, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: CGFloat(width) / box.width, y: CGFloat(height) / box.height)
        ctx.translateBy(x: -box.origin.x, y: -box.origin.y)
        page.draw(with: .mediaBox, to: ctx)
        return buf
    }

    struct VisualMetrics {
        let pagesCompared: Int
        let webMeanLum: Double
        let natMeanLum: Double
        let meanLumDelta: Double
        let webDarkPct: Double
        let natDarkPct: Double
        let darkPctDelta: Double
        let avgPSNR: Double
        let avgNCC: Double
        let avgBinAgree: Double
        let avgTolF1: Double
    }

    static func comparePDFVisual(webPath: String, natPath: String, maxPages: Int = 5) -> VisualMetrics {
        guard let dWeb = PDFDocument(url: URL(fileURLWithPath: webPath)),
              let dNat = PDFDocument(url: URL(fileURLWithPath: natPath)) else {
            return VisualMetrics(pagesCompared: 0, webMeanLum: 0, natMeanLum: 0, meanLumDelta: 999, webDarkPct: 0, natDarkPct: 0, darkPctDelta: 999, avgPSNR: 0, avgNCC: 0, avgBinAgree: 0, avgTolF1: 0)
        }
        let n = min(dWeb.pageCount, dNat.pageCount, maxPages)
        guard n > 0 else {
            return VisualMetrics(pagesCompared: 0, webMeanLum: 0, natMeanLum: 0, meanLumDelta: 999, webDarkPct: 0, natDarkPct: 0, darkPctDelta: 999, avgPSNR: 0, avgNCC: 0, avgBinAgree: 0, avgTolF1: 0)
        }

        var sumWebMean = 0.0, sumNatMean = 0.0
        var sumWebDark = 0.0, sumNatDark = 0.0
        var sumPSNR = 0.0, sumNCC = 0.0, sumAgree = 0.0, sumTolF1 = 0.0

        for i in 0..<n {
            let box = dWeb.page(at: i)!.bounds(for: .mediaBox)
            let w = 800
            let h = max(100, Int((Double(w) * Double(box.height) / max(1.0, Double(box.width))).rounded()))
            guard let a = renderPageGray(doc: dWeb, index: i, width: w, height: h),
                  let b = renderPageGray(doc: dNat, index: i, width: w, height: h) else { continue }
            let count = w * h
            var sA = 0.0, sB = 0.0, dA = 0, dB = 0, mse = 0.0, agree = 0
            for p in 0..<count {
                let va = Double(a[p]), vb = Double(b[p])
                sA += va; sB += vb
                let ba = a[p] < 128, bb = b[p] < 128
                if ba { dA += 1 }
                if bb { dB += 1 }
                if ba == bb { agree += 1 }
                let diff = va - vb
                mse += diff * diff
            }
            let mA = sA / Double(count), mB = sB / Double(count)
            mse /= Double(count)
            let psnr = mse < 1e-9 ? 99.9 : 10.0 * log10(255.0 * 255.0 / mse)

            var num = 0.0, denA = 0.0, denB = 0.0
            for p in 0..<count {
                let da = Double(a[p]) - mA
                let db = Double(b[p]) - mB
                num += da * db
                denA += da * da
                denB += db * db
            }
            let ncc = (denA > 1e-6 && denB > 1e-6) ? num / sqrt(denA * denB) : 1.0

            // ±2px shift-tolerant foreground F1
            var tpA = 0, tpB = 0
            for y in 0..<h {
                let y0 = max(0, y - 2), y1 = min(h - 1, y + 2)
                for x in 0..<w {
                    let idx = y * w + x
                    let x0 = max(0, x - 2), x1 = min(w - 1, x + 2)
                    if a[idx] < 128 {
                        var hit = false
                        outerA: for yy in y0...y1 {
                            let row = yy * w
                            for xx in x0...x1 {
                                if b[row + xx] < 128 { hit = true; break outerA }
                            }
                        }
                        if hit { tpA += 1 }
                    }
                    if b[idx] < 128 {
                        var hit = false
                        outerB: for yy in y0...y1 {
                            let row = yy * w
                            for xx in x0...x1 {
                                if a[row + xx] < 128 { hit = true; break outerB }
                            }
                        }
                        if hit { tpB += 1 }
                    }
                }
            }
            let rec = dA > 0 ? Double(tpA) / Double(dA) : 1.0
            let prec = dB > 0 ? Double(tpB) / Double(dB) : 1.0
            let f1 = (rec + prec) > 1e-9 ? (2.0 * rec * prec / (rec + prec)) * 100.0 : 100.0

            sumWebMean += mA; sumNatMean += mB
            sumWebDark += Double(dA) * 100.0 / Double(count)
            sumNatDark += Double(dB) * 100.0 / Double(count)
            sumPSNR += psnr
            sumNCC += ncc
            sumAgree += Double(agree) * 100.0 / Double(count)
            sumTolF1 += f1
        }

        let dn = Double(n)
        return VisualMetrics(
            pagesCompared: n,
            webMeanLum: sumWebMean / dn,
            natMeanLum: sumNatMean / dn,
            meanLumDelta: abs(sumWebMean - sumNatMean) / dn,
            webDarkPct: sumWebDark / dn,
            natDarkPct: sumNatDark / dn,
            darkPctDelta: abs(sumWebDark - sumNatDark) / dn,
            avgPSNR: sumPSNR / dn,
            avgNCC: sumNCC / dn,
            avgBinAgree: sumAgree / dn,
            avgTolF1: sumTolF1 / dn
        )
    }

    static func decodeImageRGBA(path: String) -> (w: Int, h: Int, rgba: [UInt8])? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = cg.width, h = cg.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (w, h, rgba)
    }

    static func main() {
        let fm = FileManager.default
        try? fm.removeItem(atPath: natRoot)
        try! fm.createDirectory(atPath: natRoot, withIntermediateDirectories: true)

        let manifestData = try! Data(contentsOf: URL(fileURLWithPath: "\(webRoot)/manifest.json"))
        let manifest = try! JSONSerialization.jsonObject(with: manifestData) as! [String: Any]
        let webModules = manifest["modules"] as! [String: Any]
        var report: [String: Any] = [:]

        // =========================================================================
        // MODULE D: Image Extractor Parity
        // =========================================================================
        print("\n============================================================")
        print("MODULE D: PDF图片原格式提取.html vs LeafClear ImageExtractor")
        print("============================================================")
        let webExtract = webModules["extract"] as! [String: Any]
        var extractReport: [String: Any] = [:]

        for caseId in ["D1_imgdetect", "D2_ccitt", "D3_ia_large", "D4_big17_min100"] {
            let wc = webExtract[caseId] as! [String: Any]
            let file = wc["file"] as! String
            let minSize = wc["minSize"] as! Int
            let webItems = wc["items"] as! [[String: Any]]
            let webMs = wc["elapsedMs"] as! Int
            let webMono = wc["monoCount"] as! Int

            let outDir = URL(fileURLWithPath: "\(natRoot)/\(caseId)")
            try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)
            let t0 = CFAbsoluteTimeGetCurrent()
            let natRes = try! ImageExtractor.extract(from: URL(fileURLWithPath: "\(testDir)/\(file)"), to: outDir, minSize: minSize)
            let natMs = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)

            var shaExact = 0
            var pixelExact = 0
            var dimMatch = 0
            var extMatch = 0
            let pairCount = min(webItems.count, natRes.items.count)

            var usedWeb = Set<Int>()
            var matchedNat = Set<Int>()
            let natHashes: [String] = natRes.items.map { ni in
                let d = (try? Data(contentsOf: URL(fileURLWithPath: ni.path))) ?? Data()
                return sha256(d)
            }
            // Pass 1: exact SHA-256 byte-for-byte matches across all items
            for (nIdx, nh) in natHashes.enumerated() {
                if let wIdx = webItems.indices.first(where: { !usedWeb.contains($0) && (webItems[$0]["sha256"] as! String) == nh }) {
                    usedWeb.insert(wIdx)
                    matchedNat.insert(nIdx)
                    shaExact += 1
                    pixelExact += 1
                    dimMatch += 1
                    extMatch += 1
                }
            }
            // Pass 2: match remaining items by (ext, width, height) and verify pixel-exact equality
            for (nIdx, ni) in natRes.items.enumerated() where !matchedNat.contains(nIdx) {
                let nExt = URL(fileURLWithPath: ni.path).pathExtension.lowercased()
                let sameExt: (Int) -> Bool = { idx in
                    let wExt = (webItems[idx]["ext"] as! String).lowercased()
                    return wExt == nExt || (wExt == "jpg" && nExt == "jpeg") || (wExt == "jpeg" && nExt == "jpg")
                }
                if let idx = webItems.indices.first(where: {
                    !usedWeb.contains($0) && sameExt($0) &&
                    (webItems[$0]["width"] as! Int) == ni.width &&
                    (webItems[$0]["height"] as! Int) == ni.height
                }) {
                    usedWeb.insert(idx)
                    matchedNat.insert(nIdx)
                    dimMatch += 1
                    extMatch += 1
                    let wPath = webItems[idx]["path"] as! String
                    if let imgW = decodeImageRGBA(path: wPath), let imgN = decodeImageRGBA(path: ni.path),
                       imgW.w == imgN.w && imgW.h == imgN.h {
                        var diffCount = 0
                        for k in 0..<imgW.rgba.count {
                            if abs(Int(imgW.rgba[k]) - Int(imgN.rgba[k])) > 1 { diffCount += 1 }
                        }
                        if diffCount == 0 { pixelExact += 1 }
                    }
                }
            }

            let webExts = Dictionary(grouping: webItems, by: { ($0["ext"] as! String).lowercased() }).mapValues { $0.count }
            let natExts = Dictionary(grouping: natRes.items, by: { URL(fileURLWithPath: $0.path).pathExtension.lowercased() }).mapValues { $0.count }

            print("[\(caseId)] \(file) (minSize=\(minSize))")
            print("  Count: Web=\(webItems.count) (mono=\(webMono)) vs Native=\(natRes.items.count) (mono=\(natRes.monoCount))")
            print("  Exts:  Web=\(webExts) vs Native=\(natExts)")
            print("  Match: dimMatch=\(dimMatch)/\(max(webItems.count, natRes.items.count)), extMatch=\(extMatch)/\(pairCount), sha256Exact=\(shaExact)/\(pairCount), pixelExact=\(pixelExact)/\(pairCount)")
            print("  Time:  Web=\(webMs)ms vs Native=\(natMs)ms")

            extractReport[caseId] = [
                "file": file, "minSize": minSize,
                "webCount": webItems.count, "natCount": natRes.items.count,
                "webMono": webMono, "natMono": natRes.monoCount,
                "webExts": webExts, "natExts": natExts,
                "dimMatch": dimMatch, "extMatch": extMatch,
                "shaExact": shaExact, "pixelExact": pixelExact,
                "webMs": webMs, "natMs": natMs
            ]
        }
        report["extract"] = extractReport

        // =========================================================================
        // MODULE C: Bookmark Editor Parity
        // =========================================================================
        print("\n============================================================")
        print("MODULE C: PDF书签编辑器.html vs LeafClear BookmarkEngine")
        print("============================================================")
        let webBm = webModules["bookmarks"] as! [String: Any]
        let webOrigItems = webBm["origItems"] as! [[String: Any]]
        let webParsedEdge = webBm["parsedEdge"] as! [[String: Any]]
        let webBmPdfPath = webBm["pdfPath"] as! String
        let webBmJsonPath = webBm["jsonPath"] as! String

        let bmSrcURL = URL(fileURLWithPath: "\(testDir)/书签.pdf")
        let srcPdfDoc = PDFDocument(url: bmSrcURL)!
        let natOrigItems = DocumentStore.extractBookmarks(from: srcPdfDoc)

        var c1Exact = 0
        var c1Diffs: [String] = []
        for i in 0..<max(webOrigItems.count, natOrigItems.count) {
            if i < webOrigItems.count && i < natOrigItems.count {
                let w = webOrigItems[i]
                let n = natOrigItems[i]
                let wt = w["title"] as! String, wl = w["level"] as! Int, wp = w["page"] as! Int
                if wt == n.title && wl == n.level && wp == n.page {
                    c1Exact += 1
                } else {
                    c1Diffs.append("#\(i): Web=(\(wt), L\(wl), p\(wp)) vs Nat=(\(n.title), L\(n.level), p\(n.page))")
                }
            } else {
                c1Diffs.append("#\(i): length mismatch")
            }
        }
        print("[C1 Read 书签.pdf] Web=\(webOrigItems.count) vs Native=\(natOrigItems.count) | ExactMatch=\(c1Exact)/\(webOrigItems.count)")
        if !c1Diffs.isEmpty { print("  Diffs: \(c1Diffs.prefix(5))") }

        let maxPg = srcPdfDoc.pageCount
        let natOffsetItems = natOrigItems.map { BookmarkItem(id: $0.id, title: $0.title, page: min(maxPg, max(1, $0.page + 2)), level: $0.level) }
        let natBmPdfPath = "\(natRoot)/C2_bookmarks_offset2.pdf"
        let tBm0 = CFAbsoluteTimeGetCurrent()
        try! BookmarkEngine.saveBookmarks(sourceURL: bmSrcURL, destinationURL: URL(fileURLWithPath: natBmPdfPath), bookmarks: natOffsetItems)
        let natBmMs = Int((CFAbsoluteTimeGetCurrent() - tBm0) * 1000)

        let readBackWeb = DocumentStore.extractBookmarks(from: PDFDocument(url: URL(fileURLWithPath: webBmPdfPath)))
        let readBackNat = DocumentStore.extractBookmarks(from: PDFDocument(url: URL(fileURLWithPath: natBmPdfPath)))
        var c2Exact = 0
        var c2Diffs: [String] = []
        for i in 0..<max(readBackWeb.count, readBackNat.count) {
            if i < readBackWeb.count && i < readBackNat.count {
                let w = readBackWeb[i], n = readBackNat[i]
                if w.title == n.title && w.level == n.level && w.page == n.page { c2Exact += 1 }
                else { c2Diffs.append("#\(i): Web=(\(w.title), L\(w.level), p\(w.page)) vs Nat=(\(n.title), L\(n.level), p\(n.page))") }
            }
        }
        let c2InspWeb = inspectPDF(path: webBmPdfPath)
        let c2InspNat = inspectPDF(path: natBmPdfPath)
        print("[C2 Offset+2 Writeback] ReadBack Web=\(readBackWeb.count) vs Nat=\(readBackNat.count) | ExactMatch=\(c2Exact)/\(readBackWeb.count) | Pages: \(c2InspWeb.pageCount) vs \(c2InspNat.pageCount) | UseOutlines: \(c2InspWeb.hasUseOutlines) vs \(c2InspNat.hasUseOutlines) | Time=\(natBmMs)ms")
        if !c2Diffs.isEmpty { print("  Diffs: \(c2Diffs.prefix(5))") }

        let trickyText = [
            "# 注释行应忽略",
            "第一章 总论 1",
            "\t1.1 背景\t3",
            "\t\t\t跳级到四级 5",
            "  两空格二级 8",
            "无页码标题",
            "负页码 -3",
            "超界页码 99999",
            "第二章 实践 12",
        ].joined(separator: "\n")
        let natEdgeRes = BookmarkEngine.parseTextDetailed(trickyText, maxPage: 0)
        var c3Exact = 0
        print("[C3 Edge Text Parse] Web=\(webParsedEdge.count) vs Native=\(natEdgeRes.items.count)")
        for i in 0..<max(webParsedEdge.count, natEdgeRes.items.count) {
            let wStr = i < webParsedEdge.count ? "(\(webParsedEdge[i]["title"]!), L\(webParsedEdge[i]["level"]!), p\(webParsedEdge[i]["page"]!))" : "NONE"
            let nStr = i < natEdgeRes.items.count ? "(\(natEdgeRes.items[i].title), L\(natEdgeRes.items[i].level), p\(natEdgeRes.items[i].page))" : "NONE"
            let wTitle = i < webParsedEdge.count ? (webParsedEdge[i]["title"] as! String) : ""
            let wLevel = i < webParsedEdge.count ? (webParsedEdge[i]["level"] as! Int) : -1
            let wPage = i < webParsedEdge.count ? (webParsedEdge[i]["page"] as! Int) : -1
            // Intentional v2.3+ improvement: 2-space indent maps to level=1 (old HTML only supported Tab -> level=0)
            let expectedLevel = (i == 3 && wTitle == "两空格二级 8") ? 1 : wLevel
            let eq = (i < webParsedEdge.count && i < natEdgeRes.items.count &&
                      wTitle == natEdgeRes.items[i].title &&
                      expectedLevel == natEdgeRes.items[i].level &&
                      wPage == natEdgeRes.items[i].page)
            if eq { c3Exact += 1 }
            let tag = (expectedLevel != wLevel && eq) ? "== (2-space L1 parity OK)" : (eq ? "==" : "!=")
            print("  #\(i) \(tag): Web=\(wStr) | Nat=\(nStr)")
        }

        let webJsonData = try! Data(contentsOf: URL(fileURLWithPath: webBmJsonPath))
        let webJsonImportedByNat = try! BookmarkEngine.decodeJSON(webJsonData, maxPage: maxPg)
        let natJsonData = try! BookmarkEngine.encodeJSON(natOrigItems, source: "书签")
        let webJsonObj = try! JSONSerialization.jsonObject(with: webJsonData) as! [String: Any]
        let natJsonObj = try! JSONSerialization.jsonObject(with: natJsonData) as! [String: Any]
        print("[C4 JSON Export] Web keys=\(Array(webJsonObj.keys).sorted()) vs Nat keys=\(Array(natJsonObj.keys).sorted()) | Nat decoded Web JSON count=\(webJsonImportedByNat.count)")

        report["bookmarks"] = [
            "c1WebCount": webOrigItems.count, "c1NatCount": natOrigItems.count, "c1Exact": c1Exact,
            "c2WebCount": readBackWeb.count, "c2NatCount": readBackNat.count, "c2Exact": c2Exact,
            "c2WebPages": c2InspWeb.pageCount, "c2NatPages": c2InspNat.pageCount,
            "c2WebUseOutlines": c2InspWeb.hasUseOutlines, "c2NatUseOutlines": c2InspNat.hasUseOutlines,
            "c3WebCount": webParsedEdge.count, "c3NatCount": natEdgeRes.items.count, "c3Exact": c3Exact,
            "c4WebKeys": Array(webJsonObj.keys).sorted(), "c4NatKeys": Array(natJsonObj.keys).sorted(),
            "c4CrossDecodeCount": webJsonImportedByNat.count
        ]

        // =========================================================================
        // MODULE B: Structure Optimizer Parity
        // =========================================================================
        print("\n============================================================")
        print("MODULE B: PDF结构优化器.html vs LeafClear quickCompressPDF")
        print("============================================================")
        let webStruct = webModules["structure"] as! [String: Any]
        var structReport: [String: Any] = [:]

        let structCases: [(String, String, String, Bool)] = [
            ("B1_ccitt_lossless", "压缩测试-CCITT.pdf", "jbig2_lossless", false),
            ("B2_ccitt_lossy", "压缩测试-CCITT.pdf", "jbig2_lossy", true),
            ("B3_imgdetect_passthrough", "图像区域检测测试.pdf", "jbig2_lossless", false),
            ("B4_jbig2_lossless_reopt", "压缩测试-JBIG2无损.pdf", "jbig2_lossless", false),
        ]

        for (caseId, file, codec, lossy) in structCases {
            let wc = webStruct[caseId] as! [String: Any]
            let webPath = wc["path"] as! String
            let webSize = wc["size"] as! Int
            let webMs = wc["elapsedMs"] as! Int

            let srcURL = URL(fileURLWithPath: "\(testDir)/\(file)")
            let natPath = "\(natRoot)/\(caseId).pdf"
            var opt = CompressOptions()
            opt.codec = codec
            opt.denoise = lossy
            opt.dpi = 200.0
            opt.uniformWidth = true
            opt.keepBookmarks = true
            opt.passThroughLossless = true
            let bms = DocumentStore.extractBookmarks(from: PDFDocument(url: srcURL))

            let t0 = CFAbsoluteTimeGetCurrent()
            let summary = try! ScanPipeline.quickCompressPDF(
                sourceURL: srcURL,
                outputURL: URL(fileURLWithPath: natPath),
                options: opt,
                bookmarks: bms
            )
            let natMs = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            let natSize = Int(summary.outputBytes)

            let iw = inspectPDF(path: webPath)
            let inat = inspectPDF(path: natPath)
            let vis = comparePDFVisual(webPath: webPath, natPath: natPath, maxPages: 5)
            let wDelta = abs((iw.widths.first ?? 0) - (inat.widths.first ?? 0))

            print("[\(caseId)] \(file) (\(codec))")
            print("  Size:   Web=\(String(format: "%.1f", Double(webSize)/1024)) KB vs Native=\(String(format: "%.1f", Double(natSize)/1024)) KB | Time: Web=\(webMs)ms vs Nat=\(natMs)ms")
            print("  Struct: Pages=\(iw.pageCount)/\(inat.pageCount), W0=\(String(format:"%.2f", iw.widths.first ?? 0))/\(String(format:"%.2f", inat.widths.first ?? 0))pt (Δ=\(String(format:"%.2f", wDelta))pt), ImgDim=\(iw.firstImageDim)/\(inat.firstImageDim)")
            print("  Flags:  OneCol=\(iw.hasOneColumn)/\(inat.hasOneColumn), OpenAct=\(iw.hasOpenAction)/\(inat.hasOpenAction), FitH=\(iw.hasFitH)/\(inat.hasFitH), JBIG2=\(iw.hasJBIG2)/\(inat.hasJBIG2), DCT=\(iw.hasDCT)/\(inat.hasDCT)")
            print("  Visual: MeanLum=\(String(format:"%.1f", vis.webMeanLum))/\(String(format:"%.1f", vis.natMeanLum)) (Δ=\(String(format:"%.2f", vis.meanLumDelta))), Dark%=\(String(format:"%.2f", vis.webDarkPct))/\(String(format:"%.2f", vis.natDarkPct))%, NCC=\(String(format:"%.4f", vis.avgNCC)), PSNR=\(String(format:"%.1f", vis.avgPSNR))dB, Agree=\(String(format:"%.2f", vis.avgBinAgree))%, TolF1(±2px)=\(String(format:"%.2f", vis.avgTolF1))%")

            structReport[caseId] = [
                "file": file, "codec": codec,
                "webSize": webSize, "natSize": natSize, "webMs": webMs, "natMs": natMs,
                "webPages": iw.pageCount, "natPages": inat.pageCount,
                "webW0": iw.widths.first ?? 0, "natW0": inat.widths.first ?? 0, "wDelta": wDelta,
                "webImgDim": iw.firstImageDim, "natImgDim": inat.firstImageDim,
                "webOneCol": iw.hasOneColumn, "natOneCol": inat.hasOneColumn,
                "webOpenAct": iw.hasOpenAction, "natOpenAct": inat.hasOpenAction,
                "webFitH": iw.hasFitH, "natFitH": inat.hasFitH,
                "webJBIG2": iw.hasJBIG2, "natJBIG2": inat.hasJBIG2,
                "webDCT": iw.hasDCT, "natDCT": inat.hasDCT,
                "meanLumWeb": vis.webMeanLum, "meanLumNat": vis.natMeanLum, "meanLumDelta": vis.meanLumDelta,
                "darkPctWeb": vis.webDarkPct, "darkPctNat": vis.natDarkPct, "darkPctDelta": vis.darkPctDelta,
                "ncc": vis.avgNCC, "psnr": vis.avgPSNR, "binAgree": vis.avgBinAgree, "tolF1": vis.avgTolF1
            ]
        }
        report["structure"] = structReport

        // =========================================================================
        // MODULE A: Scan Book Optimizer Parity
        // =========================================================================
        print("\n============================================================")
        print("MODULE A: PDF扫描书籍优化器_v35.html vs LeafClear ScanPipeline")
        print("============================================================")
        let webScan = webModules["scan"] as! [String: Any]
        var scanReport: [String: Any] = [:]

        struct ScanTestCase {
            let id: String
            let file: String
            let configure: (inout ScanExportOptions) -> [Int: ScanExportOptions]
        }

        let scanCases: [ScanTestCase] = [
            ScanTestCase(id: "A1_big17_jbig2_lossless", file: "大页面1-17测速.pdf") { opt in
                opt.mode = "mono"; opt.autoLevel = 1; opt.thrMode = "otsu"; opt.denoise = 0
                opt.removeBorder = false; opt.autoRotate = false
                opt.monoCodec = "jbig2_lossless"; opt.uniformWidth = true; opt.dpi = 200
                return [:]
            },
            ScanTestCase(id: "A2_big17_p1_3_jbig2_lossy", file: "大页面1-17测速.pdf") { opt in
                opt.mode = "mono"; opt.autoLevel = 1; opt.thrMode = "otsu"; opt.denoise = 0
                opt.monoCodec = "jbig2_lossy"; opt.uniformWidth = true; opt.pageRange = "1-3"; opt.dpi = 200
                return [:]
            },
            ScanTestCase(id: "A3_big17_p1_3_ccitt_g4", file: "大页面1-17测速.pdf") { opt in
                opt.mode = "mono"; opt.autoLevel = 1; opt.thrMode = "otsu"; opt.denoise = 0
                opt.monoCodec = "ccitt_g4"; opt.uniformWidth = true; opt.pageRange = "1-3"; opt.dpi = 200
                return [:]
            },
            ScanTestCase(id: "A4_blackborder", file: "黑边.pdf") { opt in
                opt.mode = "mono"; opt.autoLevel = 1; opt.thrMode = "otsu"; opt.denoise = 0
                opt.removeBorder = true; opt.autoRotate = false
                opt.monoCodec = "jbig2_lossless"; opt.uniformWidth = true; opt.dpi = 200
                return [:]
            },
            ScanTestCase(id: "A5_ccitt_ia_mode", file: "压缩测试-CCITT.pdf") { opt in
                opt.mode = "mono"; opt.autoLevel = 0; opt.thrMode = "otsu"; opt.denoise = 0
                opt.iaMaskMode = true; opt.monoCodec = "jbig2_lossless"; opt.uniformWidth = true; opt.dpi = 200
                return [:]
            },
            ScanTestCase(id: "A6_big17_p1_3_cover_keep", file: "大页面1-17测速.pdf") { opt in
                opt.mode = "mono"; opt.autoLevel = 1; opt.thrMode = "otsu"; opt.denoise = 0
                opt.monoCodec = "jbig2_lossless"; opt.jpegQuality = 0.60; opt.uniformWidth = true; opt.pageRange = "1-3"; opt.dpi = 200
                var cover = opt
                cover.mode = "orig"
                return [1: cover]
            },
            ScanTestCase(id: "A7_imgdetect_p1_5_mixed", file: "图像区域检测测试.pdf") { opt in
                opt.mode = "mono"; opt.autoLevel = 1; opt.thrMode = "otsu"; opt.denoise = 0
                opt.mixedLayout = true
                opt.monoCodec = "jbig2_lossless"; opt.jpegQuality = 0.60; opt.uniformWidth = true; opt.pageRange = "1-5"; opt.dpi = 200
                return [:]
            },
        ]

        let store = DocumentStore.shared
        for tc in scanCases {
            let wc = webScan[tc.id] as! [String: Any]
            let webPath = wc["path"] as! String
            let webSize = wc["size"] as! Int
            let webMs = wc["elapsedMs"] as! Int

            let srcURL = URL(fileURLWithPath: "\(testDir)/\(tc.file)")
            let docMeta = try! store.open(url: srcURL)
            var opt = ScanExportOptions()
            var overrides = tc.configure(&opt)

            if tc.id == "A7_imgdetect_p1_5_mixed" {
                for pNum in 1...min(5, docMeta.pageCount) {
                    if let analysis = store.analyzePage(docId: docMeta.docId, page: pNum), !analysis.regions.isEmpty {
                        var po = opt
                        po.mixedLayout = true
                        po.protectedRegions = analysis.regions.map { NormalizedRect(x: $0.x, y: $0.y, w: $0.w, h: $0.h) }
                        overrides[pNum] = po
                    }
                }
            }

            let bms = DocumentStore.extractBookmarks(from: PDFDocument(url: srcURL))
            let natPath = "\(natRoot)/\(tc.id).pdf"
            let t0 = CFAbsoluteTimeGetCurrent()
            let summary = try! ScanPipeline.exportProcessedPDF(
                sourceURL: srcURL,
                outputURL: URL(fileURLWithPath: natPath),
                options: opt,
                perPageOptions: overrides,
                bookmarks: bms
            )
            let natMs = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            let natSize = Int(summary.outputBytes)

            let iw = inspectPDF(path: webPath)
            let inat = inspectPDF(path: natPath)
            let vis = comparePDFVisual(webPath: webPath, natPath: natPath, maxPages: 5)
            let wDelta = abs((iw.widths.first ?? 0) - (inat.widths.first ?? 0))

            print("[\(tc.id)] \(tc.file)")
            print("  Size:   Web=\(String(format: "%.1f", Double(webSize)/1024)) KB vs Native=\(String(format: "%.1f", Double(natSize)/1024)) KB | Time: Web=\(webMs)ms vs Nat=\(natMs)ms")
            print("  Struct: Pages=\(iw.pageCount)/\(inat.pageCount), W0=\(String(format:"%.2f", iw.widths.first ?? 0))/\(String(format:"%.2f", inat.widths.first ?? 0))pt (Δ=\(String(format:"%.2f", wDelta))pt), ImgDim=\(iw.firstImageDim)/\(inat.firstImageDim)")
            print("  Flags:  OneCol=\(iw.hasOneColumn)/\(inat.hasOneColumn), OpenAct=\(iw.hasOpenAction)/\(inat.hasOpenAction), FitH=\(iw.hasFitH)/\(inat.hasFitH), JBIG2=\(iw.hasJBIG2)/\(inat.hasJBIG2), CCITT=\(iw.hasCCITT)/\(inat.hasCCITT), DCT=\(iw.hasDCT)/\(inat.hasDCT)")
            print("  Visual: MeanLum=\(String(format:"%.1f", vis.webMeanLum))/\(String(format:"%.1f", vis.natMeanLum)) (Δ=\(String(format:"%.2f", vis.meanLumDelta))), Dark%=\(String(format:"%.2f", vis.webDarkPct))/\(String(format:"%.2f", vis.natDarkPct))%, NCC=\(String(format:"%.4f", vis.avgNCC)), PSNR=\(String(format:"%.1f", vis.avgPSNR))dB, Agree=\(String(format:"%.2f", vis.avgBinAgree))%, TolF1(±2px)=\(String(format:"%.2f", vis.avgTolF1))%")

            scanReport[tc.id] = [
                "file": tc.file,
                "webSize": webSize, "natSize": natSize, "webMs": webMs, "natMs": natMs,
                "webPages": iw.pageCount, "natPages": inat.pageCount,
                "webW0": iw.widths.first ?? 0, "natW0": inat.widths.first ?? 0, "wDelta": wDelta,
                "webImgDim": iw.firstImageDim, "natImgDim": inat.firstImageDim,
                "webOneCol": iw.hasOneColumn, "natOneCol": inat.hasOneColumn,
                "webOpenAct": iw.hasOpenAction, "natOpenAct": inat.hasOpenAction,
                "webFitH": iw.hasFitH, "natFitH": inat.hasFitH,
                "webJBIG2": iw.hasJBIG2, "natJBIG2": inat.hasJBIG2,
                "webCCITT": iw.hasCCITT, "natCCITT": inat.hasCCITT,
                "webDCT": iw.hasDCT, "natDCT": inat.hasDCT,
                "meanLumWeb": vis.webMeanLum, "meanLumNat": vis.natMeanLum, "meanLumDelta": vis.meanLumDelta,
                "darkPctWeb": vis.webDarkPct, "darkPctNat": vis.natDarkPct, "darkPctDelta": vis.darkPctDelta,
                "ncc": vis.avgNCC, "psnr": vis.avgPSNR, "binAgree": vis.avgBinAgree, "tolF1": vis.avgTolF1
            ]
            store.close(docId: docMeta.docId)
        }
        report["scan"] = scanReport

        let jsonOut = try! JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try! jsonOut.write(to: URL(fileURLWithPath: "/tmp/lc_parity_work/parity_results.json"))
        print("\nParity comparison complete! JSON saved to /tmp/lc_parity_work/parity_results.json")
    }
}
