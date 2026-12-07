import AppKit
import Combine

/// Pure AppKit Right Inspector Panel of Scan Studio:
/// Page Header (第 X 页 + IA 模式 + 色彩模式) -> #1 页面调节 -> #2 参数调节 -> #3 应用设置 -> #4 导出设置 + Fixed Export Footer
@MainActor
final class StudioInspectorNSView: LeafFlippedView {
    private let vm: AppViewModel
    private var cancellables = Set<AnyCancellable>()
    private var syncPending = false
    private let formLabelWidth: CGFloat = L10n.isChinese ? 66 : 74

    private let scrollView = NSScrollView()
    private let docView = LeafFlippedView()
    private let mainStack = NSStackView()

    // Page header card
    private let pageTitleLabel = LeafTheme.makeLabel(L10n.t("未打开文档", "No Document"), size: LeafMetrics.fontTitle, weight: .semibold, color: LeafTheme.textPrimary, monospacedDigits: true)
    private let angleLabel = LeafTheme.makeLabel("", size: LeafMetrics.fontMicro, weight: .medium, color: LeafTheme.amber, monospacedDigits: true)
    private let iaBtn = LeafTactileButton(title: L10n.t("IA 模式", "IA Mode"), systemImage: "square.3.layers.3d", horizontalPadding: 8)
    private let colorModeSeg: LeafSegmentedControl<String>

    // #1 页面调节
    private let autoLevelSeg: LeafSegmentedControl<Int>
    private let autoRotateSwitch = LeafSwitch(compact: true)
    private let removeBorderSwitch = LeafSwitch(compact: true)
    private let mixedLayoutGroup = NSStackView()
    private let mixedLayoutSwitch = LeafSwitch(compact: true)
    private let clearCropBtn = LeafTactileButton(systemImage: "xmark", tone: .icon, horizontalPadding: 5)
    private let cropBtn = LeafTactileButton(title: L10n.t("页面裁切", "Crop"), tone: .secondary, horizontalPadding: 9)

    private let mixedDetailsStack = NSStackView()
    private let aiLayoutRow = NSStackView()
    private let aiLayoutPopUp: LeafPopUpButton<String>
    private let autoCountLabel = LeafTheme.makeLabel("", size: LeafMetrics.fontCaption, color: LeafTheme.amber, monospacedDigits: true)
    private let manualActionRow = NSStackView()
    private let mixedActionBtn = LeafTactileButton(title: L10n.t("继续框选", "Draw"), tone: .secondary, horizontalPadding: 9)

    private let iaSectionStack = NSStackView()
    private let iaInvertRow: LeafToggleRow
    private let iaSmoothRow: LeafSliderRow
    private let iaColorUpscaleRow: LeafSliderRow

    // #2 参数调节
    private let card2: LeafCardView
    private let smartPresetBtn = LeafTactileButton(title: L10n.t("智能预设", "Smart Preset"), tone: .secondary, horizontalPadding: 9)
    private let expandBtn = LeafChevronToggleButton()
    private let smoothRow: LeafSliderRow
    private let upscaleRow: LeafSliderRow
    private let detailRow: LeafSliderRow
    private let sharpenRow: LeafSliderRow
    private let denoiseRow: LeafSliderRow

    private let advSectionStack = NSStackView()
    private let thrRowContainer = NSStackView()
    private let thrPopUp: LeafPopUpButton<String>
    private let invertSwitch = LeafSwitch(compact: true)
    private let fixedThrRow: LeafSliderRow
    private let adaptWinRow: LeafSliderRow
    private let adaptOffRow: LeafSliderRow
    private let blurRow: LeafSliderRow
    private let manualAngleRow: LeafSliderRow
    private let sharpRadiusRow: LeafSliderRow
    private let brightnessRow: LeafSliderRow
    private let contrastRow: LeafSliderRow

    // #3 应用设置
    private let applyStatusLabel = LeafTheme.makeLabel(L10n.t("侧栏已选 0 页", "0 selected"), size: LeafMetrics.fontCaption, weight: .medium, color: LeafTheme.textSecondary, monospacedDigits: true)
    private let applyRangeField = LeafTextFieldView(placeholder: L10n.t("如 1-5,8", "e.g. 1-5,8"), showsClearButton: true)
    private let rangePresetsCapsule = LeafConnectedCapsuleView(equalWidthSegments: true)
    private let applyActionsCapsule = LeafConnectedCapsuleView(equalWidthSegments: true)

    // #4 导出设置
    private let exportStatusLabel = LeafTheme.makeLabel(L10n.t("侧栏已选 0 页", "0 selected"), size: LeafMetrics.fontCaption, weight: .medium, color: LeafTheme.textSecondary, monospacedDigits: true)
    private let monoCodecPopUp: LeafPopUpButton<String>
    private let jpegQualityRow: LeafSliderRow
    private let exportRangeField = LeafTextFieldView(placeholder: L10n.t("如 1-5,8 或留空", "e.g. 1-5,8"))
    private let partExportBtn = LeafTactileButton(title: L10n.t("导出", "Export"), tone: .prominent, horizontalPadding: 14)
    private let uniformWidthRow: LeafToggleRow
    private let embedOCRRow: LeafToggleRow
    private let exportOCRTextBtn = LeafTactileButton(title: L10n.t("导出全部 OCR 文本 (.txt)…", "Export All OCR Text (.txt)…"), systemImage: "doc.plaintext", tone: .secondary)

    // Fixed footer
    private let footerDivider = LeafDivider(axis: .horizontal)
    private let footerContainer = LeafFlippedView()
    private let footerStack = NSStackView()
    private let exportProgressBox = NSStackView()
    private let exportProgressBar = LeafProgressBar()
    private let exportProgressMsg = LeafTheme.makeLabel("", size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary)
    private let stopExportBtn = LeafTactileButton(title: L10n.t("停止并保存", "Stop & Save"), tone: .danger, horizontalPadding: 10)
    private let resultBannerContainer = LeafFlippedView()
    private var lastResultPath: String?

