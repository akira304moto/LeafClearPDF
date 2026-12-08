import Foundation

/// Native Swift port of the battle-tested RegionDetector v3 (`RD.detect`) pipeline:
/// 1. Paper luminance & chroma estimation (catches colored light illustrations, not just dark gray).
/// 2. Working-grid content mask + separable morphology (close -> fillHoles -> open -> geodesic reconstruction).
/// 3. Text-gap & density filtering + profile-trimmed rectangularity test.
/// 4. `refineRect` (narrow-window edge voting, Theil-Sen + trimmed OLS line fit, light-edge step extension, weak-edge `grow`).
/// 5. `refineSil` (tight silhouette extent + 4-sided blurred/dilated connected `grow`).
/// 6. Slender solid grouping (`solids` — e.g. bamboo slips / strips erased by morphological opening).
/// 7. Nested-box pruning (>= 60% covered by larger box).
/// 8. `mergeScatter` (merges adjacent irregular/silhouette components + absorbs nearby non-text fine-line objects).
enum RegionDetector {
    struct DetectedRegion {
        let pts: [(Double, Double)]  // 4 corners in pixel coordinates
        let bb: (Int, Int, Int, Int) // (x0, y0, x1, y1) pixel bounding box
        let how: String
        let inl: Double?
        let n: Int
        let absorbed: Int
    }

    private struct LabelResult {
        let lab: [Int32]
        let n: Int
        let area: [Int]
    }

    private struct LineFit {
        let a: Double
        let b: Double
        let inl: Double
    }

    private struct GrowResult {
        var top: Int = 0
        var bottom: Int = 0
        var left: Int = 0
        var right: Int = 0
    }

    private enum Side: Int, CaseIterable {
        case top = 0, bottom = 1, left = 2, right = 3
        var isHorizontal: Bool { self == .top || self == .bottom }
    }

    /// Detects illustration regions from an RGBA pixel buffer (`[R, G, B, A]` byte order, `w * h * 4` bytes)
    /// and returns normalized `[0..1]` bounding boxes sorted top-to-bottom, left-to-right.
    static func detectNormalized(rgba: [UInt32], width w: Int, height h: Int, scaleFactor u: Double = 1.0) -> [NormalizedRect] {
        guard w > 16, h > 16, rgba.count >= w * h else { return [] }
        let regions: [DetectedRegion] = rgba.withUnsafeBytes { rawBuf in
            let ptr = rawBuf.bindMemory(to: UInt8.self)
            return detectRaw(rgba: ptr, w: w, h: h, u: u)
        }
        let fw = Double(w), fh = Double(h)
        return regions.compactMap { r in
            let x0 = max(0.0, min(1.0, Double(r.bb.0) / fw))
            let y0 = max(0.0, min(1.0, Double(r.bb.1) / fh))
            let x1 = max(x0, min(1.0, Double(r.bb.2) / fw))
            let y1 = max(y0, min(1.0, Double(r.bb.3) / fh))
            let rw = x1 - x0, rh = y1 - y0
            guard rw > 1e-4, rh > 1e-4 else { return nil }
            return NormalizedRect(x: x0, y: y0, w: rw, h: rh)
        }
    }

