import AppKit

/// Unified design tokens shared across all 4 native macOS workspaces.
enum LeafMetrics {
    static let fontTitle: CGFloat = 15
    static let fontBody: CGFloat = 13.5
    static let fontCaption: CGFloat = 12.5
    static let fontMicro: CGFloat = 11.5

    static let radiusControl: CGFloat = 7
    static let radiusCard: CGFloat = 10
    static let radiusContainer: CGFloat = 12

    static let controlHeightRegular: CGFloat = 28
    static let controlHeightSmall: CGFloat = 25
    static let iconHitSize: CGFloat = 26
    static let cardPadding: CGFloat = 11
    static let formMaxWidth: CGFloat = 680
}

/// Pure Neutral Grayscale + Medium Leaf Green Tactile AppKit Theme.
enum LeafTheme {
    private static func hex(_ value: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    private static func adaptive(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    // Pure neutral grayscale surfaces
    static let windowBg     = adaptive(light: hex(0xF6F6F6), dark: hex(0x181818))
    static let surface      = adaptive(light: hex(0xFAFAFA), dark: hex(0x1E1E1E))
    static let surfaceMuted = adaptive(light: hex(0xEFEFEF), dark: hex(0x262626))
    static let stageNSColor = adaptive(light: hex(0xE6E6E6), dark: hex(0x2B2B2B))
    static let stageBg      = stageNSColor
    static let stageDotNSColor = adaptive(light: hex(0x000000, alpha: 0.065), dark: hex(0xFFFFFF, alpha: 0.075))
    static let cardBg       = adaptive(light: hex(0xFFFFFF, alpha: 0.99), dark: hex(0x242424, alpha: 0.98))
    static let border       = adaptive(light: hex(0xDCDCDC), dark: hex(0x383838))
    static let subtleBorder = adaptive(light: hex(0xEAEAEA), dark: hex(0x2C2C2C))

    // Tactile light-skeuomorphic surface tokens
    static let segTrackBg     = adaptive(light: hex(0xEBEBEB), dark: hex(0x151515))
    static let segThumbTop    = adaptive(light: hex(0xFFFFFF), dark: hex(0x444444))
    static let segThumbBot    = adaptive(light: hex(0xF9F9F9), dark: hex(0x393939))
    static let btnRestTop     = adaptive(light: hex(0xFFFFFF), dark: hex(0x323232))
    static let btnRestBot     = adaptive(light: hex(0xF4F4F4), dark: hex(0x292929))
    static let btnPressTop    = adaptive(light: hex(0xD9D9D9), dark: hex(0x141414))
    static let btnPressBot    = adaptive(light: hex(0xCCCCCC), dark: hex(0x0D0D0D))
    static let pressInnerEdge = adaptive(light: hex(0x000000, alpha: 0.20), dark: hex(0x000000, alpha: 0.55))
    static let topSpecular    = adaptive(light: hex(0xFFFFFF, alpha: 0.92), dark: hex(0xFFFFFF, alpha: 0.12))
    static let wellShadow     = adaptive(light: hex(0x000000, alpha: 0.055), dark: hex(0x000000, alpha: 0.42))
    static let fieldBg        = adaptive(light: hex(0xFFFFFF), dark: hex(0x161616))

    // Typography
    static let textPrimary    = adaptive(light: hex(0x1A1A1A), dark: hex(0xF2F2F2))
    static let textSecondary  = adaptive(light: hex(0x636363), dark: hex(0xA0A0A0))
    static let textTertiary   = adaptive(light: hex(0x8E8E8E), dark: hex(0x6E6E6E))
    static let segSelectedTxt = adaptive(light: hex(0x1A1A1A), dark: hex(0xFFFFFF))

    // Brand accent: medium leaf green
    static let accentNSColor  = adaptive(light: hex(0x22864E), dark: hex(0x3FB36E))
    static let accent         = accentNSColor
    static let accentFill     = adaptive(light: hex(0x248B51), dark: hex(0x258A50))
    static let accentTop      = adaptive(light: hex(0x2F9C5E), dark: hex(0x2E995B))
    static let accentBot      = adaptive(light: hex(0x1E7B46), dark: hex(0x1F7A45))
    static let accentPressTop = adaptive(light: hex(0x21814B), dark: hex(0x24844C))
    static let accentPressBot = adaptive(light: hex(0x18683B), dark: hex(0x196539))
    static let accentSoft     = adaptive(light: hex(0x22864E, alpha: 0.10), dark: hex(0x3FB36E, alpha: 0.14))

    // Semantic indicators
    static let amberNSColor   = adaptive(light: hex(0xC87A16), dark: hex(0xF3AE44))
    static let amber          = amberNSColor
    static let danger         = adaptive(light: hex(0xC83A32), dark: hex(0xF06A62))
    static let dangerTop      = adaptive(light: hex(0xD84840), dark: hex(0xE2564E))
    static let dangerBot      = adaptive(light: hex(0xB8322B), dark: hex(0xC63C35))
    static let info           = adaptive(light: hex(0x247CE0), dark: hex(0x58A6FF))

    private static var cachedAppIcon: NSImage?
    static func appIconImage() -> NSImage {
        if let cached = cachedAppIcon { return cached }
        if let resURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let img = NSImage(contentsOf: resURL) {
            cachedAppIcon = img
            return img
        }
        let icon = NSApp.applicationIconImage ?? NSImage(systemSymbolName: "leaf.fill", accessibilityDescription: "LeafClear PDF")!
        cachedAppIcon = icon
        return icon
    }

    private static let symbolCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 256
        return c
    }()

    static func symbolImage(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .medium) -> NSImage? {
        let key = "\(name)|\(Int((pointSize * 10).rounded()))|\(Int((weight.rawValue * 100).rounded()))" as NSString
        if let cached = symbolCache.object(forKey: key) {
            return cached
        }
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else {
            return nil
        }
        img.isTemplate = true
        symbolCache.setObject(img, forKey: key)
        return img
    }

    static func makeLabel(
        _ text: String = "",
        size: CGFloat = LeafMetrics.fontBody,
        weight: NSFont.Weight = .regular,
        color: NSColor = LeafTheme.textPrimary,
        monospacedDigits: Bool = false,
        alignment: NSTextAlignment = .left,
        lineBreakMode: NSLineBreakMode = .byTruncatingTail
    ) -> NSTextField {
        let tf = NSTextField(labelWithString: text)
        tf.font = monospacedDigits
            ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            : NSFont.systemFont(ofSize: size, weight: weight)
        tf.textColor = color
        tf.alignment = alignment
        tf.lineBreakMode = lineBreakMode
        tf.maximumNumberOfLines = 1
        tf.translatesAutoresizingMaskIntoConstraints = false
        return tf
    }

    static func blend(_ a: NSColor, _ b: NSColor, t: CGFloat) -> NSColor {
        let clamped = max(0, min(1, t))
        if clamped <= 0.001 { return a }
        if clamped >= 0.999 { return b }
        let ca = a.usingColorSpace(.sRGB) ?? a
        let cb = b.usingColorSpace(.sRGB) ?? b
        return NSColor(
            srgbRed: ca.redComponent + (cb.redComponent - ca.redComponent) * clamped,
            green: ca.greenComponent + (cb.greenComponent - ca.greenComponent) * clamped,
            blue: ca.blueComponent + (cb.blueComponent - ca.blueComponent) * clamped,
            alpha: ca.alphaComponent + (cb.alphaComponent - ca.alphaComponent) * clamped
        )
    }
}

/// Lightweight 120Hz ease-out cubic float animator for smooth native AppKit control transitions.
@MainActor
final class LeafFloatAnimator {
    private var timer: Timer?
    private var startTime: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0.2
    private var fromValue: CGFloat = 0
    private var toValue: CGFloat = 0
    private var onUpdate: ((CGFloat) -> Void)?

    func animate(from: CGFloat, to: CGFloat, duration: CFTimeInterval = 0.2, onUpdate: @escaping (CGFloat) -> Void) {
        timer?.invalidate()
        timer = nil
        if abs(to - from) < 0.0005 || duration <= 0 {
            onUpdate(to)
            return
        }
        self.fromValue = from
        self.toValue = to
        self.duration = duration
        self.startTime = CACurrentMediaTime()
        self.onUpdate = onUpdate

        let t = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        self.timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let elapsed = CACurrentMediaTime() - startTime
        let raw = min(1.0, max(0.0, elapsed / duration))
        // Smooth ease-out cubic (fast start, crisp deceleration, zero overshoot jitter)
        let inv = 1.0 - raw
        let eased = CGFloat(1.0 - inv * inv * inv)
        let current = fromValue + (toValue - fromValue) * eased
        onUpdate?(current)
        if raw >= 1.0 {
            stop()
        }
    }

    deinit {
        timer?.invalidate()
    }
}

/// Lightweight opt-in frame probe for automated native GUI layout regression tests.
enum LeafLayoutProbe {
    static var enabled: Bool = false
    static var frames: [String: CGRect] = [:]

    static func reset() {
        frames.removeAll()
    }

