import AppKit
import Foundation
import QuartzCore

/// 独立收纳框的纯函数布局计算器（无 UI 依赖，100% 单元测试覆盖）：
/// 精确计算自适应宽度、边缘钳位、多显示器定位、刘海避让与超宽横向滚动溢出。
public enum TrayLayoutCalculator {
    public static let trayHeight: CGFloat = 38
    public static let horizontalPadding: CGFloat = 8
    public static let itemSpacing: CGFloat = 4
    public static let gapBelowMenuBar: CGFloat = 4
    public static let screenEdgeMargin: CGFloat = 10
    public static let emptyTrayWidth: CGFloat = 198
    public static let minimumSlotWidth: CGFloat = 30
    public static let maximumSlotWidth: CGFloat = 84

    public struct LayoutResult: Equatable, Sendable {
        /// 独立收纳框在 AppKit 坐标系下的窗口区域。
        public let panelFrame: CGRect
        /// 内部内容总宽度（可能大于 panelFrame.width 以触发平滑横向滚动）。
        public let contentWidth: CGFloat
        /// 是否因超出屏幕可用宽度进入横向滚动溢出模式。
        public let isOverflowScrolling: Bool
        /// 每个槽位在内容坐标系中的帧矩形。
        public let slotFrames: [CGRect]
    }

    /// 根据当前槽位宽度列表、工具图标锚点与所在屏幕几何，计算最优窗口矩形与内部槽位坐标。
    public static func compute(
        slotWidths: [CGFloat],
        anchorAppKitFrame: CGRect,
        displays: [DisplayGeometry]
    ) -> LayoutResult {
        let display = DisplayGeometry.display(containingAppKitFrame: anchorAppKitFrame, in: displays)
            ?? displays.first
            ?? DisplayGeometry(appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080), primaryDisplayHeight: 1080, menuBarHeight: 30)

        let screenBounds = display.appKitFrame
        let maxAvailableWidth = max(120, screenBounds.width - screenEdgeMargin * 2)

        var frames: [CGRect] = []
        let contentWidth: CGFloat

        if slotWidths.isEmpty {
            contentWidth = emptyTrayWidth
        } else {
            var cursorX = horizontalPadding
            for rawWidth in slotWidths {
                let w = max(minimumSlotWidth, min(rawWidth, maximumSlotWidth))
                frames.append(CGRect(x: cursorX, y: 4, width: w, height: trayHeight - 8))
                cursorX += w + itemSpacing
            }
            contentWidth = cursorX - itemSpacing + horizontalPadding
        }

        let isOverflow = contentWidth > maxAvailableWidth
        let panelWidth = min(contentWidth, maxAvailableWidth)

        // 以 Psst! 工具图标水平中心为视觉锚点居中展开，自动钳位不超出屏幕左右边缘
        let idealMinX = anchorAppKitFrame.midX - panelWidth / 2
        let minAllowedX = screenBounds.minX + screenEdgeMargin
        let maxAllowedX = screenBounds.maxX - screenEdgeMargin - panelWidth
        let clampedMinX = max(minAllowedX, min(idealMinX, maxAllowedX))

        // 紧贴当前屏幕菜单栏底缘下方 gapBelowMenuBar（自然位于刘海下方区域，绝不被刘海遮挡）
        let menuBarBottomY = display.appKitMenuBarBand.minY
        let panelMinY = menuBarBottomY - gapBelowMenuBar - trayHeight

        let panelFrame = CGRect(
            x: clampedMinX.rounded(),
            y: panelMinY.rounded(),
            width: panelWidth.rounded(),
            height: trayHeight
        )

        return LayoutResult(
            panelFrame: panelFrame,
            contentWidth: contentWidth.rounded(),
            isOverflowScrolling: isOverflow,
            slotFrames: frames
        )
    }

    /// 给定内容坐标系中的水平坐标 x，计算拖动插入槽位索引（用于内部排序与外部拖入预览）。
    public static func insertionIndex(forContentX x: CGFloat, slotFrames: [CGRect]) -> Int {
        for (idx, frame) in slotFrames.enumerated() {
            if x < frame.midX {
                return idx
            }
        }
        return slotFrames.count
    }
}