    /// Full RD v3 detection returning pixel-space `DetectedRegion`s with mode metadata.
    static func detectRaw(rgba d: UnsafeBufferPointer<UInt8>, w: Int, h: Int, u: Double = 1.0, td: Int = 22, minDens: Double = 0.3) -> [DetectedRegion] {
        let mn = min(w, h)
        let n = w * h
        guard n > 0, d.count >= n * 4 else { return [] }

        // 1. Grayscale & paper luminance peak P (5-bin sliding window mode on 100..255)
        var g = [UInt8](repeating: 0, count: n)
        var hist = [Int](repeating: 0, count: 256)
        g.withUnsafeMutableBufferPointer { gp in
            guard let gb = gp.baseAddress, let db = d.baseAddress else { return }
            var i = 0
            for j in 0..<n {
                let v = (Int(db[i]) * 77 + Int(db[i + 1]) * 150 + Int(db[i + 2]) * 29) >> 8
                let bv = UInt8(v)
                gb[j] = bv
                hist[v] += 1
                i += 4
            }
        }
        var P = 255
        var bm = -1
        for k in 100..<256 {
            var m = 0
            for j in -2...2 {
                m += hist[min(255, k + j)]
            }
            if m > bm { bm = m; P = k }
        }

        // Paper chroma reference (a0 = mean(R-G), b0 = mean(G-B) on paper pixels sampled every 2px)
        var a0Sum = 0.0, b0Sum = 0.0
        var c0 = 0
        if let db = d.baseAddress {
            var y = 0
            while y < h {
                var j = y * w
                var i = j * 4
                var x = 0
                while x < w {
                    if abs(Int(g[j]) - P) <= 12 {
                        a0Sum += Double(Int(db[i]) - Int(db[i + 1]))
                        b0Sum += Double(Int(db[i + 1]) - Int(db[i + 2]))
                        c0 += 1
                    }
                    x += 2; j += 2; i += 8
                }
                y += 2
            }
        }
        let a0 = a0Sum / Double(max(1, c0))
        let b0 = b0Sum / Double(max(1, c0))

        // 2. Working grid N (darkness OR chroma deviation from paper)
        let st = max(1, Int((max(u, Double(mn) / 600.0)).rounded()))
        let sw = w / st
        let sh = h / st
        let sn = sw * sh
        guard sw >= 4, sh >= 4 else { return [] }

        var N = [UInt8](repeating: 0, count: sn)
        let pMinusTD = Double(P - td)
        if let db = d.baseAddress {
            if st == 1 {
                for j in 0..<sn {
                    let i = j * 4
                    let dark = Int(g[j]) < P - td
                    let rg = Double(Int(db[i]) - Int(db[i + 1]))
                    let gb = Double(Int(db[i + 1]) - Int(db[i + 2]))
                    let col = abs(rg - a0) + abs(gb - b0) > 40.0
                    N[j] = (dark || col) ? 1 : 0
                }
            } else {
                var sS = [Int](repeating: 0, count: sw)
                var sR = [Int](repeating: 0, count: sw)
                var sG = [Int](repeating: 0, count: sw)
                let tt = Double(st * st)
                for by in 0..<sh {
                    for bx in 0..<sw { sS[bx] = 0; sR[bx] = 0; sG[bx] = 0 }
                    for yy in 0..<st {
                        var j = (by * st + yy) * w
                        var i = j * 4
                        for bx in 0..<sw {
                            var s = 0, rg = 0, gb = 0
                            for _ in 0..<st {
                                s += Int(g[j])
                                rg += Int(db[i]) - Int(db[i + 1])
                                gb += Int(db[i + 1]) - Int(db[i + 2])
                                j += 1
                                i += 4
                            }
                            sS[bx] += s; sR[bx] += rg; sG[bx] += gb
                        }
                    }
                    let o = by * sw
                    for bx in 0..<sw {
                        let dark = Double(sS[bx]) / tt < pMinusTD
                        let col = abs(Double(sR[bx]) / tt - a0) + abs(Double(sG[bx]) / tt - b0) > 40.0
                        N[o + bx] = (dark || col) ? 1 : 0
                    }
                }
            }
        }

        // 3. Morphology: close -> fillHoles -> open -> geodesic reconstruction
        let smn = min(sw, sh)
        let rc = max(1, Int((Double(smn) * 0.0035).rounded()))
        let ro = max(3, Int((Double(smn) * 0.02).rounded()))
        let M0 = ero(dil(N, sw, sh, rc), sw, sh, rc)
        let M = fillHoles(M0, sw, sh, ratio: 0.6)
        let mk = dil(ero(M, sw, sh, ro), sw, sh, ro)
        let R = reconstruct(marker: mk, mask: M, w: sw, h: sh, maxDist: ro + 4)

        let L = label(R, sw, sh, val: 1, conn8: true)
        var out: [DetectedRegion] = []
        let minA = Double(sn) * 0.004

        // 4. Component filtering & refinement (precompute component bboxes in 1 pass)
        var cMinX = [Int](repeating: sw, count: L.n + 1)
        var cMaxX = [Int](repeating: -1, count: L.n + 1)
        var cMinY = [Int](repeating: sh, count: L.n + 1)
        var cMaxY = [Int](repeating: -1, count: L.n + 1)
        if L.n > 0 {
            for y in 0..<sh {
                let rowOff = y * sw
                for x in 0..<sw {
                    let c = Int(L.lab[rowOff + x])
                    if c == 0 { continue }
                    if x < cMinX[c] { cMinX[c] = x }
                    if x > cMaxX[c] { cMaxX[c] = x }
                    if y < cMinY[c] { cMinY[c] = y }
                    if y > cMaxY[c] { cMaxY[c] = y }
                }
            }
        }

        for c in 1...max(1, L.n) {
            if c > L.n { break }
            if Double(L.area[c]) < minA { continue }
            let x0 = cMinX[c], y0 = cMinY[c], x1 = cMaxX[c], y1 = cMaxY[c]
            guard x1 >= x0, y1 >= y0 else { continue }
            var dk = 0
            var rowC = [Int](repeating: 0, count: sh)
            var colC = [Int](repeating: 0, count: sw)
            var rowN = [UInt8](repeating: 0, count: sh)
            var colN = [UInt8](repeating: 0, count: sw)
            let c32 = Int32(c)
            for y in y0...y1 {
                let rowOff = y * sw
                for x in x0...x1 {
                    if L.lab[rowOff + x] == c32 {
                        rowC[y] += 1; colC[x] += 1
                        if N[rowOff + x] != 0 { dk += 1; rowN[y] = 1; colN[x] = 1 }
                    }
                }
            }
            let area = L.area[c]
            let dens = Double(dk) / Double(area)

            // Profile trim: keep rows/cols >= 0.5 * max
            var mr = 0, mc = 0
            for y in y0...y1 { if rowC[y] > mr { mr = rowC[y] } }
            for x in x0...x1 { if colC[x] > mc { mc = colC[x] } }
            var ty0 = y0, ty1 = y1, tx0 = x0, tx1 = x1
            let halfR = 0.5 * Double(mr), halfC = 0.5 * Double(mc)
            while ty0 < ty1 && Double(rowC[ty0]) < halfR { ty0 += 1 }
            while ty1 > ty0 && Double(rowC[ty1]) < halfR { ty1 -= 1 }
            while tx0 < tx1 && Double(colC[tx0]) < halfC { tx0 += 1 }
            while tx1 > tx0 && Double(colC[tx1]) < halfC { tx1 -= 1 }

            var inside = 0
            for y in ty0...ty1 {
                let rowOff = y * sw
                for x in tx0...tx1 {
                    if L.lab[rowOff + x] == c32 { inside += 1 }
                }
            }
            let fill = Double(inside) / Double((tx1 - tx0 + 1) * (ty1 - ty0 + 1))
            let cover = Double(inside) / Double(area)
            let rectMode = (fill >= 0.85 && cover >= 0.8)

            // Text-gap rejection
            var eC = 0, eR = 0
            for x in x0...x1 { if colN[x] == 0 { eC += 1 } }
            for y in y0...y1 { if rowN[y] == 0 { eR += 1 } }
            let gap = max(Double(eC) / Double(x1 - x0 + 1), Double(eR) / Double(y1 - y0 + 1))
            if gap > 0.04 && (Double(area) < Double(sn) * 0.05 || dens < 0.5) { continue }
            if dens < minDens { continue }
            if Double(min(x1 - x0, y1 - y0)) < Double(smn) * 0.04 { continue }

            var res: DetectedRegion?
            if rectMode {
                let (rectRes, isWeak) = refineRect(
                    g: g, w: w, h: h, P: P, td: td, st: st,
                    lab: L.lab, c: c32, sw: sw, sh: sh,
                    tb: (tx0, ty0, tx1, ty1), mn: mn, N0: N
                )
                if let r = rectRes, !isWeak {
                    res = r
                } else {
                    res = refineSil(g: g, w: w, h: h, P: P, td: td, st: st, bx: (x0, y0, x1, y1), mn: mn)
                }
            } else {
                res = refineSil(g: g, w: w, h: h, P: P, td: td, st: st, bx: (x0, y0, x1, y1), mn: mn)
            }
            if let r = res { out.append(r) }
        }

        // 5. Slender solid grouping (`solids`: e.g. bamboo slips / strips)
        do {
            let L2 = label(M0, sw, sh, val: 1, conn8: true)
            let K = L2.n + 1
            var bx0 = [Int](repeating: 1_000_000_000, count: K)
            var by0 = [Int](repeating: 1_000_000_000, count: K)
            var bx1 = [Int](repeating: -1, count: K)
            var by1 = [Int](repeating: -1, count: K)
            var dk2 = [Int](repeating: 0, count: K)
            for y in 0..<sh {
                let rowOff = y * sw
                for x in 0..<sw {
                    let c = Int(L2.lab[rowOff + x])
                    if c == 0 { continue }
                    if x < bx0[c] { bx0[c] = x }; if x > bx1[c] { bx1[c] = x }
                    if y < by0[c] { by0[c] = y }; if y > by1[c] { by1[c] = y }
                    if N[rowOff + x] != 0 { dk2[c] += 1 }
                }
            }
            let minW = max(3, Int((Double(smn) * 0.006).rounded()))
            let minL = Double(smn) * 0.15
            let near = Double(smn) * 0.05
            func inOut(_ cx: Double, _ cy: Double) -> Bool {
                out.contains { o in cx >= Double(o.bb.0) && cx <= Double(o.bb.2) && cy >= Double(o.bb.1) && cy <= Double(o.bb.3) }
            }
            var el: [(Int, Int, Int, Int)] = []
            for c in 1..<K {
                if bx1[c] < 0 { continue }
                let bw = bx1[c] - bx0[c] + 1
                let bh = by1[c] - by0[c] + 1
                let vert = bh >= bw
                let sd = vert ? bw : bh
                let ln = vert ? bh : bw
                if sd < minW || Double(ln) < minL || Double(dk2[c]) / Double(bw * bh) < 0.45 { continue }
                let cx = Double(bx0[c] + bx1[c] + 1) * Double(st) * 0.5
                let cy = Double(by0[c] + by1[c] + 1) * Double(st) * 0.5
                if inOut(cx, cy) { continue }

                var em = 0
                if vert {
                    for y in by0[c]...by1[c] {
                        var has = false
                        for x in bx0[c]...bx1[c] { if N[y * sw + x] != 0 { has = true; break } }
                        if !has { em += 1 }
                    }
                } else {
                    for x in bx0[c]...bx1[c] {
                        var has = false
                        for y in by0[c]...by1[c] { if N[y * sw + x] != 0 { has = true; break } }
                        if !has { em += 1 }
                    }
                }
                if Double(em) > 0.03 * Double(ln) { continue }

                // Cross-section fill 10th percentile after trimming 15% from each end
                var pf: [Double] = []
                pf.reserveCapacity(ln)
                if vert {
                    for y in by0[c]...by1[c] {
                        var k = 0
                        for x in bx0[c]...bx1[c] { if N[y * sw + x] != 0 { k += 1 } }
                        pf.append(Double(k) / Double(sd))
                    }
                } else {
                    for x in bx0[c]...bx1[c] {
                        var k = 0
                        for y in by0[c]...by1[c] { if N[y * sw + x] != 0 { k += 1 } }
                        pf.append(Double(k) / Double(sd))
                    }
                }
                let t0 = Int(floor(Double(pf.count) * 0.15))
                let t1 = Int(ceil(Double(pf.count) * 0.85))
                if t1 > t0 {
                    var tr = Array(pf[t0..<t1])
                    tr.sort()
                    if tr[Int(floor(Double(tr.count) * 0.1))] < 0.4 { continue }
                }
                el.append((bx0[c], by0[c], bx1[c], by1[c]))
            }

            if el.count >= 3 {
                var par = Array(0..<el.count)
                func find(_ k: Int) -> Int {
                    var r = k
                    while par[r] != r { r = par[r] }
                    var cur = k
                    while par[cur] != r { let nxt = par[cur]; par[cur] = r; cur = nxt }
                    return r
                }
                func rectDist(_ a: (Int, Int, Int, Int), _ b: (Int, Int, Int, Int)) -> Double {
                    let dx = Double(max(0, max(a.0, b.0) - min(a.2, b.2)))
                    let dy = Double(max(0, max(a.1, b.1) - min(a.3, b.3)))
                    return hypot(dx, dy)
                }
                for a in 0..<el.count {
                    for b in (a + 1)..<el.count {
                        if rectDist(el[a], el[b]) <= near {
                            par[find(a)] = find(b)
                        }
                    }
                }
                var grp: [Int: [(Int, Int, Int, Int)]] = [:]
                var grpOrder: [Int] = []
                for k in 0..<el.count {
                    let r = find(k)
                    if grp[r] == nil { grpOrder.append(r) }
                    grp[r, default: []].append(el[k])
                }
                for r in grpOrder {
                    guard let gList = grp[r], gList.count >= 3 else { continue }
                    let gx0 = Double(gList.map { $0.0 }.min()! * st)
                    let gy0 = Double(gList.map { $0.1 }.min()! * st)
                    let gx1 = Double((gList.map { $0.2 }.max()! + 1) * st)
                    let gy1 = Double((gList.map { $0.3 }.max()! + 1) * st)
                    let r2 = finish([(gx0, gy0), (gx1, gy0), (gx1, gy1), (gx0, gy1)], w: w, h: h, how: "solids", inl: nil, n: gList.count, absorbed: 0)
                    let A2 = Double((r2.bb.2 - r2.bb.0) * (r2.bb.3 - r2.bb.1))
                    let ovl = out.contains { o in
                        let iw = min(o.bb.2, r2.bb.2) - max(o.bb.0, r2.bb.0)
                        let ih = min(o.bb.3, r2.bb.3) - max(o.bb.1, r2.bb.1)
                        guard iw > 0, ih > 0 else { return false }
                        let oA = Double((o.bb.2 - o.bb.0) * (o.bb.3 - o.bb.1))
                        return Double(iw * ih) >= 0.3 * min(oA, A2)
                    }
                    if !ovl && A2 >= Double(n) * 0.01 { out.append(r2) }
                }
            }
        }

        // 6. Nested box pruning (drop smaller boxes >= 60% covered by a larger box)
        func boxArea(_ r: DetectedRegion) -> Double {
            Double(max(0, r.bb.2 - r.bb.0) * max(0, r.bb.3 - r.bb.1))
        }
        var keepR: [DetectedRegion] = []
        for r in out.sorted(by: { boxArea($0) > boxArea($1) }) {
            let a = boxArea(r)
            var nested = false
            for k in keepR {
                let iw = min(r.bb.2, k.bb.2) - max(r.bb.0, k.bb.0)
                let ih = min(r.bb.3, k.bb.3) - max(r.bb.1, k.bb.1)
                if iw > 0 && ih > 0 && Double(iw * ih) >= 0.6 * a { nested = true; break }
            }
            if !nested { keepR.append(r) }
        }
        keepR.sort { $0.bb.1 != $1.bb.1 ? $0.bb.1 < $1.bb.1 : $0.bb.0 < $1.bb.0 }

        // 7. Scatter merging (`mergeScatter`)
        var merged = mergeScatter(keepR, N: N, sw: sw, sh: sh, st: st, w: w, h: h, mn: mn)
        merged.sort { $0.bb.1 != $1.bb.1 ? $0.bb.1 < $1.bb.1 : $0.bb.0 < $1.bb.0 }
        return merged
    }

