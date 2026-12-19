import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import OSLog

/// 正在被用户按住 Command 从系统菜单栏拖出的第三方应用信息。
public struct DraggedMenuBarApp: Equatable, Sendable {
    public let bundleIdentifier: String
    public let displayName: String
    public let initialFrameCG: CGRect

    public init(bundleIdentifier: String, displayName: String, initialFrameCG: CGRect) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.initialFrameCG = initialFrameCG
    }
}

/// 跨进程 Command 拖入检测引擎：
/// 监听用户在系统菜单栏按住 Command 拖动第三方软件图标的全过程：
/// 1. Command 键接近菜单栏时低开销预热常显图标坐标与原版图腾快照；
/// 2. ⌘ + 左键按下时 0ms 锁定正在被拖动的第三方应用（热缓存 + AX 坐标兜底）；
/// 3. 拖动过程中实时判定是否进入 Psst! 图标有效接收区或已展开的独立收纳框；
/// 4. 松手时若在有效接收区内，立即触发收纳（附带 150ms 末帧防抖防止松手微滑漏判）。
public final class MenuBarDragTracker {
    /// Psst! 图标四周的有效吸附接收容差（pt），兼顾手感与 MenuBarAgent 拖动重排时的微小让位。
    public static let iconDropZoneHorizontalPadding: CGFloat = 14
    public static let iconDropZoneVerticalPadding: CGFloat = 10
    /// 松手前若刚离开接收区不超过 150ms 且距离仍在 24pt 内，视为有效松手落入（避免松手微滑）。
    public static let releaseGraceInterval: TimeInterval = 0.15

    private let logger = Logger(subsystem: "com.psst.menubar", category: "DragTracker")

    private let inventory: MenuBarInventoryProviding
    private let glyphStore: MenuBarGlyphStore
    private let ownBundleIdentifier: String?
    private let toggleIconAppKitFrameProvider: () -> CGRect?
    private let expandedTrayAppKitFrameProvider: () -> CGRect?
    private let displaysProvider: () -> [DisplayGeometry]
    private let mouseLocationProvider: () -> CGPoint
    private let nowProvider: () -> TimeInterval

    /// 拖入预反馈变化（true = 进入 Psst! 图标接收区，放大 1.10x；false = 离开复位）。
    public var onIconDropHighlightChanged: ((Bool) -> Void)?
    /// 外部拖动进入/在已展开收纳框内移动（传 AppKit 坐标与被拖应用，供收纳框实时让位预览；nil 表示离开收纳框）。
    public var onExternalDragOverTray: ((CGPoint?, DraggedMenuBarApp?) -> Void)?
    /// 用户松手确认收纳（参数：被拖应用，是否落在展开收纳框内及坐标，供精准定位插入索引）。
    public var onDropAccepted: ((DraggedMenuBarApp, CGPoint?, Bool) -> Void)?
    /// 零权限 / 未授权状态下，用户仍按住 Command 从菜单栏拖入 Psst! 图标并松手时触发（用于弹出快速选取或一键受限访问引导，杜绝“拖入毫无反应”）。
    public var onUnidentifiedDropRequested: (() -> Void)?
    /// 预热扫描观测到新的常显菜单栏应用时回调（供引擎补充白名单，防后台代理进程被误藏）。
    public var onObservedMenuBarBundles: ((Set<String>) -> Void)?

    private var monitorTokens: [Any] = []
    private var hotVisibleItems: [MenuBarItemSnapshot] = []
    private var lastWarmupAt: TimeInterval = -100
    private var isWarmingUp = false

    private var activeDraggedApp: DraggedMenuBarApp?
    private var isTrackingUnidentifiedDrag = false
    private var dragStartedAt: TimeInterval = 0
    private var isHoveringIconZone = false
    private var lastHoveredIconAt: TimeInterval = 0
    private var isHoveringTrayZone = false

    public var isTrackingExternalDrag: Bool {
        activeDraggedApp != nil || isTrackingUnidentifiedDrag
    }

    public init(
        inventory: MenuBarInventoryProviding,
        glyphStore: MenuBarGlyphStore,
        ownBundleIdentifier: String? = Bundle.main.bundleIdentifier,
        toggleIconAppKitFrameProvider: @escaping () -> CGRect?,
        expandedTrayAppKitFrameProvider: @escaping () -> CGRect?,
        displaysProvider: @escaping () -> [DisplayGeometry] = DisplayGeometry.currentDisplays,
        mouseLocationProvider: @escaping () -> CGPoint = { NSEvent.mouseLocation },
        nowProvider: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.inventory = inventory
        self.glyphStore = glyphStore
        self.ownBundleIdentifier = ownBundleIdentifier
        self.toggleIconAppKitFrameProvider = toggleIconAppKitFrameProvider
        self.expandedTrayAppKitFrameProvider = expandedTrayAppKitFrameProvider
        self.displaysProvider = displaysProvider
        self.mouseLocationProvider = mouseLocationProvider
        self.nowProvider = nowProvider
    }

