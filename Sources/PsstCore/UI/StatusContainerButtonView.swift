import AppKit
import Foundation
import QuartzCore

/// Psst! 菜单栏容器图标视图（挂载于固定宽度的 NSStatusBarButton 内）：
/// - 采用透光跃步同形实心猫爪（优先使用打包的 `@1x / @2x` 原版光栅图，矢量 5 路径兜底）；
/// - 默认折叠朝右（`MenuCollapsed`），展开时精确水平镜像朝左（`MenuExpanded`）；
/// - 按 `effectiveAppearance` 显式着色（深色菜单栏纯白，浅色菜单栏纯黑），在 macOS 27 纯黑/毛玻璃菜单栏下 100% 清晰锐利；
/// - 外层状态项宽度恒定为 28pt，所有缩放动画在纯 `CALayer` 中心完成，零抖动、零偏移。
public final class StatusContainerButtonView: NSView {
    public static let fixedItemLength: CGFloat = 28
    public static let preFeedbackScale: CGFloat = 1.10
    public static let absorbContractScale: CGFloat = 0.88

    private let highlightLayer = CALayer()
    private let iconLayer = CALayer()
    private let collapsedTemplateImage = StatusBarGlyphs.collapsedPawImage()
    private let expandedTemplateImage = StatusBarGlyphs.expandedPawImage()

    private var isTrayExpanded = false
    private var isDropHighlighted = false
    private var storedCount = 0

    /// 供真机验收与自动化检测读取当前逻辑缩放系数。
    public private(set) var currentTargetScale: CGFloat = 1.0
    public private(set) var absorbAnimationCount: Int = 0
    /// 当前是否展示展开态（朝左镜像猫爪）。
    public var isShowingExpandedGlyph: Bool { isTrayExpanded }

    public var isReduceMotionEnabled: () -> Bool = {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupLayers()
    }