    // MARK: - Morphology, Labeling, Hole Filling, Reconstruction

    private static func morph(_ M: [UInt8], _ w: Int, _ h: Int, _ r: Int, erode: Bool) -> [UInt8] {
        var T = [UInt8](repeating: 0, count: w * h)
        var O = [UInt8](repeating: 0, count: w * h)
        let v: UInt8 = erode ? 0 : 1
        var c = [Int32](repeating: 0, count: w + 1)

        // Horizontal prefix sum
        for y in 0..<h {
            let o = y * w
            c[0] = 0
            for x in 0..<w {
                c[x + 1] = c[x] + (M[o + x] == v ? 1 : 0)
            }
            for x in 0..<w {
                let hi = (x + r >= w) ? w : (x + r + 1)
                let lo = (x > r) ? (x - r) : 0
                let cnt = c[hi] - c[lo]
                T[o + x] = ((cnt > 0) != erode) ? 1 : 0
            }
        }

        // Vertical sliding window
        var cnt = [Int32](repeating: 0, count: w)
        func addRow(_ y: Int, _ s: Int32) {
            let o = y * w
            for x in 0..<w {
                if T[o + x] == v { cnt[x] += s }
            }
        }
        for y in 0...min(r, h - 1) { addRow(y, 1) }
        for y in 0..<h {
            if y > 0 {
                if y + r < h { addRow(y + r, 1) }
                if y - r - 1 >= 0 { addRow(y - r - 1, -1) }
            }
            let o = y * w
            for x in 0..<w {
                O[o + x] = ((cnt[x] > 0) != erode) ? 1 : 0
            }
        }
        return O
    }

    private static func dil(_ M: [UInt8], _ w: Int, _ h: Int, _ r: Int) -> [UInt8] { morph(M, w, h, r, erode: false) }
    private static func ero(_ M: [UInt8], _ w: Int, _ h: Int, _ r: Int) -> [UInt8] { morph(M, w, h, r, erode: true) }