/// 独立收纳框展示数据模型。
public struct TrayItemModel: Equatable {
    public let bundleIdentifier: String
    public let displayName: String
    public let image: NSImage
    public let slotWidth: CGFloat

    public init(bundleIdentifier: String, displayName: String, image: NSImage, slotWidth: CGFloat) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.image = image
        self.slotWidth = slotWidth
    }
}

/// 紧贴菜单栏下方展开的轻量、自适应原生毛玻璃独立收纳框：
/// - 非激活面板（绝不抢占前台应用焦点）；
/// - 尺寸随图标增减平滑过渡，零多余空白，超宽时支持横向平滑滚动；
/// - 展开后点击图标触发原软件真实左/右键/组合键菜单与弹窗；
/// - 展开后按住 Command 拖动内部图标实时让位排序，拖回系统菜单栏立即恢复常驻显示；
/// - 支持直接将外部常驻图标拖入已展开收纳框指定位置。
public final class AdaptiveTrayPanel: NSPanel {
    private let visualEffectView = NSVisualEffectView()
    private let scrollView = HorizontalPassthroughScrollView()
    private let canvasView = TrayCanvasView()

    public private(set) var isTrayVisible = false
    public private(set) var items: [TrayItemModel] = []
    public private(set) var lastLayout: TrayLayoutCalculator.LayoutResult?

    /// 点击内部图标回调（bundleID, 按键, 修饰键, 槽位屏幕 CG 矩形, 收纳框屏幕 CG 矩形）。
    public var onItemClicked: ((String, CGMouseButton, NSEvent.ModifierFlags, CGRect?, CGRect?) -> Void)?
    /// 点击空收纳框内置的 `+` 快速收纳按钮回调（零权限即刻可用）。
    public var onQuickPickRequested: (() -> Void)?
    /// 内部 Command 拖动完成重排回调（fromIndex, toIndex）。
    public var onItemReordered: ((Int, Int) -> Void)?
    /// 内部 Command 拖动拖出收纳框（恢复常驻菜单栏）回调。
    public var onItemDraggedOut: ((String) -> Void)?
    /// 拖动状态变更回调（供防误折叠守卫在内部拖动期间严禁折叠）。
    public var onInternalDragStateChanged: ((Bool) -> Void)?

    public var isReduceMotionEnabled: () -> Bool = {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private var lastAnchorFrame: CGRect = .zero

    public init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: TrayLayoutCalculator.emptyTrayWidth, height: TrayLayoutCalculator.trayHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        configureWindow()
        configureSubviews()
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }
    public override func animationResizeTime(_ newFrame: NSRect) -> TimeInterval { 0.18 }