    init(vm: AppViewModel) {
        self.vm = vm

        self.colorModeSeg = LeafSegmentedControl(options: [(L10n.t("黑白", "Mono"), "mono"), (L10n.t("灰度", "Gray"), "gray"), (L10n.t("原色", "Color"), "orig")], selection: vm.activeOptions.mode)
        self.autoLevelSeg = LeafSegmentedControl(options: [(L10n.t("无", "Off"), 0), (L10n.t("色阶", "Levels"), 1), (L10n.t("对比度", "Contrast"), 2), (L10n.t("亮度", "Bright"), 3)], selection: vm.activeOptions.autoLevel)
        let initialDetect = vm.activeOptions.mixedMode == "manual" ? "manual" : (vm.activeOptions.aiLayoutDetect ? "ai" : "default")
        self.aiLayoutPopUp = LeafPopUpButton(options: [(L10n.t("默认算法", "Default Algorithm"), "default"), (L10n.t("AI 模型", "AI Model"), "ai"), (L10n.t("手动框选", "Manual"), "manual")], selection: initialDetect)

        self.iaInvertRow = LeafToggleRow(title: L10n.t("反相（深底白字）", "Invert Colors"), isOn: vm.activeOptions.invert) { _ in }
        self.iaSmoothRow = LeafSliderRow(title: L10n.t("图片平滑", "Smooth"), valueText: L10n.t("关", "Off"), min: 0, max: 20, step: 1, value: 0, defaultValue: 0, labelWidth: L10n.isChinese ? 66 : 74, onValueChanged: { _ in }, onCommit: {})
        self.iaColorUpscaleRow = LeafSliderRow(title: L10n.t("放大倍数", "Scale"), valueText: "1.0×", min: 0.1, max: 2.0, step: 0.1, value: 1.0, defaultValue: 1.0, labelWidth: L10n.isChinese ? 66 : 74, onValueChanged: { _ in }, onCommit: {})

        self.card2 = LeafCardView(title: L10n.t("参数调节", "Parameters"), badge: "#2")
        self.smoothRow = LeafSliderRow(title: L10n.t("图片平滑", "Smooth"), valueText: L10n.t("关", "Off"), min: 0, max: 20, step: 1, value: 0, defaultValue: 0, labelWidth: L10n.isChinese ? 66 : 74, onValueChanged: { _ in }, onCommit: {})
        self.upscaleRow = LeafSliderRow(title: L10n.t("放大倍数", "Upscale"), valueText: "1.0×", min: 1.0, max: 3.0, step: 0.1, value: 1.0, defaultValue: 1.0, labelWidth: L10n.isChinese ? 66 : 74, onValueChanged: { _ in }, onCommit: {})
        self.detailRow = LeafSliderRow(title: L10n.t("细节增强", "Detail"), valueText: L10n.t("关", "Off"), min: 0, max: 10, step: 1, value: 0, defaultValue: 0, labelWidth: L10n.isChinese ? 66 : 74, onValueChanged: { _ in }, onCommit: {})
        self.sharpenRow = LeafSliderRow(title: L10n.t("锐化", "Sharpen"), valueText: L10n.t("关", "Off"), min: 0, max: 4.0, step: 0.1, value: 0, defaultValue: 0, labelWidth: L10n.isChinese ? 66 : 74, onValueChanged: { _ in }, onCommit: {})
        self.denoiseRow = LeafSliderRow(title: L10n.t("降噪", "Denoise"), valueText: L10n.t("关", "Off"), min: 0, max: 5, step: 1, value: 0, defaultValue: 0, labelWidth: L10n.isChinese ? 66 : 74, onValueChanged: { _ in }, onCommit: {})

        self.thrPopUp = LeafPopUpButton(options: [(L10n.t("Otsu 自动", "Otsu Auto"), "otsu"), (L10n.t("固定阈值", "Fixed"), "fixed"), (L10n.t("自适应", "Adaptive"), "adaptive")], selection: vm.activeOptions.thrMode)
        self.fixedThrRow = LeafSliderRow(title: L10n.t("固定阈值", "Threshold"), valueText: "128", min: 0, max: 255, step: 1, value: 128, defaultValue: 128, labelWidth: L10n.isChinese ? 66 : 74, onValueChanged: { _ in }, onCommit: {})
        self.adaptWinRow = LeafSliderRow(title: L10n.t("自适应窗口", "Window"), valueText: "20", min: 3, max: 80, step: 1, value: 20, defaultValue: 20, labelWidth: L10n.isChinese ? 66 : 74, onValueChanged: { _ in }, onCommit: {})
        self.adaptOffRow = LeafSliderRow(title: L10n.t("自适应偏移", "Offset"), valueText: "10", min: -20, max: 40, step: 1, value: 10, defaultValue: 10, labelWidth: L10n.isChinese ? 66 : 74, onValueChanged: { _ in }, onCommit: {})
        self.blurRow = LeafSliderRow(title: L10n.t("柔化", "Soften"), valueText: "0.00", min: 0, max: 0.5, step: 0.01, value: 0, defaultValue: 0, labelWidth: L10n.isChinese ? 66 : 74, onValueChanged: { _ in }, onCommit: {})
        self.manualAngleRow = LeafSliderRow(title: L10n.t("手动角度", "Angle"), valueText: "0.0°", min: -8, max: 8, step: 0.1, value: 0, defaultValue: 0, labelWidth: L10n.isChinese ? 66 : 74, onValueChanged: { _ in }, onCommit: {})
        self.sharpRadiusRow = LeafSliderRow(title: L10n.t("锐化半径", "Sharp Rad"), valueText: "0.0", min: 0, max: 6.0, step: 0.1, value: 0, defaultValue: 0, labelWidth: L10n.isChinese ? 66 : 74, onValueChanged: { _ in }, onCommit: {})
        self.brightnessRow = LeafSliderRow(title: L10n.t("亮度", "Brightness"), valueText: "0", min: -100, max: 100, step: 1, value: 0, defaultValue: 0, labelWidth: L10n.isChinese ? 66 : 74, onValueChanged: { _ in }, onCommit: {})
        self.contrastRow = LeafSliderRow(title: L10n.t("对比度", "Contrast"), valueText: "0", min: -100, max: 100, step: 1, value: 0, defaultValue: 0, labelWidth: L10n.isChinese ? 66 : 74, onValueChanged: { _ in }, onCommit: {})

        self.monoCodecPopUp = LeafPopUpButton(
            options: [(L10n.t("JBIG2（无损）", "JBIG2 (Lossless)"), "jbig2_lossless"), (L10n.t("JBIG2（有损·符号字典）", "JBIG2 (Lossy · Symbol Dict)"), "jbig2_lossy"), ("CCITT G4", "ccitt_g4")],
            selection: vm.activeOptions.monoCodec
        )
        self.jpegQualityRow = LeafSliderRow(title: L10n.t("JPEG 质量", "JPEG Qual"), valueText: "60%", min: 30, max: 95, step: 1, value: 60, defaultValue: 60, labelWidth: L10n.isChinese ? 66 : 74, onValueChanged: { _ in }, onCommit: {})
        self.uniformWidthRow = LeafToggleRow(title: L10n.t("统一页面宽度", "Uniform Page Width"), isOn: vm.activeOptions.uniformWidth) { _ in }
        self.embedOCRRow = LeafToggleRow(title: L10n.t("嵌入 OCR 文字层", "Embed OCR Text Layer"), isOn: vm.activeOptions.embedOCRText) { _ in }

        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        fillColor = LeafTheme.surface

        wireCallbacks()
        setupLayout()
        bindViewModel()
        syncAll()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func wireCallbacks() {
        iaBtn.toolTip = L10n.t("IA 掩膜模式 (⌘I)：黑白页直接提取 PDF 内 1-bit 文字掩膜，跳过全页重渲染", "IA Mask Mode (⌘I): Extract embedded 1-bit text mask directly")
        iaBtn.onClick = { [weak self] in self?.vm.toggleIAMode() }

        colorModeSeg.onSelectionChange = { [weak self] v in
            guard let self else { return }
            if v != "mono" && self.vm.drawMode == .manualRegion {
                self.vm.drawMode = .none
            }
            self.vm.updateActiveOptions { $0.mode = v }
        }

        autoLevelSeg.onSelectionChange = { [weak self] v in
            self?.vm.updateActiveOptions { $0.autoLevel = v }
        }
        autoRotateSwitch.onToggle = { [weak self] v in
            self?.vm.updateActiveOptions { $0.autoRotate = v }
            self?.vm.updateAutoRotateAngleIfNeeded()
        }
        removeBorderSwitch.onToggle = { [weak self] v in
            self?.vm.updateActiveOptions { $0.removeBorder = v }
        }
        mixedLayoutSwitch.onToggle = { [weak self] on in
            guard let self else { return }
            self.vm.updateActiveOptions { $0.mixedLayout = on }
            if on && self.vm.activeOptions.protectedRegions.isEmpty && self.vm.activeOptions.mixedMode == "auto" {
                self.vm.analyzeCurrentPage()
            } else if !on {
                self.vm.drawMode = .none
            }
        }
        clearCropBtn.toolTip = L10n.t("清除当前页裁切框 (Delete)", "Clear page crop (Delete)")
        clearCropBtn.fixedWidth = 26
        clearCropBtn.onClick = { [weak self] in self?.vm.setCrop(nil) }

        cropBtn.toolTip = L10n.t("在预览画布上拖拽框选页面裁切区域（快捷键 C，Delete 清除）", "Drag on canvas to crop page (C to toggle, Delete to clear)")
        cropBtn.onClick = { [weak self] in
            guard let self else { return }
            self.vm.drawMode = (self.vm.drawMode == .crop) ? .none : .crop
        }

        aiLayoutPopUp.onSelectionChange = { [weak self] mode in
            guard let self else { return }
            if mode == "manual" {
                self.vm.updateActiveOptions { $0.mixedMode = "manual"; $0.mixedLayout = true }
                self.vm.drawMode = .manualRegion
                return
            }
            let useAI = (mode == "ai")
            self.vm.defaultOptions.aiLayoutDetect = useAI
            for k in self.vm.pageOverrides.keys { self.vm.pageOverrides[k]?.aiLayoutDetect = useAI }
            self.vm.updateActiveOptions({ $0.mixedMode = "auto"; $0.mixedLayout = true; $0.aiLayoutDetect = useAI }, recordUndo: false)
            self.vm.drawMode = .none
            if useAI && !VisionIntelligence.isDocLayoutModelAvailable {
                ModelManagerWindowController.shared.show()
            }
            self.vm.analyzeCurrentPage()
        }
        mixedActionBtn.onClick = { [weak self] in
            guard let self else { return }
            self.vm.drawMode = (self.vm.drawMode == .manualRegion) ? .none : .manualRegion
        }

        iaInvertRow.toggleSwitch.onToggle = { [weak self] v in
            self?.vm.updateActiveOptions { $0.invert = v }
        }
        iaSmoothRow.slider.onValueChanged = { [weak self] v in
            self?.vm.activeOptions.smoothRadius = Float(v * 0.075)
            self?.iaSmoothRow.valueLabel.stringValue = v < 0.5 ? L10n.t("关", "Off") : "\(Int(v.rounded()))"
        }
        iaSmoothRow.slider.onCommit = { [weak self] in self?.vm.commitActiveOptionsChange() }

        iaColorUpscaleRow.slider.onValueChanged = { [weak self] v in
            self?.vm.activeOptions.colorUpscale = v
            self?.vm.updateCurrentPageNativeDim()
            self?.iaColorUpscaleRow.valueLabel.stringValue = String(format: "%.1f×", v)
        }
        iaColorUpscaleRow.slider.onCommit = { [weak self] in self?.vm.commitActiveOptionsChange() }

        smartPresetBtn.toolTip = L10n.t("按页面短边自动计算放大倍数（目标 2500px，1.0–3.0×）并设细节增强为 5", "Auto-compute upscale (target 2500px short edge, 1.0–3.0×) and set Detail to 5")
        smartPresetBtn.onClick = { [weak self] in self?.vm.applySmartPreset() }

        expandBtn.onToggle = { [weak self] in
            self?.vm.showAdvancedParams.toggle()
        }

        smoothRow.slider.onValueChanged = { [weak self] v in
            self?.vm.activeOptions.smoothRadius = Float(v * 0.075)
            self?.smoothRow.valueLabel.stringValue = v < 0.5 ? L10n.t("关", "Off") : "\(Int(v.rounded()))"
        }
        smoothRow.slider.onCommit = { [weak self] in self?.vm.commitActiveOptionsChange() }

        upscaleRow.slider.onValueChanged = { [weak self] v in
            self?.vm.activeOptions.upscale = v
            self?.vm.updateCurrentPageNativeDim()
            self?.upscaleRow.valueLabel.stringValue = String(format: "%.1f×", v)
        }
        upscaleRow.slider.onCommit = { [weak self] in self?.vm.commitActiveOptionsChange() }

        detailRow.slider.onValueChanged = { [weak self] v in
            let iv = Int(v.rounded())
            self?.vm.activeOptions.detailEnhance = Float(iv)
            self?.detailRow.valueLabel.stringValue = iv == 0 ? L10n.t("关", "Off") : "\(iv)"
        }
        detailRow.slider.onCommit = { [weak self] in self?.vm.commitActiveOptionsChange() }

        sharpenRow.slider.onValueChanged = { [weak self] v in
            self?.vm.activeOptions.sharpen = Float(v)
            self?.sharpenRow.valueLabel.stringValue = v < 0.05 ? L10n.t("关", "Off") : String(format: "%.1f", v)
        }
        sharpenRow.slider.onCommit = { [weak self] in self?.vm.commitActiveOptionsChange() }

        denoiseRow.slider.onValueChanged = { [weak self] v in
            let iv = Int(v.rounded())
            self?.vm.activeOptions.denoise = iv
            self?.denoiseRow.valueLabel.stringValue = iv == 0 ? L10n.t("关", "Off") : "\(iv)"
        }
        denoiseRow.slider.onCommit = { [weak self] in self?.vm.commitActiveOptionsChange() }

        thrPopUp.onSelectionChange = { [weak self] v in
            self?.vm.updateActiveOptions { $0.thrMode = v }
        }
        invertSwitch.onToggle = { [weak self] v in
            self?.vm.updateActiveOptions { $0.invert = v }
        }
        fixedThrRow.slider.onValueChanged = { [weak self] v in
            let iv = Int(v.rounded())
            self?.vm.activeOptions.fixedThr = iv
            self?.fixedThrRow.valueLabel.stringValue = "\(iv)"
        }
        fixedThrRow.slider.onCommit = { [weak self] in self?.vm.commitActiveOptionsChange() }

        adaptWinRow.slider.onValueChanged = { [weak self] v in
            let iv = Int(v.rounded())
            self?.vm.activeOptions.adaptWin = iv
            self?.adaptWinRow.valueLabel.stringValue = "\(iv)"
        }
        adaptWinRow.slider.onCommit = { [weak self] in self?.vm.commitActiveOptionsChange() }

        adaptOffRow.slider.onValueChanged = { [weak self] v in
            let iv = Int(v.rounded())
            self?.vm.activeOptions.adaptOff = iv
            self?.adaptOffRow.valueLabel.stringValue = "\(iv)"
        }
        adaptOffRow.slider.onCommit = { [weak self] in self?.vm.commitActiveOptionsChange() }

        blurRow.slider.onValueChanged = { [weak self] v in
            self?.vm.activeOptions.blur = Float(v)
            self?.blurRow.valueLabel.stringValue = String(format: "%.2f", v)
        }
        blurRow.slider.onCommit = { [weak self] in self?.vm.commitActiveOptionsChange() }

        manualAngleRow.slider.onValueChanged = { [weak self] v in
            self?.vm.activeOptions.manualAngle = Float(v)
            self?.manualAngleRow.valueLabel.stringValue = String(format: "%.1f°", v)
        }
        manualAngleRow.slider.onCommit = { [weak self] in self?.vm.commitActiveOptionsChange() }

        sharpRadiusRow.slider.onValueChanged = { [weak self] v in
            self?.vm.activeOptions.sharpRadius = Float(v)
            self?.sharpRadiusRow.valueLabel.stringValue = String(format: "%.1f", v)
        }
        sharpRadiusRow.slider.onCommit = { [weak self] in self?.vm.commitActiveOptionsChange() }

        brightnessRow.slider.onValueChanged = { [weak self] v in
            self?.vm.activeOptions.brightness = Float(v)
            self?.brightnessRow.valueLabel.stringValue = "\(Int(v.rounded()))"
        }
        brightnessRow.slider.onCommit = { [weak self] in self?.vm.commitActiveOptionsChange() }

        contrastRow.slider.onValueChanged = { [weak self] v in
            self?.vm.activeOptions.contrast = Float(v)
            self?.contrastRow.valueLabel.stringValue = "\(Int(v.rounded()))"
        }
        contrastRow.slider.onCommit = { [weak self] in self?.vm.commitActiveOptionsChange() }

        applyRangeField.onTextChanged = { [weak self] txt in
            guard let self else { return }
            self.vm.applyRangeText = txt
            self.vm.syncApplyRangePresetFromText()
        }

        monoCodecPopUp.onSelectionChange = { [weak self] v in
            self?.vm.updateExportSetting { $0.monoCodec = v }
        }
        jpegQualityRow.slider.onValueChanged = { [weak self] v in
            self?.vm.activeOptions.jpegQuality = v / 100.0
            self?.jpegQualityRow.valueLabel.stringValue = "\(Int(v.rounded()))%"
        }
        jpegQualityRow.slider.onCommit = { [weak self] in
            self?.vm.updateExportSetting { _ in }
        }
        exportRangeField.onTextChanged = { [weak self] txt in
            self?.vm.updateExportSetting { $0.pageRange = txt }
        }
        partExportBtn.toolTip = L10n.t("导出指定页码（留空则导出侧栏已选页面）", "Export specified pages (or sidebar selection if empty)")
        partExportBtn.onClick = { [weak self] in self?.vm.exportStudioPDFDialog(part: true) }

        uniformWidthRow.toggleSwitch.onToggle = { [weak self] v in
            self?.vm.updateExportSetting { $0.uniformWidth = v }
        }
        embedOCRRow.toggleSwitch.onToggle = { [weak self] v in
            self?.vm.updateExportSetting { $0.embedOCRText = v }
        }
        exportOCRTextBtn.toolTip = L10n.t("使用 ANE 识别当前页码范围（留空为全书）的全部文字并导出为 UTF-8 文本文件 (⌘⇧T)", "Run ANE OCR on page range (or full doc) and export UTF-8 text (⌘⇧T)")
        exportOCRTextBtn.onClick = { [weak self] in self?.vm.exportOCRTextDialog() }

        stopExportBtn.onClick = { [weak self] in self?.vm.cancelStudioExport() }
    }

    private func setupLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay

        docView.translatesAutoresizingMaskIntoConstraints = false
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 10
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(mainStack)
        scrollView.documentView = docView

        // --- Page Header Card ---
        let headerCard = LeafCardView(spacing: 8)
        let pageTopRow = NSStackView(views: [pageTitleLabel, NSView(), iaBtn])
        pageTopRow.orientation = .horizontal
        pageTopRow.alignment = .centerY
        pageTopRow.spacing = 6
        headerCard.addContentRow(pageTopRow)
        headerCard.addContentRow(colorModeSeg)
        colorModeSeg.heightAnchor.constraint(equalToConstant: LeafMetrics.controlHeightRegular).isActive = true

        // --- #1 页面调节 ---
        let card1 = LeafCardView(title: L10n.t("页面调节", "Page Adjust"), badge: "#1")
        let resetBtn = LeafTactileButton(title: L10n.t("重置", "Reset"), tone: .secondary, horizontalPadding: 9) { [weak self] in
            self?.vm.resetCurrentPageParams()
        }
        resetBtn.toolTip = L10n.t("重置当前页参数为默认值 (⌘⌥R)", "Reset current page parameters (⌘⌥R)")
        card1.trailingContainer.addArrangedSubview(resetBtn)

        card1.addContentRow(autoLevelSeg)
        autoLevelSeg.heightAnchor.constraint(equalToConstant: LeafMetrics.controlHeightRegular).isActive = true

        // Row 2: 自动旋转（对齐下方滑杆标签宽度）+ 角度指示器 + 去除黑边
        let rotLbl = LeafTheme.makeLabel(L10n.t("自动旋转", "Deskew"), size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary)
        rotLbl.widthAnchor.constraint(equalToConstant: formLabelWidth).isActive = true
        let rotGroup = NSStackView(views: [rotLbl, autoRotateSwitch, angleLabel])
        rotGroup.orientation = .horizontal
        rotGroup.alignment = .centerY
        rotGroup.spacing = 8
        rotGroup.setCustomSpacing(6, after: autoRotateSwitch)

        let brdLbl = LeafTheme.makeLabel(L10n.t("去除黑边", "Deborder"), size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary)
        let brdGroup = NSStackView(views: [brdLbl, removeBorderSwitch])
        brdGroup.orientation = .horizontal
        brdGroup.alignment = .centerY
        brdGroup.spacing = 6

        let row2 = NSStackView(views: [rotGroup, NSView(), brdGroup])
        row2.orientation = .horizontal
        row2.alignment = .centerY
        row2.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
        card1.addContentRow(row2)

        // Row 3: 图文混排（与自动旋转及下方滑杆对齐）+ [x] 页面裁切
        let mixLbl = LeafTheme.makeLabel(L10n.t("图文混排", "Mixed"), size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary)
        mixLbl.widthAnchor.constraint(equalToConstant: formLabelWidth).isActive = true
        mixedLayoutGroup.orientation = .horizontal
        mixedLayoutGroup.alignment = .centerY
        mixedLayoutGroup.spacing = 8
        mixedLayoutGroup.addArrangedSubview(mixLbl)
        mixedLayoutGroup.addArrangedSubview(mixedLayoutSwitch)

        let row3 = NSStackView(views: [mixedLayoutGroup, NSView(), clearCropBtn, cropBtn])
        row3.orientation = .horizontal
        row3.alignment = .centerY
        row3.spacing = 5
        row3.heightAnchor.constraint(greaterThanOrEqualToConstant: LeafMetrics.controlHeightRegular).isActive = true
        card1.addContentRow(row3)

        // Mixed layout details
        mixedDetailsStack.orientation = .vertical
        mixedDetailsStack.alignment = .leading
        mixedDetailsStack.spacing = 8
        mixedDetailsStack.translatesAutoresizingMaskIntoConstraints = false

        let aiLayoutLbl = LeafTheme.makeLabel(L10n.t("识别方式", "Detection"), size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary)
        aiLayoutLbl.widthAnchor.constraint(equalToConstant: formLabelWidth).isActive = true
        aiLayoutPopUp.widthAnchor.constraint(equalToConstant: L10n.isChinese ? 104 : 124).isActive = true
        aiLayoutPopUp.heightAnchor.constraint(equalToConstant: LeafMetrics.controlHeightRegular).isActive = true
        aiLayoutRow.orientation = .horizontal
        aiLayoutRow.alignment = .centerY
        aiLayoutRow.spacing = 8
        aiLayoutRow.addArrangedSubview(aiLayoutLbl)
        aiLayoutRow.addArrangedSubview(aiLayoutPopUp)
        let aiSpacer = NSView()
        aiSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        aiLayoutRow.addArrangedSubview(aiSpacer)
        aiLayoutRow.addArrangedSubview(autoCountLabel)
        aiLayoutRow.heightAnchor.constraint(greaterThanOrEqualToConstant: LeafMetrics.controlHeightRegular).isActive = true

        manualActionRow.orientation = .horizontal
        manualActionRow.alignment = .centerY
        manualActionRow.spacing = 6
        let manSpacer = NSView()
        manSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        manualActionRow.addArrangedSubview(manSpacer)
        manualActionRow.addArrangedSubview(mixedActionBtn)

        mixedDetailsStack.addArrangedSubview(aiLayoutRow)
        mixedDetailsStack.addArrangedSubview(manualActionRow)
        aiLayoutRow.widthAnchor.constraint(equalTo: mixedDetailsStack.widthAnchor).isActive = true
        manualActionRow.widthAnchor.constraint(equalTo: mixedDetailsStack.widthAnchor).isActive = true
        card1.addContentRow(mixedDetailsStack)

        // IA mode sub-controls
        iaSectionStack.orientation = .vertical
        iaSectionStack.alignment = .leading
        iaSectionStack.spacing = 8
        iaSectionStack.translatesAutoresizingMaskIntoConstraints = false
        let iaDiv = LeafDivider(axis: .horizontal)
        iaSectionStack.addArrangedSubview(iaDiv)
        iaSectionStack.addArrangedSubview(iaInvertRow)
        iaSectionStack.addArrangedSubview(iaSmoothRow)
        iaSectionStack.addArrangedSubview(iaColorUpscaleRow)
        for v in [iaDiv, iaInvertRow, iaSmoothRow, iaColorUpscaleRow] {
            v.widthAnchor.constraint(equalTo: iaSectionStack.widthAnchor).isActive = true
        }
        card1.addContentRow(iaSectionStack)

        // --- #2 参数调节 ---
        card2.trailingContainer.addArrangedSubview(smartPresetBtn)
        card2.trailingContainer.addArrangedSubview(expandBtn)

        for r in [smoothRow, upscaleRow, detailRow, sharpenRow, denoiseRow] {
            card2.addContentRow(r)
        }

        advSectionStack.orientation = .vertical
        advSectionStack.alignment = .leading
        advSectionStack.spacing = 8
        advSectionStack.translatesAutoresizingMaskIntoConstraints = false

        let advDiv = LeafDivider(axis: .horizontal)
        advSectionStack.addArrangedSubview(advDiv)
        advDiv.widthAnchor.constraint(equalTo: advSectionStack.widthAnchor).isActive = true

        // Single-row 阈值模式 (compact fixed 104pt width!) + spacer + 反相 + switch
        let thrLbl = LeafTheme.makeLabel(L10n.t("阈值模式", "Threshold"), size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary)
        thrLbl.widthAnchor.constraint(equalToConstant: formLabelWidth).isActive = true
        thrPopUp.widthAnchor.constraint(equalToConstant: L10n.isChinese ? 104 : 108).isActive = true
        thrPopUp.heightAnchor.constraint(equalToConstant: LeafMetrics.controlHeightRegular).isActive = true

        let invLbl = LeafTheme.makeLabel(L10n.t("反相", "Invert"), size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary)
        let invGroup = NSStackView(views: [invLbl, invertSwitch])
        invGroup.orientation = .horizontal
        invGroup.alignment = .centerY
        invGroup.spacing = 5
        invGroup.toolTip = L10n.t("反相（深底白字）", "Invert colors (white text on dark)")

        thrRowContainer.orientation = .horizontal
        thrRowContainer.alignment = .centerY
        thrRowContainer.spacing = 8
        thrRowContainer.addArrangedSubview(thrLbl)
        thrRowContainer.addArrangedSubview(thrPopUp)
        let thrSpacer = NSView()
        thrSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        thrRowContainer.addArrangedSubview(thrSpacer)
        thrRowContainer.addArrangedSubview(invGroup)

        for v in [thrRowContainer, fixedThrRow, adaptWinRow, adaptOffRow, blurRow, manualAngleRow, sharpRadiusRow, brightnessRow, contrastRow] {
            advSectionStack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: advSectionStack.widthAnchor).isActive = true
        }
        card2.addContentRow(advSectionStack)