    static func record(_ id: String, for view: NSView) {
        guard enabled, let contentView = view.window?.contentView else { return }
        let rect = view.convert(view.bounds, to: contentView)
        if contentView.isFlipped {
            frames[id] = rect
        } else {
            frames[id] = CGRect(
                x: rect.minX,
                y: contentView.bounds.height - rect.maxY,
                width: rect.width,
                height: rect.height
            )
        }
    }
}

/// Hit-test transparent NSVisualEffectView for zero-flicker drag overlays.
final class LeafPassThroughVisualEffectView: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Flipped NSView with optional background color, rounded border, and automatic Light/Dark appearance updates.
class LeafFlippedView: NSView {
    var fillColor: NSColor? { didSet { needsDisplay = true } }
    var borderColor: NSColor? { didSet { needsDisplay = true } }
    var borderWidth: CGFloat = 0 { didSet { needsDisplay = true } }
    var cornerRadius: CGFloat = 0 { didSet { needsDisplay = true } }
    var probeID: String?
    var onLayout: (() -> Void)?

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        onLayout?()
        if let pid = probeID {
            LeafLayoutProbe.record(pid, for: self)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0 && bounds.height > 0 else { return }
        guard fillColor != nil || (borderColor != nil && borderWidth > 0) else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if cornerRadius > 0 {
                let inset = borderWidth * 0.5
                let rect = bounds.insetBy(dx: inset, dy: inset)
                guard rect.width > 0 && rect.height > 0 else { return }
                let path = LeafTactileDrawing.safeRoundedRect(rect, radius: cornerRadius)
                if let fill = fillColor {
                    ctx.addPath(path)
                    ctx.setFillColor(fill.cgColor)
                    ctx.fillPath()
                }
                if let stroke = borderColor, borderWidth > 0 {
                    ctx.addPath(path)
                    ctx.setStrokeColor(stroke.cgColor)
                    ctx.setLineWidth(borderWidth)
                    ctx.strokePath()
                }
            } else {
                if let fill = fillColor {
                    ctx.setFillColor(fill.cgColor)
                    ctx.fill(bounds)
                }
                if let stroke = borderColor, borderWidth > 0 {
                    ctx.setStrokeColor(stroke.cgColor)
                    ctx.setLineWidth(borderWidth)
                    ctx.stroke(bounds.insetBy(dx: borderWidth * 0.5, dy: borderWidth * 0.5))
                }
            }
        }
    }
}

/// Floating pill view that draws its own downward elevation shadow directly via `CGContext.setShadow`
/// (Quartz device-space negative Y = always physically downward on screen, immune to `CALayer.isGeometryFlipped`).
final class LeafFloatingPillView: NSView {
    static let shadowInset: CGFloat = 18

    var fillColor: NSColor = LeafTheme.cardBg { didSet { needsDisplay = true } }
    var borderColor: NSColor = LeafTheme.border { didSet { needsDisplay = true } }
    var borderWidth: CGFloat = 0.75 { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let pillRect = bounds.insetBy(dx: Self.shadowInset, dy: Self.shadowInset)
        guard pillRect.width > 2 && pillRect.height > 2 else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let radius = pillRect.height * 0.5
            let path = LeafTactileDrawing.safeRoundedRect(pillRect, radius: radius)

            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -4),
                blur: 10,
                color: NSColor.black.withAlphaComponent(isDark ? 0.36 : 0.14).cgColor
            )
            ctx.addPath(path)
            ctx.setFillColor(fillColor.cgColor)
            ctx.fillPath()
            ctx.restoreGState()

            if borderWidth > 0 {
                let inset = borderWidth * 0.5
                let strokeRect = pillRect.insetBy(dx: inset, dy: inset)
                let strokePath = LeafTactileDrawing.safeRoundedRect(strokeRect, radius: max(0, radius - inset))
                ctx.addPath(strokePath)
                ctx.setStrokeColor(borderColor.cgColor)
                ctx.setLineWidth(borderWidth)
                ctx.strokePath()
            }
        }
    }
}

/// Crisp 1pt hairline divider that adapts to Light/Dark mode.
final class LeafDivider: NSView {
    enum Axis { case horizontal, vertical }
    let axis: Axis
    var color: NSColor = LeafTheme.border { didSet { needsDisplay = true } }

    init(axis: Axis = .horizontal, length: CGFloat? = nil) {
        self.axis = axis
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        switch axis {
        case .horizontal:
            heightAnchor.constraint(equalToConstant: 1).isActive = true
            if let l = length { widthAnchor.constraint(equalToConstant: l).isActive = true }
        case .vertical:
            widthAnchor.constraint(equalToConstant: 1).isActive = true
            if let l = length { heightAnchor.constraint(equalToConstant: l).isActive = true }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ctx.setFillColor(color.cgColor)
            ctx.fill(bounds)
        }
    }
}

// MARK: - Tactile Drawing Helpers

enum LeafTactileDrawing {
    /// Crash-proof rounded-rect CGPath: clamps corner radius to <= min(w, h) * 0.5 and handles degenerate rects safely.
    static func safeRoundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
        guard rect.width > 0.01 && rect.height > 0.01 else {
            return CGPath(rect: .zero, transform: nil)
        }
        let maxR = min(rect.width, rect.height) * 0.5
        let r = max(0, min(radius, maxR))
        if r <= 0.01 {
            return CGPath(rect: rect, transform: nil)
        }
        return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }


    static func drawCapsuleGradient(
        in ctx: CGContext,
        rect: CGRect,
        topColor: NSColor,
        bottomColor: NSColor,
        radius: CGFloat? = nil
    ) {
        guard rect.width > 0.01 && rect.height > 0.01 else { return }
        let r = radius ?? (rect.height * 0.5)
        let path = safeRoundedRect(rect, radius: r)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let space = CGColorSpaceCreateDeviceRGB()
        if let grad = CGGradient(colorsSpace: space, colors: [topColor.cgColor, bottomColor.cgColor] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
        }
        ctx.restoreGState()
    }

    static func drawTactileSurface(
        in ctx: CGContext,
        rect: CGRect,
        tone: LeafButtonTone,
        pressed: Bool,
        hovered: Bool,
        hoverAmount: CGFloat? = nil,
        pressAmount: CGFloat? = nil,
        radius: CGFloat? = nil
    ) {
        guard rect.width > 1 && rect.height > 1 else { return }
        let r = radius ?? (rect.height * 0.5)
        let pAmt = pressAmount ?? (pressed ? 1.0 : 0.0)
        let hAmt = hoverAmount ?? (hovered ? 1.0 : 0.0)

        let restTop: NSColor
        let restBot: NSColor
        let pressTop: NSColor
        let pressBot: NSColor
        let borderCol: NSColor

        switch tone {
        case .secondary, .icon:
            restTop = LeafTheme.btnRestTop; restBot = LeafTheme.btnRestBot
            pressTop = LeafTheme.btnPressTop; pressBot = LeafTheme.btnPressBot
            borderCol = LeafTheme.border
        case .active:
            restTop = LeafTheme.btnRestTop; restBot = LeafTheme.btnRestBot
            pressTop = LeafTheme.btnPressTop; pressBot = LeafTheme.btnPressBot
            borderCol = LeafTheme.accent.withAlphaComponent(0.65)
        case .prominent:
            restTop = LeafTheme.accentTop; restBot = LeafTheme.accentBot
            pressTop = LeafTheme.accentPressTop; pressBot = LeafTheme.accentPressBot
            borderCol = LeafTheme.accentBot
        case .danger:
            restTop = LeafTheme.dangerTop; restBot = LeafTheme.dangerBot
            pressTop = LeafTheme.dangerBot; pressBot = LeafTheme.dangerBot
            borderCol = LeafTheme.dangerBot
        }

        let topCol = LeafTheme.blend(restTop, pressTop, t: pAmt)
        let botCol = LeafTheme.blend(restBot, pressBot, t: pAmt)

        drawCapsuleGradient(in: ctx, rect: rect, topColor: topCol, bottomColor: botCol, radius: r)

        if tone == .active {
            let path = safeRoundedRect(rect, radius: r)
            ctx.addPath(path)
            ctx.setFillColor(LeafTheme.accentSoft.cgColor)
            ctx.fillPath()
        }

        let effectiveHover = hAmt * (1.0 - pAmt)
        if effectiveHover > 0.01 {
            let path = safeRoundedRect(rect, radius: r)
            ctx.addPath(path)
            let hoverAlpha: CGFloat = ((tone == .prominent || tone == .danger) ? 0.085 : 0.04) * effectiveHover
            let hoverTint: NSColor = (tone == .prominent || tone == .danger) ? .white : LeafTheme.textPrimary
            ctx.setFillColor(hoverTint.withAlphaComponent(hoverAlpha).cgColor)
            ctx.fillPath()
        }

        // Top specular rim / pressed inner shadow
        let innerRect = rect.insetBy(dx: 0.75, dy: 0.75)
        let innerR = max(0, r - 0.75)
        let innerPath = safeRoundedRect(innerRect, radius: innerR)
        ctx.saveGState()
        ctx.addPath(innerPath)
        ctx.setLineWidth(0.9 + 0.25 * pAmt)
        let restSpec = (tone == .prominent || tone == .danger)
            ? NSColor.white.withAlphaComponent(0.24)
            : LeafTheme.topSpecular
        let rimColor = LeafTheme.blend(restSpec, LeafTheme.pressInnerEdge, t: pAmt)
        ctx.setStrokeColor(rimColor.cgColor)
        ctx.strokePath()
        ctx.restoreGState()

        // Outer hairline border
        let strokeRect = rect.insetBy(dx: 0.375, dy: 0.375)
        let strokeR = max(0, r - 0.375)
        let strokePath = safeRoundedRect(strokeRect, radius: strokeR)
        ctx.addPath(strokePath)
        ctx.setStrokeColor(borderCol.cgColor)
        ctx.setLineWidth(0.75)
        ctx.strokePath()
    }
}

enum LeafButtonTone: Equatable {
    case secondary
    case active
    case prominent
    case danger
    case icon
}

// MARK: - LeafTactileButton (Smooth Hover/Press Animation, Zero Click Jitter)

