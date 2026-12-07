import Foundation
import PDFKit

enum BookmarkEngine {
    /// Losslessly writes updated bookmarks back to a PDF file using PDFKit without re-encoding page content.
    static func saveBookmarks(
        sourceURL: URL,
        destinationURL: URL,
        bookmarks: [BookmarkItem],
        preserveCreationDate: Date? = nil
    ) throws {
        guard let doc = PDFDocument(url: sourceURL) else {
            throw NSError(domain: "LeafClearPDF", code: 30, userInfo: [NSLocalizedDescriptionKey: "无法加载源 PDF 以保存书签"])
        }
        let pageCount = doc.pageCount
        guard pageCount > 0 else {
            throw NSError(domain: "LeafClearPDF", code: 31, userInfo: [NSLocalizedDescriptionKey: "PDF 不包含任何页面"])
        }

        // Build a fresh PDFDocument referencing the original pages losslessly so PDFKit
        // serializes our new outlineRoot cleanly instead of keeping stale source /Outlines.
        let outDoc = PDFDocument()
        for i in 0..<pageCount {
            if let page = doc.page(at: i) {
                outDoc.insert(page, at: i)
            }
        }

        if !bookmarks.isEmpty {
            let root = PDFOutline()
            outDoc.outlineRoot = root
            var stack: [(level: Int, node: PDFOutline)] = [(-1, root)]

            for item in bookmarks {
                let outline = PDFOutline()
                outline.label = item.title
                outline.isOpen = true
                let lvl = max(0, item.level)
                while let last = stack.last, last.level >= lvl {
                    stack.removeLast()
                }
                let parent = stack.last?.node ?? root
                parent.insertChild(outline, at: parent.numberOfChildren)

                let clampedIdx = max(0, min(pageCount - 1, item.page - 1))
                if let page = outDoc.page(at: clampedIdx) {
                    let bounds = page.bounds(for: .mediaBox)
                    outline.destination = PDFDestination(page: page, at: CGPoint(x: 0, y: bounds.maxY))
                }
                stack.append((lvl, outline))
            }
        }

        let dir = destinationURL.deletingLastPathComponent()
        let tmpURL = dir.appendingPathComponent(".leafclear_bm_\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let ok = outDoc.write(to: tmpURL)
        guard ok else {
            throw NSError(domain: "LeafClearPDF", code: 32, userInfo: [NSLocalizedDescriptionKey: "写入书签失败：\(destinationURL.lastPathComponent)"])
        }
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: tmpURL)
        } else {
            try FileManager.default.moveItem(at: tmpURL, to: destinationURL)
        }
        if let cdate = preserveCreationDate {
            try? FileManager.default.setAttributes([.creationDate: cdate], ofItemAtPath: destinationURL.path)
        }
    }

    struct ParseResult {
        let items: [BookmarkItem]
        let warnings: [String]
    }

    struct JSONPayload: Codable {
        struct Entry: Codable {
            let title: String
            let page: Int
            let level: Int
        }
        let source: String
        let exportedAt: String
        let bookmarks: [Entry]
    }

    /// Returns the inclusive range covering `index` and all of its nested descendants.
    static func subtreeRange(in items: [BookmarkItem], startingAt index: Int) -> ClosedRange<Int> {
        guard items.indices.contains(index) else { return index...index }
        let baseLevel = items[index].level
        var end = index
        while end + 1 < items.count && items[end + 1].level > baseLevel {
            end += 1
        }
        return index...end
    }

    /// Parses Tab- or 2-space-indented outline text into BookmarkItems with per-line diagnostics
    /// matching the original PDF书签编辑器 rules (first item level=0, level <= prevLevel+1).
    static func parseTextDetailed(_ text: String, maxPage: Int) -> ParseResult {
        var result: [BookmarkItem] = []
        var warnings: [String] = []
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var counter = 0
        var prevLevel = -1

        for (lineIdx, rawLine) in lines.enumerated() {
            if rawLine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            let lineNo = lineIdx + 1

            var rawLevel = 0
            var idx = rawLine.startIndex
            var spaceRun = 0
            while idx < rawLine.endIndex {
                let ch = rawLine[idx]
                if ch == "\t" {
                    rawLevel += 1
                    spaceRun = 0
                    idx = rawLine.index(after: idx)
                } else if ch == " " {
                    spaceRun += 1
                    if spaceRun == 2 {
                        rawLevel += 1
                        spaceRun = 0
                    }
                    idx = rawLine.index(after: idx)
                } else {
                    break
                }
            }

            let rest = String(rawLine[idx...])
            var title = rest.trimmingCharacters(in: CharacterSet(charactersIn: " \t\u{3000}"))
            var pageStr = ""

            if let tabRange = rest.range(of: "\t", options: .backwards) {
                title = String(rest[..<tabRange.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: " \t\u{3000}"))
                pageStr = String(rest[tabRange.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " \t\u{3000}"))
            } else {
                let trimmed = rest.trimmingCharacters(in: CharacterSet(charactersIn: " \u{3000}"))
                let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\u{3000}" })
                if parts.count >= 2, let lastPart = parts.last, !lastPart.isEmpty,
                   lastPart.allSatisfy({ $0.isASCII && $0.isNumber }) {
                    let dropLen = lastPart.count
                    title = String(trimmed.dropLast(dropLen)).trimmingCharacters(in: CharacterSet(charactersIn: " \u{3000}"))
                    pageStr = String(lastPart)
                }
            }

            if title.isEmpty {
                warnings.append("第 \(lineNo) 行：标题为空，已忽略")
                continue
            }

            var page = Int(pageStr) ?? -1
            if pageStr.isEmpty || page < 1 {
                warnings.append("第 \(lineNo) 行：页码「\(pageStr.isEmpty ? "空" : pageStr)」无效，按 1 处理")
                page = 1
            } else if maxPage > 0 && page > maxPage {
                warnings.append("第 \(lineNo) 行：页码 \(page) 超出总页数 \(maxPage)，已夹取")
                page = maxPage
            }

            let level: Int
            if result.isEmpty {
                level = 0
            } else {
                level = max(0, min(rawLevel, prevLevel + 1))
            }
            prevLevel = level

            counter += 1
            result.append(BookmarkItem(id: "bm_txt_\(counter)", title: title, page: page, level: level))
        }
        return ParseResult(items: result, warnings: warnings)
    }

    static func parseText(_ text: String, maxPage: Int) -> [BookmarkItem] {
        parseTextDetailed(text, maxPage: maxPage).items
    }

    static func encodeJSON(_ bookmarks: [BookmarkItem], source: String) throws -> Data {
        let iso = ISO8601DateFormatter().string(from: Date())
        let payload = JSONPayload(
            source: source,
            exportedAt: iso,
            bookmarks: bookmarks.map { JSONPayload.Entry(title: $0.title, page: $0.page, level: $0.level) }
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(payload)
    }

    static func decodeJSON(_ data: Data, maxPage: Int) throws -> [BookmarkItem] {
        let dec = JSONDecoder()
        if let payload = try? dec.decode(JSONPayload.self, from: data) {
            return payload.bookmarks.enumerated().map { idx, e in
                BookmarkItem(
                    id: "bm_json_\(idx + 1)_\(UUID().uuidString.prefix(4))",
                    title: e.title.isEmpty ? "(未命名)" : e.title,
                    page: max(1, min(max(1, maxPage), e.page)),
                    level: max(0, min(6, e.level))
                )
            }
        }
        let arr = try dec.decode([BookmarkItem].self, from: data)
        return arr.enumerated().map { idx, e in
            BookmarkItem(
                id: "bm_json_\(idx + 1)_\(UUID().uuidString.prefix(4))",
                title: e.title.isEmpty ? "(未命名)" : e.title,
                page: max(1, min(max(1, maxPage), e.page)),
                level: max(0, min(6, e.level))
            )
        }
    }

    static func formatText(_ bookmarks: [BookmarkItem]) -> String {
        bookmarks.map { item in
            let indent = String(repeating: "\t", count: max(0, item.level))
            return "\(indent)\(item.title)\t\(item.page)"
        }.joined(separator: "\n")
    }
}