        // --- #3 应用设置 ---
        let card3 = LeafCardView(title: L10n.t("应用设置", "Batch Apply"), badge: "#3")
        card3.trailingContainer.addArrangedSubview(applyStatusLabel)

        let specLbl = LeafTheme.makeLabel(L10n.t("指定页面", "Pages"), size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary)
        specLbl.widthAnchor.constraint(equalToConstant: formLabelWidth).isActive = true

        // Optically centered [全部 | 黑白] capsule (fixed 88pt total width, +2pt / -2pt optical inward shift)
        rangePresetsCapsule.widthAnchor.constraint(equalToConstant: L10n.isChinese ? 88 : 96).isActive = true
        rangePresetsCapsule.heightAnchor.constraint(equalToConstant: LeafMetrics.controlHeightRegular).isActive = true

        let row3a = NSStackView(views: [specLbl, applyRangeField, rangePresetsCapsule])
        row3a.orientation = .horizontal
        row3a.alignment = .centerY
        row3a.spacing = 6
        row3a.setCustomSpacing(8, after: specLbl)
        card3.addContentRow(row3a)

        let applyLbl = LeafTheme.makeLabel(L10n.t("应用", "Apply"), size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary)
        applyLbl.widthAnchor.constraint(equalToConstant: formLabelWidth).isActive = true
        applyLbl.setContentHuggingPriority(.required, for: .horizontal)
        applyActionsCapsule.heightAnchor.constraint(equalToConstant: LeafMetrics.controlHeightRegular).isActive = true
        applyActionsCapsule.setContentHuggingPriority(.defaultLow, for: .horizontal)
        applyActionsCapsule.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let row3b = NSStackView(views: [applyLbl, applyActionsCapsule])
        row3b.orientation = .horizontal
        row3b.alignment = .centerY
        row3b.distribution = .fill
        row3b.spacing = 8
        card3.addContentRow(row3b)