    private func configureWindow() {
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 2)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    }

    private func configureSubviews() {
        visualEffectView.material = .popover
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.state = .active
        visualEffectView.wantsLayer = true
        visualEffectView.layer?.cornerRadius = 12
        visualEffectView.layer?.masksToBounds = true
        visualEffectView.layer?.borderWidth = 0.5
        updateBorderAppearance()

        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.borderType = .noBorder
        scrollView.autohidesScrollers = true
        scrollView.documentView = canvasView
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        visualEffectView.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: visualEffectView.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor)
        ])

        contentView = visualEffectView

        canvasView.onItemClicked = { [weak self] bid, btn, mods, slotAppKitRect in
            guard let self else { return }
            let slotCG = slotAppKitRect.map { self.appKitToCGRect($0) }
            let trayCG = self.isTrayVisible ? self.appKitToCGRect(self.frame) : nil
            self.onItemClicked?(bid, btn, mods, slotCG, trayCG)
        }
        canvasView.onQuickPickRequested = { [weak self] in
            self?.onQuickPickRequested?()
        }
        canvasView.onItemReordered = { [weak self] from, to in
            self?.onItemReordered?(from, to)
        }
        canvasView.onItemDraggedOut = { [weak self] bid in
            self?.onItemDraggedOut?(bid)
        }
        canvasView.onInternalDragStateChanged = { [weak self] dragging in
            self?.onInternalDragStateChanged?(dragging)
        }
    }

    /// 设置当前正在交互（菜单/弹窗打开中）的激活高亮槽位。
    public func setActiveBundleID(_ bundleID: String?) {
        canvasView.setActiveBundleID(bundleID)
    }

    /// 获取已展开收纳框在 CoreGraphics 坐标系下的屏幕区域。
    public var trayFrameCG: CGRect? {
        guard isTrayVisible else { return nil }
        return appKitToCGRect(frame)
    }

    private func appKitToCGRect(_ rect: CGRect) -> CGRect {
        let primaryHeight = DisplayGeometry.currentDisplays().first?.appKitFrame.maxY
            ?? NSScreen.screens.first?.frame.maxY
            ?? 0
        return CGRect(
            x: rect.minX,
            y: primaryHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    /// 展开独立收纳框（带克制的 180ms 锚点微缩放与淡入动效）。
    public func show(items: [TrayItemModel], anchorAppKitFrame: CGRect, displays: [DisplayGeometry] = DisplayGeometry.currentDisplays()) {
        self.items = items
        self.lastAnchorFrame = anchorAppKitFrame
        updateBorderAppearance()

        let layout = TrayLayoutCalculator.compute(
            slotWidths: items.map(\.slotWidth),
            anchorAppKitFrame: anchorAppKitFrame,
            displays: displays
        )
        self.lastLayout = layout

        canvasView.configure(items: items, layout: layout, animated: false)
        canvasView.frame = CGRect(x: 0, y: 0, width: layout.contentWidth, height: TrayLayoutCalculator.trayHeight)

        let reduceMotion = isReduceMotionEnabled()
        let finalFrame = layout.panelFrame

        if !isTrayVisible {
            isTrayVisible = true
            let startFrame = reduceMotion ? finalFrame : finalFrame.offsetBy(dx: 0, dy: 4)
            setFrame(startFrame, display: true)
            alphaValue = 0
            orderFrontRegardless()

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = reduceMotion ? 0.12 : 0.19
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.animator().alphaValue = 1
                if !reduceMotion {
                    self.animator().setFrame(finalFrame, display: true)
                }
            }
        } else {
            animateFrameTransition(to: finalFrame)
        }
    }

    /// 增减或重排图标时平滑更新收纳框内容与容器宽度，绝不留多余空白。
    public func updateItems(
        _ newItems: [TrayItemModel],
        anchorAppKitFrame: CGRect? = nil,
        displays: [DisplayGeometry] = DisplayGeometry.currentDisplays(),
        animated: Bool = true
    ) {
        self.items = newItems
        if let anchor = anchorAppKitFrame, anchor.width > 0 {
            self.lastAnchorFrame = anchor
        }
        let layout = TrayLayoutCalculator.compute(
            slotWidths: newItems.map(\.slotWidth),
            anchorAppKitFrame: lastAnchorFrame,
            displays: displays
        )
        self.lastLayout = layout
        canvasView.frame = CGRect(x: 0, y: 0, width: layout.contentWidth, height: TrayLayoutCalculator.trayHeight)
        canvasView.configure(items: newItems, layout: layout, animated: animated && !isReduceMotionEnabled())

        if isTrayVisible {
            if animated && !isReduceMotionEnabled() {
                animateFrameTransition(to: layout.panelFrame)
            } else {
                setFrame(layout.panelFrame, display: true)
            }
        }
    }

    /// 收起独立收纳框（160ms 克制淡出与轻回缩）。
    public func dismiss(animated: Bool = true) {
        guard isTrayVisible else { return }
        isTrayVisible = false
        canvasView.clearExternalInsertPreview()

        let reduceMotion = isReduceMotionEnabled() || !animated
        if reduceMotion {
            orderOut(nil)
            alphaValue = 1
            return
        }

        let targetFrame = frame.offsetBy(dx: 0, dy: 3)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            self.animator().alphaValue = 0
            self.animator().setFrame(targetFrame, display: true)
        }, completionHandler: { [weak self] in
            guard let self, !self.isTrayVisible else { return }
            self.orderOut(nil)
            self.alphaValue = 1
        })
    }

    /// 外部从菜单栏拖动图标进入已展开收纳框时，实时预览插入缝隙并让内部图标平滑让位。
    public func updateExternalDropPreview(atAppKitPoint point: CGPoint?, width: CGFloat = 32) {
        guard isTrayVisible else { return }
        guard let point else {
            canvasView.clearExternalInsertPreview()
            return
        }
        let localInWindow = convertPoint(fromScreen: point)
        let localInCanvas = canvasView.convert(localInWindow, from: nil)
        canvasView.setExternalInsertPreview(atContentX: localInCanvas.x, gapWidth: width)
    }

    /// 计算外部松手在已展开收纳框某点时对应的精确插入索引。
    public func insertionIndex(forAppKitPoint point: CGPoint) -> Int {
        let localInWindow = convertPoint(fromScreen: point)
        let localInCanvas = canvasView.convert(localInWindow, from: nil)
        return canvasView.currentInsertionIndex(forContentX: localInCanvas.x)
    }

    private func animateFrameTransition(to targetFrame: CGRect) {
        guard frame != targetFrame else { return }
        setFrame(targetFrame, display: true, animate: true)
    }

    private func updateBorderAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        visualEffectView.layer?.borderColor = (isDark
            ? NSColor.white.withAlphaComponent(0.16)
            : NSColor.black.withAlphaComponent(0.10)).cgColor
    }
}