    private static func label(_ M: [UInt8], _ w: Int, _ h: Int, val: UInt8, conn8: Bool) -> LabelResult {
        let total = w * h
        var lab = [Int32](repeating: 0, count: total)
        var area = [0]
        var st = [Int32](repeating: 0, count: total)
        var n: Int32 = 0
        for s in 0..<total {
            if M[s] != val || lab[s] != 0 { continue }
            n += 1
            lab[s] = n
            var sp = 0, a = 0
            st[sp] = Int32(s); sp += 1
            while sp > 0 {
                sp -= 1
                let c = Int(st[sp])
                let cx = c % w
                a += 1
                let l = cx > 0, r = cx < w - 1, u = c >= w, d = c < total - w
                if l { let k = c - 1; if M[k] == val && lab[k] == 0 { lab[k] = n; st[sp] = Int32(k); sp += 1 } }
                if r { let k = c + 1; if M[k] == val && lab[k] == 0 { lab[k] = n; st[sp] = Int32(k); sp += 1 } }
                if u { let k = c - w; if M[k] == val && lab[k] == 0 { lab[k] = n; st[sp] = Int32(k); sp += 1 } }
                if d { let k = c + w; if M[k] == val && lab[k] == 0 { lab[k] = n; st[sp] = Int32(k); sp += 1 } }
                if conn8 {
                    if u && l { let k = c - w - 1; if M[k] == val && lab[k] == 0 { lab[k] = n; st[sp] = Int32(k); sp += 1 } }
                    if u && r { let k = c - w + 1; if M[k] == val && lab[k] == 0 { lab[k] = n; st[sp] = Int32(k); sp += 1 } }
                    if d && l { let k = c + w - 1; if M[k] == val && lab[k] == 0 { lab[k] = n; st[sp] = Int32(k); sp += 1 } }
                    if d && r { let k = c + w + 1; if M[k] == val && lab[k] == 0 { lab[k] = n; st[sp] = Int32(k); sp += 1 } }
                }
            }
            area.append(a)
        }
        return LabelResult(lab: lab, n: Int(n), area: area)
    }

    private static func fillHoles(_ M: [UInt8], _ w: Int, _ h: Int, ratio: Double) -> [UInt8] {
        let F = label(M, w, h, val: 1, conn8: true)
        let B = label(M, w, h, val: 0, conn8: false)
        var O = M
        var touch = [UInt8](repeating: 0, count: B.n + 1)
        var nb = [Int32](repeating: 0, count: B.n + 1)
        for y in 0..<h {
            let rowOff = y * w
            for x in 0..<w {
                let k = rowOff + x
                let b = Int(B.lab[k])
                if b == 0 { continue }
                if x == 0 || y == 0 || x == w - 1 || y == h - 1 { touch[b] = 1 }
                if nb[b] == 0 {
                    var f: Int32 = 0
                    if x + 1 < w { f = F.lab[k + 1] }
                    if f == 0 && x > 0 { f = F.lab[k - 1] }
                    if f == 0 && y + 1 < h { f = F.lab[k + w] }
                    if f == 0 && y > 0 { f = F.lab[k - w] }
                    if f != 0 { nb[b] = f }
                }
            }
        }
        var fill = [UInt8](repeating: 0, count: B.n + 1)
        if B.n >= 1 {
            for b in 1...B.n {
                if touch[b] == 0 && nb[b] != 0 && Double(B.area[b]) <= ratio * Double(F.area[Int(nb[b])]) {
                    fill[b] = 1
                }
            }
        }
        for k in 0..<(w * h) {
            let b = Int(B.lab[k])
            if b != 0 && fill[b] != 0 { O[k] = 1 }
        }
        return O
    }

    private static func reconstruct(marker: [UInt8], mask: [UInt8], w: Int, h: Int, maxDist D: Int) -> [UInt8] {
        let total = w * h
        var O = marker
        var dist = [Int16](repeating: -1, count: total)
        var q: [Int] = []
        q.reserveCapacity(total / 8)
        for k in 0..<total where marker[k] != 0 {
            dist[k] = 0
            q.append(k)
        }
        for s in 0..<D {
            if q.isEmpty { break }
            var nq: [Int] = []
            for c in q {
                let cx = c % w, cy = c / w
                for dy in -1...1 {
                    let Y = cy + dy
                    if Y < 0 || Y >= h { continue }
                    for dx in -1...1 {
                        let X = cx + dx
                        if X < 0 || X >= w { continue }
                        let k = Y * w + X
                        if mask[k] != 0 && dist[k] < 0 {
                            dist[k] = Int16(s + 1)
                            O[k] = 1
                            nq.append(k)
                        }
                    }
                }
            }
            q = nq
        }
        return O
    }

    // MARK: - Robust Line Fit, Grow, Refine

    private static func median(_ arr: [Double]) -> Double {
        let s = arr.sorted()
        return s[s.count >> 1]
    }

    private static func fitLine(_ pts: [(Double, Double)], tol: Double) -> LineFit? {
        let n = pts.count
        guard n >= 6 else { return nil }
        let step = max(1, n / 3)
        var sl: [Double] = []
        sl.reserveCapacity(n)
        for i in 0..<(n - step) {
            let dx = pts[i + step].0 - pts[i].0
            if abs(dx) > 1e-6 {
                sl.append((pts[i + step].1 - pts[i].1) / dx)
            }
        }
        guard !sl.isEmpty else { return nil }
        sl.sort()
        var b = sl[sl.count >> 1]
        var a = median(pts.map { $0.1 - b * $0.0 })
        for _ in 0..<4 {
            var sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0
            var m = 0
            for p in pts {
                if abs(p.1 - a - b * p.0) <= tol {
                    sx += p.0; sy += p.1; sxx += p.0 * p.0; sxy += p.0 * p.1; m += 1
                }
            }
            if m < 6 { break }
            let dm = Double(m)
            let den = dm * sxx - sx * sx
            if abs(den) < 1e-9 { break }
            b = (dm * sxy - sx * sy) / den
            a = (sy - b * sx) / dm
        }
        var inlCount = 0
        for p in pts where abs(p.1 - a - b * p.0) <= tol { inlCount += 1 }
        return LineFit(a: a, b: b, inl: Double(inlCount) / Double(n))
    }

    private static func finish(_ qIn: [(Double, Double)], w: Int, h: Int, how: String, inl: Double?, n: Int = 1, absorbed: Int = 0) -> DetectedRegion {
        let fw = Double(w), fh = Double(h)
        let q = qIn.map { (min(fw, max(0.0, $0.0)), min(fh, max(0.0, $0.1))) }
        let xs = q.map { $0.0 }, ys = q.map { $0.1 }
        let bb = (Int(floor(xs.min()!)), Int(floor(ys.min()!)), Int(ceil(xs.max()!)), Int(ceil(ys.max()!)))
        return DetectedRegion(pts: q, bb: bb, how: how, inl: inl, n: n, absorbed: absorbed)
    }

