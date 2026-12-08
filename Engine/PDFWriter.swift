import Foundation
import CoreGraphics

enum PDFPageImageEncoding {
    case jbig2(data: Data, width: Int, height: Int, globals: Data? = nil, decode: [Double]? = nil)
    case ccittG4(data: Data, width: Int, height: Int)
    case jpegGray(data: Data, width: Int, height: Int)
    case jpegRGB(data: Data, width: Int, height: Int)
}

struct PDFPageOverlay {
    let rect: NormalizedRect // top-left origin normalized [0..1]
    let image: PDFPageImageEncoding
    let points: [NormalizedPoint]? // optional 4-vertex polygon in page normalized [0..1] coords

    init(rect: NormalizedRect, image: PDFPageImageEncoding, points: [NormalizedPoint]? = nil) {
        self.rect = rect
        self.image = image
        self.points = points
    }
}

struct PDFOutputPage {
    let pageWidthPt: Double
    let pageHeightPt: Double
    let image: PDFPageImageEncoding
    let overlays: [PDFPageOverlay]
    let ocrLines: [OCRTextBox]

    init(
        pageWidthPt: Double,
        pageHeightPt: Double,
        image: PDFPageImageEncoding,
        overlays: [PDFPageOverlay] = [],
        ocrLines: [OCRTextBox] = []
    ) {
        self.pageWidthPt = pageWidthPt
        self.pageHeightPt = pageHeightPt
        self.image = image
        self.overlays = overlays
        self.ocrLines = ocrLines
    }
}

final class NativePDFWriter {
    private var objects: [Data] = []
    private var jbig2GlobalsCache: [Data: Int] = [:]

    private func addObject(_ data: Data) -> Int {
        objects.append(data)
        return objects.count // 1-based PDF object number
    }

    private func addObject(_ string: String) -> Int {
        addObject(Data(string.utf8))
    }

    private func addJBIG2GlobalsObject(_ globals: Data) -> Int {
        if let existing = jbig2GlobalsCache[globals] {
            return existing
        }
        var obj = Data("<< /Length \(globals.count) >>\nstream\n".utf8)
        obj.append(globals)
        obj.append(Data("\nendstream".utf8))
        let id = addObject(obj)
        jbig2GlobalsCache[globals] = id
        return id
    }

    private func addImageObject(_ image: PDFPageImageEncoding) -> Int {
        switch image {
        case let .jbig2(data, w, h, globals, decode):
            // PDF /JBIG2Decode maps JBIG2 ink=1 -> DeviceGray 0 (black) and paper=0 -> 1 (white)
            // under default /Decode [0 1]; raw IA pass-through may supply custom /Decode and /JBIG2Globals.
            var extra = ""
            if let dec = decode, dec.count == 2 {
                extra += String(format: " /Decode [%.4g %.4g]", dec[0], dec[1])
            }
            if let g = globals, !g.isEmpty {
                let gId = addJBIG2GlobalsObject(g)
                extra += " /DecodeParms << /JBIG2Globals \(gId) 0 R >>"
            }
            var dict = Data("<< /Type /XObject /Subtype /Image /Width \(w) /Height \(h) /ColorSpace /DeviceGray /BitsPerComponent 1 /Filter /JBIG2Decode\(extra) /Length \(data.count) >>\nstream\n".utf8)
            dict.append(data)
            dict.append(Data("\nendstream".utf8))
            return addObject(dict)

        case let .ccittG4(data, w, h):
            var dict = Data("<< /Type /XObject /Subtype /Image /Width \(w) /Height \(h) /ColorSpace /DeviceGray /BitsPerComponent 1 /Filter /CCITTFaxDecode /DecodeParms << /K -1 /Columns \(w) /Rows \(h) /BlackIs1 false >> /Length \(data.count) >>\nstream\n".utf8)
            dict.append(data)
            dict.append(Data("\nendstream".utf8))
            return addObject(dict)

        case let .jpegGray(data, w, h):
            var dict = Data("<< /Type /XObject /Subtype /Image /Width \(w) /Height \(h) /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /DCTDecode /Length \(data.count) >>\nstream\n".utf8)
            dict.append(data)
            dict.append(Data("\nendstream".utf8))
            return addObject(dict)

        case let .jpegRGB(data, w, h):
            var dict = Data("<< /Type /XObject /Subtype /Image /Width \(w) /Height \(h) /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length \(data.count) >>\nstream\n".utf8)
            dict.append(data)
            dict.append(Data("\nendstream".utf8))
            return addObject(dict)
        }
    }

