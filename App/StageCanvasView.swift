import AppKit

/// Native CoreGraphics stage canvas with cursor-centered wheel/magnify zoom,
/// bounded pan drag, double-click reset, crop box drawing, and interactive protected illustration boxes.
final class StageCanvasNSView: NSView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    var cgImage: CGImage?
    var cropRect: NormalizedRect?
    var protectedRegions: [NormalizedRect] = []
    var drawMode: StageDrawMode = .none {
        didSet { window?.invalidateCursorRects(for: self) }
    }
    var zoomScale: CGFloat = 1.0 {
        didSet { window?.invalidateCursorRects(for: self) }
    }
    var panOffset: CGSize = .zero

    var onZoomPanChanged: ((CGFloat, CGSize) -> Void)?
    var onCommitCrop: ((NormalizedRect) -> Void)?
    var onAddRegion: ((NormalizedRect) -> Void)?
    var onUpdateRegion: ((Int, NormalizedRect) -> Void)?
    var onDeleteRegion: ((Int) -> Void)?

    private var isPanning = false
    private var panStartMouse: NSPoint = .zero
    private var panStartOffset: CGSize = .zero

    private var isDrawingRect = false
    private var drawStartNorm: CGPoint = .zero
    private var drawCurrentNorm: CGPoint = .zero

    private enum RectDragKind {
        case move
        case resizeTL, resizeTR, resizeBL, resizeBR
    }
    private enum PolyDragKind {
        case move
        case vertex(Int)
        case edge(Int)
    }
    var selectedRegionIndex: Int? = nil
    var hasSelectedRegion: Bool {
        if let idx = selectedRegionIndex { return idx >= 0 && idx < protectedRegions.count }
        return false
    }
    private var activeRegionIndex: Int? = nil
    private var activePolyDrag: PolyDragKind? = nil
    private var regionDragStartNorm: CGPoint = .zero
    private var regionOrigRect: NormalizedRect = NormalizedRect(x: 0, y: 0, w: 0, h: 0)
    private var regionPreviewRect: NormalizedRect? = nil

    private var activeCropDrag: RectDragKind? = nil
    private var cropDragStartNorm: CGPoint = .zero
    private var cropOrigRect: NormalizedRect = NormalizedRect(x: 0, y: 0, w: 0, h: 0)
    private var cropPreviewRect: NormalizedRect? = nil

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        switch drawMode {
        case .crop, .manualRegion:
            addCursorRect(bounds, cursor: .crosshair)
        case .none:
            addCursorRect(bounds, cursor: zoomScale > 1.02 ? .openHand : .arrow)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if zoomScale <= 1.02 {
            panOffset = .zero
        } else {
            panOffset = clampedPan(panOffset)
        }
    }

    private func baseFittedSize() -> CGSize {
        guard let img = cgImage, bounds.width > 20, bounds.height > 20 else { return .zero }
        let pad: CGFloat = 10
        let availW = max(1, bounds.width - pad * 2)
        let availH = max(1, bounds.height - pad * 2)
        let imgW = CGFloat(img.width)
        let imgH = CGFloat(img.height)
        let fitScale = min(availW / imgW, availH / imgH)
        return CGSize(width: imgW * fitScale * zoomScale, height: imgH * fitScale * zoomScale)
    }

    func clampedPan(_ proposed: CGSize) -> CGSize {
        guard zoomScale > 1.02 else { return .zero }
        let disp = baseFittedSize()
        let maxX = max(40, (disp.width + bounds.width) * 0.42)
        let maxY = max(40, (disp.height + bounds.height) * 0.42)
        return CGSize(
            width: max(-maxX, min(maxX, proposed.width)),
            height: max(-maxY, min(maxY, proposed.height))
        )
    }

    func imageDisplayRect() -> CGRect {
        let disp = baseFittedSize()
        guard disp.width > 1, disp.height > 1 else { return .zero }
        let effPan = clampedPan(panOffset)
        let cx = bounds.midX + effPan.width
        let cy = bounds.midY + effPan.height
        return CGRect(
            x: cx - disp.width * 0.5,
            y: cy - disp.height * 0.5,
            width: disp.width,
            height: disp.height
        )
    }

    private func normalizedPoint(from viewPoint: NSPoint, in rect: CGRect) -> CGPoint {
        guard rect.width > 1, rect.height > 1 else { return .zero }
        let nx = max(0, min(1, (viewPoint.x - rect.minX) / rect.width))
        let ny = max(0, min(1, (viewPoint.y - rect.minY) / rect.height))
        return CGPoint(x: nx, y: ny)
    }

    private func viewRect(for norm: NormalizedRect, in imgRect: CGRect) -> CGRect {
        CGRect(
            x: imgRect.minX + CGFloat(norm.x) * imgRect.width,
            y: imgRect.minY + CGFloat(norm.y) * imgRect.height,
            width: CGFloat(norm.w) * imgRect.width,
            height: CGFloat(norm.h) * imgRect.height
        )
    }

    private func hitTestRect(_ norm: NormalizedRect, at pt: NSPoint, in imgRect: CGRect) -> RectDragKind? {
        let handleRadius: CGFloat = 10.0
        let rr = viewRect(for: norm, in: imgRect)
        let tl = CGPoint(x: rr.minX, y: rr.minY)
        let tr = CGPoint(x: rr.maxX, y: rr.minY)
        let bl = CGPoint(x: rr.minX, y: rr.maxY)
        let br = CGPoint(x: rr.maxX, y: rr.maxY)
        if hypot(pt.x - tl.x, pt.y - tl.y) <= handleRadius { return .resizeTL }
        if hypot(pt.x - tr.x, pt.y - tr.y) <= handleRadius { return .resizeTR }
        if hypot(pt.x - bl.x, pt.y - bl.y) <= handleRadius { return .resizeBL }
        if hypot(pt.x - br.x, pt.y - br.y) <= handleRadius { return .resizeBR }
        if rr.contains(pt) { return .move }
        return nil
    }

    private func viewPoint(for norm: NormalizedPoint, in imgRect: CGRect) -> CGPoint {
        CGPoint(x: imgRect.minX + CGFloat(norm.x) * imgRect.width, y: imgRect.minY + CGFloat(norm.y) * imgRect.height)
    }

    private func pointInPolygon(_ pt: CGPoint, poly: [CGPoint]) -> Bool {
        guard poly.count >= 3 else { return false }
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let pi = poly[i], pj = poly[j]
            if ((pi.y > pt.y) != (pj.y > pt.y)) &&
               (pt.x < (pj.x - pi.x) * (pt.y - pi.y) / ((pj.y - pi.y) + 1e-9) + pi.x) {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    private func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        if lenSq < 1e-6 { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    private func hitTestRegion(at pt: NSPoint, in imgRect: CGRect) -> (Int, PolyDragKind)? {
        let vertexRadius: CGFloat = 10.0
        let edgeRadius: CGFloat = 6.0
        for (idx, r) in protectedRegions.enumerated().reversed() {
            let pts = r.quadPoints.map { viewPoint(for: $0, in: imgRect) }
            for v in 0..<pts.count {
                if hypot(pt.x - pts[v].x, pt.y - pts[v].y) <= vertexRadius {
                    return (idx, .vertex(v))
                }
            }
            for e in 0..<pts.count {
                if distanceToSegment(pt, pts[e], pts[(e + 1) % pts.count]) <= edgeRadius {
                    return (idx, .edge(e))
                }
            }
            if pointInPolygon(pt, poly: pts) {
                return (idx, .move)
            }
        }
        return nil
    }

    private func applyPolyDrag(orig: NormalizedRect, kind: PolyDragKind, dx: Double, dy: Double) -> NormalizedRect {
        var pts = orig.quadPoints
        switch kind {
        case .vertex(let v):
            pts[v] = NormalizedPoint(x: max(0, min(1, pts[v].x + dx)), y: max(0, min(1, pts[v].y + dy)))
        case .edge(let e):
            let e2 = (e + 1) % pts.count
            let minX = min(pts[e].x, pts[e2].x), maxX = max(pts[e].x, pts[e2].x)
            let minY = min(pts[e].y, pts[e2].y), maxY = max(pts[e].y, pts[e2].y)
            let cdx = max(-minX, min(1.0 - maxX, dx))
            let cdy = max(-minY, min(1.0 - maxY, dy))
            pts[e] = NormalizedPoint(x: pts[e].x + cdx, y: pts[e].y + cdy)
            pts[e2] = NormalizedPoint(x: pts[e2].x + cdx, y: pts[e2].y + cdy)
        case .move:
            let minX = pts.map(\.x).min() ?? 0, maxX = pts.map(\.x).max() ?? 1
            let minY = pts.map(\.y).min() ?? 0, maxY = pts.map(\.y).max() ?? 1
            let cdx = max(-minX, min(1.0 - maxX, dx))
            let cdy = max(-minY, min(1.0 - maxY, dy))
            pts = pts.map { NormalizedPoint(x: $0.x + cdx, y: $0.y + cdy) }
        }
        return NormalizedRect(points: pts)
    }

    private func applyRectDrag(orig o: NormalizedRect, kind: RectDragKind, dx: Double, dy: Double) -> NormalizedRect {
        let minSz = 0.03
        var nx = o.x, ny = o.y, nw = o.w, nh = o.h
        switch kind {
        case .move:
            nx = max(0, min(1.0 - o.w, o.x + dx))
            ny = max(0, min(1.0 - o.h, o.y + dy))
        case .resizeTL:
            let right = o.x + o.w
            let bottom = o.y + o.h
            nx = max(0, min(right - minSz, o.x + dx))
            ny = max(0, min(bottom - minSz, o.y + dy))
            nw = right - nx
            nh = bottom - ny
        case .resizeTR:
            let bottom = o.y + o.h
            let newRight = max(o.x + minSz, min(1.0, o.x + o.w + dx))
            ny = max(0, min(bottom - minSz, o.y + dy))
            nw = newRight - o.x
            nh = bottom - ny
        case .resizeBL:
            let right = o.x + o.w
            nx = max(0, min(right - minSz, o.x + dx))
            let newBottom = max(o.y + minSz, min(1.0, o.y + o.h + dy))
            nw = right - nx
            nh = newBottom - o.y
        case .resizeBR:
            let newRight = max(o.x + minSz, min(1.0, o.x + o.w + dx))
            let newBottom = max(o.y + minSz, min(1.0, o.y + o.h + dy))
            nw = newRight - o.x
            nh = newBottom - o.y
        }
        return NormalizedRect(x: nx, y: ny, w: nw, h: nh)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: bounds)

        ctx.setFillColor(LeafTheme.stageNSColor.cgColor)
        ctx.fill(bounds)

        let dotStep: CGFloat = 22.0
        ctx.setFillColor(LeafTheme.stageDotNSColor.cgColor)
        var y: CGFloat = 11.0
        while y < bounds.height {
            var x: CGFloat = 11.0
            while x < bounds.width {
                ctx.fill(CGRect(x: x, y: y, width: 1.5, height: 1.5))
                x += dotStep
            }
            y += dotStep
        }

        guard let img = cgImage else { return }
        let imgRect = imageDisplayRect()
        guard imgRect.width > 1, imgRect.height > 1 else { return }

        // Clean downward paper elevation shadow (negative Y in CoreGraphics device space = downward)
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -3),
            blur: 12,
            color: NSColor.black.withAlphaComponent(isDark ? 0.42 : 0.14).cgColor
        )
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(imgRect)
        ctx.restoreGState()

        // Draw CGImage upright in flipped coordinate system (pixel-crisp above 200%, matching v35.html)
        ctx.saveGState()
        ctx.interpolationQuality = zoomScale > 2.0 ? .none : .high
        ctx.translateBy(x: imgRect.minX, y: imgRect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(origin: .zero, size: imgRect.size))
        ctx.restoreGState()

        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.10).cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(imgRect)

        // Draw protected illustration regions (1:1 v35.html 4-vertex freeform polygons with circular handles)
        let amber = LeafTheme.amberNSColor
        for (idx, r) in protectedRegions.enumerated() {
            let effectiveRect = (idx == activeRegionIndex ? (regionPreviewRect ?? r) : r)
            let pts = effectiveRect.quadPoints.map { viewPoint(for: $0, in: imgRect) }
            let isHi = (idx == activeRegionIndex || idx == selectedRegionIndex)

            let path = CGMutablePath()
            if let first = pts.first {
                path.move(to: first)
                for p in pts.dropFirst() { path.addLine(to: p) }
                path.closeSubpath()
            }
            ctx.addPath(path)
            ctx.setFillColor(amber.withAlphaComponent(isHi ? 0.22 : 0.13).cgColor)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor(amber.cgColor)
            ctx.setLineWidth(isHi ? 2.0 : 1.5)
            ctx.strokePath()

            let hs: CGFloat = isHi ? 8.0 : 7.0
            for c in pts {
                let hRect = CGRect(x: c.x - hs * 0.5, y: c.y - hs * 0.5, width: hs, height: hs)
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fillEllipse(in: hRect)
                ctx.setStrokeColor(amber.cgColor)
                ctx.setLineWidth(1.6)
                ctx.strokeEllipse(in: hRect)
            }

            let anchor = pts.first ?? viewRect(for: effectiveRect, in: imgRect).origin
            let tag = L10n.t("图 \(idx + 1)", "Fig \(idx + 1)") as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let sz = tag.size(withAttributes: attrs)
            let pillRect = CGRect(x: anchor.x + 6, y: anchor.y + 6, width: sz.width + 8, height: sz.height + 2)
            ctx.setFillColor(amber.withAlphaComponent(0.92).cgColor)
            ctx.addPath(LeafTactileDrawing.safeRoundedRect(pillRect, radius: 3))
            ctx.fillPath()
            tag.draw(at: CGPoint(x: pillRect.minX + 4, y: pillRect.minY + 1), withAttributes: attrs)
        }

        // Draw active crop box with dimmed exterior & corner handles
        if let crop = (cropPreviewRect ?? cropRect) {
            let cr = viewRect(for: crop, in: imgRect)
            let emerald = LeafTheme.accentNSColor
            ctx.saveGState()
            let maskPath = CGMutablePath()
            maskPath.addRect(imgRect)
            maskPath.addRect(cr)
            ctx.addPath(maskPath)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.34).cgColor)
            ctx.fillPath(using: .evenOdd)
            ctx.restoreGState()

            ctx.saveGState()
            ctx.setStrokeColor(emerald.cgColor)
            ctx.setLineWidth(2)
            ctx.setLineDash(phase: 0, lengths: [6, 4])
            ctx.stroke(cr)
            ctx.restoreGState()

            let chs: CGFloat = 8.0
            for c in [
                CGPoint(x: cr.minX, y: cr.minY),
                CGPoint(x: cr.maxX, y: cr.minY),
                CGPoint(x: cr.minX, y: cr.maxY),
                CGPoint(x: cr.maxX, y: cr.maxY)
            ] {
                let hRect = CGRect(x: c.x - chs * 0.5, y: c.y - chs * 0.5, width: chs, height: chs)
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fill(hRect)
                ctx.setStrokeColor(emerald.cgColor)
                ctx.setLineWidth(1.75)
                ctx.stroke(hRect)
            }

            let pctTag = String(format: L10n.t("裁切 %d%% × %d%%", "Crop %d%% × %d%%"), Int((crop.w * 100).rounded()), Int((crop.h * 100).rounded())) as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let sz = pctTag.size(withAttributes: attrs)
            let pillRect = CGRect(x: cr.minX + 6, y: max(imgRect.minY + 4, cr.minY - sz.height - 8), width: sz.width + 10, height: sz.height + 4)
            ctx.setFillColor(emerald.withAlphaComponent(0.92).cgColor)
            ctx.addPath(LeafTactileDrawing.safeRoundedRect(pillRect, radius: 4))
            ctx.fillPath()
            pctTag.draw(at: CGPoint(x: pillRect.minX + 5, y: pillRect.minY + 2), withAttributes: attrs)
        }

        // Draw live drag rubberband preview
        if isDrawingRect {
            let x0 = min(drawStartNorm.x, drawCurrentNorm.x)
            let y0 = min(drawStartNorm.y, drawCurrentNorm.y)
            let w = abs(drawCurrentNorm.x - drawStartNorm.x)
            let h = abs(drawCurrentNorm.y - drawStartNorm.y)
            let norm = NormalizedRect(x: Double(x0), y: Double(y0), w: Double(w), h: Double(h))
            let rr = viewRect(for: norm, in: imgRect)
            let color = (drawMode == .crop) ? LeafTheme.accentNSColor : LeafTheme.amberNSColor
            ctx.saveGState()
            ctx.setFillColor(color.withAlphaComponent(0.18).cgColor)
            ctx.fill(rr)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(2)
            ctx.setLineDash(phase: 0, lengths: [5, 3])
            ctx.stroke(rr)
            ctx.restoreGState()
        }
        }
    }

    // MARK: - Mouse & Scroll Zoom / Pan / Draw / Region Drag-Resize

    override func scrollWheel(with event: NSEvent) {
        guard cgImage != nil else { return }
        let rawDelta = event.scrollingDeltaY
        guard abs(rawDelta) > 0.01 else { return }

        // 1:1 port of v35.html wheel zoom: clamp(-120, 120), sens = ctrl ? 0.01 : shift ? 0.00015 : 0.0005
        let scaledDelta: CGFloat = event.hasPreciseScrollingDeltas ? rawDelta : (rawDelta * 18.0)
        let clamped = max(-120.0, min(120.0, scaledDelta))
        let flags = event.modifierFlags
        let sens: CGFloat = flags.contains(.control) ? 0.01 : (flags.contains(.shift) ? 0.00015 : 0.0005)
        let factor = exp(clamped * sens)
        applyZoom(factor: factor, anchorInView: convert(event.locationInWindow, from: nil))
    }

    override func magnify(with event: NSEvent) {
        guard cgImage != nil else { return }
        let factor = max(0.5, min(2.0, 1.0 + event.magnification))
        applyZoom(factor: factor, anchorInView: convert(event.locationInWindow, from: nil))
    }

    func applyZoom(factor: CGFloat, anchorInView: NSPoint) {
        let oldScale = zoomScale
        let newScale = max(0.25, min(8.0, oldScale * factor))
        guard abs(newScale - oldScale) > 0.0005 else { return }

        let ratio = newScale / oldScale
        let dx = anchorInView.x - (bounds.midX + panOffset.width)
        let dy = anchorInView.y - (bounds.midY + panOffset.height)
        zoomScale = newScale
        if zoomScale <= 1.02 {
            panOffset = .zero
        } else {
            panOffset = clampedPan(CGSize(
                width: panOffset.width - dx * (ratio - 1),
                height: panOffset.height - dy * (ratio - 1)
            ))
        }
        needsDisplay = true
        onZoomPanChanged?(zoomScale, panOffset)
    }

    override func mouseDown(with event: NSEvent) {
        guard cgImage != nil else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let imgRect = imageDisplayRect()

        if event.clickCount == 2 {
            for (idx, r) in protectedRegions.enumerated().reversed() {
                let pts = r.quadPoints.map { viewPoint(for: $0, in: imgRect) }
                if pointInPolygon(pt, poly: pts) {
                    selectedRegionIndex = nil
                    onDeleteRegion?(idx)
                    return
                }
            }
            zoomScale = 1.0
            panOffset = .zero
            needsDisplay = true
            onZoomPanChanged?(1.0, .zero)
            return
        }

        if let existingCrop = cropRect, let kind = hitTestRect(existingCrop, at: pt, in: imgRect) {
            if drawMode == .crop || kind != .move {
                activeCropDrag = kind
                cropDragStartNorm = normalizedPoint(from: pt, in: imgRect)
                cropOrigRect = existingCrop
                cropPreviewRect = existingCrop
                needsDisplay = true
                return
            }
        }

        if drawMode != .crop, let (idx, kind) = hitTestRegion(at: pt, in: imgRect) {
            window?.makeFirstResponder(self)
            selectedRegionIndex = idx
            activeRegionIndex = idx
            activePolyDrag = kind
            regionDragStartNorm = normalizedPoint(from: pt, in: imgRect)
            regionOrigRect = protectedRegions[idx]
            regionPreviewRect = regionOrigRect
            needsDisplay = true
            return
        }

        if selectedRegionIndex != nil {
            selectedRegionIndex = nil
            needsDisplay = true
        }

        if drawMode == .crop || drawMode == .manualRegion {
            guard imgRect.contains(pt) else { return }
            isDrawingRect = true
            drawStartNorm = normalizedPoint(from: pt, in: imgRect)
            drawCurrentNorm = drawStartNorm
            needsDisplay = true
            return
        }

        // Only pan when zoomed in beyond fit-to-window so the page never drifts accidentally
        if zoomScale > 1.02 {
            isPanning = true
            panStartMouse = pt
            panStartOffset = panOffset
        }
    }

    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 51 || event.keyCode == 117), let idx = selectedRegionIndex, idx < protectedRegions.count {
            selectedRegionIndex = nil
            onDeleteRegion?(idx)
            needsDisplay = true
            return
        }
        super.keyDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let imgRect = imageDisplayRect()

        if let cropKind = activeCropDrag {
            let cur = normalizedPoint(from: pt, in: imgRect)
            let dx = Double(cur.x - cropDragStartNorm.x)
            let dy = Double(cur.y - cropDragStartNorm.y)
            cropPreviewRect = applyRectDrag(orig: cropOrigRect, kind: cropKind, dx: dx, dy: dy)
            needsDisplay = true
            return
        }

        if let polyKind = activePolyDrag, activeRegionIndex != nil {
            let cur = normalizedPoint(from: pt, in: imgRect)
            let dx = Double(cur.x - regionDragStartNorm.x)
            let dy = Double(cur.y - regionDragStartNorm.y)
            regionPreviewRect = applyPolyDrag(orig: regionOrigRect, kind: polyKind, dx: dx, dy: dy)
            needsDisplay = true
            return
        }

        if isDrawingRect {
            drawCurrentNorm = normalizedPoint(from: pt, in: imgRect)
            needsDisplay = true
            return
        }
        if isPanning {
            panOffset = clampedPan(CGSize(
                width: panStartOffset.width + (pt.x - panStartMouse.x),
                height: panStartOffset.height + (pt.y - panStartMouse.y)
            ))
            needsDisplay = true
            onZoomPanChanged?(zoomScale, panOffset)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if activeCropDrag != nil, let updated = cropPreviewRect {
            let changed = updated != cropOrigRect
            activeCropDrag = nil
            cropPreviewRect = nil
            needsDisplay = true
            if changed {
                onCommitCrop?(updated)
            }
            return
        }

        if let idx = activeRegionIndex, let updated = regionPreviewRect {
            let changed = updated != regionOrigRect
            activeRegionIndex = nil
            activePolyDrag = nil
            regionPreviewRect = nil
            needsDisplay = true
            if changed {
                onUpdateRegion?(idx, updated)
            }
            return
        }

        if isDrawingRect {
            isDrawingRect = false
            let x0 = min(drawStartNorm.x, drawCurrentNorm.x)
            let y0 = min(drawStartNorm.y, drawCurrentNorm.y)
            let w = abs(drawCurrentNorm.x - drawStartNorm.x)
            let h = abs(drawCurrentNorm.y - drawStartNorm.y)
            needsDisplay = true
            if w >= 0.02 && h >= 0.02 {
                let norm = NormalizedRect(x: Double(x0), y: Double(y0), w: Double(w), h: Double(h))
                if drawMode == .crop {
                    onCommitCrop?(norm)
                } else if drawMode == .manualRegion {
                    onAddRegion?(norm)
                }
            }
            return
        }
        isPanning = false
    }
}