        // --- #4 导出设置 ---
        let card4 = LeafCardView(title: L10n.t("导出设置", "Export"), badge: "#4")
        card4.trailingContainer.addArrangedSubview(exportStatusLabel)

        let codecLbl = LeafTheme.makeLabel(L10n.t("黑白编码", "1-bit Codec"), size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary)
        codecLbl.widthAnchor.constraint(equalToConstant: formLabelWidth).isActive = true
        monoCodecPopUp.heightAnchor.constraint(equalToConstant: LeafMetrics.controlHeightRegular).isActive = true
        let codecRow = NSStackView(views: [codecLbl, monoCodecPopUp])
        codecRow.orientation = .horizontal
        codecRow.alignment = .centerY
        codecRow.spacing = 8
        card4.addContentRow(codecRow)

        card4.addContentRow(jpegQualityRow)

        let expPageLbl = LeafTheme.makeLabel(L10n.t("导出页面", "Page Range"), size: LeafMetrics.fontCaption, color: LeafTheme.textSecondary)
        expPageLbl.widthAnchor.constraint(equalToConstant: formLabelWidth).isActive = true
        let expPageRow = NSStackView(views: [expPageLbl, exportRangeField, partExportBtn])
        expPageRow.orientation = .horizontal
        expPageRow.alignment = .centerY
        expPageRow.spacing = 6
        expPageRow.setCustomSpacing(8, after: expPageLbl)
        card4.addContentRow(expPageRow)