// MARK: - 内部画布：渲染槽位、实时让位动画与 Command 内部拖动排序/拖出恢复

private final class TrayCanvasView: NSView {
    var onItemClicked: ((String, CGMouseButton, NSEvent.ModifierFlags, CGRect?) -> Void)?
    var onQuickPickRequested: (() -> Void)?
    var onItemReordered: ((Int, Int) -> Void)?
    var onItemDraggedOut: ((String) -> Void)?
    var onInternalDragStateChanged: ((Bool) -> Void)?

    private var itemModels: [TrayItemModel] = []
    private var slotViews: [TraySlotView] = []
    private let emptyLabel = NSTextField(labelWithString: "⌘ 拖入图标，或点 + 收纳")
    private let quickAddButton = NSButton(title: "+", target: nil, action: nil)
    private let insertMarker = CALayer()
    private var activeBundleID: String?

    private var externalPreviewIndex: Int?
    private var externalGapWidth: CGFloat = 32

    // 内部 Command 拖动状态
    private var draggingSourceIndex: Int?
    private var draggingTargetIndex: Int?
    private var draggingOutside = false
    private var dragGhostWindow: DragGhostWindow?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        emptyLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true
        addSubview(emptyLabel)

        quickAddButton.target = self
        quickAddButton.action = #selector(handleQuickAddClick)
        quickAddButton.bezelStyle = .rounded
        quickAddButton.controlSize = .small
        quickAddButton.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        quickAddButton.toolTip = "零权限快速选取要收纳的应用"
        quickAddButton.isHidden = true
        addSubview(quickAddButton)

        insertMarker.cornerRadius = 1.5
        insertMarker.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor
        insertMarker.isHidden = true
        layer?.addSublayer(insertMarker)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func configure(items: [TrayItemModel], layout: TrayLayoutCalculator.LayoutResult, animated: Bool) {
        self.itemModels = items
        emptyLabel.isHidden = !items.isEmpty
        quickAddButton.isHidden = !items.isEmpty
        if items.isEmpty {
            emptyLabel.frame = CGRect(x: 10, y: 11, width: max(120, layout.contentWidth - 44), height: 16)
            quickAddButton.frame = CGRect(x: layout.contentWidth - 32, y: 8, width: 22, height: 22)
        }

        // 复用相同 bundleID 的视图以获得丝滑的位移动画
        var existingByID: [String: TraySlotView] = [:]
        for v in slotViews { existingByID[v.bundleIdentifier] = v }

        var nextViews: [TraySlotView] = []
        for (idx, model) in items.enumerated() {
            let targetFrame = idx < layout.slotFrames.count ? layout.slotFrames[idx] : .zero
            let view: TraySlotView
            if let reused = existingByID.removeValue(forKey: model.bundleIdentifier) {
                reused.update(model: model, index: idx)
                view = reused
            } else {
                view = TraySlotView(model: model, index: idx)
                view.frame = targetFrame
                view.alphaValue = animated ? 0 : 1
                wireSlotView(view)
                addSubview(view)
            }
            nextViews.append(view)
        }

        // 移除已不在容器中的旧槽位
        for obsolete in existingByID.values {
            obsolete.removeFromSuperview()
        }

        slotViews = nextViews
        applyActiveSelection()
        relayoutSlots(animated: animated)
    }