final class LeafTactileButton: NSControl {
    var titleText: String = "" {
        didSet {
            guard titleText != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var systemImageName: String? = nil {
        didSet {
            guard systemImageName != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var trailingSymbolName: String? = nil {
        didSet {
            guard trailingSymbolName != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var tone: LeafButtonTone = .secondary {
        didSet {
            guard tone != oldValue else { return }
            needsDisplay = true
        }
    }
    var controlHeight: CGFloat = LeafMetrics.controlHeightRegular {
        didSet {
            guard controlHeight != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var horizontalPadding: CGFloat = 11 {
        didSet {
            guard horizontalPadding != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var fontSize: CGFloat = LeafMetrics.fontCaption {
        didSet {
            guard fontSize != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var fontWeight: NSFont.Weight = .medium {
        didSet {
            guard fontWeight != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var monospacedDigits: Bool = false {
        didSet {
            guard monospacedDigits != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var fixedWidth: CGFloat? = nil {
        didSet {
            guard fixedWidth != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var cornerRadiusOverride: CGFloat? = nil {
        didSet {
            guard cornerRadiusOverride != oldValue else { return }
            needsDisplay = true
        }
    }
    var probeID: String?
    var onClick: (() -> Void)?

    private var _enabled = true
    override var isEnabled: Bool {
        get { _enabled }
        set {
            guard _enabled != newValue else { return }
            _enabled = newValue
            if !newValue {
                isHovered = false
                isPressed = false
                hoverLevel = 0
                pressLevel = 0
            }
            needsDisplay = true
        }
    }

    private var isHovered = false
    private var isPressed = false
    private var hoverLevel: CGFloat = 0
    private var pressLevel: CGFloat = 0
    private let hoverAnim = LeafFloatAnimator()
    private let pressAnim = LeafFloatAnimator()
    private var trackingAreaRef: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(
        title: String = "",
        systemImage: String? = nil,
        tone: LeafButtonTone = .secondary,
        height: CGFloat = LeafMetrics.controlHeightRegular,
        horizontalPadding: CGFloat = 11,
        onClick: (() -> Void)? = nil
    ) {
        self.titleText = title
        self.systemImageName = systemImage
        self.tone = tone
        self.controlHeight = height
        self.horizontalPadding = horizontalPadding
        self.onClick = onClick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        if tone == .prominent || tone == .danger {
            self.fontWeight = .semibold
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        if let pid = probeID {
            LeafLayoutProbe.record(pid, for: self)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingAreaRef { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingAreaRef = t
    }

    override var intrinsicContentSize: NSSize {
        if let fw = fixedWidth {
            return NSSize(width: fw, height: controlHeight)
        }
        if tone == .icon && titleText.isEmpty {
            return NSSize(width: max(controlHeight, LeafMetrics.iconHitSize), height: controlHeight)
        }
        var w: CGFloat = horizontalPadding * 2
        if let sym = systemImageName, let img = LeafTheme.symbolImage(sym, pointSize: fontSize, weight: fontWeight) {
            w += img.size.width
            if !titleText.isEmpty { w += 5 }
        }
        if !titleText.isEmpty {
            let font = monospacedDigits
                ? NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: fontWeight)
                : NSFont.systemFont(ofSize: fontSize, weight: fontWeight)
            let tw = ceil((titleText as NSString).size(withAttributes: [.font: font]).width)
            w += tw
        }
        if let tsym = trailingSymbolName, let img = LeafTheme.symbolImage(tsym, pointSize: fontSize - 2, weight: .semibold) {
            w += 5 + img.size.width
        }
        return NSSize(width: max(controlHeight, w), height: controlHeight)
    }

    private func animateHover(to target: CGFloat) {
        hoverAnim.animate(from: hoverLevel, to: target, duration: 0.12) { [weak self] v in
            self?.hoverLevel = v
            self?.needsDisplay = true
        }
    }

    private func animatePress(to target: CGFloat) {
        pressAnim.animate(from: pressLevel, to: target, duration: 0.08) { [weak self] v in
            self?.pressLevel = v
            self?.needsDisplay = true
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        isHovered = true
        animateHover(to: 1.0)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        animateHover(to: 0.0)
        animatePress(to: 0.0)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        animatePress(to: 1.0)
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        animatePress(to: 0.0)
        if inside {
            onClick?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 1 && bounds.height > 1 else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let disabledAlpha: CGFloat = 0.42
            ctx.saveGState()
            if !isEnabled { ctx.setAlpha(disabledAlpha) }
            LeafTactileDrawing.drawTactileSurface(
                in: ctx,
                rect: bounds,
                tone: tone,
                pressed: isPressed,
                hovered: isHovered,
                hoverAmount: hoverLevel,
                pressAmount: pressLevel,
                radius: cornerRadiusOverride
            )
            ctx.restoreGState()

            let baseFg: NSColor
            switch tone {
            case .prominent, .danger: baseFg = .white
            case .active: baseFg = LeafTheme.accent
            case .secondary, .icon: baseFg = LeafTheme.textPrimary
            }
            let fgColor = isEnabled ? baseFg : baseFg.withAlphaComponent(disabledAlpha)
            let trailColor = isEnabled ? baseFg.withAlphaComponent(0.75) : baseFg.withAlphaComponent(disabledAlpha * 0.75)

            let font = monospacedDigits
                ? NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: fontWeight)
                : NSFont.systemFont(ofSize: fontSize, weight: fontWeight)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fgColor]
            let titleSize = titleText.isEmpty ? .zero : (titleText as NSString).size(withAttributes: attrs)

            let leadImg = systemImageName.flatMap { LeafTheme.symbolImage($0, pointSize: fontSize, weight: fontWeight) }
            let trailImg = trailingSymbolName.flatMap { LeafTheme.symbolImage($0, pointSize: max(9, fontSize - 2), weight: .semibold) }
            let leadTinted = leadImg.map { Self.tintedImage($0, color: fgColor) }
            let trailTinted = trailImg.map { Self.tintedImage($0, color: trailColor) }

            var contentW: CGFloat = 0
            if let lt = leadTinted { contentW += lt.size.width + (titleText.isEmpty ? 0 : 5) }
            contentW += titleSize.width
            if let tt = trailTinted { contentW += (contentW > 0 ? 5 : 0) + tt.size.width }

            var curX = (bounds.width - contentW) * 0.5

            if let lt = leadTinted {
                let iy = (bounds.height - lt.size.height) * 0.5
                lt.draw(in: CGRect(x: curX, y: iy, width: lt.size.width, height: lt.size.height), from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                curX += lt.size.width + (titleText.isEmpty ? 0 : 5)
            }

            if !titleText.isEmpty {
                let ty = (bounds.height - titleSize.height) * 0.5
                (titleText as NSString).draw(at: CGPoint(x: curX, y: ty), withAttributes: attrs)
                curX += titleSize.width + (trailTinted != nil ? 5 : 0)
            }

            if let tt = trailTinted {
                let iy = (bounds.height - tt.size.height) * 0.5
                tt.draw(in: CGRect(x: curX, y: iy, width: tt.size.width, height: tt.size.height), from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            }
        }
    }

    private static let tintedCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 512
        return c
    }()

    /// Tints an SF Symbol at 2x Retina scale and trims invisible typographic baseline/sidebearing padding
    /// so every icon renders optically dead-centered in buttons and connected capsules.
    static func tintedImage(_ img: NSImage, color: NSColor) -> NSImage {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        let r = Int((srgb.redComponent * 255).rounded())
        let g = Int((srgb.greenComponent * 255).rounded())
        let b = Int((srgb.blueComponent * 255).rounded())
        let a = Int((srgb.alphaComponent * 255).rounded())
        let sz = img.size
        let key = "\(ObjectIdentifier(img).hashValue)|\(Int((sz.width * 10).rounded()))x\(Int((sz.height * 10).rounded()))|\(r),\(g),\(b),\(a)" as NSString
        if let cached = tintedCache.object(forKey: key) {
            return cached
        }
        let scale: CGFloat = 2.0
        let pw = max(2, Int(ceil(sz.width * scale)) + 4)
        let ph = max(2, Int(ceil(sz.height * scale)) + 4)
        let bytesPerRow = pw * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * ph)
        let cs = CGColorSpaceCreateDeviceRGB()
        let result: NSImage = pixels.withUnsafeMutableBytes { raw -> NSImage in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(data: base, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                let fallback = NSImage(size: sz, flipped: false) { rect in
                    img.draw(in: rect)
                    srgb.setFill()
                    rect.fill(using: .sourceIn)
                    return true
                }
                fallback.isTemplate = false
                return fallback
            }
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            let drawRect = CGRect(x: 2, y: 2, width: sz.width * scale, height: sz.height * scale)
            img.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: false, hints: nil)
            srgb.setFill()
            drawRect.fill(using: .sourceIn)
            NSGraphicsContext.restoreGraphicsState()

            let buf = raw.bindMemory(to: UInt8.self)
            var minX = pw, maxX = -1, minY = ph, maxY = -1
            for y in 0..<ph {
                let rowOff = y * bytesPerRow
                for x in 0..<pw {
                    if buf[rowOff + x * 4 + 3] > 6 {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
            guard let fullCG = ctx.makeImage(), maxX >= minX, maxY >= minY else {
                return img
            }
            let cropRect = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
            if let cropped = fullCG.cropping(to: cropRect) {
                let out = NSImage(cgImage: cropped, size: NSSize(width: cropRect.width / scale, height: cropRect.height / scale))
                out.isTemplate = false
                return out
            }
            let out = NSImage(cgImage: fullCG, size: NSSize(width: CGFloat(pw) / scale, height: CGFloat(ph) / scale))
            out.isTemplate = false
            return out
        }
        tintedCache.setObject(result, forKey: key)
        return result
    }
}

// MARK: - LeafConnectedCapsuleView (Connected Capsule Button Group — Zero Layout Jitter)

struct LeafCapsuleSegmentItem {
    var title: String = ""
    var systemImage: String? = nil
    var isActive: Bool = false
    var isEnabled: Bool = true
    var fixedWidth: CGFloat? = nil
    var opticalShiftX: CGFloat = 0
    var toolTip: String? = nil
    var action: () -> Void
}

final class LeafConnectedCapsuleView: NSView {
    var items: [LeafCapsuleSegmentItem] = [] {
        didSet {
            let layoutChanged = oldValue.count != items.count || zip(oldValue, items).contains { a, b in
                a.title != b.title || a.systemImage != b.systemImage || a.fixedWidth != b.fixedWidth
            }
            if layoutChanged {
                invalidateIntrinsicContentSize()
            }
            needsDisplay = true
        }
    }
    var controlHeight: CGFloat = LeafMetrics.controlHeightRegular
    var fontSize: CGFloat = LeafMetrics.fontCaption
    var iconPointSize: CGFloat = 11.5
    var iconWeight: NSFont.Weight = .medium
    var equalWidthSegments: Bool = true
    var outerPadding: CGFloat = 12
    var innerPadding: CGFloat = 9
    var containerActive: Bool = false {
        didSet {
            guard containerActive != oldValue else { return }
            needsDisplay = true
        }
    }

    private var hoveredIndex: Int? = nil
    private var pressedIndex: Int? = nil
    private var trackingAreaRef: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(height: CGFloat = LeafMetrics.controlHeightRegular, equalWidthSegments: Bool = true) {
        self.controlHeight = height
        self.equalWidthSegments = equalWidthSegments
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingAreaRef { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingAreaRef = t
    }

    private func segmentWidths(for totalWidth: CGFloat?) -> [CGFloat] {
        guard !items.isEmpty else { return [] }
        let divCount = CGFloat(max(0, items.count - 1))
        if equalWidthSegments, let tw = totalWidth, tw > 0 {
            let w = (tw - divCount) / CGFloat(items.count)
            return Array(repeating: w, count: items.count)
        }
        let font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        var widths: [CGFloat] = []
        for (i, item) in items.enumerated() {
            if let fw = item.fixedWidth {
                widths.append(fw)
            } else {
                let lead = (i == 0) ? outerPadding : innerPadding
                let trail = (i == items.count - 1) ? outerPadding : innerPadding
                var cw: CGFloat = 0
                if let sym = item.systemImage, let img = LeafTheme.symbolImage(sym, pointSize: fontSize - 0.5, weight: .semibold) {
                    cw += img.size.width + (item.title.isEmpty ? 0 : 4)
                }
                if !item.title.isEmpty {
                    cw += ceil((item.title as NSString).size(withAttributes: [.font: font]).width)
                }
                widths.append(max(26, lead + cw + trail))
            }
        }
        if equalWidthSegments {
            let maxW = widths.max() ?? 40
            return Array(repeating: maxW, count: items.count)
        }
        return widths
    }

    private func segmentRects() -> [CGRect] {
        let ws = segmentWidths(for: bounds.width > 0 ? bounds.width : nil)
        var rects: [CGRect] = []
        var x: CGFloat = 0
        for (i, w) in ws.enumerated() {
            let rw = (i == ws.count - 1 && bounds.width > 0) ? max(0, bounds.width - x) : w
            rects.append(CGRect(x: x, y: 0, width: rw, height: bounds.height))
            x += rw + 1
        }
        return rects
    }

    func rectForSegment(at index: Int) -> CGRect {
        let rects = segmentRects()
        guard index >= 0 && index < rects.count else { return bounds }
        return rects[index]
    }

    override var intrinsicContentSize: NSSize {
        let ws = segmentWidths(for: nil)
        let totalW = ws.reduce(0, +) + CGFloat(max(0, ws.count - 1))
        return NSSize(width: totalW, height: controlHeight)
    }

    private func indexAt(_ pt: CGPoint) -> Int? {
        for (i, r) in segmentRects().enumerated() {
            if r.contains(pt) { return i }
        }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let idx = indexAt(pt)
        if hoveredIndex != idx {
            hoveredIndex = idx
            toolTip = idx.flatMap { items.indices.contains($0) ? items[$0].toolTip : nil }
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoveredIndex = nil
        pressedIndex = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let idx = indexAt(pt), items.indices.contains(idx), items[idx].isEnabled {
            pressedIndex = idx
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let target = pressedIndex
        pressedIndex = nil
        needsDisplay = true
        if let idx = target, indexAt(pt) == idx, items.indices.contains(idx), items[idx].isEnabled {
            items[idx].action()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 1 && bounds.height > 1 else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let r = bounds.height * 0.5
            let clipPath = LeafTactileDrawing.safeRoundedRect(bounds, radius: r)

            LeafTactileDrawing.drawTactileSurface(
                in: ctx,
                rect: bounds,
                tone: containerActive ? .active : .secondary,
                pressed: false,
                hovered: false,
                radius: r
            )

            let rects = segmentRects()
            ctx.saveGState()
            ctx.addPath(clipPath)
            ctx.clip()

            for (i, segRect) in rects.enumerated() {
                let item = items[i]
                if pressedIndex == i && item.isEnabled {
                    ctx.setFillColor(LeafTheme.textPrimary.withAlphaComponent(0.11).cgColor)
                    ctx.fill(segRect)
                } else if item.isActive {
                    ctx.setFillColor(LeafTheme.accentSoft.cgColor)
                    ctx.fill(segRect)
                } else if hoveredIndex == i && item.isEnabled {
                    ctx.setFillColor(LeafTheme.textPrimary.withAlphaComponent(0.055).cgColor)
                    ctx.fill(segRect)
                }
            }
            ctx.restoreGState()

            for (i, segRect) in rects.enumerated() {
                let item = items[i]
                if i > 0 {
                    ctx.setFillColor(LeafTheme.border.withAlphaComponent(0.75).cgColor)
                    ctx.fill(CGRect(x: segRect.minX - 1, y: floor((bounds.height - 14) * 0.5), width: 1, height: 14))
                }

                let fg: NSColor
                if !item.isEnabled {
                    fg = LeafTheme.textPrimary.withAlphaComponent(0.42)
                } else if item.isActive {
                    fg = LeafTheme.accent
                } else {
                    fg = LeafTheme.textPrimary
                }

                let weight: NSFont.Weight = item.isActive ? .semibold : .medium
                let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: weight)
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg]

                if let sym = item.systemImage, item.title.isEmpty,
                   let img = LeafTheme.symbolImage(sym, pointSize: iconPointSize, weight: iconWeight) {
                    let tinted = LeafTactileButton.tintedImage(img, color: fg)
                    let ix = segRect.midX - tinted.size.width * 0.5 + item.opticalShiftX
                    let iy = (segRect.height - tinted.size.height) * 0.5
                    tinted.draw(in: CGRect(x: ix, y: iy, width: tinted.size.width, height: tinted.size.height), from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                } else if !item.title.isEmpty {
                    let sz = (item.title as NSString).size(withAttributes: attrs)
                    let tx = segRect.midX - sz.width * 0.5 + item.opticalShiftX
                    let ty = (segRect.height - sz.height) * 0.5
                    (item.title as NSString).draw(at: CGPoint(x: tx, y: ty), withAttributes: attrs)
                }
            }
        }
    }
}

// MARK: - LeafSegmentedControl (Recessed Capsule Trough + Smooth Animated Sliding Thumb)

final class LeafSegmentedControl<T: Hashable>: NSControl {
    var options: [(String, T)] {
        didSet {
            guard !options.elementsEqual(oldValue, by: { $0.0 == $1.0 && $0.1 == $1.1 }) else { return }
            thumbAnimator.stop()
            if let idx = options.firstIndex(where: { $0.1 == selectedValue }) {
                animatedIndex = CGFloat(idx)
            }
            needsDisplay = true
        }
    }
    var selectedValue: T {
        didSet {
            guard selectedValue != oldValue else { return }
            if let idx = options.firstIndex(where: { $0.1 == selectedValue }) {
                let target = CGFloat(idx)
                if window != nil && bounds.width > 4 {
                    thumbAnimator.animate(from: animatedIndex, to: target, duration: 0.20) { [weak self] v in
                        self?.animatedIndex = v
                        self?.needsDisplay = true
                    }
                } else {
                    animatedIndex = target
                    needsDisplay = true
                }
            } else {
                needsDisplay = true
            }
        }
    }
    var controlHeight: CGFloat = LeafMetrics.controlHeightRegular
    var fontSize: CGFloat = LeafMetrics.fontCaption
    var probeID: String?
    var onSelectionChange: ((T) -> Void)?

    private var _enabled = true
    override var isEnabled: Bool {
        get { _enabled }
        set {
            guard _enabled != newValue else { return }
            _enabled = newValue
            needsDisplay = true
        }
    }

    private var animatedIndex: CGFloat = 0
    private let thumbAnimator = LeafFloatAnimator()
    private var hoveredIndex: Int? = nil
    private var trackingAreaRef: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(
        options: [(String, T)],
        selection: T,
        height: CGFloat = LeafMetrics.controlHeightRegular,
        fontSize: CGFloat = LeafMetrics.fontCaption,
        onSelectionChange: ((T) -> Void)? = nil
    ) {
        self.options = options
        self.selectedValue = selection
        self.controlHeight = height
        self.fontSize = fontSize
        self.onSelectionChange = onSelectionChange
        if let idx = options.firstIndex(where: { $0.1 == selection }) {
            self.animatedIndex = CGFloat(idx)
        }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        if let pid = probeID {
            LeafLayoutProbe.record(pid, for: self)
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: controlHeight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingAreaRef { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingAreaRef = t
    }

    private func indexForPoint(_ pt: CGPoint) -> Int? {
        guard !options.isEmpty, bounds.width > 4 else { return nil }
        let inset: CGFloat = 2.5
        let segW = (bounds.width - inset * 2) / CGFloat(options.count)
        let idx = Int(floor((pt.x - inset) / max(1, segW)))
        return max(0, min(options.count - 1, idx))
    }

    override func mouseMoved(with event: NSEvent) {
        let idx = indexForPoint(convert(event.locationInWindow, from: nil))
        if hoveredIndex != idx {
            hoveredIndex = idx
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoveredIndex = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if let idx = indexForPoint(convert(event.locationInWindow, from: nil)) {
            let newVal = options[idx].1
            if newVal != selectedValue {
                selectedValue = newVal
                onSelectionChange?(newVal)
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 4 && bounds.height > 4 else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext, !options.isEmpty else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let r = bounds.height * 0.5

            let trackPath = LeafTactileDrawing.safeRoundedRect(bounds, radius: r)
            ctx.addPath(trackPath)
            ctx.setFillColor(LeafTheme.segTrackBg.cgColor)
            ctx.fillPath()

            let wellRect = bounds.insetBy(dx: 0.75, dy: 0.75)
            let wellPath = LeafTactileDrawing.safeRoundedRect(wellRect, radius: max(0, r - 0.75))
            ctx.addPath(wellPath)
            ctx.setStrokeColor(LeafTheme.wellShadow.cgColor)
            ctx.setLineWidth(1.2)
            ctx.strokePath()

            let borderRect = bounds.insetBy(dx: 0.375, dy: 0.375)
            let borderPath = LeafTactileDrawing.safeRoundedRect(borderRect, radius: max(0, r - 0.375))
            ctx.addPath(borderPath)
            ctx.setStrokeColor(LeafTheme.border.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(0.75)
            ctx.strokePath()

            let inset: CGFloat = 2.5
            let innerW = max(1, bounds.width - inset * 2)
            let segW = innerW / CGFloat(options.count)
            let thumbH = max(1, bounds.height - inset * 2)
            let thumbR = thumbH * 0.5

            let selIdx = options.firstIndex(where: { $0.1 == selectedValue }) ?? 0

            if let hi = hoveredIndex, hi != selIdx, hi < options.count {
                let hr = CGRect(x: inset + CGFloat(hi) * segW, y: inset, width: segW, height: thumbH)
                let hp = LeafTactileDrawing.safeRoundedRect(hr, radius: thumbR)
                ctx.addPath(hp)
                ctx.setFillColor(LeafTheme.textPrimary.withAlphaComponent(0.045).cgColor)
                ctx.fillPath()
            }

            // Smoothly animated elevated capsule thumb
            let clampedIdx = max(0, min(CGFloat(options.count - 1), animatedIndex))
            let thumbRect = CGRect(x: inset + clampedIdx * segW, y: inset, width: segW, height: thumbH)
            LeafTactileDrawing.drawCapsuleGradient(
                in: ctx,
                rect: thumbRect,
                topColor: LeafTheme.segThumbTop,
                bottomColor: LeafTheme.segThumbBot,
                radius: thumbR
            )

            let tSpecRect = thumbRect.insetBy(dx: 0.6, dy: 0.6)
            let tSpecPath = LeafTactileDrawing.safeRoundedRect(tSpecRect, radius: max(0, thumbR - 0.6))
            ctx.addPath(tSpecPath)
            ctx.setStrokeColor(LeafTheme.topSpecular.cgColor)
            ctx.setLineWidth(0.9)
            ctx.strokePath()

            let tBorderRect = thumbRect.insetBy(dx: 0.375, dy: 0.375)
            let tBorderPath = LeafTactileDrawing.safeRoundedRect(tBorderRect, radius: max(0, thumbR - 0.375))
            ctx.addPath(tBorderPath)
            ctx.setStrokeColor(LeafTheme.border.cgColor)
            ctx.setLineWidth(0.75)
            ctx.strokePath()

            for (i, opt) in options.enumerated() {
                let isSel = (i == selIdx)
                let fg = isSel ? LeafTheme.segSelectedTxt : (hoveredIndex == i ? LeafTheme.textPrimary : LeafTheme.textSecondary)
                let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: isSel ? .semibold : .medium)
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg]
                let sz = (opt.0 as NSString).size(withAttributes: attrs)
                let segX = inset + CGFloat(i) * segW
                let tx = segX + (segW - sz.width) * 0.5
                let ty = (bounds.height - sz.height) * 0.5
                (opt.0 as NSString).draw(at: CGPoint(x: tx, y: ty), withAttributes: attrs)
            }
        }
    }
}

// MARK: - LeafPopUpButton (Tactile Capsule Dropdown with Native NSMenu)

final class LeafPopUpButton<T: Hashable>: NSControl {
    var options: [(String, T)] { didSet { needsDisplay = true } }
    var selectedValue: T {
        didSet {
            guard selectedValue != oldValue else { return }
            needsDisplay = true
        }
    }
    var controlHeight: CGFloat = LeafMetrics.controlHeightRegular
    var onSelectionChange: ((T) -> Void)?

    private var _enabled = true
    override var isEnabled: Bool {
        get { _enabled }
        set {
            guard _enabled != newValue else { return }
            _enabled = newValue
            needsDisplay = true
        }
    }

    private var isHovered = false
    private var isPressed = false
    private var trackingAreaRef: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(
        options: [(String, T)],
        selection: T,
        height: CGFloat = LeafMetrics.controlHeightRegular,
        onSelectionChange: ((T) -> Void)? = nil
    ) {
        self.options = options
        self.selectedValue = selection
        self.controlHeight = height
        self.onSelectionChange = onSelectionChange
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: controlHeight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingAreaRef { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingAreaRef = t
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        needsDisplay = true

        let menu = NSMenu()
        menu.autoenablesItems = false
        for (idx, opt) in options.enumerated() {
            let item = NSMenuItem(title: opt.0, action: #selector(menuItemPicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = idx
            item.state = (opt.1 == selectedValue) ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 3), in: self)
        isPressed = false
        needsDisplay = true
    }

    @objc private func menuItemPicked(_ sender: NSMenuItem) {
        let idx = sender.tag
        guard idx >= 0 && idx < options.count else { return }
        let val = options[idx].1
        if val != selectedValue {
            selectedValue = val
            onSelectionChange?(val)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 1 && bounds.height > 1 else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let disabledAlpha: CGFloat = 0.42
            ctx.saveGState()
            if !isEnabled { ctx.setAlpha(disabledAlpha) }
            LeafTactileDrawing.drawTactileSurface(
                in: ctx,
                rect: bounds,
                tone: .secondary,
                pressed: isPressed,
                hovered: isHovered
            )
            ctx.restoreGState()

            let fgText = isEnabled ? LeafTheme.textPrimary : LeafTheme.textPrimary.withAlphaComponent(disabledAlpha)
            let fgChev = isEnabled ? LeafTheme.textSecondary : LeafTheme.textSecondary.withAlphaComponent(disabledAlpha)
            let title = options.first(where: { $0.1 == selectedValue })?.0 ?? ""
            let font = NSFont.systemFont(ofSize: LeafMetrics.fontCaption, weight: .medium)
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: fgText,
                .paragraphStyle: para
            ]
            let sz = (title as NSString).size(withAttributes: attrs)
            let textRect = CGRect(
                x: 11,
                y: (bounds.height - sz.height) * 0.5,
                width: max(10, bounds.width - 30),
                height: sz.height + 2
            )
            (title as NSString).draw(in: textRect, withAttributes: attrs)

            if let chev = LeafTheme.symbolImage("chevron.up.chevron.down", pointSize: 9.5, weight: .semibold) {
                let tinted = LeafTactileButton.tintedImage(chev, color: fgChev)
                let ix = round(bounds.width - 10 - tinted.size.width)
                let iy = (bounds.height - tinted.size.height) * 0.5
                tinted.draw(in: CGRect(x: ix, y: iy, width: tinted.size.width, height: tinted.size.height), from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            }
        }
    }
}

// MARK: - LeafActionMenuButton

struct LeafMenuOption {
    let title: String
    var systemImage: String? = nil
    var isDisabled: Bool = false
    let action: () -> Void
}

private final class LeafMenuActionBox: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) {
        self.action = action
    }
}

final class LeafActionMenuButton: NSControl {
    var titleText: String
    var systemImageName: String?
    var optionsProvider: () -> [LeafMenuOption]
    var controlHeight: CGFloat = LeafMetrics.controlHeightRegular
    var horizontalPadding: CGFloat = 10

    private var _enabled = true
    override var isEnabled: Bool {
        get { _enabled }
        set {
            guard _enabled != newValue else { return }
            _enabled = newValue
            needsDisplay = true
        }
    }

    private var isHovered = false
    private var isPressed = false
    private var trackingAreaRef: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(
        title: String,
        systemImage: String? = nil,
        height: CGFloat = LeafMetrics.controlHeightRegular,
        horizontalPadding: CGFloat = 10,
        options: @escaping () -> [LeafMenuOption]
    ) {
        self.titleText = title
        self.systemImageName = systemImage
        self.controlHeight = height
        self.horizontalPadding = horizontalPadding
        self.optionsProvider = options
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingAreaRef { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingAreaRef = t
    }

    override var intrinsicContentSize: NSSize {
        let font = NSFont.systemFont(ofSize: LeafMetrics.fontCaption, weight: .medium)
        var w = horizontalPadding * 2
        if let sym = systemImageName, let img = LeafTheme.symbolImage(sym, pointSize: LeafMetrics.fontCaption, weight: .medium) {
            let trimmed = LeafTactileButton.tintedImage(img, color: LeafTheme.textPrimary)
            w += ceil(trimmed.size.width) + 5
        }
        w += ceil((titleText as NSString).size(withAttributes: [.font: font]).width)
        let chevW: CGFloat = LeafTheme.symbolImage("chevron.down", pointSize: 8.5, weight: .semibold)
            .map { ceil(LeafTactileButton.tintedImage($0, color: LeafTheme.textSecondary).size.width) } ?? 8
        w += 6 + chevW
        return NSSize(width: w, height: controlHeight)
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        needsDisplay = true
        let opts = optionsProvider()
        let menu = NSMenu()
        menu.autoenablesItems = false
        for opt in opts {
            let item = NSMenuItem(title: opt.title, action: #selector(pickMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = LeafMenuActionBox(opt.action)
            item.isEnabled = !opt.isDisabled
            if let sym = opt.systemImage {
                item.image = LeafTheme.symbolImage(sym, pointSize: 12, weight: .medium)
            }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 3), in: self)
        isPressed = false
        needsDisplay = true
    }

    @objc private func pickMenu(_ sender: NSMenuItem) {
        (sender.representedObject as? LeafMenuActionBox)?.action()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 1 && bounds.height > 1 else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let disabledAlpha: CGFloat = 0.42
            ctx.saveGState()
            if !isEnabled { ctx.setAlpha(disabledAlpha) }
            LeafTactileDrawing.drawTactileSurface(in: ctx, rect: bounds, tone: .secondary, pressed: isPressed, hovered: isHovered)
            ctx.restoreGState()

            let fgMain = isEnabled ? LeafTheme.textPrimary : LeafTheme.textPrimary.withAlphaComponent(disabledAlpha)
            let fgChev = isEnabled ? LeafTheme.textSecondary : LeafTheme.textSecondary.withAlphaComponent(disabledAlpha)
            let font = NSFont.systemFont(ofSize: LeafMetrics.fontCaption, weight: .medium)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fgMain]
            let titleSz = (titleText as NSString).size(withAttributes: attrs)
            let leadImg = systemImageName.flatMap { LeafTheme.symbolImage($0, pointSize: LeafMetrics.fontCaption, weight: .medium) }
            let chev = LeafTheme.symbolImage("chevron.down", pointSize: 8.5, weight: .semibold)

            var curX = horizontalPadding
            if let li = leadImg {
                let tinted = LeafTactileButton.tintedImage(li, color: fgMain)
                let iy = (bounds.height - tinted.size.height) * 0.5
                tinted.draw(in: CGRect(x: curX, y: iy, width: tinted.size.width, height: tinted.size.height), from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                curX += tinted.size.width + 5
            }
            let ty = (bounds.height - titleSz.height) * 0.5
            (titleText as NSString).draw(at: CGPoint(x: curX, y: ty), withAttributes: attrs)
            if let ch = chev {
                let tinted = LeafTactileButton.tintedImage(ch, color: fgChev)
                let ix = round(bounds.width - horizontalPadding - tinted.size.width)
                let iy = (bounds.height - tinted.size.height) * 0.5
                tinted.draw(in: CGRect(x: ix, y: iy, width: tinted.size.width, height: tinted.size.height), from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            }
        }
    }
}

// MARK: - LeafSwitch (Tactile Capsule Toggle with Smooth Knob & Track Animation)

final class LeafSwitch: NSControl {
    var isOn: Bool = false {
        didSet {
            guard isOn != oldValue else { return }
            let target: CGFloat = isOn ? 1.0 : 0.0
            if window != nil && bounds.width > 4 {
                knobAnimator.animate(from: knobProgress, to: target, duration: 0.18) { [weak self] v in
                    self?.knobProgress = v
                    self?.needsDisplay = true
                }
            } else {
                knobProgress = target
                needsDisplay = true
            }
        }
    }
    var compact: Bool = true
    var onToggle: ((Bool) -> Void)?

    private var _enabled = true
    override var isEnabled: Bool {
        get { _enabled }
        set {
            guard _enabled != newValue else { return }
            _enabled = newValue
            needsDisplay = true
        }
    }

    private var knobProgress: CGFloat = 0
    private let knobAnimator = LeafFloatAnimator()
    override var isFlipped: Bool { true }

    init(isOn: Bool = false, compact: Bool = true, onToggle: ((Bool) -> Void)? = nil) {
        self.isOn = isOn
        self.knobProgress = isOn ? 1.0 : 0.0
        self.compact = compact
        self.onToggle = onToggle
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        compact ? NSSize(width: 32, height: 18) : NSSize(width: 36, height: 20)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isOn.toggle()
        onToggle?(isOn)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 4 && bounds.height > 4 else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ctx.saveGState()
            if !isEnabled { ctx.setAlpha(0.45) }

            let w = bounds.width
            let h = bounds.height
            let r = h * 0.5
            let t = max(0, min(1, knobProgress))

            let trackFill = LeafTheme.blend(LeafTheme.segTrackBg, LeafTheme.accentFill, t: t)
            let trackBorder = LeafTheme.blend(LeafTheme.border, LeafTheme.accentBot, t: t)

            let trackPath = LeafTactileDrawing.safeRoundedRect(bounds, radius: r)
            ctx.addPath(trackPath)
            ctx.setFillColor(trackFill.cgColor)
            ctx.fillPath()

            let borderRect = bounds.insetBy(dx: 0.375, dy: 0.375)
            let borderPath = LeafTactileDrawing.safeRoundedRect(borderRect, radius: max(0, r - 0.375))
            ctx.addPath(borderPath)
            ctx.setStrokeColor(trackBorder.cgColor)
            ctx.setLineWidth(0.75)
            ctx.strokePath()

            let pad: CGFloat = 2.0
            let knobD = h - pad * 2
            let minX = pad
            let maxX = w - pad - knobD
            let knobX = minX + (maxX - minX) * t
            let knobRect = CGRect(x: knobX, y: pad, width: knobD, height: knobD)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -0.75), blur: 1.5, color: NSColor.black.withAlphaComponent(0.18).cgColor)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: knobRect)
            ctx.restoreGState()

            ctx.restoreGState()
        }
    }
}

// MARK: - LeafSlider & LeafSliderRow (Crash-Proof Rounded Track + Smooth Knob Feedback)

final class LeafSlider: NSControl {
    var minValue: Double = 0
    var maxValue: Double = 1
    var step: Double = 0.01
    var defaultValue: Double? = nil
    var doubleValueState: Double = 0 {
        didSet {
            guard abs(doubleValueState - oldValue) > 1e-6 else { return }
            needsDisplay = true
        }
    }
    var onValueChanged: ((Double) -> Void)?
    var onCommit: (() -> Void)?

    private var _enabled = true
    override var isEnabled: Bool {
        get { _enabled }
        set {
            guard _enabled != newValue else { return }
            _enabled = newValue
            needsDisplay = true
        }
    }

    private var isDragging = false
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?
    override var isFlipped: Bool { true }

    init(min: Double, max: Double, step: Double, value: Double, defaultValue: Double? = nil) {
        self.minValue = min
        self.maxValue = max
        self.step = step
        self.doubleValueState = value
        self.defaultValue = defaultValue
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 16)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingAreaRef { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingAreaRef = t
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; needsDisplay = true }

    private func valueForPoint(_ pt: CGPoint) -> Double {
        let knobR: CGFloat = 7.0
        let trackW = max(1, bounds.width - knobR * 2)
        let ratio = max(0, min(1, Double((pt.x - knobR) / trackW)))
        var raw = minValue + ratio * (maxValue - minValue)
        if step > 0 {
            raw = (raw / step).rounded() * step
        }
        return max(minValue, min(maxValue, raw))
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if event.clickCount == 2, let def = defaultValue {
            doubleValueState = def
            onValueChanged?(def)
            onCommit?()
            return
        }
        isDragging = true
        let v = valueForPoint(convert(event.locationInWindow, from: nil))
        if abs(v - doubleValueState) > 1e-6 {
            doubleValueState = v
            onValueChanged?(v)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, isDragging else { return }
        let v = valueForPoint(convert(event.locationInWindow, from: nil))
        if abs(v - doubleValueState) > 1e-6 {
            doubleValueState = v
            onValueChanged?(v)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        needsDisplay = true
        onCommit?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 16 && bounds.height > 4 else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ctx.saveGState()
            if !isEnabled { ctx.setAlpha(0.45) }

            let knobR: CGFloat = isDragging ? 7.0 : 6.5
            let trackH: CGFloat = 4.0
            let trackY = floor((bounds.height - trackH) * 0.5)
            let trackRect = CGRect(x: 7.0, y: trackY, width: max(1, bounds.width - 14.0), height: trackH)
            let ratio = maxValue > minValue ? CGFloat(max(0, min(1, (doubleValueState - minValue) / (maxValue - minValue)))) : 0

            // Track background (crash-proof rounded rect)
            let trackPath = LeafTactileDrawing.safeRoundedRect(trackRect, radius: 2)
            ctx.addPath(trackPath)
            ctx.setFillColor(LeafTheme.segTrackBg.cgColor)
            ctx.fillPath()
            ctx.addPath(trackPath)
            ctx.setStrokeColor(LeafTheme.border.withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(0.5)
            ctx.strokePath()

            // Active fill (crash-proof rounded rect — handles fillW in 0..<4 safely!)
            let fillW = trackRect.width * ratio
            if fillW > 0.5 {
                let fillRect = CGRect(x: trackRect.minX, y: trackRect.minY, width: fillW, height: trackH)
                let fillPath = LeafTactileDrawing.safeRoundedRect(fillRect, radius: 2)
                ctx.addPath(fillPath)
                ctx.setFillColor(LeafTheme.accent.cgColor)
                ctx.fillPath()
            }

            // Tactile knob
            let cx = trackRect.minX + fillW
            let cy = bounds.height * 0.5
            let knobRect = CGRect(x: cx - knobR, y: cy - knobR, width: knobR * 2, height: knobR * 2)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: isDragging ? 3 : 2, color: NSColor.black.withAlphaComponent(isDragging ? 0.28 : 0.20).cgColor)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: knobRect)
            ctx.restoreGState()

            ctx.setStrokeColor(((isDragging || isHovered) ? LeafTheme.accent : LeafTheme.border).cgColor)
            ctx.setLineWidth(isDragging ? 1.1 : 0.75)
            ctx.strokeEllipse(in: knobRect)

            ctx.restoreGState()
        }
    }
}

final class LeafSliderRow: LeafFlippedView {
    let titleLabel: NSTextField
    let valueLabel: NSTextField
    let slider: LeafSlider
    var defaultValue: Double?

    init(
        title: String,
        valueText: String,
        min: Double,
        max: Double,
        step: Double,
        value: Double,
        defaultValue: Double? = nil,
        labelWidth: CGFloat? = 66,
        valueWidth: CGFloat = 42,
        fontSize: CGFloat = LeafMetrics.fontCaption,
        onValueChanged: @escaping (Double) -> Void,
        onCommit: @escaping () -> Void
    ) {
        self.titleLabel = LeafTheme.makeLabel(title, size: fontSize, weight: .regular, color: LeafTheme.textSecondary)
        self.valueLabel = LeafTheme.makeLabel(valueText, size: fontSize, weight: .medium, color: LeafTheme.textPrimary, monospacedDigits: true, alignment: .right)
        self.slider = LeafSlider(min: min, max: max, step: step, value: value, defaultValue: defaultValue)
        self.defaultValue = defaultValue
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        slider.onValueChanged = onValueChanged
        slider.onCommit = onCommit
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        if let lw = labelWidth {
            titleLabel.widthAnchor.constraint(equalToConstant: lw).isActive = true
        } else {
            titleLabel.setContentHuggingPriority(.required, for: .horizontal)
            titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        valueLabel.widthAnchor.constraint(equalToConstant: valueWidth).isActive = true

        let row = NSStackView(views: [titleLabel, slider, valueLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 24)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(value: Double, text: String) {
        slider.doubleValueState = value
        if valueLabel.stringValue != text {
            valueLabel.stringValue = text
        }
    }
}

final class LeafToggleRow: LeafFlippedView {
    let titleLabel: NSTextField
    let toggleSwitch: LeafSwitch

    init(title: String, isOn: Bool = false, compact: Bool = true, fontSize: CGFloat = LeafMetrics.fontCaption, onToggle: @escaping (Bool) -> Void) {
        self.titleLabel = LeafTheme.makeLabel(title, size: fontSize, weight: .regular, color: LeafTheme.textPrimary)
        self.toggleSwitch = LeafSwitch(isOn: isOn, compact: compact, onToggle: onToggle)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [titleLabel, NSView(), toggleSwitch])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 22)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - LeafTextFieldView (Rounded Native TextField with Invalid Border & Optional Clear Button)

final class LeafTextFieldView: LeafFlippedView, NSTextFieldDelegate {
    let textField = NSTextField()
    private let clearBtn = NSButton()
    var showsClearButton: Bool = false { didSet { updateClearVisibility() } }
    var isInvalid: Bool = false {
        didSet {
            guard isInvalid != oldValue else { return }
            needsDisplay = true
        }
    }
    var controlHeight: CGFloat = LeafMetrics.controlHeightRegular
    var onTextChanged: ((String) -> Void)?
    var onSubmit: ((String) -> Void)?
    private var trailingConstraint: NSLayoutConstraint?

    var text: String {
        get { textField.stringValue }
        set {
            if textField.stringValue != newValue {
                textField.stringValue = newValue
                updateClearVisibility()
            }
        }
    }

    init(
        placeholder: String,
        text: String = "",
        height: CGFloat = LeafMetrics.controlHeightRegular,
        showsClearButton: Bool = false
    ) {
        self.controlHeight = height
        self.showsClearButton = showsClearButton
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        cornerRadius = height * 0.5
        borderWidth = 0.75

        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = NSFont.monospacedDigitSystemFont(ofSize: LeafMetrics.fontCaption, weight: .regular)
        textField.textColor = LeafTheme.textPrimary
        textField.placeholderString = placeholder
        textField.stringValue = text
        textField.usesSingleLineMode = true
        textField.cell?.isScrollable = true
        textField.cell?.wraps = false
        textField.delegate = self
        textField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textField)

        clearBtn.isBordered = false
        clearBtn.image = LeafTheme.symbolImage("xmark.circle.fill", pointSize: 11.5, weight: .regular)
        clearBtn.contentTintColor = LeafTheme.textTertiary
        clearBtn.target = self
        clearBtn.action = #selector(clearTapped)
        clearBtn.translatesAutoresizingMaskIntoConstraints = false
        addSubview(clearBtn)

        let tc = textField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11)
        self.trailingConstraint = tc

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            textField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            tc,
            textField.centerYAnchor.constraint(equalTo: centerYAnchor),
            clearBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            clearBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            clearBtn.widthAnchor.constraint(equalToConstant: 16),
            clearBtn.heightAnchor.constraint(equalToConstant: 16)
        ])
        updateClearVisibility()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateClearVisibility() {
        let show = showsClearButton && !textField.stringValue.isEmpty
        clearBtn.isHidden = !show
        trailingConstraint?.constant = show ? -25 : -11
    }

    @objc private func clearTapped() {
        textField.stringValue = ""
        updateClearVisibility()
        onTextChanged?("")
    }

    func controlTextDidChange(_ obj: Notification) {
        updateClearVisibility()
        onTextChanged?(textField.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            onSubmit?(textField.stringValue)
            return true
        }
        return false
    }

    override func draw(_ dirtyRect: NSRect) {
        fillColor = LeafTheme.fieldBg
        borderColor = isInvalid ? LeafTheme.danger : LeafTheme.border
        super.draw(dirtyRect)
    }
}

// MARK: - LeafMomentaryCompareButton (Hover or Press to Compare Original, Zero Width Drift)

final class LeafMomentaryCompareButton: NSControl {
    var titleText: String = L10n.t("对比原图", "Compare")
    var systemImageName: String = "circle.lefthalf.filled"
    var isComparing: Bool = false {
        didSet {
            guard isComparing != oldValue else { return }
            needsDisplay = true
        }
    }
    var probeID: String?
    var onCompareChange: ((Bool) -> Void)?

    private var _enabled = true
    override var isEnabled: Bool {
        get { _enabled }
        set {
            guard _enabled != newValue else { return }
            _enabled = newValue
            needsDisplay = true
        }
    }

    private var isHovered = false
    private var isPressed = false
    private var trackingAreaRef: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(onCompareChange: @escaping (Bool) -> Void) {
        self.onCompareChange = onCompareChange
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        if let pid = probeID {
            LeafLayoutProbe.record(pid, for: self)
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: L10n.isChinese ? 96 : 100, height: LeafMetrics.controlHeightRegular)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingAreaRef { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingAreaRef = t
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        isHovered = true
        onCompareChange?(true)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        if !isPressed {
            onCompareChange?(false)
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        onCompareChange?(true)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        isPressed = false
        if !isHovered {
            onCompareChange?(false)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 1 && bounds.height > 1 else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let disabledAlpha: CGFloat = 0.42
            let active = isComparing || isHovered || isPressed
            ctx.saveGState()
            if !isEnabled { ctx.setAlpha(disabledAlpha) }
            LeafTactileDrawing.drawTactileSurface(
                in: ctx,
                rect: bounds,
                tone: active ? .active : .secondary,
                pressed: isPressed,
                hovered: isHovered
            )
            ctx.restoreGState()

            let baseFg = active ? LeafTheme.accent : LeafTheme.textPrimary
            let fg = isEnabled ? baseFg : baseFg.withAlphaComponent(disabledAlpha)
            let font = NSFont.systemFont(ofSize: LeafMetrics.fontCaption, weight: .medium)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg]
            let titleSz = (titleText as NSString).size(withAttributes: attrs)
            let img = LeafTheme.symbolImage(systemImageName, pointSize: 12, weight: .medium)
            let tinted = img.map { LeafTactileButton.tintedImage($0, color: fg) }
            let totalW = (tinted?.size.width ?? 0) + (tinted != nil ? 5 : 0) + titleSz.width
            var curX = (bounds.width - totalW) * 0.5
            if let t = tinted {
                let iy = (bounds.height - t.size.height) * 0.5
                t.draw(in: CGRect(x: curX, y: iy, width: t.size.width, height: t.size.height), from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                curX += t.size.width + 5
            }
            let ty = (bounds.height - titleSz.height) * 0.5
            (titleText as NSString).draw(at: CGPoint(x: curX, y: ty), withAttributes: attrs)
        }
    }
}

// MARK: - LeafCardView (AtelierCard Pure AppKit Equivalent)

final class LeafCardView: LeafFlippedView {
    let headerStack = NSStackView()
    let contentStack = NSStackView()
    let trailingContainer = NSStackView()

    init(title: String? = nil, badge: String? = nil, spacing: CGFloat = 8) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        cornerRadius = LeafMetrics.radiusCard
        borderWidth = 0.75

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = spacing
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        let outerStack = NSStackView()
        outerStack.orientation = .vertical
        outerStack.alignment = .leading
        outerStack.spacing = 9
        outerStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(outerStack)

        if let title {
            headerStack.orientation = .horizontal
            headerStack.alignment = .centerY
            headerStack.spacing = 6
            headerStack.translatesAutoresizingMaskIntoConstraints = false

            if let badge {
                let bView = LeafFlippedView()
                bView.translatesAutoresizingMaskIntoConstraints = false
                bView.cornerRadius = 5
                bView.fillColor = LeafTheme.accentSoft
                let bLbl = LeafTheme.makeLabel(badge, size: LeafMetrics.fontMicro, weight: .semibold, color: LeafTheme.accent, monospacedDigits: true)
                bView.addSubview(bLbl)
                NSLayoutConstraint.activate([
                    bLbl.leadingAnchor.constraint(equalTo: bView.leadingAnchor, constant: 6),
                    bLbl.trailingAnchor.constraint(equalTo: bView.trailingAnchor, constant: -6),
                    bLbl.topAnchor.constraint(equalTo: bView.topAnchor, constant: 2),
                    bLbl.bottomAnchor.constraint(equalTo: bView.bottomAnchor, constant: -2)
                ])
                headerStack.addArrangedSubview(bView)
            }

            let titleLbl = LeafTheme.makeLabel(title, size: LeafMetrics.fontBody, weight: .semibold, color: LeafTheme.textPrimary)
            headerStack.addArrangedSubview(titleLbl)

            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            headerStack.addArrangedSubview(spacer)

            trailingContainer.orientation = .horizontal
            trailingContainer.alignment = .centerY
            trailingContainer.spacing = 4
            headerStack.addArrangedSubview(trailingContainer)

            outerStack.addArrangedSubview(headerStack)
            headerStack.widthAnchor.constraint(equalTo: outerStack.widthAnchor).isActive = true
        }

        outerStack.addArrangedSubview(contentStack)

        NSLayoutConstraint.activate([
            outerStack.topAnchor.constraint(equalTo: topAnchor, constant: LeafMetrics.cardPadding),
            outerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: LeafMetrics.cardPadding),
            outerStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -LeafMetrics.cardPadding),
            outerStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -LeafMetrics.cardPadding),
            contentStack.widthAnchor.constraint(equalTo: outerStack.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func addContentRow(_ view: NSView, fullWidth: Bool = true) {
        contentStack.addArrangedSubview(view)
        if fullWidth {
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        fillColor = LeafTheme.cardBg
        borderColor = LeafTheme.border
        super.draw(dirtyRect)
    }
}

// MARK: - LeafProgressBar & LeafCheckeredView

final class LeafProgressBar: NSView {
    var progress: Double = 0 {
        didSet {
            guard abs(progress - oldValue) > 0.0005 else { return }
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 5).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 1 && bounds.height > 1 else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let r = bounds.height * 0.5
            let bgPath = LeafTactileDrawing.safeRoundedRect(bounds, radius: r)
            ctx.addPath(bgPath)
            ctx.setFillColor(LeafTheme.segTrackBg.cgColor)
            ctx.fillPath()

            let clamped = CGFloat(max(0, min(1, progress)))
            if clamped > 0.005 {
                let fillW = max(bounds.height, bounds.width * clamped)
                let fPath = LeafTactileDrawing.safeRoundedRect(CGRect(x: 0, y: 0, width: fillW, height: bounds.height), radius: r)
                ctx.addPath(fPath)
                ctx.setFillColor(LeafTheme.accent.cgColor)
                ctx.fillPath()
            }
        }
    }
}

final class LeafCheckeredView: NSView {
    override var isFlipped: Bool { true }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c1 = (isDark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.94, alpha: 1)).cgColor
            let c2 = (isDark ? NSColor(white: 0.21, alpha: 1) : NSColor(white: 0.88, alpha: 1)).cgColor
            let step: CGFloat = 10
            var row = 0
            var y: CGFloat = 0
            while y < bounds.height {
                var col = 0
                var x: CGFloat = 0
                while x < bounds.width {
                    ctx.setFillColor(((row + col) % 2 == 0) ? c1 : c2)
                    ctx.fill(CGRect(x: x, y: y, width: step, height: step))
                    x += step
                    col += 1
                }
                y += step
                row += 1
            }
        }
    }
}

// MARK: - LeafEmptyStateView (Unified Empty State Component across All 4 Workspaces)

final class LeafEmptyStateView: LeafFlippedView {
    enum Style {
        case regular
        case compact
    }

    let style: Style
    let actionButton: LeafTactileButton

    private let contentStack = NSStackView()
    private let iconWell = LeafFlippedView()
    private let symbolView = NSImageView()
    private let customImageView = NSImageView()
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let subtitleLabel = NSTextField(wrappingLabelWithString: "")

    private var currentTitle: String = ""
    private var currentSubtitle: String = ""
    private var currentSymbolName: String?
    private var usesCustomImage: Bool = false

    init(
        style: Style = .regular,
        symbolName: String? = nil,
        customImage: NSImage? = nil,
        title: String = "",
        subtitle: String = "",
        actionTitle: String? = nil,
        actionSymbol: String? = nil,
        actionTone: LeafButtonTone = .prominent,
        onAction: (() -> Void)? = nil
    ) {
        self.style = style
        self.actionButton = LeafTactileButton(
            title: actionTitle ?? "",
            systemImage: actionSymbol,
            tone: actionTone,
            height: style == .regular ? 32 : 28,
            horizontalPadding: style == .regular ? 16 : 12,
            onClick: onAction
        )
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let wellSize: CGFloat = (style == .regular) ? 56 : 44
        let wellRadius: CGFloat = (style == .regular) ? 16 : 13
        iconWell.translatesAutoresizingMaskIntoConstraints = false
        iconWell.cornerRadius = wellRadius
        iconWell.fillColor = LeafTheme.accentSoft
        iconWell.borderWidth = 0.75
        iconWell.borderColor = LeafTheme.accent.withAlphaComponent(0.16)

        symbolView.translatesAutoresizingMaskIntoConstraints = false
        symbolView.contentTintColor = LeafTheme.accent
        iconWell.addSubview(symbolView)

        customImageView.translatesAutoresizingMaskIntoConstraints = false
        customImageView.imageScaling = .scaleProportionallyUpOrDown
        customImageView.wantsLayer = true
        customImageView.layer?.cornerRadius = 16
        customImageView.layer?.masksToBounds = true

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.maximumNumberOfLines = 2
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.preferredMaxLayoutWidth = (style == .regular) ? 380 : 196
        titleLabel.isSelectable = false

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.maximumNumberOfLines = 0
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.preferredMaxLayoutWidth = (style == .regular) ? 380 : 196
        subtitleLabel.isSelectable = false

        contentStack.orientation = .vertical
        contentStack.alignment = .centerX
        contentStack.spacing = (style == .regular) ? 7 : 5
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        contentStack.addArrangedSubview(iconWell)
        contentStack.addArrangedSubview(customImageView)
        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(subtitleLabel)
        contentStack.addArrangedSubview(actionButton)

        let iconGap: CGFloat = (style == .regular) ? 16 : 12
        let actionGap: CGFloat = (style == .regular) ? 18 : 14
        contentStack.setCustomSpacing(iconGap, after: iconWell)
        contentStack.setCustomSpacing(iconGap, after: customImageView)
        contentStack.setCustomSpacing(actionGap, after: subtitleLabel)

        addSubview(contentStack)

        let customSize: CGFloat = (style == .regular) ? 64 : 48
        let yOffset: CGFloat = (style == .regular) ? -8 : -12
        let hPad: CGFloat = (style == .regular) ? 28 : 16

        NSLayoutConstraint.activate([
            iconWell.widthAnchor.constraint(equalToConstant: wellSize),
            iconWell.heightAnchor.constraint(equalToConstant: wellSize),
            symbolView.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            symbolView.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),

            customImageView.widthAnchor.constraint(equalToConstant: customSize),
            customImageView.heightAnchor.constraint(equalToConstant: customSize),

            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: yOffset),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: hPad),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -hPad),
            contentStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 16),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -16)
        ])

        configure(
            symbolName: symbolName,
            customImage: customImage,
            title: title,
            subtitle: subtitle,
            actionTitle: actionTitle,
            actionSymbol: actionSymbol,
            actionTone: actionTone,
            onAction: onAction
        )
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(
        symbolName: String? = nil,
        customImage: NSImage? = nil,
        title: String,
        subtitle: String = "",
        actionTitle: String? = nil,
        actionSymbol: String? = nil,
        actionTone: LeafButtonTone = .prominent,
        onAction: (() -> Void)? = nil
    ) {
        currentTitle = title
        currentSubtitle = subtitle
        currentSymbolName = symbolName
        usesCustomImage = (customImage != nil)

        if let img = customImage {
            customImageView.image = img
            customImageView.isHidden = false
            iconWell.isHidden = true
        } else if let sym = symbolName {
            let ptSize: CGFloat = (style == .regular) ? 24 : 18
            symbolView.image = LeafTheme.symbolImage(sym, pointSize: ptSize, weight: .medium)
            iconWell.isHidden = false
            customImageView.isHidden = true
        } else {
            iconWell.isHidden = true
            customImageView.isHidden = true
        }

        subtitleLabel.isHidden = subtitle.isEmpty
        if let actTitle = actionTitle, !actTitle.isEmpty {
            actionButton.titleText = actTitle
            actionButton.systemImageName = actionSymbol
            actionButton.tone = actionTone
            actionButton.isHidden = false
            if let onAction { actionButton.onClick = onAction }
        } else {
            actionButton.isHidden = true
        }

        // If subtitle is hidden, keep clean gap between title and action button
        let actionGap: CGFloat = (style == .regular) ? 18 : 14
        contentStack.setCustomSpacing(subtitle.isEmpty ? actionGap : ((style == .regular) ? 7 : 5), after: titleLabel)

        applyTypography()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTypography()
        iconWell.fillColor = LeafTheme.accentSoft
        iconWell.borderColor = LeafTheme.accent.withAlphaComponent(0.16)
        symbolView.contentTintColor = LeafTheme.accent
    }

    private func applyTypography() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let titlePara = NSMutableParagraphStyle()
            titlePara.alignment = .center
            titlePara.lineSpacing = (style == .regular) ? 3.0 : 2.5
            titlePara.lineBreakMode = .byWordWrapping
            titleLabel.attributedStringValue = NSAttributedString(
                string: currentTitle,
                attributes: [
                    .font: NSFont.systemFont(ofSize: (style == .regular) ? LeafMetrics.fontTitle : LeafMetrics.fontBody, weight: .semibold),
                    .foregroundColor: LeafTheme.textPrimary,
                    .paragraphStyle: titlePara
                ]
            )

            let subPara = NSMutableParagraphStyle()
            subPara.alignment = .center
            subPara.lineSpacing = (style == .regular) ? 4.5 : 3.5
            subPara.lineBreakMode = .byWordWrapping
            subtitleLabel.attributedStringValue = NSAttributedString(
                string: currentSubtitle,
                attributes: [
                    .font: NSFont.systemFont(ofSize: (style == .regular) ? 13 : 12, weight: .regular),
                    .foregroundColor: LeafTheme.textSecondary,
                    .paragraphStyle: subPara
                ]
            )
        }
    }
}

// MARK: - Formatting Helper

func formatByteCount(_ bytes: Int64) -> String {
    if bytes < 1024 { return "\(bytes) B" }
    let kb = Double(bytes) / 1024.0
    if kb < 1024 { return String(format: "%.1f KB", kb) }
    let mb = kb / 1024.0
    if mb < 1024 { return String(format: "%.2f MB", mb) }
    return String(format: "%.2f GB", mb / 1024.0)
}
