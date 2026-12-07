import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

extension ScanPipeline {
    // MARK: - ITU-T T.6 CCITT Group 4 Encoder (exact parity with v35.html)

    private static let g4WhiteTerm: [(UInt32, Int)] = parseBitCodes("00110101 000111 0111 1000 1011 1100 1110 1111 10011 10100 00111 01000 001000 000011 110100 110101 101010 101011 0100111 0001100 0001000 0010111 0000011 0000100 0101000 0101011 0010011 0100100 0011000 00000010 00000011 00011010 00011011 00010010 00010011 00010100 00010101 00010110 00010111 00101000 00101001 00101010 00101011 00101100 00101101 00000100 00000101 00001010 00001011 01010010 01010011 01010100 01010101 00100100 00100101 01011000 01011001 01011010 01011011 01001010 01001011 00110010 00110011 00110100")
    private static let g4BlackTerm: [(UInt32, Int)] = parseBitCodes("0000110111 010 11 10 011 0011 0010 00011 000101 000100 0000100 0000101 0000111 00000100 00000111 000011000 0000010111 0000011000 0000001000 00001100111 00001101000 00001101100 00000110111 00000101000 00000010111 00000011000 000011001010 000011001011 000011001100 000011001101 000001101000 000001101001 000001101010 000001101011 000011010010 000011010011 000011010100 000011010101 000011010110 000011010111 000001101100 000001101101 000011011010 000011011011 000001010100 000001010101 000001010110 000001010111 000001100100 000001100101 000001010010 000001010011 000000100100 000000110111 000000111000 000000100111 000000101000 000001011000 000001011001 000000101011 000000101100 000001011010 000001100110 000001100111")
    private static let g4WhiteMake: [(UInt32, Int)] = parseBitCodes("11011 10010 010111 0110111 00110110 00110111 01100100 01100101 01101000 01100111 011001100 011001101 011010010 011010011 011010100 011010101 011010110 011010111 011011000 011011001 011011010 011011011 010011000 010011001 010011010 011000 010011011")
    private static let g4BlackMake: [(UInt32, Int)] = parseBitCodes("0000001111 000011001000 000011001001 000001011011 000000110011 000000110100 000000110101 0000001101100 0000001101101 0000001001010 0000001001011 0000001001100 0000001001101 0000001110010 0000001110011 0000001110100 0000001110101 0000001110110 0000001110111 0000001010010 0000001010011 0000001010100 0000001010101 0000001011010 0000001011011 0000001100100 0000001100101")
    private static let g4ExtMake: [(UInt32, Int)] = parseBitCodes("00000001000 00000001100 00000001101 000000010010 000000010011 000000010100 000000010101 000000010110 000000010111 000000011100 000000011101 000000011110 000000011111")
    private static let g4Vert: [(UInt32, Int)] = [(2, 7), (2, 6), (2, 3), (1, 1), (3, 3), (3, 6), (3, 7)]

    private static func parseBitCodes(_ str: String) -> [(UInt32, Int)] {
        str.split(separator: " ").map { tok in
            var val: UInt32 = 0
            for ch in tok {
                val = (val << 1) | (ch == "1" ? 1 : 0)
            }
            return (val, tok.count)
        }
    }

    static func encodeCCITTG4(binarized: [UInt8], width: Int, height: Int) -> Data {
        var out = [UInt8]()
        out.reserveCapacity(max(1024, (width * height) >> 4))
        var acc: UInt32 = 0
        var nb = 0

        @inline(__always) func put(_ v: UInt32, _ l: Int) {
            acc = (acc << l) | v
            nb += l
            while nb >= 8 {
                out.append(UInt8((acc >> (nb - 8)) & 0xFF))
                nb -= 8
            }
            acc &= (UInt32(1) << nb) - 1
        }

        @inline(__always) func putRun(_ len: Int, _ isBlack: Bool) {
            var n = len
            while n >= 2560 {
                let c = g4ExtMake[12]
                put(c.0, c.1)
                n -= 2560
            }
            if n >= 1792 {
                let c = g4ExtMake[(n >> 6) - 28]
                put(c.0, c.1)
                n &= 63
            } else if n >= 64 {
                let tbl = isBlack ? g4BlackMake : g4WhiteMake
                let c = tbl[(n >> 6) - 1]
                put(c.0, c.1)
                n &= 63
            }
            let term = isBlack ? g4BlackTerm[n] : g4WhiteTerm[n]
            put(term.0, term.1)
        }

        var ref = [Int](repeating: width, count: width + 6)
        var cl = [Int](repeating: width, count: width + 6)

        binarized.withUnsafeBufferPointer { px in
            for y in 0..<height {
                let o = y * width
                var n = 0
                var prevWhite = true
                for x in 0..<width {
                    let isWhite = (px[o + x] != 0)
                    if isWhite != prevWhite {
                        cl[n] = x
                        n += 1
                        prevWhite = isWhite
                    }
                }
                cl[n] = width; cl[n + 1] = width; cl[n + 2] = width; cl[n + 3] = width

                var a0 = -1
                var col = 0
                var ai = 0
                var bi = 0
                while a0 < width {
                    while ai > 0 && cl[ai - 1] > a0 { ai -= 1 }
                    while cl[ai] <= a0 && cl[ai] < width { ai += 1 }
                    if (ai & 1) != col { ai += 1 }
                    let a1 = cl[ai]
                    let a2 = cl[ai + 1]

                    while bi > 0 && ref[bi - 1] > a0 { bi -= 1 }
                    while ref[bi] <= a0 && ref[bi] < width { bi += 1 }
                    if (bi & 1) != col { bi += 1 }
                    let b1 = ref[bi]
                    let b2 = ref[bi + 1]

                    if b2 < a1 {
                        put(1, 4)
                        a0 = b2
                    } else if abs(a1 - b1) <= 3 {
                        let vc = g4Vert[a1 - b1 + 3]
                        put(vc.0, vc.1)
                        a0 = a1
                        col ^= 1
                    } else {
                        put(1, 3)
                        putRun(a1 - max(a0, 0), col == 1)
                        putRun(a2 - a1, (col ^ 1) == 1)
                        a0 = a2
                    }
                }
                swap(&ref, &cl)
            }
        }
        put(1, 12)
        put(1, 12)
        if nb > 0 { put(0, 8 - nb) }
        return Data(out)
    }