        card4.addContentRow(LeafDivider(axis: .horizontal))
        card4.addContentRow(uniformWidthRow)
        card4.addContentRow(embedOCRRow)
        card4.addContentRow(exportOCRTextBtn)

        for card in [headerCard, card1, card2, card3, card4] {
            mainStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        }

        // Fixed footer
        footerContainer.translatesAutoresizingMaskIntoConstraints = false
        footerContainer.fillColor = LeafTheme.surface

        exportProgressBox.orientation = .vertical
        exportProgressBox.alignment = .leading
        exportProgressBox.spacing = 5
        exportProgressBox.translatesAutoresizingMaskIntoConstraints = false
        let progRow = NSStackView(views: [exportProgressMsg, NSView(), stopExportBtn])
        progRow.orientation = .horizontal
        progRow.alignment = .centerY
        exportProgressBox.addArrangedSubview(exportProgressBar)
        exportProgressBox.addArrangedSubview(progRow)
        exportProgressBar.widthAnchor.constraint(equalTo: exportProgressBox.widthAnchor).isActive = true
        progRow.widthAnchor.constraint(equalTo: exportProgressBox.widthAnchor).isActive = true

        resultBannerContainer.translatesAutoresizingMaskIntoConstraints = false

        footerStack.orientation = .vertical
        footerStack.alignment = .leading
        footerStack.spacing = 8
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        footerStack.addArrangedSubview(exportProgressBox)
        footerStack.addArrangedSubview(resultBannerContainer)
        exportProgressBox.widthAnchor.constraint(equalTo: footerStack.widthAnchor).isActive = true
        resultBannerContainer.widthAnchor.constraint(equalTo: footerStack.widthAnchor).isActive = true
        footerContainer.addSubview(footerStack)