    deinit {
        stop()
    }

    /// 启动极低开销的全局事件监听（仅在按下 Command 或拖动中执行轻量判断，平时零轮询）。
    public func start() {
        stop()
        warmupCache(force: true)

        if let flagsToken = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            self?.handleFlagsChanged(event.modifierFlags)
        }) {
            monitorTokens.append(flagsToken)
        }

        if let downToken = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] event in
            self?.handleGlobalMouseDown(at: NSEvent.mouseLocation, modifierFlags: event.modifierFlags)
        }) {
            monitorTokens.append(downToken)
        }

        if let dragToken = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged, handler: { [weak self] event in
            self?.handleGlobalMouseDragged(at: NSEvent.mouseLocation, modifierFlags: event.modifierFlags)
        }) {
            monitorTokens.append(dragToken)
        }

        if let upToken = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] _ in
            self?.handleGlobalMouseUp(at: NSEvent.mouseLocation)
        }) {
            monitorTokens.append(upToken)
        }
    }

    public func stop() {
        for token in monitorTokens {
            NSEvent.removeMonitor(token)
        }
        monitorTokens.removeAll()
        cancelActiveDrag()
    }

    /// 主动预热常显菜单栏图标坐标与原版高清截图缓存。
    public func warmupCache(force: Bool = false) {
        guard inventory.isAuthorized else { return }
        let now = nowProvider()
        if !force && (isWarmingUp || now - lastWarmupAt < 1.2) {
            return
        }
        isWarmingUp = true
        lastWarmupAt = now

        inventory.snapshot { [weak self] items, appearsHidden in
            guard let self else { return }
            self.isWarmingUp = false
            guard !appearsHidden else { return }

            let validItems = items.filter { item in
                guard let bid = item.bundleIdentifier,
                      bid != self.ownBundleIdentifier,
                      !PartitionResolver.systemOwners.contains(bid),
                      !bid.hasPrefix("com.apple.accessibility."),
                      !item.isUnreadable,
                      item.frame.width >= 6 else { return false }
                return true
            }
            self.hotVisibleItems = validItems
            // 把当前菜单栏所有可见非自身宿主（含后台代理/系统附加模块）同步给隐藏引擎白名单，杜绝误藏
            let allObservedBundles = Set(items.compactMap(\.bundleIdentifier).filter { $0 != self.ownBundleIdentifier })
            self.onObservedMenuBarBundles?(allObservedBundles)
            self.glyphStore.captureVisibleItems(validItems)
        }
    }

    /// 供单元测试或自动化验证直接注入热快照。
    public func injectHotVisibleItemsForTesting(_ items: [MenuBarItemSnapshot]) {
        self.hotVisibleItems = items
    }

    // MARK: - 可单测与真机共用的状态机入口

    public func handleFlagsChanged(_ flags: NSEvent.ModifierFlags) {
        guard flags.contains(.command) else {
            // 拖动过程中用户松开 Command 且未松开鼠标时不强行打断；仅在未起拖时跳过
            return
        }
        let point = mouseLocationProvider()
        if isNearMenuBar(appKitPoint: point, marginBelow: 140) {
            warmupCache(force: false)
        }
    }

    public func handleGlobalMouseDown(at appKitPoint: CGPoint, modifierFlags: NSEvent.ModifierFlags) {
        guard modifierFlags.contains(.command) else { return }
        guard isInsideMenuBarBand(appKitPoint: appKitPoint) else { return }

        // 若按在 Psst! 图标自身上，这是用户在拖动 Psst! 图标调整位置，不视为拖入其他软件
        if let ownFrame = toggleIconAppKitFrameProvider(),
           ownFrame.insetBy(dx: -2, dy: -2).contains(appKitPoint) {
            return
        }

        let cgPoint = appKitToCGPoint(appKitPoint)
        if let matched = matchDraggedAppFromHotCache(at: cgPoint) {
            beginDragSession(for: matched)
        } else if inventory.isAuthorized {
            // 热缓存未命中时异步用 AXUIElementCopyElementAtPosition 兜底探测，同时先开启未识别跟踪避免漏反馈
            beginUnidentifiedDragSession()
            probeDraggedAppViaAccessibility(at: cgPoint)
        } else {
            // 零权限状态：依然跟踪本次 Command 拖动轨迹，拖到 Psst! 图标上松手后弹出快速收纳/一键受限访问菜单
            beginUnidentifiedDragSession()
        }
    }

    public func handleGlobalMouseDragged(at appKitPoint: CGPoint, modifierFlags: NSEvent.ModifierFlags) {
        guard activeDraggedApp != nil || isTrackingUnidentifiedDrag else { return }

        let now = nowProvider()
        let hoveringIcon = isPointInIconDropZone(appKitPoint)
        let hoveringTray = isPointInExpandedTrayZone(appKitPoint)

        if hoveringIcon {
            lastHoveredIconAt = now
        }

        if hoveringIcon != isHoveringIconZone {
            isHoveringIconZone = hoveringIcon
            onIconDropHighlightChanged?(hoveringIcon)
        }

        if let dragged = activeDraggedApp {
            if hoveringTray {
                isHoveringTrayZone = true
                onExternalDragOverTray?(appKitPoint, dragged)
            } else if isHoveringTrayZone {
                isHoveringTrayZone = false
                onExternalDragOverTray?(nil, nil)
            }
        }
    }

    public func handleGlobalMouseUp(at appKitPoint: CGPoint) {
        if let dragged = activeDraggedApp {
            let now = nowProvider()

            let droppedOnTray = isPointInExpandedTrayZone(appKitPoint) || isHoveringTrayZone
            let droppedOnIconDirect = isPointInIconDropZone(appKitPoint)
            let droppedOnIconGrace = (now - lastHoveredIconAt <= Self.releaseGraceInterval)
                && isPointInIconDropZone(appKitPoint, extraPadding: 14)

            let accepted = droppedOnTray || droppedOnIconDirect || droppedOnIconGrace

            // 清理拖动状态
            let wasHoveringIcon = isHoveringIconZone
            let wasHoveringTray = isHoveringTrayZone
            activeDraggedApp = nil
            isTrackingUnidentifiedDrag = false
            isHoveringIconZone = false
            isHoveringTrayZone = false

            if wasHoveringTray {
                onExternalDragOverTray?(nil, nil)
            }
            if !accepted && wasHoveringIcon {
                onIconDropHighlightChanged?(false)
            }

            if accepted {
                logger.notice("Accepted drop into container: \(dragged.bundleIdentifier, privacy: .public) (onTray=\(droppedOnTray))")
                onDropAccepted?(dragged, droppedOnTray ? appKitPoint : nil, droppedOnTray)
                // 收纳落地后延迟刷新常显热缓存
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.warmupCache(force: true)
                }
            }
            return
        }

        guard isTrackingUnidentifiedDrag else { return }
        let now = nowProvider()
        let droppedOnIcon = isPointInIconDropZone(appKitPoint)
            || ((now - lastHoveredIconAt <= Self.releaseGraceInterval) && isPointInIconDropZone(appKitPoint, extraPadding: 14))
            || isPointInExpandedTrayZone(appKitPoint)
        let wasHoveringIcon = isHoveringIconZone

        isTrackingUnidentifiedDrag = false
        isHoveringIconZone = false
        isHoveringTrayZone = false

        if wasHoveringIcon {
            onIconDropHighlightChanged?(false)
        }
        if droppedOnIcon {
            logger.notice("Unidentified Command-drop onto container (tier=\(String(describing: self.inventory.accessTier), privacy: .public)); opening quick pick / restricted access guide")
            onUnidentifiedDropRequested?()
        }
    }

    // MARK: - 内部几何命中与 AX 兜底

    private func beginDragSession(for app: DraggedMenuBarApp) {
        activeDraggedApp = app
        isTrackingUnidentifiedDrag = false
        dragStartedAt = nowProvider()
        isHoveringIconZone = false
        isHoveringTrayZone = false
        lastHoveredIconAt = 0
        logger.debug("Started tracking menu bar Command-drag of \(app.bundleIdentifier, privacy: .public)")
    }

    private func beginUnidentifiedDragSession() {
        activeDraggedApp = nil
        isTrackingUnidentifiedDrag = true
        dragStartedAt = nowProvider()
        isHoveringIconZone = false
        isHoveringTrayZone = false
        lastHoveredIconAt = 0
    }

    private func cancelActiveDrag() {
        let hadHighlight = isHoveringIconZone
        let hadTray = isHoveringTrayZone
        activeDraggedApp = nil
        isTrackingUnidentifiedDrag = false
        isHoveringIconZone = false
        isHoveringTrayZone = false
        if hadHighlight { onIconDropHighlightChanged?(false) }
        if hadTray { onExternalDragOverTray?(nil, nil) }
    }

    private func matchDraggedAppFromHotCache(at cgPoint: CGPoint) -> DraggedMenuBarApp? {
        // 先精确命中，再按水平最近邻兜底（容差 6pt）
        if let exact = hotVisibleItems.first(where: { $0.frame.insetBy(dx: -4, dy: -4).contains(cgPoint) }),
           let bid = exact.bundleIdentifier {
            return DraggedMenuBarApp(
                bundleIdentifier: bid,
                displayName: exact.ownerName ?? bid,
                initialFrameCG: exact.frame
            )
        }
        let near = hotVisibleItems
            .filter { abs($0.frame.midY - cgPoint.y) <= 24 && abs($0.frame.midX - cgPoint.x) <= max($0.frame.width * 0.65, 16) }
            .min { abs($0.frame.midX - cgPoint.x) < abs($1.frame.midX - cgPoint.x) }
        if let near, let bid = near.bundleIdentifier {
            return DraggedMenuBarApp(
                bundleIdentifier: bid,
                displayName: near.ownerName ?? bid,
                initialFrameCG: near.frame
            )
        }
        return nil
    }

    private func probeDraggedAppViaAccessibility(at cgPoint: CGPoint) {
        let ownBundle = ownBundleIdentifier
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let systemWide = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(systemWide, 0.15)
            var found: AXUIElement?
            guard AXUIElementCopyElementAtPosition(systemWide, Float(cgPoint.x), Float(cgPoint.y), &found) == .success,
                  let element = found else {
                return
            }
            var pid: pid_t = 0
            guard AXUIElementGetPid(element, &pid) == .success,
                  let running = NSRunningApplication(processIdentifier: pid),
                  let bid = running.bundleIdentifier,
                  bid != ownBundle,
                  !PartitionResolver.systemOwners.contains(bid),
                  !bid.hasPrefix("com.apple.accessibility.") else {
                return
            }
            let app = DraggedMenuBarApp(
                bundleIdentifier: bid,
                displayName: running.localizedName ?? bid,
                initialFrameCG: CGRect(x: cgPoint.x - 14, y: cgPoint.y - 14, width: 28, height: 28)
            )
            DispatchQueue.main.async {
                guard let self, self.activeDraggedApp == nil else { return }
                // 仅当鼠标左键仍处于按下拖动状态时接管
                if NSEvent.pressedMouseButtons != 0 {
                    self.beginDragSession(for: app)
                }
            }
        }
    }

    private func isPointInIconDropZone(_ appKitPoint: CGPoint, extraPadding: CGFloat = 0) -> Bool {
        guard let iconFrame = toggleIconAppKitFrameProvider(), iconFrame.width > 0 else {
            return false
        }
        let zone = iconFrame.insetBy(
            dx: -(Self.iconDropZoneHorizontalPadding + extraPadding),
            dy: -(Self.iconDropZoneVerticalPadding + extraPadding)
        )
        return zone.contains(appKitPoint)
    }

    private func isPointInExpandedTrayZone(_ appKitPoint: CGPoint) -> Bool {
        guard let trayFrame = expandedTrayAppKitFrameProvider(), trayFrame.width > 0 else {
            return false
        }
        return trayFrame.insetBy(dx: -8, dy: -8).contains(appKitPoint)
    }

    private func isInsideMenuBarBand(appKitPoint: CGPoint) -> Bool {
        displaysProvider().contains { $0.appKitMenuBarBand.insetBy(dx: 0, dy: -4).contains(appKitPoint) }
    }

    private func isNearMenuBar(appKitPoint: CGPoint, marginBelow: CGFloat) -> Bool {
        displaysProvider().contains { d in
            let b = d.appKitMenuBarBand
            let r = CGRect(x: b.minX, y: b.minY - marginBelow, width: b.width, height: b.height + marginBelow)
            return r.contains(appKitPoint)
        }
    }

    private func appKitToCGPoint(_ appKitPoint: CGPoint) -> CGPoint {
        let primaryHeight = displaysProvider().first?.appKitFrame.maxY ?? NSScreen.screens.first?.frame.maxY ?? 0
        return CGPoint(x: appKitPoint.x, y: primaryHeight - appKitPoint.y)
    }
}