    private func setupLayers() {
        wantsLayer = true
        layer?.masksToBounds = false

        highlightLayer.cornerRadius = 5
        highlightLayer.opacity = 0
        layer?.addSublayer(highlightLayer)

        iconLayer.contentsGravity = .resizeAspect
        iconLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer?.addSublayer(iconLayer)

        refreshGlyphContents()
    }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlightLayer.frame = bounds.insetBy(dx: 2, dy: 2)
        iconLayer.bounds = CGRect(x: 0, y: 0, width: 18, height: 18)
        iconLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshGlyphContents()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshGlyphContents()
    }

    /// 忽略自身独立命中，将所有鼠标左/右键与 Command 拖动事件原样透传给宿主 NSStatusBarButton。
    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    public func updateState(trayExpanded: Bool, storedCount: Int) {
        let expandedChanged = (trayExpanded != isTrayExpanded)
        isTrayExpanded = trayExpanded
        self.storedCount = storedCount
        guard expandedChanged else { return }

        if !isReduceMotionEnabled() {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.13
            transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            iconLayer.add(transition, forKey: "psst.glyphFlip")
        }
        refreshGlyphContents()
    }

    /// 拖入预反馈：图标进入有效接收区时轻微放大（1.10x），拖离时自然复位（1.00x）。
    public func setDropTargetHighlighted(_ highlighted: Bool) {
        guard highlighted != isDropHighlighted else { return }
        isDropHighlighted = highlighted
        currentTargetScale = highlighted ? Self.preFeedbackScale : 1.0

        let reduceMotion = isReduceMotionEnabled()
        let duration: CFTimeInterval = 0.14

        updateHighlightBackdropColor()

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = highlightLayer.presentation()?.opacity ?? highlightLayer.opacity
        opacityAnim.toValue = highlighted ? Float(1.0) : Float(0.0)
        opacityAnim.duration = duration
        opacityAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        highlightLayer.opacity = highlighted ? 1.0 : 0.0
        highlightLayer.add(opacityAnim, forKey: "psst.dropHighlightOpacity")

        guard !reduceMotion else {
            iconLayer.removeAnimation(forKey: "psst.scale")
            iconLayer.transform = CATransform3DIdentity
            return
        }

        let targetTransform = highlighted
            ? CATransform3DMakeScale(Self.preFeedbackScale, Self.preFeedbackScale, 1.0)
            : CATransform3DIdentity

        let anim = CABasicAnimation(keyPath: "transform")
        anim.fromValue = iconLayer.presentation()?.transform ?? iconLayer.transform
        anim.toValue = targetTransform
        anim.duration = duration
        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        iconLayer.transform = targetTransform
        iconLayer.add(anim, forKey: "psst.scale")
    }

    /// 收纳成功回弹动效：轻微收缩（0.88x）后弹性回弹至原始尺寸（1.00x），形成物体落入容器的触感。
    public func playAbsorbFeedback() {
        absorbAnimationCount += 1
        isDropHighlighted = false
        currentTargetScale = 1.0

        let fadeOut = CABasicAnimation(keyPath: "opacity")
        fadeOut.fromValue = highlightLayer.presentation()?.opacity ?? highlightLayer.opacity
        fadeOut.toValue = Float(0.0)
        fadeOut.duration = 0.16
        highlightLayer.opacity = 0.0
        highlightLayer.add(fadeOut, forKey: "psst.dropHighlightOpacity")

        if isReduceMotionEnabled() {
            let pulse = CAKeyframeAnimation(keyPath: "opacity")
            pulse.values = [1.0, 0.52, 1.0]
            pulse.keyTimes = [0.0, 0.45, 1.0]
            pulse.duration = 0.17
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            iconLayer.add(pulse, forKey: "psst.absorbPulse")
            iconLayer.transform = CATransform3DIdentity
            return
        }

        let keyframe = CAKeyframeAnimation(keyPath: "transform.scale")
        keyframe.values = [Self.preFeedbackScale, Self.absorbContractScale, 1.03, 1.0]
        keyframe.keyTimes = [0.0, 0.40, 0.74, 1.0]
        keyframe.timingFunctions = [
            CAMediaTimingFunction(name: .easeIn),
            CAMediaTimingFunction(name: .easeOut),
            CAMediaTimingFunction(name: .easeInEaseOut)
        ]
        keyframe.duration = 0.19
        iconLayer.transform = CATransform3DIdentity
        iconLayer.add(keyframe, forKey: "psst.scale")
    }

    /// 获取渲染层实时的水平缩放值（用于真机动画曲线采样验收）。
    public func currentPresentedScale() -> CGFloat {
        let t = iconLayer.presentation()?.transform ?? iconLayer.transform
        return CGFloat(t.m11)
    }

    /// 生成指定颜色与缩放倍率的实心跃步猫爪 CGImage（使用模板 alpha 蒙版精确着色）。
    public static func renderTintedPawCGImage(
        from templateImage: NSImage,
        color: NSColor,
        scale: CGFloat
    ) -> CGImage? {
        let pxW = max(18, Int((StatusBarGlyphs.menuIconSize.width * scale).rounded()))
        let pxH = max(18, Int((StatusBarGlyphs.menuIconSize.height * scale).rounded()))
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        var proposed = NSRect(origin: .zero, size: StatusBarGlyphs.menuIconSize)
        guard let maskCG = templateImage.cgImage(
            forProposedRect: &proposed,
            context: nil,
            hints: [.ctm: AffineTransform(scale: scale)]
        ) else {
            return nil
        }

        let drawRect = CGRect(x: 0, y: 0, width: pxW, height: pxH)
        ctx.clip(to: drawRect, mask: maskCG)
        ctx.setFillColor(color.cgColor)
        ctx.fill(drawRect)
        return ctx.makeImage()
    }

    private func refreshGlyphContents() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let fgColor = isDark
            ? NSColor.white.withAlphaComponent(0.95)
            : NSColor.black.withAlphaComponent(0.88)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let template = isTrayExpanded ? expandedTemplateImage : collapsedTemplateImage

        if let cg = Self.renderTintedPawCGImage(from: template, color: fgColor, scale: scale) {
            iconLayer.contents = cg
            iconLayer.contentsScale = scale
        }
        updateHighlightBackdropColor()
    }

    private func updateHighlightBackdropColor() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        highlightLayer.backgroundColor = (isDark
            ? NSColor.white.withAlphaComponent(0.18)
            : NSColor.black.withAlphaComponent(0.12)).cgColor
    }
}