        addSubview(scrollView)
        addSubview(footerDivider)
        addSubview(footerContainer)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footerDivider.topAnchor),

            docView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            docView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            docView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            docView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            mainStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 10),
            mainStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 10),
            mainStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -10),
            mainStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -10),

            footerDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            footerDivider.bottomAnchor.constraint(equalTo: footerContainer.topAnchor),

            footerContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            footerContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            footerContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            footerStack.topAnchor.constraint(equalTo: footerContainer.topAnchor, constant: LeafMetrics.cardPadding),
            footerStack.leadingAnchor.constraint(equalTo: footerContainer.leadingAnchor, constant: LeafMetrics.cardPadding),
            footerStack.trailingAnchor.constraint(equalTo: footerContainer.trailingAnchor, constant: -LeafMetrics.cardPadding),
            footerStack.bottomAnchor.constraint(equalTo: footerContainer.bottomAnchor, constant: -LeafMetrics.cardPadding)
        ])
    }

    private func bindViewModel() {
        vm.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.scheduleSync()
            }
            .store(in: &cancellables)
    }

    private func scheduleSync() {
        guard !syncPending else { return }
        syncPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.syncPending = false
            guard !self.isHiddenOrHasHiddenAncestor else { return }
            self.syncAll()
        }
    }

    func syncAll() {
        let hasDoc = vm.docInfo != nil
        let opts = vm.activeOptions

        scrollView.alphaValue = hasDoc ? 1.0 : 0.56
        pageTitleLabel.stringValue = hasDoc ? L10n.t("第 \(vm.currentPage) 页", "Page \(vm.currentPage)") : L10n.t("未打开文档", "No Document")
        angleLabel.stringValue = vm.detectedAngleText
        angleLabel.isHidden = !opts.autoRotate || vm.detectedAngleText.isEmpty

        iaBtn.isEnabled = hasDoc
        iaBtn.tone = opts.iaMaskMode ? .active : .secondary
        colorModeSeg.selectedValue = opts.mode

        // #1 页面调节
        autoLevelSeg.selectedValue = opts.autoLevel
        autoRotateSwitch.isOn = opts.autoRotate
        removeBorderSwitch.isOn = opts.removeBorder

        let isMono = (opts.mode == "mono")
        mixedLayoutSwitch.isOn = opts.mixedLayout
        mixedLayoutSwitch.isEnabled = isMono
        mixedLayoutGroup.alphaValue = isMono ? 1.0 : 0.45

        let showMixedSub = opts.mixedLayout && isMono
        clearCropBtn.isHidden = (opts.crop == nil)
        cropBtn.titleText = (vm.drawMode == .crop) ? L10n.t("完成裁切", "Done") : L10n.t("页面裁切", "Crop")
        cropBtn.tone = (vm.drawMode == .crop || opts.crop != nil) ? .active : .secondary

        mixedDetailsStack.isHidden = !showMixedSub
        if showMixedSub {
            let isManual = (opts.mixedMode == "manual")
            let countText = L10n.t("\(opts.protectedRegions.count) 个区域", "\(opts.protectedRegions.count) regions")
            aiLayoutRow.isHidden = false
            manualActionRow.isHidden = !isManual
            aiLayoutPopUp.selectedValue = isManual ? "manual" : (opts.aiLayoutDetect ? "ai" : "default")
            autoCountLabel.stringValue = countText
            if isManual {
                mixedActionBtn.titleText = (vm.drawMode == .manualRegion) ? L10n.t("完成框选", "Done") : L10n.t("继续框选", "Draw")
                mixedActionBtn.tone = (vm.drawMode == .manualRegion) ? .active : .secondary
            }
        }

        iaSectionStack.isHidden = !opts.iaMaskMode
        if opts.iaMaskMode {
            iaInvertRow.isHidden = !isMono
            iaInvertRow.toggleSwitch.isOn = opts.invert
            iaSmoothRow.isHidden = isMono
            iaColorUpscaleRow.isHidden = isMono
            let smStep = Double((opts.smoothRadius / 0.075).rounded())
            iaSmoothRow.update(value: smStep, text: opts.smoothRadius < 0.05 ? L10n.t("关", "Off") : "\(Int(smStep))")
            iaColorUpscaleRow.update(value: opts.colorUpscale, text: String(format: "%.1f×", opts.colorUpscale))
        }

        // #2 参数调节
        card2.isHidden = opts.iaMaskMode
        if !opts.iaMaskMode {
            smartPresetBtn.tone = vm.isSmartPresetActive ? .active : .secondary
            expandBtn.isExpanded = vm.showAdvancedParams

            let showSmooth = (opts.mode != "mono" || opts.mixedLayout)
            smoothRow.isHidden = !showSmooth
            let smStep = Double((opts.smoothRadius / 0.075).rounded())
            smoothRow.update(value: smStep, text: opts.smoothRadius < 0.05 ? L10n.t("关", "Off") : "\(Int(smStep))")
            upscaleRow.update(value: opts.upscale, text: String(format: "%.1f×", opts.upscale))
            let deVal = Int(opts.detailEnhance.rounded())
            detailRow.update(value: Double(opts.detailEnhance), text: deVal == 0 ? L10n.t("关", "Off") : "\(deVal)")
            sharpenRow.update(value: Double(opts.sharpen), text: opts.sharpen < 0.05 ? L10n.t("关", "Off") : String(format: "%.1f", opts.sharpen))
            denoiseRow.update(value: Double(opts.denoise), text: opts.denoise == 0 ? L10n.t("关", "Off") : "\(opts.denoise)")

            advSectionStack.isHidden = !vm.showAdvancedParams
            if vm.showAdvancedParams {
                thrRowContainer.isHidden = !isMono
                thrPopUp.selectedValue = opts.thrMode
                invertSwitch.isOn = opts.invert
                fixedThrRow.isHidden = !(isMono && opts.thrMode == "fixed")
                fixedThrRow.update(value: Double(opts.fixedThr), text: "\(opts.fixedThr)")
                adaptWinRow.isHidden = !(isMono && opts.thrMode == "adaptive")
                adaptWinRow.update(value: Double(opts.adaptWin), text: "\(opts.adaptWin)")
                adaptOffRow.isHidden = !(isMono && opts.thrMode == "adaptive")
                adaptOffRow.update(value: Double(opts.adaptOff), text: "\(opts.adaptOff)")
                blurRow.update(value: Double(opts.blur), text: String(format: "%.2f", opts.blur))
                manualAngleRow.update(value: Double(opts.manualAngle), text: String(format: "%.1f°", opts.manualAngle))
                sharpRadiusRow.update(value: Double(opts.sharpRadius), text: String(format: "%.1f", opts.sharpRadius))
                brightnessRow.update(value: Double(opts.brightness), text: "\(Int(opts.brightness.rounded()))")
                contrastRow.update(value: Double(opts.contrast), text: "\(Int(opts.contrast.rounded()))")
            }
        }

        // #3 应用设置
        let applyTarget = vm.resolvedApplyTarget()
        let isInvalidRange = applyTarget.isFromText && !applyTarget.isValid
        if isInvalidRange {
            applyStatusLabel.stringValue = L10n.t("范围格式无效", "Invalid range")
            applyStatusLabel.textColor = LeafTheme.danger
        } else if applyTarget.isFromText {
            applyStatusLabel.stringValue = L10n.t("目标 \(applyTarget.pages.count) 页", "\(applyTarget.pages.count) pages")
            applyStatusLabel.textColor = LeafTheme.accent
        } else {
            applyStatusLabel.stringValue = L10n.t("侧栏已选 \(vm.selectedPages.count) 页", "\(vm.selectedPages.count) selected")
            applyStatusLabel.textColor = LeafTheme.textSecondary
        }
        applyRangeField.isInvalid = isInvalidRange
        if applyRangeField.textField.currentEditor() == nil {
            applyRangeField.text = vm.applyRangeText
        }

        rangePresetsCapsule.items = [
            LeafCapsuleSegmentItem(
                title: L10n.t("全部", "All"),
                isActive: vm.activeRangePreset == "all",
                isEnabled: hasDoc,
                opticalShiftX: 2.0,
                toolTip: L10n.t("填入全部页码（再次点击清空）", "Fill all pages (click again to clear)")
            ) { [weak self] in
                guard let self else { return }
                self.vm.selectApplyRangePreset(self.vm.activeRangePreset == "all" ? nil : "all")
            },
            LeafCapsuleSegmentItem(
                title: L10n.t("黑白", "Mono"),
                isActive: vm.activeRangePreset == "mono",
                isEnabled: hasDoc,
                opticalShiftX: -2.0,
                toolTip: L10n.t("填入所有黑白页码（再次点击清空）", "Fill all mono pages (click again to clear)")
            ) { [weak self] in
                guard let self else { return }
                self.vm.selectApplyRangePreset(self.vm.activeRangePreset == "mono" ? nil : "mono")
            }
        ]

        let canApply = hasDoc && applyTarget.isValid
        applyActionsCapsule.items = [
            LeafCapsuleSegmentItem(
                title: L10n.t("页面", "Page"),
                isActive: false,
                isEnabled: canApply,
                opticalShiftX: 1.5,
                toolTip: L10n.t("将当前页的页面调节（色阶/旋转/去黑边/图文混排/裁切）应用到目标页面", "Apply Page Adjust settings to target pages")
            ) { [weak self] in self?.vm.batchApply(scope: .pageAdjust) },
            LeafCapsuleSegmentItem(
                title: L10n.t("参数", "Params"),
                isActive: false,
                isEnabled: canApply,
                toolTip: L10n.t("将当前页的参数调节（放大/细节增强/锐化/降噪/阈值等）应用到目标页面", "Apply Parameter settings to target pages")
            ) { [weak self] in self?.vm.batchApply(scope: .toneParams) },
            LeafCapsuleSegmentItem(
                title: L10n.t("全部", "All"),
                isActive: false,
                isEnabled: canApply,
                opticalShiftX: -1.5,
                toolTip: L10n.t("将当前页的全部设置应用到目标页面", "Apply all current page settings to target pages")
            ) { [weak self] in self?.vm.batchApply(scope: .all) }
        ]

        // #4 导出设置
        let expTrimmed = opts.pageRange.trimmingCharacters(in: .whitespacesAndNewlines)
        let expParsed: [Int]? = (!expTrimmed.isEmpty && (vm.docInfo?.pageCount ?? 0) > 0)
            ? ScanPipeline.parsePageRangeStrict(expTrimmed, totalPages: vm.docInfo!.pageCount)
            : nil
        let isExpInvalid = !expTrimmed.isEmpty && expParsed == nil
        if isExpInvalid {
            exportStatusLabel.stringValue = L10n.t("范围格式无效", "Invalid range")
            exportStatusLabel.textColor = LeafTheme.danger
        } else if let pages = expParsed {
            exportStatusLabel.stringValue = L10n.t("目标 \(pages.count) 页", "\(pages.count) pages")
            exportStatusLabel.textColor = LeafTheme.accent
        } else {
            exportStatusLabel.stringValue = L10n.t("侧栏已选 \(vm.selectedPages.count) 页", "\(vm.selectedPages.count) selected")
            exportStatusLabel.textColor = LeafTheme.textSecondary
        }

        monoCodecPopUp.selectedValue = opts.monoCodec
        let qPct = (opts.jpegQuality * 100).rounded()
        jpegQualityRow.update(value: qPct, text: "\(Int(qPct))%")
        exportRangeField.isInvalid = isExpInvalid
        if exportRangeField.textField.currentEditor() == nil {
            exportRangeField.text = opts.pageRange
        }
        partExportBtn.isEnabled = hasDoc && !vm.studioRunning
        uniformWidthRow.toggleSwitch.isOn = opts.uniformWidth
        embedOCRRow.toggleSwitch.isOn = opts.embedOCRText
        exportOCRTextBtn.isEnabled = hasDoc && !vm.studioRunning

        // Fixed footer
        let showFooter = vm.studioRunning || vm.studioResult != nil
        footerDivider.isHidden = !showFooter
        footerContainer.isHidden = !showFooter
        exportProgressBox.isHidden = !vm.studioRunning
        exportProgressBar.progress = vm.studioProgress
        exportProgressMsg.stringValue = vm.studioProgressMsg

        if let res = vm.studioResult {
            resultBannerContainer.isHidden = false
            let key = "\(res.outputPath)|\(res.outputBytes)|\(res.wasPartial)"
            if lastResultPath != key {
                lastResultPath = key
                resultBannerContainer.subviews.forEach { $0.removeFromSuperview() }
                let banner = ExportResultBannerView(summary: res) { [weak self] in
                    self?.vm.revealInFinder(res.outputPath)
                }
                resultBannerContainer.addSubview(banner)
                NSLayoutConstraint.activate([
                    banner.topAnchor.constraint(equalTo: resultBannerContainer.topAnchor),
                    banner.leadingAnchor.constraint(equalTo: resultBannerContainer.leadingAnchor),
                    banner.trailingAnchor.constraint(equalTo: resultBannerContainer.trailingAnchor),
                    banner.bottomAnchor.constraint(equalTo: resultBannerContainer.bottomAnchor)
                ])
            }
        } else {
            resultBannerContainer.isHidden = true
            lastResultPath = nil
        }
    }
}

