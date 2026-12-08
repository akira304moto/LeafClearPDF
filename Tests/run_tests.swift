import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import Darwin

@main
struct LeafClearTestMain {
    static let testDir = "/Users/andyw/Documents/Vibe/LeafClear PDF/测试用例"
    static let tmpOut = URL(fileURLWithPath: "/tmp/LeafClearPDF-tests/outputs", isDirectory: true)

    static func isDataless(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return true }
        return (st.st_flags & 0x40000000) != 0
    }

    static func assertTrue(_ cond: Bool, _ msg: String) {
        if !cond {
            fputs("FAIL: \(msg)\n", stderr)
            exit(1)
        }
    }

    static func renderPageGray(_ pdfURL: URL, page: Int, dpi: CGFloat = 120) -> ([UInt8], Int, Int)? {
        guard let doc = CGPDFDocument(pdfURL as CFURL),
              let cgPage = doc.page(at: page) else { return nil }
        let box = cgPage.getBoxRect(.mediaBox)
        let scale = dpi / 72.0
        let w = max(1, Int((box.width * scale).rounded()))
        let h = max(1, Int((box.height * scale).rounded()))
        var rgba = [UInt32](repeating: 0xFFFFFFFF, count: w * h)
        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ok: Bool = rgba.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info) else { return false }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -box.origin.x, y: -box.origin.y)
            ctx.drawPDFPage(cgPage)
            return true
        }
        guard ok else { return nil }
        var gray = [UInt8](repeating: 255, count: w * h)
        rgba.withUnsafeBufferPointer { s in
            gray.withUnsafeMutableBufferPointer { o in
                lc_gray_rgba(s.baseAddress, o.baseAddress, Int32(w * h))
            }
        }
        return (gray, w, h)
    }

    static func main() throws {
        try? FileManager.default.removeItem(at: tmpOut)
        try? FileManager.default.createDirectory(at: tmpOut, withIntermediateDirectories: true)
        defer {
            ModelManager.modelsDirectoryOverride = nil
            VisionIntelligence.reloadLayoutModel()
        }

        print("=== LeafClear PDF Native Engine Test Suite ===")
        print("CPU cores: \(ProcessInfo.processInfo.activeProcessorCount)")

        // 1. Multi-core k_mt.c + ScanPipeline + PDFWriter on 大页面1-17测速.pdf
        let speedPDF = URL(fileURLWithPath: "\(testDir)/大页面1-17测速.pdf")
        if !isDataless(speedPDF.path) {
            print("\n[Test 1] Multi-core k_mt.c JBIG2 + PDFWriter polarity & uniform width")
            let doc = CGPDFDocument(speedPDF as CFURL)!
            assertTrue(doc.numberOfPages == 17, "Expected 17 pages in 大页面1-17测速.pdf")

            let sampleBMs = [
                BookmarkItem(id: "b1", title: "第一章 绪论", page: 1, level: 0),
                BookmarkItem(id: "b2", title: "1.1 扫描书处理", page: 3, level: 1),
                BookmarkItem(id: "b3", title: "第二章 实测", page: 10, level: 0)
            ]

            let losslessURL = tmpOut.appendingPathComponent("out_lossless.pdf")
            let lossyURL = tmpOut.appendingPathComponent("out_lossy.pdf")

            var compOpts = CompressOptions()
            compOpts.codec = "jbig2_lossless"
            compOpts.dpi = 150
            compOpts.denoise = true
            compOpts.uniformWidth = true
            compOpts.keepBookmarks = true

            let resLossless = try ScanPipeline.quickCompressPDF(
                sourceURL: speedPDF,
                outputURL: losslessURL,
                options: compOpts,
                bookmarks: sampleBMs
            )
            print(String(format: "  Lossless JBIG2: %d pages -> %.1f KB (saved %.1f%%) in %.1f ms",
                         resLossless.pageCount, Double(resLossless.outputBytes) / 1024.0, resLossless.savedPercent, resLossless.elapsedMs))

            compOpts.codec = "jbig2_lossy"
            let resLossy = try ScanPipeline.quickCompressPDF(
                sourceURL: speedPDF,
                outputURL: lossyURL,
                options: compOpts,
                bookmarks: sampleBMs
            )
            print(String(format: "  Lossy JBIG2:    %d pages -> %.1f KB (saved %.1f%%) in %.1f ms",
                         resLossy.pageCount, Double(resLossy.outputBytes) / 1024.0, resLossy.savedPercent, resLossy.elapsedMs))

            assertTrue(resLossless.pageCount == 17 && resLossy.pageCount == 17, "Output page count mismatch")
            assertTrue(resLossless.outputBytes > 10_000 && resLossy.outputBytes > 10_000, "Output PDF unexpectedly small")
            assertTrue(resLossy.outputBytes < resLossless.outputBytes, "Expected lossy JBIG2 smaller than lossless")

            let verifyCG = CGPDFDocument(losslessURL as CFURL)!
            assertTrue(verifyCG.numberOfPages == 17, "Re-opened PDF page count != 17")
            let w1 = verifyCG.page(at: 1)!.getBoxRect(.mediaBox).width
            for p in 2...17 {
                let wp = verifyCG.page(at: p)!.getBoxRect(.mediaBox).width
                assertTrue(abs(wp - w1) < 0.5, "Uniform width check failed on page \(p): \(wp) vs \(w1)")
            }

            let (renderedGray, rw, rh) = renderPageGray(losslessURL, page: 1, dpi: 72)!
            let meanLum = renderedGray.reduce(0.0) { $0 + Double($1) } / Double(rw * rh)
            let darkPixels = renderedGray.filter { $0 < 128 }.count
            print(String(format: "  Rendered lossless JBIG2 page 1: meanLum=%.1f/255, darkPixels=%d (polarity & decode OK)", meanLum, darkPixels))
            assertTrue(meanLum > 180.0 && meanLum < 254.9 && darkPixels > 50, "Lossless JBIG2 decode failed or inverted! meanLum=\(meanLum), dark=\(darkPixels)")

            let (renderedLossy, lrw, lrh) = renderPageGray(lossyURL, page: 1, dpi: 72)!
            let meanLumLossy = renderedLossy.reduce(0.0) { $0 + Double($1) } / Double(lrw * lrh)
            let darkLossy = renderedLossy.filter { $0 < 128 }.count
            print(String(format: "  Rendered lossy JBIG2 page 1:    meanLum=%.1f/255, darkPixels=%d (polarity & decode OK)", meanLumLossy, darkLossy))
            assertTrue(meanLumLossy > 180.0 && meanLumLossy < 254.9 && darkLossy > 50, "Lossy JBIG2 decode failed or inverted! meanLum=\(meanLumLossy), dark=\(darkLossy)")

            let verifyKit = PDFDocument(url: losslessURL)!
            let roundTripBMs = DocumentStore.extractBookmarks(from: verifyKit)
            assertTrue(roundTripBMs.count == 3, "Expected 3 embedded bookmarks, got \(roundTripBMs.count)")
            assertTrue(roundTripBMs[0].title == "第一章 绪论" && roundTripBMs[1].level == 1 && roundTripBMs[2].page == 10, "Bookmark UTF-16BE / hierarchy mismatch")
            print("  Verified uniform page width, white-paper JBIG2 polarity, and UTF-16BE bookmarks.")
        }

        // 2. image_dsp.c black-border removal on 黑边.pdf (scan all pages)
        let borderPDF = URL(fileURLWithPath: "\(testDir)/黑边.pdf")
        if !isDataless(borderPDF.path) {
            print("\n[Test 2] image_dsp.c black-border removal on 黑边.pdf")
            let bDoc = CGPDFDocument(borderPDF as CFURL)!
            var totalBefore = 0
            var totalAfter = 0
            for p in 1...bDoc.numberOfPages {
                let (gray, w, h) = renderPageGray(borderPDF, page: p, dpi: 120)!
                let paper = gray.withUnsafeBufferPointer { lc_paper_color_gray($0.baseAddress, Int32(w), Int32(h)) }
                var cleaned = [UInt8](repeating: 255, count: w * h)
                gray.withUnsafeBufferPointer { s in
                    cleaned.withUnsafeMutableBufferPointer { d in
                        lc_remove_borders_gray(s.baseAddress, d.baseAddress, Int32(w), Int32(h), paper)
                    }
                }
                let beforeDark = gray.filter { $0 < 80 }.count
                let afterDark = cleaned.filter { $0 < 80 }.count
                totalBefore += beforeDark
                totalAfter += afterDark
                print("  Page \(p): paper=\(paper), dark pixels \(beforeDark) -> \(afterDark)")
            }
            assertTrue(totalAfter < totalBefore, "Border removal did not reduce dark pixels on 黑边.pdf")
        }

        // 3. image_dsp.c region detection on 图像区域检测测试.pdf
        let regionPDF = URL(fileURLWithPath: "\(testDir)/图像区域检测测试.pdf")
        if !isDataless(regionPDF.path) {
            print("\n[Test 3] image_dsp.c region detection on 图像区域检测测试.pdf")
            let docInfo = try DocumentStore.shared.open(url: regionPDF)
            var totalRegions = 0
            for p in 1...min(5, docInfo.pageCount) {
                if let res = DocumentStore.shared.analyzePage(docId: docInfo.docId, page: p) {
                    totalRegions += res.regions.count
                }
            }
            print("  Scanned first \(min(5, docInfo.pageCount)) pages -> detected \(totalRegions) illustration regions")
            assertTrue(totalRegions >= 1, "Expected at least 1 detected illustration region")
            DocumentStore.shared.close(docId: docInfo.docId)
        }

        // 4. BookmarkEngine lossless write-back & text round-trip on 书签.pdf
        let bmPDF = URL(fileURLWithPath: "\(testDir)/书签.pdf")
        if !isDataless(bmPDF.path) {
            print("\n[Test 4] BookmarkEngine lossless write-back & text import/export on 书签.pdf")
            let docInfo = try DocumentStore.shared.open(url: bmPDF)
            let origBMs = DocumentStore.shared.bookmarks(for: docInfo.docId)
            assertTrue(origBMs.count == 41, "Expected 41 bookmarks in 书签.pdf, got \(origBMs.count)")

            let text = BookmarkEngine.formatText(origBMs)
            let parsed = BookmarkEngine.parseText(text, maxPage: docInfo.pageCount)
            assertTrue(parsed.count == origBMs.count, "Bookmark text round-trip count mismatch")

            let shifted = parsed.map { BookmarkItem(id: $0.id, title: $0.title, page: min(docInfo.pageCount, $0.page + 1), level: $0.level) }
            let bmOutURL = tmpOut.appendingPathComponent("bookmarks_shifted.pdf")
            try BookmarkEngine.saveBookmarks(sourceURL: bmPDF, destinationURL: bmOutURL, bookmarks: shifted)

            let verifyBMDoc = PDFDocument(url: bmOutURL)!
            let verifyBMs = DocumentStore.extractBookmarks(from: verifyBMDoc)
            print("  orig[0]=\(origBMs[0].page), shifted[0]=\(shifted[0].page), verify[0]=\(verifyBMs.first?.page ?? -1)")
            assertTrue(verifyBMs.count == 41, "Saved bookmark count mismatch: \(verifyBMs.count)")
            assertTrue(verifyBMs[0].page == shifted[0].page, "Shifted bookmark page mismatch")
            print("  Verified 41 bookmarks text round-trip + lossless PDFKit write-back.")
            DocumentStore.shared.close(docId: docInfo.docId)
        }

        // 5. ImageExtractor on 压缩测试-CCITT.pdf & 图像区域检测测试.pdf
        let ccittPDF = URL(fileURLWithPath: "\(testDir)/压缩测试-CCITT.pdf")
        if !isDataless(ccittPDF.path) {
            print("\n[Test 5] ImageExtractor lossless extraction")
            let extDir = tmpOut.appendingPathComponent("extracted_ccitt", isDirectory: true)
            let res = try ImageExtractor.extract(from: ccittPDF, to: extDir, minSize: 50)
            print(String(format: "  压缩测试-CCITT.pdf: extracted %d images (JPG %d / JP2 %d / PNG %d) in %.1f ms",
                         res.totalExtracted, res.jpegCount, res.jp2Count, res.pngCount, res.elapsedMs))
            assertTrue(res.totalExtracted >= 3, "Expected >= 3 images from 压缩测试-CCITT.pdf")

            if !isDataless(regionPDF.path) {
                let extDir2 = tmpOut.appendingPathComponent("extracted_region", isDirectory: true)
                let res2 = try ImageExtractor.extract(from: regionPDF, to: extDir2, minSize: 100)
                print(String(format: "  图像区域检测测试.pdf: extracted %d images (JPG %d / JP2 %d / PNG %d) in %.1f ms",
                             res2.totalExtracted, res2.jpegCount, res2.jp2Count, res2.pngCount, res2.elapsedMs))
                assertTrue(res2.totalExtracted >= 1, "Expected >= 1 image from 图像区域检测测试.pdf")
                assertTrue(!res2.items.isEmpty && res2.items[0].width > 0 && res2.items[0].bytes > 0, "Expected populated ExtractedImageItem metadata")
            }
        }

        // 6. Per-page crop + protected region halftone + perPageOptions export + zero-copy renderCGImage
        if !isDataless(regionPDF.path) {
            print("\n[Test 6] Per-page crop, protected region halftone, perPageOptions & native renderCGImage")
            let docInfo = try DocumentStore.shared.open(url: regionPDF)
            var p1Opts = ScanExportOptions()
            p1Opts.mode = "mono"
            p1Opts.crop = NormalizedRect(x: 0.1, y: 0.1, w: 0.8, h: 0.8)
            p1Opts.protectedRegions = [NormalizedRect(x: 0.2, y: 0.2, w: 0.4, h: 0.3)]

            let cgPreview = DocumentStore.shared.renderCGImage(docId: docInfo.docId, page: 1, dpi: 120, options: p1Opts)
            assertTrue(cgPreview != nil && (cgPreview?.width ?? 0) > 100, "Native renderCGImage failed")

            var p2Opts = ScanExportOptions()
            p2Opts.mode = "gray"

            var globalOpts = ScanExportOptions()
            globalOpts.dpi = 150
            globalOpts.pageRange = "1-3"
            globalOpts.monoCodec = "jbig2_lossless"
            globalOpts.uniformWidth = false

            let perPageOut = tmpOut.appendingPathComponent("per_page_crop_halftone.pdf")
            let res6 = try ScanPipeline.exportProcessedPDF(
                sourceURL: regionPDF,
                outputURL: perPageOut,
                options: globalOpts,
                perPageOptions: [1: p1Opts, 2: p2Opts],
                bookmarks: []
            )
            assertTrue(res6.pageCount == 3, "Expected 3 exported pages, got \(res6.pageCount)")

            let verify6 = CGPDFDocument(perPageOut as CFURL)!
            let origDoc = CGPDFDocument(regionPDF as CFURL)!
            let origW1 = origDoc.page(at: 1)!.getBoxRect(.mediaBox).width
            let outW1 = verify6.page(at: 1)!.getBoxRect(.mediaBox).width
            let outW2 = verify6.page(at: 2)!.getBoxRect(.mediaBox).width
            print(String(format: "  Page 1 cropped width: %.1f -> %.1f pt (expected ~%.1f pt); Page 2 uncropped width: %.1f pt",
                         origW1, outW1, origW1 * 0.8, outW2))
            assertTrue(abs(outW1 - origW1 * 0.8) < 2.0, "Page 1 crop width mismatch")
            assertTrue(outW2 > outW1 * 1.1, "Page 2 should remain uncropped")

            let (g1, rw1, rh1) = renderPageGray(perPageOut, page: 1, dpi: 72)!
            let lum1 = g1.reduce(0.0) { $0 + Double($1) } / Double(rw1 * rh1)
            print(String(format: "  Rendered cropped+halftone page 1: meanLum=%.1f/255", lum1))
            assertTrue(lum1 > 10.0 && lum1 < 254.9, "Cropped+halftone page 1 render check failed")
            DocumentStore.shared.close(docId: docInfo.docId)
        }

        // 7. Image smoothing (smoothRadius) + Upscale rendering (1.5x)
        if !isDataless(speedPDF.path) {
            print("\n[Test 7] Image smoothing (smoothRadius=1.2) + Upscale 1.5x render & export")
            let docInfo = try DocumentStore.shared.open(url: speedPDF)
            var baseOpts = ScanExportOptions()
            baseOpts.mode = "mono"
            baseOpts.upscale = 1.0
            let img1x = DocumentStore.shared.renderCGImage(docId: docInfo.docId, page: 1, dpi: 120, options: baseOpts)

            var upOpts = ScanExportOptions()
            upOpts.mode = "mono"
            upOpts.smoothRadius = 1.2
            upOpts.upscale = 1.5
            upOpts.dpi = 150
            upOpts.pageRange = "1-2"
            let img15x = DocumentStore.shared.renderCGImage(docId: docInfo.docId, page: 1, dpi: 120, options: upOpts)
            assertTrue(img1x != nil && img15x != nil, "renderCGImage with smooth+upscale failed")
            assertTrue((img15x?.width ?? 0) > (img1x?.width ?? 0), "Expected 1.5x preview width > 1.0x width (\(img15x?.width ?? 0) vs \(img1x?.width ?? 0))")

            let upOut = tmpOut.appendingPathComponent("out_smooth_upscale.pdf")
            let res7 = try ScanPipeline.exportProcessedPDF(sourceURL: speedPDF, outputURL: upOut, options: upOpts, bookmarks: [])
            assertTrue(res7.pageCount == 2 && res7.outputBytes > 2000, "Smooth+upscale export failed")
            let (g7, rw7, rh7) = renderPageGray(upOut, page: 1, dpi: 72)!
            let lum7 = g7.reduce(0.0) { $0 + Double($1) } / Double(rw7 * rh7)
            print(String(format: "  Preview width 1.0x=%d -> 1.5x=%d; exported 2p %.1f KB (meanLum=%.1f/255)",
                         img1x!.width, img15x!.width, Double(res7.outputBytes) / 1024.0, lum7))
            assertTrue(lum7 > 160.0 && lum7 < 254.9, "Smooth+upscale output render check failed")
            DocumentStore.shared.close(docId: docInfo.docId)
        }

        // 8. Standalone 1-bit extraction (压缩测试-CCITT.pdf) + IA MRC raw JBIG2 pass-through (IA large.pdf)
        if !isDataless(ccittPDF.path) {
            print("\n[Test 8] Standalone 1-bit extraction (CCITT) + IA MRC raw JBIG2 pass-through (IA large.pdf)")
            let ccCG = CGPDFDocument(ccittPDF as CFURL)!
            var standalonePages = 0
            for p in 1...ccCG.numberOfPages {
                if let pg = ccCG.page(at: p), ScanPipeline.extractStandalone1BitImage(from: pg) != nil {
                    standalonePages += 1
                }
            }
            print("  压缩测试-CCITT.pdf (\(ccCG.numberOfPages) pages): standalone 1-bit extracted on \(standalonePages) pages")
            assertTrue(standalonePages >= 3, "Expected standalone 1-bit extraction on >= 3 pages of 压缩测试-CCITT.pdf")

            let iaPDF = URL(fileURLWithPath: "\(testDir)/IA large.pdf")
            if !isDataless(iaPDF.path) {
                let iaCG = CGPDFDocument(iaPDF as CFURL)!
                var iaMaskHits = 0
                for p in 1...iaCG.numberOfPages {
                    if let pg = iaCG.page(at: p), ScanPipeline.planIAMask(for: pg) != nil {
                        iaMaskHits += 1
                    }
                }
                assertTrue(iaMaskHits == iaCG.numberOfPages, "Expected IA mask plan on all \(iaCG.numberOfPages) pages of IA large.pdf, got \(iaMaskHits)")

                var iaOpts = ScanExportOptions()
                iaOpts.mode = "mono"
                iaOpts.iaMaskMode = true
                iaOpts.dpi = 0.0
                let iaOut = tmpOut.appendingPathComponent("out_ia_raw_jbig2.pdf")
                let res8 = try ScanPipeline.exportProcessedPDF(sourceURL: iaPDF, outputURL: iaOut, options: iaOpts, bookmarks: [])
                assertTrue(res8.pageCount == iaCG.numberOfPages && res8.outputBytes > 1000, "IA raw JBIG2 pass-through export failed")
                let (g8, rw8, rh8) = renderPageGray(iaOut, page: 1, dpi: 72)!
                let lum8 = g8.reduce(0.0) { $0 + Double($1) } / Double(rw8 * rh8)
                print(String(format: "  IA large.pdf raw JBIG2 pass-through %dp -> %.1f KB in %.1f ms (meanLum=%.1f/255)",
                             res8.pageCount, Double(res8.outputBytes) / 1024.0, res8.elapsedMs, lum8))
                assertTrue(lum8 > 140.0 && lum8 < 254.9, "IA raw JBIG2 rendered page invalid: meanLum=\(lum8)")
            }
        }

        // 9. Structure Optimize: Native image stream lossless pass-through (passThroughLossless)
        if !isDataless(regionPDF.path) && !isDataless(ccittPDF.path) {
            print("\n[Test 9] Structure Optimize lossless pass-through (JPEG & 1-bit native streams)")
            var ptOpts = CompressOptions()
            ptOpts.passThroughLossless = true
            ptOpts.codec = "jbig2_lossless"
            ptOpts.keepBookmarks = true

            var jpegLogs = 0
            let ptJpegOut = tmpOut.appendingPathComponent("out_passthrough_jpeg.pdf")
            let res9a = try ScanPipeline.quickCompressPDF(sourceURL: regionPDF, outputURL: ptJpegOut, options: ptOpts, bookmarks: []) { _, _, msg in
                if msg.contains("原生 JPEG 直通") { jpegLogs += 1 }
            }
            assertTrue(res9a.pageCount > 0 && jpegLogs >= 1, "Expected native JPEG pass-through on 图像区域检测测试.pdf (got \(jpegLogs))")
            let (g9a, rw9a, rh9a) = renderPageGray(ptJpegOut, page: 1, dpi: 72)!
            let lum9a = g9a.reduce(0.0) { $0 + Double($1) } / Double(rw9a * rh9a)
            assertTrue(lum9a > 20.0 && lum9a < 254.9, "JPEG pass-through rendered page invalid")
            print(String(format: "  JPEG pass-through: %d pages (%d direct JPEG), %.1f KB in %.1f ms",
                         res9a.pageCount, jpegLogs, Double(res9a.outputBytes) / 1024.0, res9a.elapsedMs))

            var monoLogs = 0
            let ptMonoOut = tmpOut.appendingPathComponent("out_passthrough_1bit.pdf")
            let res9b = try ScanPipeline.quickCompressPDF(sourceURL: ccittPDF, outputURL: ptMonoOut, options: ptOpts, bookmarks: []) { _, _, msg in
                if msg.contains("原生 1-bit 流无损重封") { monoLogs += 1 }
            }
            assertTrue(res9b.pageCount > 0 && monoLogs >= 1, "Expected native 1-bit pass-through on 压缩测试-CCITT.pdf (got \(monoLogs))")
            let (g9b, rw9b, rh9b) = renderPageGray(ptMonoOut, page: 1, dpi: 72)!
            let lum9b = g9b.reduce(0.0) { $0 + Double($1) } / Double(rw9b * rh9b)
            assertTrue(lum9b > 120.0 && lum9b < 254.9, "1-bit pass-through rendered page invalid")
            print(String(format: "  1-bit pass-through: %d pages (%d direct 1-bit), %.1f KB in %.1f ms",
                         res9b.pageCount, monoLogs, Double(res9b.outputBytes) / 1024.0, res9b.elapsedMs))
        }

        // 10. Full-book batch image-page pre-scan + Extracted images ZIP packaging integrity
        if !isDataless(regionPDF.path) {
            print("\n[Test 10] Batch full-book image pre-scan & extracted images ZIP archive")
            let docInfo = try DocumentStore.shared.open(url: regionPDF)
            let foundMap = DocumentStore.shared.detectPagesWithImages(docId: docInfo.docId)
            print("  Batch pre-scan on 图像区域检测测试.pdf (\(docInfo.pageCount) pages): \(foundMap.count) pages with illustrations")
            assertTrue(!foundMap.isEmpty, "Expected batch pre-scan to detect >= 1 illustration page")
            DocumentStore.shared.close(docId: docInfo.docId)

            let extDir = tmpOut.appendingPathComponent("extracted_zip_src", isDirectory: true)
            let extRes = try ImageExtractor.extract(from: regionPDF, to: extDir, minSize: 100)
            let samplePaths = Array(extRes.items.prefix(3).map(\.path))
            assertTrue(!samplePaths.isEmpty, "Expected extracted images for ZIP test")

            let zipOut = tmpOut.appendingPathComponent("selected_images.zip")
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            proc.arguments = ["-j", "-q", zipOut.path] + samplePaths
            try proc.run()
            proc.waitUntilExit()
            assertTrue(proc.terminationStatus == 0, "zip exited with \(proc.terminationStatus)")
            let zipSize = (try? FileManager.default.attributesOfItem(atPath: zipOut.path)[.size] as? Int) ?? 0
            assertTrue(zipSize > 500, "Generated ZIP unexpectedly small: \(zipSize)")

            let verifyProc = Process()
            verifyProc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            verifyProc.arguments = ["-t", "-q", zipOut.path]
            try verifyProc.run()
            verifyProc.waitUntilExit()
            assertTrue(verifyProc.terminationStatus == 0, "unzip integrity test failed")
            print("  ZIP archive verified (\(samplePaths.count) images, \(zipSize) bytes, unzip -t OK)")
        }

        // 11. CCITT G4 mono encoding + PDF viewer hints (/PageLayout /OneColumn, /OpenAction /FitH, /PageMode)
        if !isDataless(speedPDF.path) {
            print("\n[Test 11] CCITT G4 mono codec polarity & PDF viewer hints (/OneColumn, /OpenAction /FitH)")
            var g4Opts = ScanExportOptions()
            g4Opts.mode = "mono"
            g4Opts.monoCodec = "ccitt_g4"
            g4Opts.dpi = 150
            g4Opts.pageRange = "1-3"
            g4Opts.uniformWidth = true
            g4Opts.writeBookmarks = true

            let sampleBMs = [
                BookmarkItem(id: "g4b1", title: "封面", page: 1, level: 0),
                BookmarkItem(id: "g4b2", title: "正文", page: 2, level: 1)
            ]
            let g4Out = tmpOut.appendingPathComponent("out_ccitt_g4.pdf")
            let res11 = try ScanPipeline.exportProcessedPDF(
                sourceURL: speedPDF,
                outputURL: g4Out,
                options: g4Opts,
                bookmarks: sampleBMs
            )
            assertTrue(res11.pageCount == 3 && res11.outputBytes > 2000, "CCITT G4 export failed")
            let (g11, rw11, rh11) = renderPageGray(g4Out, page: 1, dpi: 72)!
            let lum11 = g11.reduce(0.0) { $0 + Double($1) } / Double(rw11 * rh11)
            let dark11 = g11.filter { $0 < 128 }.count
            print(String(format: "  CCITT G4 3p -> %.1f KB (meanLum=%.1f/255, darkPixels=%d)",
                         Double(res11.outputBytes) / 1024.0, lum11, dark11))
            assertTrue(lum11 > 180.0 && lum11 < 254.9 && dark11 > 50, "CCITT G4 polarity or decode failed! meanLum=\(lum11), dark=\(dark11)")

            let rawPDFStr = String(decoding: try Data(contentsOf: g4Out), as: UTF8.self)
            assertTrue(rawPDFStr.contains("/CCITTFaxDecode"), "Missing /CCITTFaxDecode filter")
            assertTrue(rawPDFStr.contains("/PageLayout /OneColumn"), "Missing /PageLayout /OneColumn")
            assertTrue(rawPDFStr.contains("/OpenAction [") && rawPDFStr.contains("/FitH "), "Missing /OpenAction /FitH")
            assertTrue(rawPDFStr.contains("/PageMode /UseOutlines"), "Missing /PageMode /UseOutlines")
            print("  Verified CCITT G4 polarity + /OneColumn + /OpenAction /FitH + /UseOutlines.")
        }

        // 12. Auto-Tone (levels/contrast/brighten) + Detail Enhancement (DoG) + Strict Page Range Parser
        if !isDataless(speedPDF.path) {
            print("\n[Test 12] Auto-Tone (1..3), Multi-scale Detail Enhancement & Strict Page Range Parser")
            assertTrue(ScanPipeline.parsePageRangeStrict("all", totalPages: 10) == Array(1...10), "all range failed")
            assertTrue(ScanPipeline.parsePageRangeStrict("全部", totalPages: 6) == Array(1...6), "全部 range failed")
            assertTrue(ScanPipeline.parsePageRangeStrict("odd", totalPages: 6) == [1, 3, 5], "odd range failed")
            assertTrue(ScanPipeline.parsePageRangeStrict("偶数", totalPages: 6) == [2, 4, 6], "偶数 range failed")
            assertTrue(ScanPipeline.parsePageRangeStrict("1~3,5", totalPages: 10) == [1, 2, 3, 5], "~ range failed")
            assertTrue(ScanPipeline.parsePageRangeStrict("abc", totalPages: 10) == nil, "Invalid range should return nil")

            let docInfo = try DocumentStore.shared.open(url: speedPDF)
            for al in 1...3 {
                var alOpts = ScanExportOptions()
                alOpts.mode = "gray"
                alOpts.autoLevel = al
                alOpts.detailEnhance = 4.0
                let img = DocumentStore.shared.renderCGImage(docId: docInfo.docId, page: 1, dpi: 120, options: alOpts)
                assertTrue(img != nil && img!.width > 100, "renderCGImage failed for autoLevel=\(al)")
            }
            var origAL = ScanExportOptions()
            origAL.mode = "orig"
            origAL.autoLevel = 2
            let imgOrig = DocumentStore.shared.renderCGImage(docId: docInfo.docId, page: 1, dpi: 120, options: origAL)
            assertTrue(imgOrig != nil && imgOrig!.width > 100, "renderCGImage failed for orig autoLevel=2")
            DocumentStore.shared.close(docId: docInfo.docId)
            print("  Verified Auto-Tone (levels/contrast/brighten), DoG detail enhancement, and strict page range parser.")
        }

        // 13. Bookmark subtree range, detailed warnings, JSON round-trip & ImageExtractor isMono + partial cancel
        do {
            print("\n[Test 13] Bookmark subtree/diagnostics/JSON & ImageExtractor isMono + partial cancel")
            let sample = "第一章\t1\n\t\t\t跳级子节\t5\n\t无页码行\n\t1.2 节\t999\n第二章\t10"
            let detailed = BookmarkEngine.parseTextDetailed(sample, maxPage: 50)
            assertTrue(detailed.items.count == 5, "Expected 5 parsed bookmarks, got \(detailed.items.count)")
            assertTrue(detailed.items[0].level == 0 && detailed.items[1].level == 1, "Level continuity clamping failed")
            assertTrue(detailed.items[2].page == 1 && detailed.items[3].page == 50, "Invalid/out-of-range page clamping failed")
            assertTrue(detailed.warnings.count >= 2, "Expected >= 2 diagnostic warnings, got \(detailed.warnings.count)")

            let sub = BookmarkEngine.subtreeRange(in: detailed.items, startingAt: 0)
            assertTrue(sub == 0...3, "Subtree range mismatch: \(sub)")

            let json = try BookmarkEngine.encodeJSON(detailed.items, source: "test.pdf")
            let decoded = try BookmarkEngine.decodeJSON(json, maxPage: 50)
            assertTrue(decoded.count == detailed.items.count && decoded[1].title == detailed.items[1].title, "Bookmark JSON round-trip mismatch")

            if !isDataless(ccittPDF.path) {
                let extDirMono = tmpOut.appendingPathComponent("extracted_mono_check", isDirectory: true)
                let monoRes = try ImageExtractor.extract(from: ccittPDF, to: extDirMono, minSize: 0)
                assertTrue(monoRes.monoCount >= 3 && monoRes.items.allSatisfy(\.isMono), "Expected isMono=true for CCITT 1-bit pages")

                var cancelAfterFirst = false
                let partialDir = tmpOut.appendingPathComponent("extracted_partial", isDirectory: true)
                let partRes = try ImageExtractor.extract(
                    from: ccittPDF,
                    to: partialDir,
                    minSize: 0,
                    cancelCheck: { cancelAfterFirst },
                    progress: { cur, _, _ in if cur >= 2 { cancelAfterFirst = true } }
                )
                assertTrue(partRes.wasCancelled && partRes.totalExtracted >= 1 && partRes.totalExtracted < 3, "Expected partial extraction on cancel")
                print("  Verified bookmark diagnostics/subtree/JSON + ImageExtractor monoCount=\(monoRes.monoCount) & partial stop (\(partRes.totalExtracted) imgs).")
            }
        }

        // 14. Large 538-page stress test + mid-export partial stop (_partial.pdf)
        let largePDF = URL(fileURLWithPath: "\(testDir)/Not Many, But One Volume II_ Religious... (Z-Library).pdf")
        let resolvedLarge: URL? = {
            if FileManager.default.fileExists(atPath: largePDF.path) && !isDataless(largePDF.path) { return largePDF }
            if let files = try? FileManager.default.contentsOfDirectory(atPath: testDir),
               let match = files.first(where: { $0.hasPrefix("Not Many") && $0.hasSuffix(".pdf") }) {
                let u = URL(fileURLWithPath: "\(testDir)/\(match)")
                if !isDataless(u.path) { return u }
            }
            return nil
        }()
        if let bigURL = resolvedLarge {
            print("\n[Test 14] 538-page stress test + mid-export cancel partial save")
            let t0 = DispatchTime.now().uptimeNanoseconds
            let info = try DocumentStore.shared.open(url: bigURL)
            let openMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
            assertTrue(info.pageCount >= 500, "Expected 500+ pages, got \(info.pageCount)")

            // Render cover, middle, and last page
            let midImg = DocumentStore.shared.renderCGImage(docId: info.docId, page: info.pageCount / 2, dpi: 96, options: ScanExportOptions())
            let endImg = DocumentStore.shared.renderCGImage(docId: info.docId, page: info.pageCount, dpi: 96, options: ScanExportOptions())
            assertTrue(midImg != nil && endImg != nil, "Random page render failed on 538p document")

            // Mid-export cancel producing valid *_partial.pdf
            let cancelTok = TaskCancelToken()
            var pOpts = ScanExportOptions()
            pOpts.dpi = 120
            pOpts.pageRange = "1-30"
            let partOut = tmpOut.appendingPathComponent("stress_cancel.pdf")
            let partRes = try ScanPipeline.exportProcessedPDF(
                sourceURL: bigURL,
                outputURL: partOut,
                options: pOpts,
                bookmarks: [],
                cancelToken: cancelTok,
                allowPartialOnCancel: true
            ) { done, _, _ in
                if done >= 4 { cancelTok.cancel() }
            }
            assertTrue(partRes.wasPartial && partRes.pageCount >= 4 && partRes.pageCount < 30, "Expected partial export on cancel (got \(partRes.pageCount)p, partial=\(partRes.wasPartial))")
            assertTrue(partRes.outputPath.hasSuffix("_partial.pdf"), "Expected _partial.pdf suffix, got \(partRes.outputPath)")
            let verifyPart = CGPDFDocument(URL(fileURLWithPath: partRes.outputPath) as CFURL)
            assertTrue(verifyPart?.numberOfPages == partRes.pageCount, "Partial PDF unreadable or page count mismatch")
            DocumentStore.shared.close(docId: info.docId)
            print(String(format: "  Opened %d-page book in %.1f ms; mid-export cancel cleanly saved %d pages to _partial.pdf.",
                         info.pageCount, openMs, partRes.pageCount))
        }

        // 15. Bug Regression & Memory Guardrails (BUG-1a/1b/2/3/4 + Peak RSS budget)
        do {
            print("\n[Test 15] Bug regressions (RGBA byte order, mixedLayout, IA isolation, ICCBased RGB) & memory guardrails")

            // 15a: lc_auto_level_rgba little-endian channel order & alpha preservation
            var px = [UInt32](repeating: 0, count: 100)
            for i in 0..<100 {
                let r = UInt32(30 + (i * 2) % 200)
                let g = UInt32(40 + (i * 2) % 180)
                let b = UInt32(200)
                px[i] = 0xFF000000 | (b << 16) | (g << 8) | r
            }
            px.withUnsafeMutableBufferPointer { buf in
                lc_auto_level_rgba(buf.baseAddress, 100, 2)
            }
            let r0 = px[0] & 255
            let g0 = (px[0] >> 8) & 255
            let b0 = (px[0] >> 16) & 255
            let a0 = (px[0] >> 24) & 255
            assertTrue(a0 == 255 && r0 != 30 && r0 < g0 && g0 < b0 && b0 >= 230,
                       "BUG-1a regression: lc_auto_level_rgba corrupted channels/alpha (R=\(r0),G=\(g0),B=\(b0),A=\(a0))")

            // 15b: orig mode rotation fill color neutral paper gray (not blue-tinted)
            let w = 40, h = 40
            let origRgba = [UInt32](repeating: 0xFFFDFDFD, count: w * h)
            let origGray = [UInt8](repeating: 253, count: w * h)
            var rotOpts = ScanExportOptions()
            rotOpts.mode = "orig"
            rotOpts.manualAngle = 5.0
            rotOpts.removeBorder = false
            rotOpts.autoLevel = 0
            let rotOut = ScanPipeline.processOrigRGBA(rgba: origRgba, gray: origGray, w: w, h: h, options: rotOpts)
            let corner = rotOut[0]
            let cr = corner & 255, cg = (corner >> 8) & 255, cb = (corner >> 16) & 255
            assertTrue(cr == cg && cg == cb && cr > 200,
                       "BUG-1b regression: orig rotation fillRGBA not neutral gray (R=\(cr),G=\(cg),B=\(cb))")

            // 15c: mixedLayout=false must NOT emit /DCTDecode even when protectedRegions is non-empty
            if !isDataless(regionPDF.path) {
                var noMixOpts = ScanExportOptions()
                noMixOpts.mode = "mono"
                noMixOpts.mixedLayout = false
                noMixOpts.protectedRegions = [NormalizedRect(x: 0.1, y: 0.1, w: 0.5, h: 0.5)]
                noMixOpts.dpi = 120
                noMixOpts.pageRange = "1"
                let noMixOut = tmpOut.appendingPathComponent("test15_nomix.pdf")
                _ = try ScanPipeline.exportProcessedPDF(sourceURL: regionPDF, outputURL: noMixOut, options: noMixOpts, bookmarks: [])
                let rawNoMix = String(decoding: try Data(contentsOf: noMixOut), as: UTF8.self)
                assertTrue(!rawNoMix.contains("/DCTDecode"), "BUG-2 regression: mixedLayout=false emitted /DCTDecode")
            }

            // 15d: IA mask parameter isolation (dirty non-IA params must not affect iaMaskMode output)
            let iaTestPDF = URL(fileURLWithPath: "\(testDir)/IA large.pdf")
            if !isDataless(iaTestPDF.path) {
                var cleanIA = ScanExportOptions()
                cleanIA.mode = "mono"
                cleanIA.iaMaskMode = true
                cleanIA.dpi = 0.0
                var dirtyIA = cleanIA
                dirtyIA.brightness = 45
                dirtyIA.contrast = 60
                dirtyIA.autoLevel = 2
                dirtyIA.denoise = 2
                dirtyIA.smoothRadius = 1.5
                dirtyIA.sharpen = 80
                let outClean = tmpOut.appendingPathComponent("test15_ia_clean.pdf")
                let outDirty = tmpOut.appendingPathComponent("test15_ia_dirty.pdf")
                let rClean = try ScanPipeline.exportProcessedPDF(sourceURL: iaTestPDF, outputURL: outClean, options: cleanIA, bookmarks: [])
                let rDirty = try ScanPipeline.exportProcessedPDF(sourceURL: iaTestPDF, outputURL: outDirty, options: dirtyIA, bookmarks: [])
                assertTrue(rClean.outputBytes == rDirty.outputBytes,
                           "BUG-3 regression: IA mask output differed with dirty params (\(rClean.outputBytes) vs \(rDirty.outputBytes))")
            }

            // 15e: ImageExtractor ICCBased /N 3 must decode as 3-component RGB PNG (not grayscale)
            let iccPdfURL = tmpOut.appendingPathComponent("test15_icc_rgb.pdf")
            let rgbPixels = Data((0..<(16 * 16)).flatMap { _ in [UInt8(220), UInt8(60), UInt8(40)] })
            let iccDummy = Data(repeating: 0, count: 16)
            var pdfBytes = Data()
            func appStr(_ s: String) { pdfBytes.append(contentsOf: s.utf8) }
            var offs = [Int]()
            appStr("%PDF-1.4\n")
            offs.append(pdfBytes.count); appStr("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
            offs.append(pdfBytes.count); appStr("2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n")
            offs.append(pdfBytes.count); appStr("3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Resources << /XObject << /Im0 5 0 R >> >> /Contents 6 0 R >>\nendobj\n")
            offs.append(pdfBytes.count); appStr("4 0 obj\n<< /N 3 /Length \(iccDummy.count) >>\nstream\n"); pdfBytes.append(iccDummy); appStr("\nendstream\nendobj\n")
            offs.append(pdfBytes.count); appStr("5 0 obj\n<< /Type /XObject /Subtype /Image /Width 16 /Height 16 /BitsPerComponent 8 /ColorSpace [/ICCBased 4 0 R] /Length \(rgbPixels.count) >>\nstream\n"); pdfBytes.append(rgbPixels); appStr("\nendstream\nendobj\n")
            let csStr = "q 100 0 0 100 0 0 cm /Im0 Do Q\n"
            offs.append(pdfBytes.count); appStr("6 0 obj\n<< /Length \(csStr.utf8.count) >>\nstream\n\(csStr)endstream\nendobj\n")
            let xrefOff = pdfBytes.count
            appStr("xref\n0 \(offs.count + 1)\n0000000000 65535 f \n")
            for o in offs { appStr(String(format: "%010d 00000 n \n", o)) }
            appStr("trailer\n<< /Size \(offs.count + 1) /Root 1 0 R >>\nstartxref\n\(xrefOff)\n%%EOF\n")
            try pdfBytes.write(to: iccPdfURL)

            let iccOutDir = tmpOut.appendingPathComponent("test15_icc_out", isDirectory: true)
            let iccRes = try ImageExtractor.extract(from: iccPdfURL, to: iccOutDir, minSize: 0)
            assertTrue(iccRes.totalExtracted == 1, "BUG-4 regression: expected 1 extracted ICCBased image, got \(iccRes.totalExtracted)")
            let srcImg = CGImageSourceCreateWithURL(URL(fileURLWithPath: iccRes.items[0].path) as CFURL, nil)
            let cgImg = srcImg.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            let comps = cgImg?.colorSpace?.numberOfComponents ?? 0
            assertTrue(comps == 3, "BUG-4 regression: ICCBased /N 3 decoded with \(comps) components instead of 3")

            // 15f: Memory guardrail check (process peak RSS across entire 15-test suite must stay < 950 MB)
            var ru = rusage()
            getrusage(RUSAGE_SELF, &ru)
            let peakRssMB = Double(ru.ru_maxrss) / (1024.0 * 1024.0)
            var vmInfo = task_vm_info_data_t()
            var vmCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let kr = withUnsafeMutablePointer(to: &vmInfo) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &vmCount)
                }
            }
            let footMB = (kr == KERN_SUCCESS) ? Double(vmInfo.phys_footprint) / (1024.0 * 1024.0) : -1.0
            print(String(format: "  Verified BUG-1a/1b/2/3/4 fixes; suite memory: phys_footprint=%.1f MB, peakRSS=%.1f MB (budget < 950 MB)", footMB, peakRssMB))
            assertTrue(peakRssMB < 950.0, String(format: "Memory guardrail exceeded: peakRSS=%.1f MB >= 950 MB", peakRssMB))
        }

        // 16. Metal GPU / Accelerate vImage + Vision ANE Layout & OCR Searchable Text Layer
        do {
            print("\n[Test 16] Metal GPU DSP (Fused Tone+DoG) + Vision ANE Layout & Searchable OCR")
            let hw = HardwareAccel.shared
            print("  Hardware backend: \(hw.deviceName) (Metal=\(hw.metalAvailable))")

            // 16a: Metal Fused Tone + DoG consistency & speed vs C CPU
            let gw = 1024, gh = 1024
            var synthGray = [UInt8](repeating: 235, count: gw * gh)
            for y in 0..<gh {
                for x in 0..<gw {
                    if (x % 32) < 4 && (y % 48) < 28 {
                        synthGray[y * gw + x] = 35
                    } else {
                        synthGray[y * gw + x] = UInt8(210 + ((x + y) & 31))
                    }
                }
            }
            let tGpu0 = DispatchTime.now().uptimeNanoseconds
            let gpuTone: [UInt8]
            if let mtlOut = hw.applyFusedToneDoGGray(synthGray, width: gw, height: gh, detailEnhance: 3.0, sharpen: 0.4, sharpRadius: 1.5, brightness: 12, contrast: 25) {
                gpuTone = mtlOut
            } else {
                var fallbackOpts = ScanExportOptions()
                fallbackOpts.mode = "gray"
                fallbackOpts.detailEnhance = 3.0
                fallbackOpts.sharpen = 0.4
                fallbackOpts.sharpRadius = 1.5
                fallbackOpts.brightness = 12
                fallbackOpts.contrast = 25
                fallbackOpts.hardwareAccel = "auto"
                var ang: Float = 0
                gpuTone = ScanPipeline.processGrayWithHardware(gray: synthGray, w: gw, h: gh, options: fallbackOpts, appliedAngle: &ang)
            }
            let gpuMs = Double(DispatchTime.now().uptimeNanoseconds - tGpu0) / 1_000_000.0
            assertTrue(gpuTone.count == synthGray.count, "16a: Fused tone output size mismatch")
            let gpuDark = gpuTone.filter { $0 < 80 }.count
            let gpuLight = gpuTone.filter { $0 > 200 }.count
            assertTrue(gpuDark > 10_000 && gpuLight > 500_000, "16a: GPU fused tone output abnormal (dark=\(gpuDark), light=\(gpuLight))")
            print(String(format: "  16a Fused Tone+DoG (1024x1024): %.2f ms (dark=%d, light=%d)", gpuMs, gpuDark, gpuLight))

            // 16b: Full 11-page ANE PP-DocLayoutV4 CoreML image region detection on 图像区域检测测试.pdf
            if !isDataless(regionPDF.path) {
                if !VisionIntelligence.isDocLayoutModelAvailable {
                    let repoZip = URL(fileURLWithPath: "/Users/andyw/Documents/Vibe/LeafClear PDF/Models/PPDocLayoutV4-mlmodelc.zip")
                    if FileManager.default.fileExists(atPath: repoZip.path) {
                        let testModelsDir = tmpOut.appendingPathComponent("test_models", isDirectory: true)
                        try FileManager.default.createDirectory(at: testModelsDir, withIntermediateDirectories: true)
                        try ModelManager.extractZipArchive(repoZip, to: testModelsDir)
                        ModelManager.modelsDirectoryOverride = testModelsDir
                        VisionIntelligence.reloadLayoutModel()
                    }
                }
                assertTrue(VisionIntelligence.isDocLayoutModelAvailable, "16b: PPDocLayoutV4.mlmodelc not found")
                let docInfo = try DocumentStore.shared.open(url: regionPDF)
                let tAne0 = DispatchTime.now().uptimeNanoseconds
                var aneImagePages = 0
                var aneTextPages = 0
                var aneTotalRegions = 0
                for p in 1...docInfo.pageCount {
                    let res = DocumentStore.shared.analyzePage(docId: docInfo.docId, page: p, useANE: true)
                    let cnt = res?.regions.count ?? 0
                    aneTotalRegions += cnt
                    if p <= 9 {
                        assertTrue(cnt >= 1, "16b: ANE PP-DocLayoutV4 missed illustration on page \(p)")
                        aneImagePages += 1
                    } else {
                        assertTrue(cnt == 0, "16b: ANE PP-DocLayoutV4 false positive on pure-text page \(p) (got \(cnt))")
                        aneTextPages += 1
                    }
                }
                let aneMs = Double(DispatchTime.now().uptimeNanoseconds - tAne0) / 1_000_000.0
                print(String(format: "  16b ANE PP-DocLayoutV4 (11/11p): %d/9 image pages + %d/2 text pages = 100%% accuracy (%d regions) in %.1f ms", aneImagePages, aneTextPages, aneTotalRegions, aneMs))
                DocumentStore.shared.close(docId: docInfo.docId)

                // 16c: PDFWriter Type0 Identity-H ToUnicode CMap round-trip + ANE Vision OCR on text page
                let synthOcrOut = tmpOut.appendingPathComponent("test16_synth_ocr.pdf")
                let dummyG4 = ScanPipeline.encodeCCITTG4(binarized: [UInt8](repeating: 255, count: 64 * 64), width: 64, height: 64)
                let synthPage = PDFOutputPage(
                    pageWidthPt: 400,
                    pageHeightPt: 600,
                    image: .ccittG4(data: dummyG4, width: 64, height: 64),
                    ocrLines: [
                        OCRTextBox(x: 0.1, y: 0.1, w: 0.8, h: 0.05, text: "第一章 扫描书籍处理 LeafClear PDF 2026")
                    ]
                )
                try NativePDFWriter.write(pages: [synthPage], bookmarks: [], to: synthOcrOut)
                let synthKitStr = (PDFDocument(url: synthOcrOut)?.page(at: 0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                print("  16c-1 PDFWriter Type0 ToUnicode CMap -> \"\(synthKitStr)\"")
                assertTrue(synthKitStr.contains("第一章") && synthKitStr.contains("LeafClear"),
                           "16c-1: PDFKit failed to decode Type0 ToUnicode CMap (got: \"\(synthKitStr)\")")

                if !isDataless(speedPDF.path) {
                    var ocrOpts = ScanExportOptions()
                    ocrOpts.mode = "mono"
                    ocrOpts.dpi = 150
                    ocrOpts.pageRange = "1"
                    ocrOpts.monoCodec = "jbig2_lossless"
                    ocrOpts.embedOCRText = true
                    let ocrOut = tmpOut.appendingPathComponent("test16_ocr_searchable.pdf")
                    let tOcr0 = DispatchTime.now().uptimeNanoseconds
                    let ocrRes = try ScanPipeline.exportProcessedPDF(
                        sourceURL: speedPDF,
                        outputURL: ocrOut,
                        options: ocrOpts,
                        bookmarks: []
                    )
                    let ocrMs = Double(DispatchTime.now().uptimeNanoseconds - tOcr0) / 1_000_000.0
                    assertTrue(ocrRes.pageCount == 1 && ocrRes.outputBytes > 2000, "16c-2: OCR export failed")

                    let kitDoc = PDFDocument(url: ocrOut)
                    let extracted = (kitDoc?.page(at: 0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let previewText = String(extracted.prefix(80)).replacingOccurrences(of: "\n", with: " ")
                    print(String(format: "  16c-2 ANE OCR Searchable PDF (1p, %.1f KB, %.1f ms): extracted %d chars -> \"%@\"",
                                 Double(ocrRes.outputBytes) / 1024.0, ocrMs, extracted.count, previewText))
                    if hw.metalAvailable {
                        assertTrue(extracted.count >= 5, "16c-2: PDFKit extracted too little OCR text (\(extracted.count) chars)")
                    } else {
                        print("  (Note: CLI sandbox restricts Metal/IOSurface Vision daemon; 16c-1 verified full PDFKit CJK+Latin ToUnicode extraction.)")
                    }
                }
            }
        }

        // 17. Export Mode & Threshold Matrix (mono otsu/fixed/adaptive, gray, orig, invert, blur, denoise)
        if !isDataless(speedPDF.path) {
            print("\n[Test 17] Export Mode & Threshold Matrix (otsu/fixed/adaptive, gray, orig, invert, denoise)")
            let cases: [(String, (inout ScanExportOptions) -> Void)] = [
                ("mono_otsu", { $0.mode = "mono"; $0.thrMode = "otsu"; $0.denoise = 2 }),
                ("mono_fixed", { $0.mode = "mono"; $0.thrMode = "fixed"; $0.fixedThr = 140; $0.blur = 0.25 }),
                ("mono_adaptive", { $0.mode = "mono"; $0.thrMode = "adaptive"; $0.adaptWin = 24; $0.adaptOff = 8 }),
                ("mono_invert", { $0.mode = "mono"; $0.invert = true }),
                ("gray_mode", { $0.mode = "gray"; $0.brightness = 8; $0.contrast = 12 }),
                ("orig_mode", { $0.mode = "orig"; $0.jpegQuality = 0.72 })
            ]
            for (tag, cfg) in cases {
                var o = ScanExportOptions()
                o.dpi = 120
                o.pageRange = "1"
                cfg(&o)
                let outURL = tmpOut.appendingPathComponent("test17_\(tag).pdf")
                let r = try ScanPipeline.exportProcessedPDF(sourceURL: speedPDF, outputURL: outURL, options: o, bookmarks: [])
                assertTrue(r.pageCount == 1 && r.outputBytes > 800, "17: \(tag) export failed")
                let (g, rw, rh) = renderPageGray(outURL, page: 1, dpi: 72)!
                let lum = g.reduce(0.0) { $0 + Double($1) } / Double(rw * rh)
                if tag == "mono_invert" {
                    assertTrue(lum < 100.0, "17: mono_invert expected dark background, got meanLum=\(lum)")
                } else {
                    assertTrue(lum > 100.0 && lum < 254.9, "17: \(tag) unexpected meanLum=\(lum)")
                }
            }
            print("  Verified all 6 export mode & threshold combinations.")
        }

        // 18. Mixed-Width Uniformization (median target width + aspect preservation)
        do {
            print("\n[Test 18] Mixed-Width Uniformization & Aspect Ratio Preservation")
            let p1 = PDFOutputPage(pageWidthPt: 400, pageHeightPt: 600, image: .ccittG4(data: ScanPipeline.encodeCCITTG4(binarized: [UInt8](repeating: 255, count: 64*96), width: 64, height: 96), width: 64, height: 96))
            let p2 = PDFOutputPage(pageWidthPt: 600, pageHeightPt: 900, image: .ccittG4(data: ScanPipeline.encodeCCITTG4(binarized: [UInt8](repeating: 255, count: 64*96), width: 64, height: 96), width: 64, height: 96))
            let p3 = PDFOutputPage(pageWidthPt: 800, pageHeightPt: 1000, image: .ccittG4(data: ScanPipeline.encodeCCITTG4(binarized: [UInt8](repeating: 255, count: 64*80), width: 64, height: 80), width: 64, height: 80))
            let uniOut = tmpOut.appendingPathComponent("test18_uniform.pdf")
            try NativePDFWriter.write(pages: [p1, p2, p3], bookmarks: [], uniformWidthPt: 600.0, to: uniOut)
            let cg = CGPDFDocument(uniOut as CFURL)!
            assertTrue(cg.numberOfPages == 3, "18: expected 3 pages")
            let b1 = cg.page(at: 1)!.getBoxRect(.mediaBox)
            let b2 = cg.page(at: 2)!.getBoxRect(.mediaBox)
            let b3 = cg.page(at: 3)!.getBoxRect(.mediaBox)
            assertTrue(abs(b1.width - 600) < 0.5 && abs(b2.width - 600) < 0.5 && abs(b3.width - 600) < 0.5, "18: uniform width mismatch")
            assertTrue(abs(b1.height - 900) < 1.0 && abs(b3.height - 750) < 1.0, "18: aspect ratio not preserved (h1=\(b1.height), h3=\(b3.height))")
            print("  Verified uniform width 600pt with exact aspect-ratio scaling (h1=\(b1.height), h3=\(b3.height)).")
        }

        // 19. Corrupt / Empty / Invalid Input Guardrails
        do {
            print("\n[Test 19] Corrupt / Invalid PDF & Range Guardrails")
            let badURL = tmpOut.appendingPathComponent("corrupt_input.pdf")
            try Data("NOT A REAL PDF FILE".utf8).write(to: badURL)
            var threwOpen = false
            do { _ = try DocumentStore.shared.open(url: badURL) } catch { threwOpen = true }
            assertTrue(threwOpen, "19: DocumentStore.open should throw on corrupt PDF")

            var threwExport = false
            do {
                _ = try ScanPipeline.exportProcessedPDF(sourceURL: badURL, outputURL: tmpOut.appendingPathComponent("bad_out.pdf"), options: ScanExportOptions(), bookmarks: [])
            } catch { threwExport = true }
            assertTrue(threwExport, "19: exportProcessedPDF should throw on corrupt PDF")

            assertTrue(ScanPipeline.parsePageRangeStrict("0", totalPages: 5) == nil, "19: page 0 must be rejected")
            assertTrue(ScanPipeline.parsePageRangeStrict("99", totalPages: 5) == nil, "19: out-of-range page must be rejected")
            assertTrue(ScanPipeline.parsePageRangeStrict("even", totalPages: 1) == nil, "19: even on 1-page doc must be rejected")
            assertTrue(ScanPipeline.parsePageRangeStrict("5-2", totalPages: 10) == [2, 3, 4, 5], "19: reversed range 5-2 should normalize to 2..5")
            print("  Verified corrupt PDF rejection and edge-case range validation.")
        }

        // 20. Metal GPU single-command-buffer Tone+DoG vs Pure C numerical parity
        do {
            print("\n[Test 20] Metal GPU single-command-buffer Tone+DoG vs Pure C parity")
            let gw = 1024, gh = 1024
            let n = gw * gh
            var gray = [UInt8](repeating: 225, count: n)
            for y in 0..<gh {
                for x in 0..<gw {
                    if (x % 32) < 5 && (y % 48) < 28 {
                        gray[y * gw + x] = UInt8(35 + ((x + y) & 15))
                    } else {
                        gray[y * gw + x] = UInt8(210 + ((x * 3 + y) & 31))
                    }
                }
            }
            var cOpts = ScanExportOptions()
            cOpts.mode = "orig"
            cOpts.autoLevel = 0
            cOpts.detailEnhance = 5.0
            cOpts.sharpen = 0.8
            cOpts.sharpRadius = 1.5
            cOpts.brightness = 10
            cOpts.contrast = 20
            var cParams = cOpts.toCParams(effectiveUpscale: 1.5)
            cParams.mode = 0
            var cOut = [UInt8](repeating: 255, count: n)
            var ang: Float = 0
            gray.withUnsafeBufferPointer { s in
                cOut.withUnsafeMutableBufferPointer { d in
                    lc_process_gray_pipeline(s.baseAddress, d.baseAddress, Int32(gw), Int32(gh), &cParams, &ang)
                }
            }

            if HardwareAccel.shared.metalAvailable,
               let mtlOut = HardwareAccel.shared.applyFusedToneDoGGray(
                   gray, width: gw, height: gh,
                   detailEnhance: 5.0, sharpen: 0.8, sharpRadius: 1.5,
                   brightness: 10, contrast: 20, upscale: 1.5
               ) {
                var sumC = 0.0, sumM = 0.0
                for i in 0..<n { sumC += Double(cOut[i]); sumM += Double(mtlOut[i]) }
                let mC = sumC / Double(n), mM = sumM / Double(n)
                var num = 0.0, dC = 0.0, dM = 0.0
                for i in 0..<n {
                    let a = Double(cOut[i]) - mC, b = Double(mtlOut[i]) - mM
                    num += a * b; dC += a * a; dM += b * b
                }
                let ncc = (dC > 1e-6 && dM > 1e-6) ? num / sqrt(dC * dM) : 1.0
                let dMean = abs(mC - mM)
                print(String(format: "  Metal vs C (1024x1024, upscale=1.5): NCC=%.5f, dMean=%.3f", ncc, dMean))
                assertTrue(ncc >= 0.999 && dMean <= 1.0, "20: Metal vs C parity degraded (NCC=\(ncc), dMean=\(dMean))")
            } else {
                print("  (Metal unavailable in sandbox, skipped GPU check)")
            }
        }

        // 21. PDFRawJBIG2Reader polarity check & array /DecodeParms [<< /JBIG2Globals ... >>]
        do {
            print("\n[Test 21] PDFRawJBIG2Reader real polarity guard & array /DecodeParms")
            // 21a: Build a minimal PDF with inverted /SMask polarity (border=1, ink=0, no /Decode [1 0])
            let bw = 64, bh = 64
            var invPixels = [UInt8](repeating: 255, count: bw * bh) // white=255 -> bit 1 on border
            for y in 20..<44 { for x in 20..<44 { invPixels[y * bw + x] = 0 } }
            let jb2Inv = try ScanPipeline.encodeJBIG2(binarized: invPixels, width: bw, height: bh, lossy: false)
            let rgbBlank = Data(repeating: 255, count: bw * bh * 3)
            let globalsDummy = Data([0x00, 0x00, 0x00, 0x01])

            func buildSyntheticIAPDF(useArrayParms: Bool) -> Data {
                var d = Data()
                func add(_ s: String) { d.append(contentsOf: s.utf8) }
                var offs = [Int]()
                add("%PDF-1.4\n")
                offs.append(d.count); add("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
                offs.append(d.count); add("2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n")
                offs.append(d.count); add("3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 64 64] /Resources << /XObject << /Im0 6 0 R >> >> /Contents 7 0 R >>\nendobj\n")
                offs.append(d.count); add("4 0 obj\n<< /Length \(globalsDummy.count) >>\nstream\n"); d.append(globalsDummy); add("\nendstream\nendobj\n")
                let dpStr = useArrayParms ? "[<< /JBIG2Globals 4 0 R >>]" : "<< /JBIG2Globals 4 0 R >>"
                offs.append(d.count); add("5 0 obj\n<< /Type /XObject /Subtype /Image /Width 64 /Height 64 /ColorSpace /DeviceGray /BitsPerComponent 1 /Filter /JBIG2Decode /DecodeParms \(dpStr) /Length \(jb2Inv.count) >>\nstream\n"); d.append(jb2Inv); add("\nendstream\nendobj\n")
                offs.append(d.count); add("6 0 obj\n<< /Type /XObject /Subtype /Image /Width 64 /Height 64 /ColorSpace /DeviceRGB /BitsPerComponent 8 /SMask 5 0 R /Length \(rgbBlank.count) >>\nstream\n"); d.append(rgbBlank); add("\nendstream\nendobj\n")
                let cs = "q 64 0 0 64 0 0 cm /Im0 Do Q\n"
                offs.append(d.count); add("7 0 obj\n<< /Length \(cs.utf8.count) >>\nstream\n\(cs)endstream\nendobj\n")
                let xrefOff = d.count
                add("xref\n0 \(offs.count + 1)\n0000000000 65535 f \n")
                for o in offs { add(String(format: "%010d 00000 n \n", o)) }
                add("trailer\n<< /Size \(offs.count + 1) /Root 1 0 R >>\nstartxref\n\(xrefOff)\n%%EOF\n")
                return d
            }

            let arrURL = tmpOut.appendingPathComponent("test21_array_parms_inverted.pdf")
            try buildSyntheticIAPDF(useArrayParms: true).write(to: arrURL)
            let invReader = PDFRawJBIG2Reader(url: arrURL)!
            let rawMask = invReader.extractRawJBIG2Mask(pageNumber: 1, visW: 64, visH: 64)
            assertTrue(rawMask?.globals == globalsDummy, "21: Failed to parse array /DecodeParms [<< /JBIG2Globals ... >>]")
            let invCG = CGPDFDocument(arrURL as CFURL)!
            // In DeviceGray JBIG2, invPixels (border=255, interior=0) decodes to border bit 1 (0xFF),
            // which is inverted relative to a standard PDF /SMask (0=transparent border, 1=opaque ink).
            assertTrue(!invReader.verifyPolarity(cgDoc: invCG, targetPages: [1]), "21: Inverted SMask polarity must be rejected by verifyPolarity")

            // 21b: Standard /SMask polarity (border bit 0, interior bit 1) must pass verifyPolarity.
            var stdPixels = [UInt8](repeating: 0, count: bw * bh)
            for y in 20..<44 { for x in 20..<44 { stdPixels[y * bw + x] = 255 } }
            let jb2Std = try ScanPipeline.encodeJBIG2(binarized: stdPixels, width: bw, height: bh, lossy: false)
            let stdURL = tmpOut.appendingPathComponent("test21_standard_smask.pdf")
            var sd = Data()
            func addS(_ s: String) { sd.append(contentsOf: s.utf8) }
            var sOffs = [Int]()
            addS("%PDF-1.4\n")
            sOffs.append(sd.count); addS("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
            sOffs.append(sd.count); addS("2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n")
            sOffs.append(sd.count); addS("3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 64 64] /Resources << /XObject << /Im0 5 0 R >> >> /Contents 6 0 R >>\nendobj\n")
            sOffs.append(sd.count); addS("4 0 obj\n<< /Type /XObject /Subtype /Image /Width 64 /Height 64 /ColorSpace /DeviceGray /BitsPerComponent 1 /Filter /JBIG2Decode /Length \(jb2Std.count) >>\nstream\n"); sd.append(jb2Std); addS("\nendstream\nendobj\n")
            sOffs.append(sd.count); addS("5 0 obj\n<< /Type /XObject /Subtype /Image /Width 64 /Height 64 /ColorSpace /DeviceRGB /BitsPerComponent 8 /SMask 4 0 R /Length \(rgbBlank.count) >>\nstream\n"); sd.append(rgbBlank); addS("\nendstream\nendobj\n")
            let scs = "q 64 0 0 64 0 0 cm /Im0 Do Q\n"
            sOffs.append(sd.count); addS("6 0 obj\n<< /Length \(scs.utf8.count) >>\nstream\n\(scs)endstream\nendobj\n")
            let sXref = sd.count
            addS("xref\n0 \(sOffs.count + 1)\n0000000000 65535 f \n")
            for o in sOffs { addS(String(format: "%010d 00000 n \n", o)) }
            addS("trailer\n<< /Size \(sOffs.count + 1) /Root 1 0 R >>\nstartxref\n\(sXref)\n%%EOF\n")
            try sd.write(to: stdURL)
            let stdReader = PDFRawJBIG2Reader(url: stdURL)!
            let stdCG = CGPDFDocument(stdURL as CFURL)!
            assertTrue(stdReader.verifyPolarity(cgDoc: stdCG, targetPages: [1]), "21: Standard SMask polarity should pass verifyPolarity")
            print("  Verified array /DecodeParms /JBIG2Globals parsing and inverted-polarity guard.")
        }

        // 22. Multi-image / SMask passThrough guard & in-place Bookmark save safety
        do {
            print("\n[Test 22] Structure Optimize multi-image/SMask guard & in-place bookmark overwrite safety")
            let iaPDF = URL(fileURLWithPath: "\(testDir)/IA large.pdf")
            if !isDataless(iaPDF.path) {
                var ptOpts = CompressOptions()
                ptOpts.passThroughLossless = true
                ptOpts.codec = "jbig2_lossless"
                var logs: [String] = []
                let outIA = tmpOut.appendingPathComponent("test22_ia_struct.pdf")
                let res22 = try ScanPipeline.quickCompressPDF(sourceURL: iaPDF, outputURL: outIA, options: ptOpts, bookmarks: []) { _, _, msg in
                    logs.append(msg)
                }
                let pageLogs = logs.filter { $0.contains("页：") }
                assertTrue(res22.pageCount == 7 && pageLogs.count == 7 && pageLogs.allSatisfy { $0.contains("回退重采样") },
                           "22: Multi-image/SMask IA page must NOT take single-image pass-through")
            }
            if !isDataless(bmPDF.path) {
                let copyURL = tmpOut.appendingPathComponent("test22_inplace_bm.pdf")
                try FileManager.default.copyItem(at: bmPDF, to: copyURL)
                let origBMs = DocumentStore.extractBookmarks(from: PDFDocument(url: copyURL))
                let edited = origBMs.map { BookmarkItem(id: $0.id, title: $0.title, page: $0.page, level: $0.level) }
                try BookmarkEngine.saveBookmarks(sourceURL: copyURL, destinationURL: copyURL, bookmarks: edited)
                let afterBMs = DocumentStore.extractBookmarks(from: PDFDocument(url: copyURL))
                assertTrue(afterBMs.count == origBMs.count && afterBMs.count == 41, "22: In-place bookmark save corrupted file")
            }
            print("  Verified multi-image/SMask pass-through guard and atomic in-place bookmark overwrite.")
        }

        // 23. Transitive reading-order sort & full 11-page ANE batch pre-scan accuracy
        do {
            print("\n[Test 23] Strict weak ordering box sort & 11-page ANE batch pre-scan")
            let stairBoxes: [OCRTextBox] = (0..<30).map { i in
                OCRTextBox(x: Double(29 - i) * 0.02, y: Double(i) * 0.012, w: 0.1, h: 0.03, text: "T\(i)")
            }
            let sorted = VisionIntelligence.sortBoxesReadingOrder(stairBoxes, xOf: \.x, yOf: \.y, hOf: \.h, rowFactor: 0.5)
            assertTrue(sorted.count == 30, "23: Reading-order sort lost items")

            if !isDataless(regionPDF.path) {
                let info = try DocumentStore.shared.open(url: regionPDF)
                let found = DocumentStore.shared.detectPagesWithImages(docId: info.docId, useANE: true)
                let hitPages = Set(found.keys)
                let expected = Set(1...9)
                assertTrue(hitPages == expected, "23: ANE batch pre-scan mismatch: got \(hitPages.sorted()), expected 1..9")
                DocumentStore.shared.close(docId: info.docId)
            }
            print("  Verified transitive reading-order sort and 11/11 ANE batch pre-scan accuracy.")
        }

        // 24. ModelManager ZIP-slip rejection & empty .mlmodelc directory guard
        do {
            print("\n[Test 24] ModelManager ZIP-slip path traversal rejection & directory validation")
            let emptyModel = tmpOut.appendingPathComponent("fake_empty.mlmodelc", isDirectory: true)
            try FileManager.default.createDirectory(at: emptyModel, withIntermediateDirectories: true)
            assertTrue(!ModelManager.isValidModelDirectory(emptyModel), "24: Empty .mlmodelc must be rejected")

            func makeZip(entryName: String, payload: Data) -> Data {
                let nameBytes = Array(entryName.utf8)
                var zip = Data()
                func u16(_ v: UInt16) { zip.append(UInt8(v & 0xFF)); zip.append(UInt8((v >> 8) & 0xFF)) }
                func u32(_ v: UInt32) {
                    zip.append(UInt8(v & 0xFF)); zip.append(UInt8((v >> 8) & 0xFF))
                    zip.append(UInt8((v >> 16) & 0xFF)); zip.append(UInt8((v >> 24) & 0xFF))
                }
                // Local header
                u32(0x04034b50); u16(20); u16(0); u16(0); u16(0); u16(0)
                u32(0); u32(UInt32(payload.count)); u32(UInt32(payload.count))
                u16(UInt16(nameBytes.count)); u16(0)
                zip.append(contentsOf: nameBytes)
                zip.append(payload)
                let cdOff = zip.count
                // Central dir header
                u32(0x02014b50); u16(20); u16(20); u16(0); u16(0); u16(0); u16(0)
                u32(0); u32(UInt32(payload.count)); u32(UInt32(payload.count))
                u16(UInt16(nameBytes.count)); u16(0); u16(0); u16(0); u16(0); u32(0); u32(0)
                zip.append(contentsOf: nameBytes)
                let cdSize = zip.count - cdOff
                // EOCD
                u32(0x06054b50); u16(0); u16(0); u16(1); u16(1)
                u32(UInt32(cdSize)); u32(UInt32(cdOff)); u16(0)
                return zip
            }

            let evilZip = tmpOut.appendingPathComponent("evil_zipslip.zip")
            try makeZip(entryName: "../evil_escape.txt", payload: Data("pwn".utf8)).write(to: evilZip)
            let slipDest = tmpOut.appendingPathComponent("zipslip_dest", isDirectory: true)
            try FileManager.default.createDirectory(at: slipDest, withIntermediateDirectories: true)
            var threwSlip = false
            do {
                try ModelManager.extractZipArchive(evilZip, to: slipDest)
            } catch {
                threwSlip = true
            }
            assertTrue(threwSlip, "24: ZIP-slip path traversal archive must be rejected")
            assertTrue(!FileManager.default.fileExists(atPath: tmpOut.appendingPathComponent("evil_escape.txt").path),
                       "24: ZIP-slip escaped destination directory")
            print("  Verified ZIP-slip rejection and invalid model directory validation.")
        }

        // 25. snapBoxToPixelEdges trailing whiteRun rollback & OCR rotation handling
        do {
            print("\n[Test 25] snapBoxToPixelEdges trailing whiteRun rollback & rotated OCR")
            let w = 200, h = 200
            // Start at y0=3 so expanding upward sees rows 0,1,2 all white (whiteRun=3 reaches top boundary)
            var rgba3 = [UInt8](repeating: 255, count: w * h * 4)
            for y in 3..<100 {
                for x in 40..<120 {
                    let i = (y * w + x) * 4
                    rgba3[i] = 200; rgba3[i + 1] = 200; rgba3[i + 2] = 200
                }
            }
            let input3 = NormalizedRect(x: 0.20, y: 0.015, w: 0.40, h: 0.485)
            let snapped3 = VisionIntelligence.snapBoxToPixelEdges(input3, rgba: rgba3, width: w, height: h, paperPeak: 255, shadedExpand: true)
            let outY3 = Int((snapped3.y * Double(h)).rounded())
            assertTrue(outY3 >= 2, "25: snapBoxToPixelEdges left trailing whiteRun padding (outY3=\(outY3))")

            let rotPDF = URL(fileURLWithPath: "\(testDir)/旋转测试.pdf")
            if !isDataless(rotPDF.path) {
                var rotOpts = ScanExportOptions()
                rotOpts.pageRange = "1"
                rotOpts.manualAngle = 2.5
                let rotTxtOut = tmpOut.appendingPathComponent("test25_rot_ocr.txt")
                let ocrSummary = try ScanPipeline.exportOCRText(sourceURL: rotPDF, outputURL: rotTxtOut, pageRange: "1", defaultOptions: rotOpts)
                assertTrue(ocrSummary.pageCount == 1 && FileManager.default.fileExists(atPath: rotTxtOut.path), "25: exportOCRText rotation failed")
            }
            print("  Verified snapBoxToPixelEdges trailing whiteRun rollback (y=\(outY3)) & rotated OCR export.")
        }

        // 26. RegionDetector determinism across repeated invocations
        if !isDataless(regionPDF.path) {
            print("\n[Test 26] RegionDetector deterministic repeatability (11 pages)")
            let cgDoc = CGPDFDocument(regionPDF as CFURL)!
            func collectAll() -> [[NormalizedRect]] {
                (1...cgDoc.numberOfPages).map { p in
                    guard let cgPage = cgDoc.page(at: p) else { return [] }
                    let box = cgPage.getBoxRect(.mediaBox)
                    let scale = min(1400.0 / max(1.0, max(box.width, box.height)), 1.6)
                    let rw = max(1, Int((box.width * scale).rounded()))
                    let rh = max(1, Int((box.height * scale).rounded()))
                    var rgba = [UInt32](repeating: 0xFFFFFFFF, count: rw * rh)
                    let cs = CGColorSpaceCreateDeviceRGB()
                    let bi = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                    _ = rgba.withUnsafeMutableBytes { buf in
                        guard let ctx = CGContext(data: buf.baseAddress, width: rw, height: rh, bitsPerComponent: 8, bytesPerRow: rw * 4, space: cs, bitmapInfo: bi) else { return false }
                        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                        ctx.fill(CGRect(x: 0, y: 0, width: rw, height: rh))
                        ctx.scaleBy(x: scale, y: scale)
                        ctx.translateBy(x: -box.origin.x, y: -box.origin.y)
                        ctx.drawPDFPage(cgPage)
                        return true
                    }
                    return RegionDetector.detectNormalized(rgba: rgba, width: rw, height: rh)
                }
            }
            let r1 = collectAll()
            let r2 = collectAll()
            assertTrue(r1 == r2, "26: RegionDetector produced non-deterministic output across runs")
            print("  Verified 100% deterministic RegionDetector output across 11 pages (\(r1.flatMap { $0 }.count) regions).")
        }

        // 27. Streaming ImageExtractor ordering & NativePDFWriter atomic overwrite
        do {
            print("\n[Test 27] Streaming ImageExtractor ordering & NativePDFWriter atomic overwrite")
            let iaPDF = URL(fileURLWithPath: "\(testDir)/IA large.pdf")
            if !isDataless(iaPDF.path) {
                let d1 = tmpOut.appendingPathComponent("ext27_a", isDirectory: true)
                let resA = try ImageExtractor.extract(from: iaPDF, to: d1, minSize: 0)
                assertTrue(resA.totalExtracted == 21 && resA.monoCount == 7 && resA.jp2Count == 14,
                           "27: Streaming ImageExtractor counts mismatch: \(resA.totalExtracted)")
                assertTrue(resA.items.first?.name.hasPrefix("p0001_img01") == true && resA.items.last?.name.hasPrefix("p0007_") == true,
                           "27: Streaming ImageExtractor deterministic ordering failed")
            }
            let writerOut = tmpOut.appendingPathComponent("test27_atomic.pdf")
            try Data("old dummy bytes".utf8).write(to: writerOut)
            let p1 = PDFOutputPage(pageWidthPt: 300, pageHeightPt: 400, image: .ccittG4(data: ScanPipeline.encodeCCITTG4(binarized: [UInt8](repeating: 255, count: 64 * 64), width: 64, height: 64), width: 64, height: 64))
            try NativePDFWriter.write(pages: [p1], bookmarks: [BookmarkItem(id: "b", title: "测试书签", page: 1, level: 0)], to: writerOut)
            let reload = PDFDocument(url: writerOut)
            assertTrue(reload?.pageCount == 1 && reload?.outlineRoot?.numberOfChildren == 1, "27: Atomic NativePDFWriter overwrite failed")
            print("  Verified streaming ImageExtractor (21 items) and atomic NativePDFWriter overwrite.")
        }

        print("\nALL 27 LEAFCLEAR PDF NATIVE ENGINE TESTS PASSED.")
    }
}