    /// Writes a valid PDF 1.4 file with optional uniform page width scaling and nested UTF-16BE bookmarks.
    static func write(
        pages: [PDFOutputPage],
        bookmarks: [BookmarkItem],
        uniformWidthPt: Double? = nil,
        to url: URL,
        preserveCreationDate: Date? = nil
    ) throws {
        guard !pages.isEmpty else {
            throw NSError(domain: "LeafClearPDF", code: 20, userInfo: [NSLocalizedDescriptionKey: "没有可导出的页面"])
        }

        let writer = NativePDFWriter()
        // Reserve object 1 = Catalog, object 2 = Pages
        let catalogId = writer.addObject("")
        let pagesId = writer.addObject("")

        // Shared minimal Type0 Unicode CIDFont for invisible searchable OCR text layer (3 Tr)
        var usedCodeUnits = Set<UInt16>()
        for p in pages {
            for line in p.ocrLines {
                for u in line.text.utf16 { usedCodeUnits.insert(u) }
            }
        }
        let ocrFontObjId: Int? = usedCodeUnits.isEmpty ? nil : writer.addInvisibleUnicodeOCRFont(usedCodeUnits: Array(usedCodeUnits).sorted())

        var pageIds: [Int] = []
        var pageHeights: [Double] = []
        pageIds.reserveCapacity(pages.count)
        pageHeights.reserveCapacity(pages.count)

        for (idx, p) in pages.enumerated() {
            let finalW: Double
            let finalH: Double
            if let targetW = uniformWidthPt, targetW > 10, p.pageWidthPt > 1 {
                let ratio = targetW / p.pageWidthPt
                finalW = targetW
                finalH = p.pageHeightPt * ratio
            } else {
                finalW = max(1, p.pageWidthPt)
                finalH = max(1, p.pageHeightPt)
            }

            let imgName = "Im\(idx + 1)"
            let imgObjId = writer.addImageObject(p.image)

            var xobjEntries: [String] = ["/\(imgName) \(imgObjId) 0 R"]
            var contentLines: [String] = [String(format: "q %.3f 0 0 %.3f 0 0 cm /%@ Do Q", finalW, finalH, imgName)]

            for (ovIdx, ov) in p.overlays.enumerated() {
                let ovName = "Ov\(idx + 1)_\(ovIdx + 1)"
                let ovId = writer.addImageObject(ov.image)
                xobjEntries.append("/\(ovName) \(ovId) 0 R")
                let rw = max(1.0, ov.rect.w * finalW)
                let rh = max(1.0, ov.rect.h * finalH)
                let rx = ov.rect.x * finalW
                // PDF coordinates have bottom-left origin; NormalizedRect has top-left origin.
                let ry = finalH * (1.0 - ov.rect.y - ov.rect.h)
                if let pts = ov.points, pts.count == 4 {
                    // 1:1 v35.html PDFW: arbitrary 4-vertex polygon clip path (`m l l l h W n`)
                    let x0 = pts[0].x * finalW, y0 = finalH * (1.0 - pts[0].y)
                    let x1 = pts[1].x * finalW, y1 = finalH * (1.0 - pts[1].y)
                    let x2 = pts[2].x * finalW, y2 = finalH * (1.0 - pts[2].y)
                    let x3 = pts[3].x * finalW, y3 = finalH * (1.0 - pts[3].y)
                    contentLines.append(String(
                        format: "q %.3f %.3f m %.3f %.3f l %.3f %.3f l %.3f %.3f l h W n %.3f 0 0 %.3f %.3f %.3f cm /%@ Do Q",
                        x0, y0, x1, y1, x2, y2, x3, y3, rw, rh, rx, ry, ovName
                    ))
                } else {
                    contentLines.append(String(format: "q %.3f 0 0 %.3f %.3f %.3f cm /%@ Do Q", rw, rh, rx, ry, ovName))
                }
            }

            if !p.ocrLines.isEmpty, ocrFontObjId != nil {
                contentLines.append("BT /F_OCR 1 Tf 3 Tr")
                for line in p.ocrLines {
                    let utf16 = Array(line.text.utf16)
                    guard !utf16.isEmpty else { continue }
                    let fontSize = max(4.0, line.h * finalH * 0.92)
                    let xPt = line.x * finalW
                    let yPt = finalH * (1.0 - line.y - line.h) + fontSize * 0.12
                    let estWidth = max(1.0, Double(utf16.count) * fontSize)
                    let targetW = max(1.0, line.w * finalW)
                    let hScale = max(20.0, min(400.0, (targetW / estWidth) * 100.0))
                    var hex = ""
                    hex.reserveCapacity(utf16.count * 4)
                    for u in utf16 {
                        Self.appendHexUInt16(u, to: &hex)
                    }
                    contentLines.append(String(format: "%.1f Tz %.3f 0 0 %.3f %.3f %.3f Tm <%@> Tj", hScale, fontSize, fontSize, xPt, yPt, hex))
                }
                contentLines.append("ET")
            }

            let contentStr = contentLines.joined(separator: "\n")
            let contentData = Data(contentStr.utf8)
            var contentObj = Data("<< /Length \(contentData.count) >>\nstream\n".utf8)
            contentObj.append(contentData)
            contentObj.append(Data("\nendstream".utf8))
            let contentId = writer.addObject(contentObj)

            let xobjDictStr = xobjEntries.joined(separator: " ")
            let fontResStr = (!p.ocrLines.isEmpty && ocrFontObjId != nil) ? " /Font << /F_OCR \(ocrFontObjId!) 0 R >>" : ""
            let pageDict = String(
                format: "<< /Type /Page /Parent %d 0 R /MediaBox [0 0 %.3f %.3f] /Resources << /XObject << %@ >>%@ >> /Contents %d 0 R >>",
                pagesId, finalW, finalH, xobjDictStr, fontResStr, contentId
            )
            let pageId = writer.addObject(pageDict)
            pageIds.append(pageId)
            pageHeights.append(finalH)
        }

        // Build optional Outlines tree
        let outlinesId = writer.buildOutlines(bookmarks: bookmarks, pageIds: pageIds, pageHeights: pageHeights)

        // Producer / Info dictionary
        let infoId = writer.addObject("<< /Producer (LeafClear PDF) /Creator (LeafClear PDF) >>")

        // Fill Pages object (id 2)
        let kidsStr = pageIds.map { "\($0) 0 R" }.joined(separator: " ")
        writer.objects[pagesId - 1] = Data("<< /Type /Pages /Count \(pageIds.count) /Kids [ \(kidsStr) ] >>".utf8)

        // Fill Catalog object (id 1) with /PageLayout /OneColumn, /OpenAction [/FitH top], and /PageMode
        let openActionStr = pageIds.isEmpty
            ? ""
            : String(format: " /OpenAction [%d 0 R /FitH %.2f]", pageIds[0], pageHeights[0])
        if let outlinesId {
            writer.objects[catalogId - 1] = Data("<< /Type /Catalog /Pages \(pagesId) 0 R /PageLayout /OneColumn\(openActionStr) /Outlines \(outlinesId) 0 R /PageMode /UseOutlines >>".utf8)
        } else {
            writer.objects[catalogId - 1] = Data("<< /Type /Catalog /Pages \(pagesId) 0 R /PageLayout /OneColumn\(openActionStr) /PageMode /UseNone >>".utf8)
        }

        // Serialize PDF 1.4 binary via streaming atomic temp file (avoids duplicating full PDF in RAM)
        let fm = FileManager.default
        let destDir = url.deletingLastPathComponent()
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        let tmpURL = destDir.appendingPathComponent(".leafclear_pdf_\(UUID().uuidString).pdf")
        defer { try? fm.removeItem(at: tmpURL) }
        guard fm.createFile(atPath: tmpURL.path, contents: nil),
              let fh = try? FileHandle(forWritingTo: tmpURL) else {
            throw NSError(domain: "LeafClearPDF", code: 21, userInfo: [NSLocalizedDescriptionKey: "无法创建临时 PDF 文件"])
        }

        var writtenBytes = 0
        func writeData(_ d: Data) throws {
            try fh.write(contentsOf: d)
            writtenBytes += d.count
        }

        do {
            try writeData(Data("%PDF-1.4\n%\u{00E2}\u{00E3}\u{00CF}\u{00D3}\n".utf8))

            let objCount = writer.objects.count
            var offsets: [Int] = [0]
            offsets.reserveCapacity(objCount + 1)

            for i in 0..<objCount {
                offsets.append(writtenBytes)
                let objData = writer.objects[i]
                writer.objects[i] = Data()
                try writeData(Data("\(i + 1) 0 obj\n".utf8))
                try writeData(objData)
                try writeData(Data("\nendobj\n".utf8))
            }

            let xrefOffset = writtenBytes
            var tail = String()
            tail.reserveCapacity(objCount * 22 + 128)
            tail += "xref\n0 \(objCount + 1)\n0000000000 65535 f \n"
            for i in 1...objCount {
                tail += String(format: "%010d 00000 n \n", offsets[i])
            }
            tail += """
            trailer
            << /Size \(objCount + 1) /Root \(catalogId) 0 R /Info \(infoId) 0 R >>
            startxref
            \(xrefOffset)
            %%EOF
            """
            try writeData(Data(tail.utf8))
            try fh.close()
        } catch {
            try? fh.close()
            throw error
        }

        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: tmpURL)
        } else {
            try fm.moveItem(at: tmpURL, to: url)
        }
        if let cdate = preserveCreationDate {
            try? fm.setAttributes([.creationDate: cdate], ofItemAtPath: url.path)
        }
    }

    private final class OutlineNode {
        let title: String
        let pageIndex: Int
        var parent: OutlineNode?
        var children: [OutlineNode] = []
        var objId: Int = 0
        init(title: String, pageIndex: Int) {
            self.title = title
            self.pageIndex = pageIndex
        }
    }

    private func buildOutlines(bookmarks: [BookmarkItem], pageIds: [Int], pageHeights: [Double]) -> Int? {
        guard !bookmarks.isEmpty, !pageIds.isEmpty else { return nil }

        let root = OutlineNode(title: "", pageIndex: 0)
        var stack: [(level: Int, node: OutlineNode)] = [(-1, root)]

        for bm in bookmarks {
            let clampedPage = max(0, min(pageIds.count - 1, bm.page - 1))
            let node = OutlineNode(title: bm.title, pageIndex: clampedPage)
            let lvl = max(0, bm.level)
            while let last = stack.last, last.level >= lvl {
                stack.removeLast()
            }
            let parent = stack.last?.node ?? root
            node.parent = parent
            parent.children.append(node)
            stack.append((lvl, node))
        }

        guard !root.children.isEmpty else { return nil }

        let rootObjId = addObject("")
        root.objId = rootObjId

        func assignIds(_ node: OutlineNode) {
            for child in node.children {
                child.objId = addObject("")
                assignIds(child)
            }
        }
        assignIds(root)

        func countDescendants(_ node: OutlineNode) -> Int {
            var total = node.children.count
            for child in node.children { total += countDescendants(child) }
            return total
        }

        func fill(_ node: OutlineNode) {
            for (idx, child) in node.children.enumerated() {
                var parts: [String] = []
                parts.append("/Title <\(Self.utf16BEHex(child.title))>")
                parts.append("/Parent \(node.objId) 0 R")
                let ph = pageHeights.indices.contains(child.pageIndex) ? pageHeights[child.pageIndex] : 792.0
                parts.append(String(format: "/Dest [%d 0 R /XYZ 0 %.2f 0]", pageIds[child.pageIndex], ph))
                if idx > 0 {
                    parts.append("/Prev \(node.children[idx - 1].objId) 0 R")
                }
                if idx + 1 < node.children.count {
                    parts.append("/Next \(node.children[idx + 1].objId) 0 R")
                }
                if !child.children.isEmpty {
                    parts.append("/First \(child.children.first!.objId) 0 R")
                    parts.append("/Last \(child.children.last!.objId) 0 R")
                    parts.append("/Count \(countDescendants(child))")
                }
                objects[child.objId - 1] = Data("<< \(parts.joined(separator: " ")) >>".utf8)
                fill(child)
            }
        }

        fill(root)
        let rootCount = countDescendants(root)
        objects[rootObjId - 1] = Data("<< /Type /Outlines /First \(root.children.first!.objId) 0 R /Last \(root.children.last!.objId) 0 R /Count \(rootCount) >>".utf8)
        return rootObjId
    }

    /// Creates a standards-compliant Type0 Identity-H Unicode CIDFont with ISO 32000-1 ToUnicode CMap
    /// (chunked beginbfchar blocks <= 100 entries) for invisible (3 Tr) searchable CJK + Latin OCR text layers.
    private func addInvisibleUnicodeOCRFont(usedCodeUnits: [UInt16]) -> Int {
        var cmapLines: [String] = [
            "/CIDInit /ProcSet findresource begin",
            "12 dict begin",
            "begincmap",
            "/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def",
            "/CMapName /LeafClear-Identity-UCS def",
            "/CMapType 2 def",
            "1 begincodespacerange",
            "<0000> <FFFF>",
            "endcodespacerange"
        ]
        let chunkSize = 100
        var idx = 0
        while idx < usedCodeUnits.count {
            let end = min(idx + chunkSize, usedCodeUnits.count)
            let chunk = usedCodeUnits[idx..<end]
            cmapLines.append("\(chunk.count) beginbfchar")
            for u in chunk {
                let hx = String(format: "%04X", u)
                cmapLines.append("<\(hx)> <\(hx)>")
            }
            cmapLines.append("endbfchar")
            idx = end
        }
        cmapLines.append(contentsOf: [
            "endcmap",
            "CMapName currentdict /CMap defineresource pop",
            "end",
            "end"
        ])
        let cmapData = Data(cmapLines.joined(separator: "\n").utf8)
        var cmapObj = Data("<< /Length \(cmapData.count) >>\nstream\n".utf8)
        cmapObj.append(cmapData)
        cmapObj.append(Data("\nendstream".utf8))
        let toUnicodeId = addObject(cmapObj)

        let fontDescId = addObject("<< /Type /FontDescriptor /FontName /STSong-Light /Flags 4 /FontBBox [0 -200 1000 900] /ItalicAngle 0 /Ascent 880 /Descent -120 /CapHeight 800 /StemV 80 >>")
        let cidFontId = addObject("<< /Type /Font /Subtype /CIDFontType2 /BaseFont /STSong-Light /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /CIDToGIDMap /Identity /FontDescriptor \(fontDescId) 0 R /DW 1000 >>")
        let type0Id = addObject("<< /Type /Font /Subtype /Type0 /BaseFont /STSong-Light /Encoding /Identity-H /DescendantFonts [\(cidFontId) 0 R] /ToUnicode \(toUnicodeId) 0 R >>")
        return type0Id
    }

    private static let hexDigits: [Character] = Array("0123456789ABCDEF")

    private static func appendHexUInt16(_ value: UInt16, to s: inout String) {
        s.append(hexDigits[Int((value >> 12) & 0xF)])
        s.append(hexDigits[Int((value >> 8) & 0xF)])
        s.append(hexDigits[Int((value >> 4) & 0xF)])
        s.append(hexDigits[Int(value & 0xF)])
    }

    private static func utf16BEHex(_ text: String) -> String {
        var hex = "FEFF"
        hex.reserveCapacity(4 + text.utf16.count * 4)
        for u in text.utf16 {
            appendHexUInt16(u, to: &hex)
        }
        return hex
    }
}