// MARK: - Flush-Right Rotating Disclosure Chevron Button

private final class LeafChevronToggleButton: NSControl {
    var isExpanded: Bool = false {
        didSet {
            guard isExpanded != oldValue else { return }
            toolTip = isExpanded ? L10n.t("收起更多参数", "Hide advanced parameters") : L10n.t("展开更多参数（阈值、柔化、反相、亮度对比度等）", "Show advanced parameters")
            let target: CGFloat = isExpanded ? 1.0 : 0.0
            if window != nil {
                anim.animate(from: angleFrac, to: target, duration: 0.18) { [weak self] v in
                    self?.angleFrac = v
                    self?.needsDisplay = true
                }
            } else {
                angleFrac = target
                needsDisplay = true
            }
        }
    }
    var onToggle: (() -> Void)?
    private let anim = LeafFloatAnimator()
    private var angleFrac: CGFloat = 0

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = L10n.t("展开更多参数（阈值、柔化、反相、亮度对比度等）", "Show advanced parameters")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: 16, height: 24) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        onToggle?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            guard let img = LeafTheme.symbolImage("chevron.right", pointSize: 11, weight: .semibold) else { return }
            let col = LeafTheme.blend(LeafTheme.textSecondary, LeafTheme.accent, t: angleFrac)
            let tinted = LeafTactileButton.tintedImage(img, color: col)
            let cx = bounds.width - tinted.size.width * 0.5 - 1
            let cy = bounds.height * 0.5
            ctx.saveGState()
            ctx.translateBy(x: cx, y: cy)
            ctx.rotate(by: angleFrac * .pi * 0.5)
            tinted.draw(in: CGRect(x: -tinted.size.width * 0.5, y: -tinted.size.height * 0.5, width: tinted.size.width, height: tinted.size.height), from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            ctx.restoreGState()
        }
    }
}