    func setActiveBundleID(_ bundleID: String?) {
        activeBundleID = bundleID
        applyActiveSelection()
    }

    private func applyActiveSelection() {
        for view in slotViews {
            view.setSelected(view.bundleIdentifier == activeBundleID)
        }
    }

    @objc private func handleQuickAddClick() {
        onQuickPickRequested?()
    }

    func setExternalInsertPreview(atContentX x: CGFloat, gapWidth: CGFloat) {
        let baseFrames = computeBaseSlotFrames()
        let idx = TrayLayoutCalculator.insertionIndex(forContentX: x, slotFrames: baseFrames)
        if externalPreviewIndex != idx || abs(externalGapWidth - gapWidth) > 1 {
            externalPreviewIndex = idx
            externalGapWidth = gapWidth
            relayoutSlots(animated: true)
        }
    }

    func clearExternalInsertPreview() {
        guard externalPreviewIndex != nil else { return }
        externalPreviewIndex = nil
        insertMarker.isHidden = true
        relayoutSlots(animated: true)
    }

    func currentInsertionIndex(forContentX x: CGFloat) -> Int {
        if let idx = externalPreviewIndex { return idx }
        return TrayLayoutCalculator.insertionIndex(forContentX: x, slotFrames: computeBaseSlotFrames())
    }

    // MARK: - 内部槽位连线与 Command 拖动排序/拖出恢复

    private func wireSlotView(_ view: TraySlotView) {
        view.onClick = { [weak self, weak view] bid, button, modifiers in
            guard let self else { return }
            let slotScreenRect: CGRect?
            if let view, let win = view.window {
                let inWindow = view.convert(view.bounds, to: nil)
                slotScreenRect = win.convertToScreen(inWindow)
            } else {
                slotScreenRect = nil
            }
            self.onItemClicked?(bid, button, modifiers, slotScreenRect)
        }

        view.onCommandDragBegan = { [weak self] index, screenPoint in
            guard let self, self.itemModels.indices.contains(index) else { return }
            self.draggingSourceIndex = index
            self.draggingTargetIndex = index
            self.draggingOutside = false
            self.onInternalDragStateChanged?(true)

            let model = self.itemModels[index]
            let ghost = DragGhostWindow(image: model.image, size: CGSize(width: model.slotWidth, height: 30))
            ghost.move(toScreenCenter: screenPoint, showEjectHint: false)
            ghost.orderFrontRegardless()
            self.dragGhostWindow = ghost

            if self.slotViews.indices.contains(index) {
                self.slotViews[index].animator().alphaValue = 0.22
            }
        }

        view.onCommandDragMoved = { [weak self] screenPoint in
            guard let self, self.draggingSourceIndex != nil, let win = self.window else { return }
            // 判断是否拖出了收纳框有效范围（向上拖回菜单栏或拖离收纳框 22pt）
            let expandedBounds = win.frame.insetBy(dx: -22, dy: -22)
            let isOutside = !expandedBounds.contains(screenPoint)
            self.draggingOutside = isOutside
            self.dragGhostWindow?.move(toScreenCenter: screenPoint, showEjectHint: isOutside)

            if isOutside {
                self.draggingTargetIndex = nil
                self.relayoutSlots(animated: true)
            } else {
                let inWindow = win.convertPoint(fromScreen: screenPoint)
                let inCanvas = self.convert(inWindow, from: nil)
                let baseFrames = self.computeBaseSlotFrames()
                let targetIdx = max(0, min(TrayLayoutCalculator.insertionIndex(forContentX: inCanvas.x, slotFrames: baseFrames), self.itemModels.count - 1))
                if targetIdx != self.draggingTargetIndex {
                    self.draggingTargetIndex = targetIdx
                    self.relayoutSlots(animated: true)
                }
            }
        }

        view.onCommandDragEnded = { [weak self] _ in
            guard let self, let sourceIdx = self.draggingSourceIndex else { return }
            let outside = self.draggingOutside
            let targetIdx = self.draggingTargetIndex
            let draggedID = self.itemModels.indices.contains(sourceIdx) ? self.itemModels[sourceIdx].bundleIdentifier : nil

            self.dragGhostWindow?.orderOut(nil)
            self.dragGhostWindow = nil
            self.draggingSourceIndex = nil
            self.draggingTargetIndex = nil
            self.draggingOutside = false
            self.onInternalDragStateChanged?(false)

            if self.slotViews.indices.contains(sourceIdx) {
                self.slotViews[sourceIdx].alphaValue = 1.0
            }

            if outside, let bid = draggedID {
                self.onItemDraggedOut?(bid)
            } else if let targetIdx, targetIdx != sourceIdx {
                self.onItemReordered?(sourceIdx, targetIdx)
            } else {
                self.relayoutSlots(animated: true)
            }
        }
    }