    private static func grow(g: [UInt8], w: Int, h: Int, T: Int, bb: (Int, Int, Int, Int), weak: [Bool], mn: Int) -> GrowResult {
        let EXT = Int((Double(mn) * 0.15).rounded())
        let B = max(6, Int((Double(mn) * 0.006).rounded()))
        let LAT = max(2, Int((Double(mn) * 0.008).rounded()))
        let (bx0, by0, bx1, by1) = bb
        var out = GrowResult()
        let R = max(1, Int((Double(mn) * 0.0012).rounded()))
        let tf = Float(T)

        for sd in Side.allCases {
            if !weak[sd.rawValue] { continue }
            var wx0: Int, wy0: Int, wx1: Int, wy1: Int
            switch sd {
            case .top:    wx0 = bx0 - LAT; wx1 = bx1 + LAT; wy0 = by0 - EXT; wy1 = by0 + B
            case .bottom: wx0 = bx0 - LAT; wx1 = bx1 + LAT; wy0 = by1 - B;   wy1 = by1 + EXT
            case .left:   wx0 = bx0 - EXT; wx1 = bx0 + B;   wy0 = by0 - LAT; wy1 = by1 + LAT
            case .right:  wx0 = bx1 - B;   wx1 = bx1 + EXT; wy0 = by0 - LAT; wy1 = by1 + LAT
            }
            wx0 = max(0, wx0); wy0 = max(0, wy0); wx1 = min(w, wx1); wy1 = min(h, wy1)
            let ww = wx1 - wx0, wh = wy1 - wy0
            if ww < 3 || wh < 3 { continue }

            var Bt = [Float](repeating: 0, count: ww * wh)
            var cs = [Float](repeating: 0, count: max(ww, wh) + 1)
            for y in 0..<wh {
                cs[0] = 0
                let gRow = (wy0 + y) * w + wx0
                for x in 0..<ww { cs[x + 1] = cs[x] + Float(g[gRow + x]) }
                let bRow = y * ww
                for x in 0..<ww {
                    let a = max(0, x - R), b = min(ww - 1, x + R)
                    Bt[bRow + x] = (cs[b + 1] - cs[a]) / Float(b - a + 1)
                }
            }
            for x in 0..<ww {
                cs[0] = 0
                for y in 0..<wh { cs[y + 1] = cs[y] + Bt[y * ww + x] }
                for y in 0..<wh {
                    let a = max(0, y - R), b = min(wh - 1, y + R)
                    Bt[y * ww + x] = (cs[b + 1] - cs[a]) / Float(b - a + 1)
                }
            }
            var Dk = [UInt8](repeating: 0, count: ww * wh)
            for i in 0..<(ww * wh) { if Bt[i] < tf { Dk[i] = 1 } }
            var Dd = [UInt8](repeating: 0, count: ww * wh)
            for y in 0..<wh {
                let y0 = max(0, y - 1), y1 = min(wh - 1, y + 1)
                for x in 0..<ww {
                    let x0 = max(0, x - 1), x1 = min(ww - 1, x + 1)
                    var v: UInt8 = 0
                    outer: for j in y0...y1 {
                        let jr = j * ww
                        for i in x0...x1 { if Dk[jr + i] != 0 { v = 1; break outer } }
                    }
                    Dd[y * ww + x] = v
                }
            }

            var vis = [UInt8](repeating: 0, count: ww * wh)
            var stk = [Int32](repeating: 0, count: ww * wh)
            var sp = 0
            for y in 0..<wh {
                let Y = wy0 + y
                let inY = Y >= by0 && Y < by1
                if !inY { continue }
                for x in 0..<ww {
                    let X = wx0 + x
                    if !(X >= bx0 && X < bx1) || Dd[y * ww + x] == 0 { continue }
                    let inner: Bool
                    switch sd {
                    case .top:    inner = Y < by0 + B
                    case .bottom: inner = Y >= by1 - B
                    case .left:   inner = X < bx0 + B
                    case .right:  inner = X >= bx1 - B
                    }
                    if inner {
                        let k = y * ww + x
                        vis[k] = 1; stk[sp] = Int32(k); sp += 1
                    }
                }
            }
            while sp > 0 {
                sp -= 1
                let c = Int(stk[sp])
                let cx = c % ww, cy = c / ww
                for dy in -1...1 {
                    let Y = cy + dy
                    if Y < 0 || Y >= wh { continue }
                    for dx in -1...1 {
                        let X = cx + dx
                        if X < 0 || X >= ww { continue }
                        let k = Y * ww + X
                        if Dd[k] != 0 && vis[k] == 0 {
                            vis[k] = 1; stk[sp] = Int32(k); sp += 1
                        }
                    }
                }
            }

            let NEED = 2
            switch sd {
            case .top:
                for y in 0..<wh {
                    var cnt = 0
                    let rOff = y * ww
                    for x in 0..<ww { if vis[rOff + x] != 0 && Dk[rOff + x] != 0 { cnt += 1 } }
                    if cnt >= NEED { out.top = max(0, by0 - (wy0 + y)); break }
                }
            case .bottom:
                for y in stride(from: wh - 1, through: 0, by: -1) {
                    var cnt = 0
                    let rOff = y * ww
                    for x in 0..<ww { if vis[rOff + x] != 0 && Dk[rOff + x] != 0 { cnt += 1 } }
                    if cnt >= NEED { out.bottom = max(0, (wy0 + y + 1) - by1); break }
                }
            case .left:
                for x in 0..<ww {
                    var cnt = 0
                    for y in 0..<wh { if vis[y * ww + x] != 0 && Dk[y * ww + x] != 0 { cnt += 1 } }
                    if cnt >= NEED { out.left = max(0, bx0 - (wx0 + x)); break }
                }
            case .right:
                for x in stride(from: ww - 1, through: 0, by: -1) {
                    var cnt = 0
                    for y in 0..<wh { if vis[y * ww + x] != 0 && Dk[y * ww + x] != 0 { cnt += 1 } }
                    if cnt >= NEED { out.right = max(0, (wx0 + x + 1) - bx1); break }
                }
            }
        }
        return out
    }

    private static func refineSil(g: [UInt8], w: Int, h: Int, P: Int, td: Int, st: Int, bx: (Int, Int, Int, Int), mn: Int) -> DetectedRegion? {
        let m = 2 * st + 2
        let X0 = max(0, bx.0 * st - m)
        let Y0 = max(0, bx.1 * st - m)
        let X1 = min(w, (bx.2 + 1) * st + m)
        let Y1 = min(h, (bx.3 + 1) * st + m)
        guard X1 > X0, Y1 > Y0 else { return nil }
        let T = P - td
        let need = 2
        var l = X1, r = X0, t = Y1, b = Y0
        var rc = [Int](repeating: 0, count: Y1 - Y0)
        var cc = [Int](repeating: 0, count: X1 - X0)
        for y in Y0..<Y1 {
            let rowOff = y * w
            for x in X0..<X1 {
                if Int(g[rowOff + x]) < T {
                    rc[y - Y0] += 1
                    cc[x - X0] += 1
                }
            }
        }
        for y in Y0..<Y1 where rc[y - Y0] >= need { if y < t { t = y }; if y > b { b = y } }
        for x in X0..<X1 where cc[x - X0] >= need { if x < l { l = x }; if x > r { r = x } }
        guard r > l, b > t else { return nil }
        let pad = max(2, Int((Double(mn) * 0.002).rounded()))
        l -= pad; t -= pad; r += pad + 1; b += pad + 1
        let gd = grow(g: g, w: w, h: h, T: T, bb: (max(0, l), max(0, t), min(w, r), min(h, b)), weak: [true, true, true, true], mn: mn)
        if gd.left > 0 { l -= gd.left + pad }
        if gd.top > 0 { t -= gd.top + pad }
        if gd.right > 0 { r += gd.right + pad }
        if gd.bottom > 0 { b += gd.bottom + pad }
        return finish([(Double(l), Double(t)), (Double(r), Double(t)), (Double(r), Double(b)), (Double(l), Double(b))], w: w, h: h, how: "silhouette-extent", inl: nil)
    }