    static func encodeJBIG2(binarized: [UInt8], width: Int, height: Int, lossy: Bool) throws -> Data {
        let n = width * height
        let cap = (n >> 2) + 65536

        if lossy {
            let workCap = max(16 * 1024 * 1024, n * 12 + 8 * 1024 * 1024)
            let outCap = 3 * cap + 8192
            // Use calloc/malloc so macOS VM only faults physical pages actually touched by lc_jb2sym
            // and immediately unmaps large buffers on free().
            guard let workPtr = calloc(workCap, 1)?.assumingMemoryBound(to: UInt8.self),
                  let outPtr = malloc(outCap)?.assumingMemoryBound(to: UInt8.self) else {
                throw NSError(domain: "LeafClearPDF", code: 58, userInfo: [NSLocalizedDescriptionKey: "JBIG2 内存分配失败"])
            }
            defer {
                free(workPtr)
                free(outPtr)
            }
            let len = binarized.withUnsafeBufferPointer { px in
                Int(lc_jb2sym(px.baseAddress, Int32(width), Int32(height), workPtr, Int32(workCap), outPtr, Int32(outCap)))
            }
            if len > 0 {
                return Data(bytes: outPtr, count: len)
            }
        }

        let bmSize = (height + 2) * (width + 5)
        guard let bmPtr = malloc(bmSize)?.assumingMemoryBound(to: UInt8.self),
              let iPtr = malloc(65536)?.assumingMemoryBound(to: UInt8.self),
              let mPtr = malloc(65536)?.assumingMemoryBound(to: UInt8.self),
              let mqBufPtr = malloc(cap)?.assumingMemoryBound(to: UInt8.self),
              let rawMQPtr = malloc(cap)?.assumingMemoryBound(to: UInt8.self) else {
            throw NSError(domain: "LeafClearPDF", code: 58, userInfo: [NSLocalizedDescriptionKey: "JBIG2 内存分配失败"])
        }
        defer {
            free(bmPtr); free(iPtr); free(mPtr); free(mqBufPtr); free(rawMQPtr)
        }
        let len = binarized.withUnsafeBufferPointer { px in
            Int(lc_jb2gen(px.baseAddress, Int32(width), Int32(height), bmPtr, iPtr, mPtr, mqBufPtr, Int32(cap), rawMQPtr))
        }
        guard len > 0 else {
            throw NSError(domain: "LeafClearPDF", code: 57, userInfo: [NSLocalizedDescriptionKey: "JBIG2 编码失败"])
        }

        func putBE32(_ buf: inout [UInt8], _ val: UInt32) {
            buf.append(UInt8((val >> 24) & 0xFF))
            buf.append(UInt8((val >> 16) & 0xFF))
            buf.append(UInt8((val >> 8) & 0xFF))
            buf.append(UInt8(val & 0xFF))
        }
        func putSegHeader(_ buf: inout [UInt8], num: UInt32, type: UInt8, dataLen: UInt32) {
            putBE32(&buf, num)
            buf.append(type)
            buf.append(0)
            buf.append(1)
            putBE32(&buf, dataLen)
        }

        var stream = [UInt8]()
        stream.reserveCapacity(11 + 19 + 11 + 26 + len)

        putSegHeader(&stream, num: 0, type: 48, dataLen: 19)
        putBE32(&stream, UInt32(width))
        putBE32(&stream, UInt32(height))
        stream.append(contentsOf: [UInt8](repeating: 0, count: 8))
        stream.append(1)
        stream.append(0); stream.append(0)

        putSegHeader(&stream, num: 1, type: 38, dataLen: UInt32(26 + len))
        putBE32(&stream, UInt32(width))
        putBE32(&stream, UInt32(height))
        stream.append(contentsOf: [UInt8](repeating: 0, count: 10))
        stream.append(contentsOf: [3, 255, 253, 255, 2, 254, 254, 254])
        stream.append(contentsOf: UnsafeBufferPointer(start: rawMQPtr, count: len))

        return Data(stream)
    }

    static func encodeRGBAToJPEG(rgba: [UInt32], width: Int, height: Int, quality: Double) -> Data? {
        let data = rgba.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        guard let img = CGImage(
            width: width, height: height,
            bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: info,
            provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ) else { return nil }
        return encodeCGImageJPEG(img, quality: quality)
    }

    static func encodeGrayToJPEG(gray: [UInt8], width: Int, height: Int, quality: Double) -> Data? {
        let data = Data(gray)
        guard let provider = CGDataProvider(data: data as CFData),
              let img = CGImage(
                width: width, height: height,
                bitsPerComponent: 8, bitsPerPixel: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { return nil }
        return encodeCGImageJPEG(img, quality: quality)
    }

    private static func encodeCGImageJPEG(_ image: CGImage, quality: Double) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: max(0.2, min(1.0, quality))]
        CGImageDestinationAddImage(dest, image, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