    private func computeBaseSlotFrames() -> [CGRect] {
        var frames: [CGRect] = []
        var x = TrayLayoutCalculator.horizontalPadding
        for model in itemModels {
            let w = max(TrayLayoutCalculator.minimumSlotWidth, min(model.slotWidth, TrayLayoutCalculator.maximumSlotWidth))
            frames.append(CGRect(x: x, y: 4, width: w, height: TrayLayoutCalculator.trayHeight - 8))
            x += w + TrayLayoutCalculator.itemSpacing
        }
        return frames
    }

    private func relayoutSlots(animated: Bool) {
        guard !slotViews.isEmpty else {
            insertMarker.isHidden = true
            return
        }

        // 计算视觉显示顺序（考虑内部拖动实时让位或外部拖入缝隙预览）
        var orderedViews = slotViews
        if let src = draggingSourceIndex, orderedViews.indices.contains(src) {
            let moving = orderedViews.remove(at: src)
            if !draggingOutside, let dst = draggingTargetIndex {
                let clamped = max(0, min(dst, orderedViews.count))
                orderedViews.insert(moving, at: clamped)
            } else {
                // 拖出收纳框预览：其余槽位平滑合拢，被拖出的视图淡出停在末尾
                orderedViews.append(moving)
            }
        }

        var cursorX = TrayLayoutCalculator.horizontalPadding
        var markerX: CGFloat?

        let applyLayout = {
            for (visualIdx, view) in orderedViews.enumerated() {
                if let extIdx = self.externalPreviewIndex, extIdx == visualIdx {
                    markerX = cursorX + 1
                    cursorX += self.externalGapWidth * 0.45
                }
                let isEjectingView = self.draggingOutside && self.draggingSourceIndex != nil && view === self.slotViews[self.draggingSourceIndex!]
                let w = view.slotWidth
                let targetFrame = CGRect(x: cursorX, y: 4, width: w, height: TrayLayoutCalculator.trayHeight - 8)
                if animated {
                    view.animator().frame = targetFrame
                    view.animator().alphaValue = isEjectingView ? 0.0 : (view === self.draggingSourceIndex.flatMap { self.slotViews[$0] } ? 0.22 : 1.0)
                } else {
                    view.frame = targetFrame
                    view.alphaValue = isEjectingView ? 0.0 : 1.0
                }
                if !isEjectingView {
                    cursorX += w + TrayLayoutCalculator.itemSpacing
                }
            }
            if let extIdx = self.externalPreviewIndex, extIdx >= orderedViews.count {
                markerX = cursorX
            }
        }

        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                applyLayout()
            }
        } else {
            applyLayout()
        }

        if let markerX {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            insertMarker.isHidden = false
            insertMarker.frame = CGRect(x: markerX, y: 7, width: 2.5, height: TrayLayoutCalculator.trayHeight - 14)
            CATransaction.commit()
        } else {
            insertMarker.isHidden = true
        }
    }
}

// MARK: - 单个收纳槽位视图（悬停高亮、真实左/右键/Option 点击、Command 拖动起拖）