    private static func refineRect(
        g: [UInt8], w: Int, h: Int, P: Int, td: Int, st: Int,
        lab: [Int32], c: Int32, sw: Int, sh: Int,
        tb: (Int, Int, Int, Int), mn: Int, N0: [UInt8]
    ) -> (DetectedRegion?, Bool) {
        var cm = [UInt8](repeating: 0, count: sw * sh)
        for k in 0..<(sw * sh) { if lab[k] == c { cm[k] = 1 } }
        let near = dil(cm, sw, sh, 3)
        let T = P - td
        let Lr = max(4, Int((Double(mn) * 0.004).rounded()))
        let W = max(2 * st + 6, Int((Double(mn) * 0.008).rounded()))
        @inline(__always) func at(_ x: Int, _ y: Int) -> Int {
            if x < 0 || y < 0 || x >= w || y >= h { return -1 }
            return Int(g[y * w + x]) < T ? 1 : 0
        }
        @inline(__always) func inMask(_ x: Int, _ y: Int) -> Bool {
            x >= 0 && y >= 0 && x < sw && y < sh && lab[y * sw + x] == c
        }

        let (tx0, ty0, tx1, ty1) = tb
        let mg = 1
        var V: [[(Double, Double, Int)]] = [[], [], [], []]

        for sd in Side.allCases {
            let hz = sd.isHorizontal
            let a0 = hz ? tx0 : ty0
            let a1 = hz ? tx1 : ty1
            let span = (a1 - a0 + 1) * st
            let m = Int((Double(span) * 0.04).rounded())
            let stp = max(1, Int((Double(span) / 400.0).rounded()))
            var pts: [(Double, Double, Int)] = []
            var tt = a0 * st + m
            let ttEnd = (a1 + 1) * st - m
            while tt <= ttEnd {
                let q = min(hz ? sw - 1 : sh - 1, tt / st)
                var coarse: Int? = nil
                switch sd {
                case .top:
                    for y in max(0, ty0 - mg)...min(sh - 1, ty1 + mg) {
                        if inMask(q, y) { coarse = y * st; break }
                    }
                case .bottom:
                    for y in stride(from: min(sh - 1, ty1 + mg), through: max(0, ty0 - mg), by: -1) {
                        if inMask(q, y) { coarse = (y + 1) * st; break }
                    }
                case .left:
                    for x in max(0, tx0 - mg)...min(sw - 1, tx1 + mg) {
                        if inMask(x, q) { coarse = x * st; break }
                    }
                case .right:
                    for x in stride(from: min(sw - 1, tx1 + mg), through: max(0, tx0 - mg), by: -1) {
                        if inMask(x, q) { coarse = (x + 1) * st; break }
                    }
                }
                if let cPos = coarse {
                    let dir = (sd == .top || sd == .left) ? 1 : -1
                    let lim = hz ? h : w
                    if cPos <= 0 || cPos >= lim {
                        pts.append((Double(tt), Double(cPos <= 0 ? 0 : lim), 1))
                    } else {
                        var pos: Int? = nil
                        for s in -W...W {
                            let p0 = cPos + dir * s
                            var cnt = 0, ok = true
                            for k in 0..<Lr {
                                let pp = p0 + dir * k
                                let v = hz ? at(tt, pp) : at(pp, tt)
                                if v < 0 { ok = false; break }
                                cnt += v
                            }
                            if !ok { continue }
                            if Double(cnt) >= 0.7 * Double(Lr) {
                                pos = (sd == .top || sd == .left) ? p0 : p0 + 1
                                break
                            }
                        }
                        if let p = pos { pts.append((Double(tt), Double(p), 0)) }
                    }
                }
                tt += stp
            }
            V[sd.rawValue] = pts
        }

        for sd in Side.allCases { if V[sd.rawValue].count < 8 { return (nil, false) } }

        func estAng() -> Double {
            let tolT = max(3.0, Double(mn) * 0.002)
            var est: [(th: Double, wt: Double)] = []
            for sd in Side.allCases {
                let pts = V[sd.rawValue].map { ($0.0, $0.1) }
                guard let f = fitLine(pts, tol: tolT), f.inl >= 0.55 else { continue }
                let deg = atan(f.b) * 180.0 / .pi
                let th = (sd == .left || sd == .right) ? -deg : deg
                est.append((th, f.inl * Double(pts.count)))
            }
            guard est.count >= 2 else { return 0.0 }
            let srt = est.sorted { $0.th < $1.th }
            let mid = srt[srt.count >> 1].th
            let ok = est.filter { abs($0.th - mid) <= 0.35 }
            guard ok.count >= 2 else { return 0.0 }
            var swSum = 0.0, saSum = 0.0
            for e in ok { swSum += e.wt; saSum += e.wt * e.th }
            let t = saSum / swSum
            return abs(t) >= 0.2 ? t : 0.0
        }

        var ang = estAng()
        let XW = Int((Double(mn) * 0.12).rounded())
        let SM = 5
        let tol = max(1.5, Double(mn) * 0.0012)
        var fits: [LineFit?] = [nil, nil, nil, nil]
        for sd in Side.allCases {
            fits[sd.rawValue] = fitLine(V[sd.rawValue].map { ($0.0, $0.1) }, tol: tol)
            if fits[sd.rawValue] == nil { return (nil, false) }
        }

        // Light-edge extension (white wall / sky)
        let dP = Double(P)
        let MINZ = max(6, Int((Double(mn) * 0.003).rounded()))
        for sd in Side.allCases {
            if fits[sd.rawValue]!.inl >= 0.75 { continue }
            let hzs = sd.isHorizontal
            let dir = (sd == .top || sd == .left) ? -1 : 1
            let lim = hzs ? h : w
            let vts = V[sd.rawValue]

            func gsm(_ t: Int, _ p: Int) -> Double {
                var s = 0, cnt = 0
                var k = -SM
                while k <= SM {
                    let x = hzs ? t + k : p
                    let y = hzs ? p : t + k
                    if x >= 0 && y >= 0 && x < w && y < h {
                        s += Int(g[y * w + x]); cnt += 1
                    }
                    k += 2
                }
                return cnt > 0 ? Double(s) / Double(cnt) : .nan
            }
            func foreign(_ t: Int, _ q: Int) -> Bool {
                let x = hzs ? t : q, y = hzs ? q : t
                let X = x / st, Y = y / st
                if X < 0 || Y < 0 || X >= sw || Y >= sh { return false }
                let k = Y * sw + X
                return N0[k] == 1 && near[k] == 0
            }

            let slp = (hzs ? 1.0 : -1.0) * tan(ang * .pi / 180.0)
            let tm0 = vts[vts.count >> 1].0
            var ext: [(Double, Double)] = []

            for v in vts {
                if v.2 != 0 { continue }
                let t = Int(v.0)
                let p = Int(v.1)
                var best: Double? = nil
                var gap = 0
                var firstL = -1
                for k in 1...XW {
                    let q = p + dir * k
                    if q < 2 || q >= lim - 2 { break }
                    let cur = gsm(t, q)
                    if cur.isNaN { break }
                    if foreign(t, q) { break }
                    if cur > dP - 2.5 { gap += 1; if gap > 2 { break } } else { gap = 0 }
                    if cur >= dP - 40.0 && firstL < 0 { firstL = k }
                    if firstL > 0 && k - firstL >= MINZ {
                        let inn = (gsm(t, q - dir * 2) + gsm(t, q - dir * 3)) * 0.5
                        let o1 = gsm(t, q + dir * 2), o2 = gsm(t, q + dir * 4), o3 = gsm(t, q + dir * 6)
                        let outv = (o1 + o2 + o3) / 3.0
                        if !outv.isNaN && !inn.isNaN && outv - inn >= 2.5 && abs(outv - dP) <= 3.0 &&
                           (max(o1, max(o2, o3)) - min(o1, min(o2, o3))) <= 2.0 && inn <= dP - 2.5 {
                            best = Double(dir > 0 ? q + 1 : q)
                        }
                    }
                }
                if let b = best { ext.append((v.0, b)) }
            }

            if Double(ext.count) >= Double(vts.count) * 0.4 {
                var histMap: [Int: Int] = [:]
                for (t, q) in ext {
                    let k = Int((q - slp * (t - tm0)).rounded())
                    histMap[k, default: 0] += 1
                }
                var bq = 0, bc = -1
                for q in histMap.keys {
                    var c2 = 0
                    for o in -3...3 { c2 += histMap[q + o] ?? 0 }
                    if c2 > bc { bc = c2; bq = q }
                }
                let inW = ext.compactMap { e -> Double? in
                    let val = e.1 - slp * (e.0 - tm0)
                    return abs(val - Double(bq)) <= 3.0 ? val : nil
                }.sorted()
                let bqMed = inW.isEmpty ? Double(bq) : inW[inW.count >> 1]
                let cur0 = median(vts.map { $0.1 - slp * ($0.0 - tm0) })
                if Double(bc) >= Double(vts.count) * 0.4 && (dir > 0 ? bqMed > cur0 : bqMed < cur0) {
                    var mMap: [Double: Double] = [:]
                    for (t, q) in ext { mMap[t] = q }
                    V[sd.rawValue] = vts.map { v in
                        let e = bqMed + slp * (v.0 - tm0)
                        if let mv = mMap[v.0], abs(mv - e) <= 6.0 { return (v.0, mv, v.2) }
                        return (v.0, e, v.2)
                    }
                }
            }
        }

        for sd in Side.allCases {
            if let f = fitLine(V[sd.rawValue].map { ($0.0, $0.1) }, tol: tol) {
                fits[sd.rawValue] = f
            }
        }
        ang = estAng()
        let rad = ang * .pi / 180.0
        let co = cos(rad), si = sin(rad)
        let cx = Double(tx0 + tx1 + 1) * Double(st) * 0.5
        let cy = Double(ty0 + ty1 + 1) * Double(st) * 0.5

        var off = [0.0, 0.0, 0.0, 0.0]
        for sd in Side.allCases {
            let hzs = sd.isHorizontal
            let vals = V[sd.rawValue].map { (tt, pp, _) -> Double in
                hzs ? (-(tt - cx) * si + (pp - cy) * co) : ((pp - cx) * co + (tt - cy) * si)
            }
            let m0 = median(vals)
            let kept = vals.filter { abs($0 - m0) <= tol * 2.0 }
            off[sd.rawValue] = median(kept.count >= 5 ? kept : vals)
        }
        func U(_ uVal: Double, _ vVal: Double) -> (Double, Double) {
            (cx + uVal * co - vVal * si, cy + uVal * si + vVal * co)
        }
        var q = [
            U(off[Side.left.rawValue], off[Side.top.rawValue]),
            U(off[Side.right.rawValue], off[Side.top.rawValue]),
            U(off[Side.right.rawValue], off[Side.bottom.rawValue]),
            U(off[Side.left.rawValue], off[Side.bottom.rawValue])
        ]
        let w2 = off[Side.right.rawValue] - off[Side.left.rawValue]
        let h2 = off[Side.bottom.rawValue] - off[Side.top.rawValue]
        if w2 < 8.0 || h2 < 8.0 { return (nil, false) }

        let STRONG = 0.6
        var weak = [false, false, false, false]
        var ns = 0
        for sd in Side.allCases {
            weak[sd.rawValue] = fits[sd.rawValue]!.inl < STRONG
            if !weak[sd.rawValue] { ns += 1 }
        }
        if ns < 3 { return (nil, true) }

        if ns < 4 {
            let xs = q.map { $0.0 }, ys = q.map { $0.1 }
            let bb0 = (max(0, Int(floor(xs.min()!))), max(0, Int(floor(ys.min()!))), min(w, Int(ceil(xs.max()!))), min(h, Int(ceil(ys.max()!))))
            let gr = grow(g: g, w: w, h: h, T: T, bb: bb0, weak: weak, mn: mn)
            let pd = Double(max(2, Int((Double(mn) * 0.002).rounded())))
            if gr.top > 0 { off[Side.top.rawValue] -= Double(gr.top) + pd }
            if gr.bottom > 0 { off[Side.bottom.rawValue] += Double(gr.bottom) + pd }
            if gr.left > 0 { off[Side.left.rawValue] -= Double(gr.left) + pd }
            if gr.right > 0 { off[Side.right.rawValue] += Double(gr.right) + pd }
            q = [
                U(off[Side.left.rawValue], off[Side.top.rawValue]),
                U(off[Side.right.rawValue], off[Side.top.rawValue]),
                U(off[Side.right.rawValue], off[Side.bottom.rawValue]),
                U(off[Side.left.rawValue], off[Side.bottom.rawValue])
            ]
        }
        let minInl = min(min(fits[0]!.inl, fits[1]!.inl), min(fits[2]!.inl, fits[3]!.inl))
        return (finish(q, w: w, h: h, how: "edge-vote", inl: minInl), false)
    }