private final class TraySlotView: NSView {
    let bundleIdentifier: String
    private(set) var index: Int
    private(set) var slotWidth: CGFloat

    private let imageView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isSelected = false
    private var isCommandDragging = false

    var onClick: ((String, CGMouseButton, NSEvent.ModifierFlags) -> Void)?
    var onCommandDragBegan: ((Int, CGPoint) -> Void)?
    var onCommandDragMoved: ((CGPoint) -> Void)?
    var onCommandDragEnded: ((CGPoint) -> Void)?

    init(model: TrayItemModel, index: Int) {
        self.bundleIdentifier = model.bundleIdentifier
        self.index = index
        self.slotWidth = model.slotWidth
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 7
        toolTip = model.displayName

        imageView.imageScaling = .scaleProportionallyDown
        imageView.imageAlignment = .alignCenter
        imageView.image = model.image
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        NSLayoutConstraint.activate([
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            imageView.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -6),
            imageView.heightAnchor.constraint(lessThanOrEqualToConstant: 22)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func update(model: TrayItemModel, index: Int) {
        self.index = index
        self.slotWidth = model.slotWidth
        self.toolTip = model.displayName
        self.imageView.image = model.image
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateHoverStyle()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateHoverStyle()
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            isCommandDragging = true
            onCommandDragBegan?(index, NSEvent.mouseLocation)
        } else {
            onClick?(bundleIdentifier, .left, event.modifierFlags)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isCommandDragging else { return }
        onCommandDragMoved?(NSEvent.mouseLocation)
    }

    override func mouseUp(with event: NSEvent) {
        guard isCommandDragging else { return }
        isCommandDragging = false
        onCommandDragEnded?(NSEvent.mouseLocation)
    }

    override func rightMouseDown(with event: NSEvent) {
        onClick?(bundleIdentifier, .right, event.modifierFlags)
    }

    func setSelected(_ selected: Bool) {
        guard isSelected != selected else { return }
        isSelected = selected
        updateHoverStyle()
    }

    private func updateHoverStyle() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if isSelected {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.34 : 0.22).cgColor
        } else if isHovered {
            layer?.backgroundColor = (isDark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.08)).cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}

// MARK: - 拖动跟随半透明浮影窗口

private final class DragGhostWindow: NSPanel {
    private let container = NSVisualEffectView()
    private let iconView = NSImageView()
    private let badge = NSTextField(labelWithString: "移出")

    init(image: NSImage, size: CGSize) {
        let panelSize = CGSize(width: max(34, size.width + 6), height: 32)
        super.init(
            contentRect: CGRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 5)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

        container.material = .popover
        container.blendingMode = .behindWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 8
        container.layer?.masksToBounds = true
        container.alphaValue = 0.92

        iconView.image = image
        iconView.imageScaling = .scaleProportionallyDown
        iconView.frame = CGRect(x: 4, y: 5, width: panelSize.width - 8, height: 22)
        container.addSubview(iconView)

        badge.font = NSFont.systemFont(ofSize: 9, weight: .semibold)
        badge.textColor = .white
        badge.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.9)
        badge.drawsBackground = true
        badge.isBezeled = false
        badge.alignment = .center
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 4
        badge.layer?.masksToBounds = true
        badge.frame = CGRect(x: panelSize.width - 26, y: 1, width: 24, height: 12)
        badge.isHidden = true
        container.addSubview(badge)

        contentView = container
    }

    func move(toScreenCenter point: CGPoint, showEjectHint: Bool) {
        let origin = CGPoint(x: (point.x - frame.width / 2).rounded(), y: (point.y - frame.height / 2).rounded())
        setFrameOrigin(origin)
        badge.isHidden = !showEjectHint
    }
}

// MARK: - 支持垂直滚轮映射为横向平滑滚动的 ScrollView

private final class HorizontalPassthroughScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX), let doc = documentView {
            var origin = contentView.bounds.origin
            let maxX = max(0, doc.frame.width - contentView.bounds.width)
            origin.x = max(0, min(maxX, origin.x - event.scrollingDeltaY))
            contentView.scroll(to: origin)
            reflectScrolledClipView(contentView)
            return
        }
        super.scrollWheel(with: event)
    }
}