    // MARK: - Scatter Merging

    private static func mergeScatter(
        _ rs: [DetectedRegion], N: [UInt8], sw: Int, sh: Int, st: Int, w: Int, h: Int, mn: Int
    ) -> [DetectedRegion] {
        guard rs.count >= 2 else { return rs }
        let GAP = Double(mn) * 0.05
        func gapOf(_ a: DetectedRegion, _ b: DetectedRegion) -> Double {
            let dx = Double(max(0, max(a.bb.0, b.bb.0) - min(a.bb.2, b.bb.2)))
            let dy = Double(max(0, max(a.bb.1, b.bb.1) - min(a.bb.3, b.bb.3)))
            return hypot(dx, dy)
        }
        func isIrregular(_ r: DetectedRegion) -> Bool {
            if r.how.contains("silhouette") { return true }
            if let inl = r.inl, inl < 0.6 { return true }
            return false
        }

        var par = Array(0..<rs.count)
        func find(_ i: Int) -> Int {
            var r = i
            while par[r] != r { r = par[r] }
            var cur = i
            while par[cur] != r { let nxt = par[cur]; par[cur] = r; cur = nxt }
            return r
        }
        for i in 0..<rs.count {
            for j in (i + 1)..<rs.count {
                if (isIrregular(rs[i]) || isIrregular(rs[j])) && gapOf(rs[i], rs[j]) <= GAP {
                    par[find(i)] = find(j)
                }
            }
        }
        var groups: [Int: [DetectedRegion]] = [:]
        var groupOrder: [Int] = []
        for i in 0..<rs.count {
            let k = find(i)
            if groups[k] == nil { groupOrder.append(k) }
            groups[k, default: []].append(rs[i])
        }

        var cachedScatter: (L: LabelResult, bx: [Int], by: [Int], bX: [Int], bY: [Int])? = nil

        var res: [DetectedRegion] = []
        for k in groupOrder {
            let gList = groups[k]!
            if gList.count < 2 { res.append(gList[0]); continue }
            var bb = (
                gList.map { $0.bb.0 }.min()!,
                gList.map { $0.bb.1 }.min()!,
                gList.map { $0.bb.2 }.max()!,
                gList.map { $0.bb.3 }.max()!
            )
            var absorbed = 0
            let smn = min(sw, sh)
            let rb = max(1, Int((Double(smn) * 0.005).rounded()))
            let EXT = Double(mn) * 0.14
            let MIN = Double(mn) * 0.04
            if cachedScatter == nil {
                let D = dil(N, sw, sh, rb)
                let L = label(D, sw, sh, val: 1, conn8: true)
                var bx = [Int](repeating: 1_000_000_000, count: L.n + 1)
                var by = [Int](repeating: 1_000_000_000, count: L.n + 1)
                var bX = [Int](repeating: -1, count: L.n + 1)
                var bY = [Int](repeating: -1, count: L.n + 1)
                for y in 0..<sh {
                    let rOff = y * sw
                    for x in 0..<sw {
                        let c = Int(L.lab[rOff + x])
                        if c == 0 { continue }
                        if x < bx[c] { bx[c] = x }; if x > bX[c] { bX[c] = x }
                        if y < by[c] { by[c] = y }; if y > bY[c] { bY[c] = y }
                    }
                }
                cachedScatter = (L, bx, by, bX, bY)
            }
            let L = cachedScatter!.L
            let bx = cachedScatter!.bx
            let by = cachedScatter!.by
            let bX = cachedScatter!.bX
            let bY = cachedScatter!.bY
            var used = [UInt8](repeating: 0, count: L.n + 1)

            func textLike(_ ax: Int, _ ay: Int, _ cx: Int, _ cy: Int) -> Bool {
                var eC = 0, eR = 0
                for x in ax...cx {
                    var has = false
                    for y in ay...cy { if N[y * sw + x] != 0 { has = true; break } }
                    if !has { eC += 1 }
                }
                for y in ay...cy {
                    var has = false
                    for x in ax...cx { if N[y * sw + x] != 0 { has = true; break } }
                    if !has { eR += 1 }
                }
                if max(Double(eC) / Double(cx - ax + 1), Double(eR) / Double(cy - ay + 1)) <= 0.04 { return false }
                let bw = cx - ax + 1, bh = cy - ay + 1
                var vis = [UInt8](repeating: 0, count: bw * bh)
                var stk: [Int] = []
                var blobs = 0
                for y in 0..<bh {
                    for x in 0..<bw {
                        let idx = y * bw + x
                        if vis[idx] != 0 || N[(ay + y) * sw + ax + x] == 0 { continue }
                        var cnt = 0
                        vis[idx] = 1
                        stk.append(idx)
                        while let p = stk.popLast() {
                            let py = p / bw, px = p - py * bw
                            cnt += 1
                            for dy in -1...1 {
                                let ny = py + dy
                                if ny < 0 || ny >= bh { continue }
                                for dx in -1...1 {
                                    let nx = px + dx
                                    if nx < 0 || nx >= bw { continue }
                                    let q = ny * bw + nx
                                    if vis[q] == 0 && N[(ay + ny) * sw + ax + nx] != 0 {
                                        vis[q] = 1; stk.append(q)
                                    }
                                }
                            }
                        }
                        if cnt >= 3 { blobs += 1 }
                    }
                }
                return blobs >= 10
            }

            for _ in 0..<2 {
                let b0 = bb
                var grew = false
                if L.n >= 1 {
                    for c in 1...L.n {
                        if used[c] != 0 { continue }
                        let x0 = bx[c] * st, y0 = by[c] * st, x1 = (bX[c] + 1) * st, y1 = (bY[c] + 1) * st
                        let bw = Double(x1 - x0), bh = Double(y1 - y0)
                        if x0 >= b0.0 && y0 >= b0.1 && x1 <= b0.2 && y1 <= b0.3 { used[c] = 1; continue }
                        if !(Double(x1) > Double(b0.0) - EXT && Double(x0) < Double(b0.2) + EXT &&
                             Double(y1) > Double(b0.1) - EXT && Double(y0) < Double(b0.3) + EXT) { continue }
                        if min(bw, bh) < MIN { continue }
                        if bw > 4.0 * bh && bh < Double(mn) * 0.08 { continue }
                        if max(bw, bh) > Double(mn) * 0.55 { continue }
                        if textLike(bx[c], by[c], bX[c], bY[c]) { continue }
                        used[c] = 1; absorbed += 1; grew = true
                        bb = (min(bb.0, x0), min(bb.1, y0), max(bb.2, x1), max(bb.3, y1))
                    }
                }
                if !grew { break }
            }
            bb = (max(0, bb.0), max(0, bb.1), min(w, bb.2), min(h, bb.3))
            let r = finish(
                [(Double(bb.0), Double(bb.1)), (Double(bb.2), Double(bb.1)), (Double(bb.2), Double(bb.3)), (Double(bb.0), Double(bb.3))],
                w: w, h: h, how: "merged", inl: nil, n: gList.count, absorbed: absorbed
            )
            res.append(r)
        }

        // Merge overlapping boxes when at least one is `merged` and overlap >= 0.2
        func overlap(_ a: DetectedRegion, _ b: DetectedRegion) -> Double {
            let iw = min(a.bb.2, b.bb.2) - max(a.bb.0, b.bb.0)
            let ih = min(a.bb.3, b.bb.3) - max(a.bb.1, b.bb.1)
            if iw <= 0 || ih <= 0 { return 0.0 }
            let aa = Double((a.bb.2 - a.bb.0) * (a.bb.3 - a.bb.1))
            let ba = Double((b.bb.2 - b.bb.0) * (b.bb.3 - b.bb.1))
            return Double(iw * ih) / min(aa, ba)
        }
        var again = true
        while again {
            again = false
            outer: for i in 0..<res.count {
                for j in (i + 1)..<res.count {
                    let a = res[i], b = res[j]
                    if !(a.how == "merged" || b.how == "merged") || overlap(a, b) < 0.2 { continue }
                    let bb = (min(a.bb.0, b.bb.0), min(a.bb.1, b.bb.1), max(a.bb.2, b.bb.2), max(a.bb.3, b.bb.3))
                    res.remove(at: j)
                    res[i] = finish(
                        [(Double(bb.0), Double(bb.1)), (Double(bb.2), Double(bb.1)), (Double(bb.2), Double(bb.3)), (Double(bb.0), Double(bb.3))],
                        w: w, h: h, how: "merged", inl: nil, n: a.n + b.n, absorbed: a.absorbed + b.absorbed
                    )
                    again = true
                    break outer
                }
            }
        }
        return res
    }
}
