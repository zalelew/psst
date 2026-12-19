import AppKit
import Foundation

/// 定时调度抽象（便于在单元测试中驱动虚拟时钟验证 500ms 离开/重入取消与弹窗等待）。
public protocol TimerScheduling: AnyObject {
    func schedule(after delay: TimeInterval, block: @escaping () -> Void) -> AnyObject
    func cancel(_ token: AnyObject)
}

/// 基于 DispatchSourceTimer 的低功耗主队列调度器。
public final class MainQueueTimerScheduler: TimerScheduling {
    public init() {}

    public func schedule(after delay: TimeInterval, block: @escaping () -> Void) -> AnyObject {
        let workItem = DispatchWorkItem(block: block)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        return workItem
    }

    public func cancel(_ token: AnyObject) {
        (token as? DispatchWorkItem)?.cancel()
    }
}

/// 全局鼠标与键盘修饰键监听抽象。
public protocol GlobalEventMonitoring: AnyObject {
    func addGlobalMonitor(mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> Void) -> Any?
    func addLocalMonitor(mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) -> Any?
    func removeMonitor(_ token: Any)
}

public final class SystemGlobalEventMonitor: GlobalEventMonitoring {
    public init() {}

    public func addGlobalMonitor(mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> Void) -> Any? {
        NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler)
    }

    public func addLocalMonitor(mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: mask, handler: handler)
    }

    public func removeMonitor(_ token: Any) {
        NSEvent.removeMonitor(token)
    }
}

/// 事件驱动的自动折叠与防误折叠状态机：
/// - 折叠态零监听器、零定时器、CPU 占用接近 0；
/// - 展开态监听鼠标移出收纳区域，延迟 `autoCollapseDelay`（默认 500ms）后检查五重守卫再折叠；
/// - 鼠标重新移入收纳区立刻取消折叠；
/// - 用户操作下拉菜单、二级菜单、Popover 弹窗或按住 Command 拖动图标时严禁提前折叠，操作结束后自动恢复收纳；
/// - 点击菜单栏及活跃弹窗以外的其他区域时自动折叠。
public final class AutoCollapseController {
    /// 菜单栏下缘向下延伸的平滑容差（防止鼠标贴着图标底缘移动时抖动误触发离开）。
    public static let leaveToleranceBelowMenuBar: CGFloat = 8
    /// 弹窗/菜单打开期间等待操作结束的复检间隔（仅在已触发离开且有弹窗存在时短时启用）。
    public static let activeInteractionRecheckInterval: TimeInterval = 0.25
    /// 点击外部区域后的极短防抖，给二级弹窗或菜单切换留出渲染帧。
    public static let outsideClickSettleDelay: TimeInterval = 0.12

    private let settings: PsstSettings
    private let interactionGuard: InteractionGuard
    private let scheduler: TimerScheduling
    private let eventMonitor: GlobalEventMonitoring
    private let displaysProvider: () -> [DisplayGeometry]
    private let mouseLocationProvider: () -> CGPoint
    /// 可选：当前已展开独立收纳框的 AppKit 屏幕区域（与菜单栏共同构成收纳有效区，防移入收纳框时误折叠）。
    public var expandedTrayFrameProvider: () -> CGRect? = { nil }
    /// 可选：Psst! 菜单栏锚点图标的 AppKit 屏幕区域（用于与下方收纳框形成无缝桥接带）。
    public var anchorFrameProvider: () -> CGRect? = { nil }

    public var onRequestCollapse: (() -> Void)?
    public var onDragEndedInMenuBar: (() -> Void)?

    private var isMonitoringExpandedState = false
    private var pendingCollapseToken: AnyObject?
    private var recheckToken: AnyObject?
    private var outsideClickToken: AnyObject?
    private var monitorTokens: [Any] = []
    private var pointerWasOutsideRegion = false

    public var hasPendingCollapseTimer: Bool {
        pendingCollapseToken != nil
    }

    public var isWaitingForInteractionToEnd: Bool {
        recheckToken != nil
    }

    public init(
        settings: PsstSettings,
        interactionGuard: InteractionGuard,
        scheduler: TimerScheduling = MainQueueTimerScheduler(),
        eventMonitor: GlobalEventMonitoring = SystemGlobalEventMonitor(),
        displaysProvider: @escaping () -> [DisplayGeometry] = DisplayGeometry.currentDisplays,
        mouseLocationProvider: @escaping () -> CGPoint = { NSEvent.mouseLocation }
    ) {
        self.settings = settings
        self.interactionGuard = interactionGuard
        self.scheduler = scheduler
        self.eventMonitor = eventMonitor
        self.displaysProvider = displaysProvider
        self.mouseLocationProvider = mouseLocationProvider
    }

    deinit {
        stopMonitoring()
    }

    /// 展开态启动监听与基线记录。
    public func beginMonitoringExpandedBar() {
        stopMonitoring()
        isMonitoringExpandedState = true
        pointerWasOutsideRegion = false
        interactionGuard.captureExpansionBaseline()
        installExpandedMonitors()
    }

    /// 折叠态彻底卸载全部监听器与定时器，实现静置零 CPU 消耗。
    public func stopMonitoring() {
        isMonitoringExpandedState = false
        cancelAllTimers()
        for token in monitorTokens {
            eventMonitor.removeMonitor(token)
        }
        monitorTokens.removeAll()
        interactionGuard.isDraggingMenuBarItem = false
        interactionGuard.isCommandKeyHeldInMenuBar = false
        interactionGuard.resetDeferral()
    }

    // MARK: - 可由外部事件或单元测试直接驱动的核心处理入口

    /// 处理鼠标移动（AppKit 屏幕坐标）。
    public func handlePointerMoved(to appKitPoint: CGPoint, modifierFlags: NSEvent.ModifierFlags = []) {
        guard isMonitoringExpandedState else { return }

        let inRegion = isPointInsideMenuBarZone(appKitPoint)
        interactionGuard.isCommandKeyHeldInMenuBar = inRegion && modifierFlags.contains(.command)

        if inRegion {
            // 重新移入菜单栏/收纳区域，立即取消待折叠与等待任务
            pointerWasOutsideRegion = false
            cancelCollapseTimer()
            cancelRecheckTimer()
            return
        }

        // 鼠标已离开收纳区域
        pointerWasOutsideRegion = true
        guard settings.autoCollapseEnabled else { return }

        if pendingCollapseToken == nil && recheckToken == nil {
            armCollapseTimer(delay: settings.autoCollapseDelay)
        }
    }

    /// 处理鼠标按下事件（AppKit 屏幕坐标）。
    public func handleMouseDown(at appKitPoint: CGPoint, modifierFlags: NSEvent.ModifierFlags) {
        guard isMonitoringExpandedState else { return }

        let inZone = isPointInsideMenuBarZone(appKitPoint)
        if inZone {
            // 在菜单栏内按下（点击图标或开始 Command 拖动）立即取消任何待折叠任务
            cancelAllTimers()
            if modifierFlags.contains(.command) {
                interactionGuard.isDraggingMenuBarItem = true
                interactionGuard.isCommandKeyHeldInMenuBar = true
            }
            return
        }

        // 点击发生在菜单栏之外：先判断是否命中正在展开的下拉菜单或 Popover 弹窗内部
        let cgPoint = appKitToCGPoint(appKitPoint)
        if interactionGuard.isPointInsideActivePopup(cgPoint) {
            // 用户正在操作菜单或弹窗内部控件，严禁折叠
            cancelCollapseTimer()
            return
        }

        // 点击其他普通区域：短时防抖后校验是否真的无活跃弹窗再自动折叠
        cancelOutsideClickTimer()
        outsideClickToken = scheduler.schedule(after: Self.outsideClickSettleDelay) { [weak self] in
            guard let self, self.isMonitoringExpandedState else { return }
            self.outsideClickToken = nil
            if self.interactionGuard.activeBlockingReason() == nil {
                self.triggerCollapse()
            } else {
                // 若刚才的点击打开了二级菜单或仍有活跃弹窗，转入结束等待
                self.scheduleInteractionRecheck()
            }
        }
    }

    /// 处理鼠标拖动事件。
    public func handleMouseDragged(at appKitPoint: CGPoint, modifierFlags: NSEvent.ModifierFlags) {
        guard isMonitoringExpandedState else { return }
        if modifierFlags.contains(.command) || isPointInsideMenuBarZone(appKitPoint) {
            interactionGuard.isDraggingMenuBarItem = true
            cancelAllTimers()
        }
    }

    /// 处理鼠标抬起事件（用于感知 Command 拖动图标完成）。
    public func handleMouseUp(at appKitPoint: CGPoint, modifierFlags: NSEvent.ModifierFlags) {
        guard isMonitoringExpandedState else { return }
        let wasDragging = interactionGuard.isDraggingMenuBarItem
        interactionGuard.isDraggingMenuBarItem = false
        interactionGuard.isCommandKeyHeldInMenuBar = modifierFlags.contains(.command) && isPointInsideMenuBarZone(appKitPoint)

        if wasDragging {
            // 拖动松手后延迟一小会儿通知引擎重新扫描菜单栏以记忆新的收纳分区与排序
            _ = scheduler.schedule(after: 0.25) { [weak self] in
                self?.onDragEndedInMenuBar?()
            }
        }

        // 拖动或按压结束后，若鼠标已不在菜单栏内且启用了自动折叠，恢复倒计时
        if !isPointInsideMenuBarZone(appKitPoint), settings.autoCollapseEnabled {
            pointerWasOutsideRegion = true
            if pendingCollapseToken == nil && recheckToken == nil {
                armCollapseTimer(delay: settings.autoCollapseDelay)
            }
        }
    }

    /// 处理键盘修饰键变化（实时捕捉 Command 键按下与松开）。
    public func handleFlagsChanged(_ modifierFlags: NSEvent.ModifierFlags) {
        guard isMonitoringExpandedState else { return }
        let point = mouseLocationProvider()
        let inZone = isPointInsideMenuBarZone(point)
        let cmdHeld = modifierFlags.contains(.command)
        interactionGuard.isCommandKeyHeldInMenuBar = inZone && cmdHeld
        if cmdHeld && inZone {
            cancelAllTimers()
        }
    }

    /// 判断某个 AppKit 屏幕坐标点是否位于有效收纳区域内（含已展开独立收纳框、锚点桥接带与菜单栏容差带）。
    public func isPointInsideMenuBarZone(_ appKitPoint: CGPoint) -> Bool {
        if let trayFrame = expandedTrayFrameProvider(), trayFrame.width > 0 {
            // 独立收纳框本身及其向上连通至菜单栏的过渡桥接区
            let expandedTray = trayFrame.insetBy(dx: -8, dy: -6)
            if expandedTray.contains(appKitPoint) {
                return true
            }
            if let anchor = anchorFrameProvider(), anchor.width > 0 {
                let bridge = trayFrame.union(anchor).insetBy(dx: -8, dy: -4)
                if bridge.contains(appKitPoint) {
                    return true
                }
            }
        }
        let displays = displaysProvider()
        return displays.contains { display in
            let band = display.appKitMenuBarBand
            let tolerantZone = CGRect(
                x: band.minX,
                y: band.minY - Self.leaveToleranceBelowMenuBar,
                width: band.width,
                height: band.height + Self.leaveToleranceBelowMenuBar
            )
            return tolerantZone.contains(appKitPoint)
        }
    }

    // MARK: - 内部调度与监听

    private func armCollapseTimer(delay: TimeInterval) {
        cancelCollapseTimer()
        pendingCollapseToken = scheduler.schedule(after: delay) { [weak self] in
            guard let self, self.isMonitoringExpandedState else { return }
            self.pendingCollapseToken = nil
            self.evaluateAndCollapseOrDefer()
        }
    }

    private func evaluateAndCollapseOrDefer() {
        guard isMonitoringExpandedState else { return }

        // 二次确认指针确实还在菜单栏外
        let currentPoint = mouseLocationProvider()
        if isPointInsideMenuBarZone(currentPoint) {
            pointerWasOutsideRegion = false
            return
        }

        if interactionGuard.activeBlockingReason() != nil {
            // 正在操作菜单/二级菜单/弹窗/拖动，推迟折叠并等待操作结束
            scheduleInteractionRecheck()
            return
        }

        triggerCollapse()
    }

    private func scheduleInteractionRecheck() {
        cancelRecheckTimer()
        recheckToken = scheduler.schedule(after: Self.activeInteractionRecheckInterval) { [weak self] in
            guard let self, self.isMonitoringExpandedState else { return }
            self.recheckToken = nil

            let currentPoint = self.mouseLocationProvider()
            if self.isPointInsideMenuBarZone(currentPoint) {
                self.pointerWasOutsideRegion = false
                return
            }

            if self.interactionGuard.activeBlockingReason() != nil {
                // 操作仍在进行中，继续守护
                self.scheduleInteractionRecheck()
            } else if self.settings.autoCollapseEnabled {
                // 弹窗/菜单刚刚关闭且鼠标仍在菜单栏外，再给用户一个完整的离开延迟缓冲后优雅折叠
                self.armCollapseTimer(delay: self.settings.autoCollapseDelay)
            }
        }
    }

    private func triggerCollapse() {
        cancelAllTimers()
        onRequestCollapse?()
    }

    private func installExpandedMonitors() {
        let moveMask: NSEvent.EventTypeMask = [.mouseMoved]
        if let token = eventMonitor.addGlobalMonitor(mask: moveMask, handler: { [weak self] event in
            self?.handlePointerMoved(to: NSEvent.mouseLocation, modifierFlags: event.modifierFlags)
        }) {
            monitorTokens.append(token)
        }
        if let token = eventMonitor.addLocalMonitor(mask: moveMask, handler: { [weak self] event in
            self?.handlePointerMoved(to: NSEvent.mouseLocation, modifierFlags: event.modifierFlags)
            return event
        }) {
            monitorTokens.append(token)
        }

        let downMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        if let token = eventMonitor.addGlobalMonitor(mask: downMask, handler: { [weak self] event in
            self?.handleMouseDown(at: NSEvent.mouseLocation, modifierFlags: event.modifierFlags)
        }) {
            monitorTokens.append(token)
        }

        let dragMask: NSEvent.EventTypeMask = [.leftMouseDragged]
        if let token = eventMonitor.addGlobalMonitor(mask: dragMask, handler: { [weak self] event in
            self?.handleMouseDragged(at: NSEvent.mouseLocation, modifierFlags: event.modifierFlags)
        }) {
            monitorTokens.append(token)
        }

        let upMask: NSEvent.EventTypeMask = [.leftMouseUp]
        if let token = eventMonitor.addGlobalMonitor(mask: upMask, handler: { [weak self] event in
            self?.handleMouseUp(at: NSEvent.mouseLocation, modifierFlags: event.modifierFlags)
        }) {
            monitorTokens.append(token)
        }

        let flagsMask: NSEvent.EventTypeMask = [.flagsChanged]
        if let token = eventMonitor.addGlobalMonitor(mask: flagsMask, handler: { [weak self] event in
            self?.handleFlagsChanged(event.modifierFlags)
        }) {
            monitorTokens.append(token)
        }
    }

    private func appKitToCGPoint(_ appKitPoint: CGPoint) -> CGPoint {
        let primaryHeight = displaysProvider().first?.appKitFrame.maxY ?? NSScreen.screens.first?.frame.maxY ?? 0
        return CGPoint(x: appKitPoint.x, y: primaryHeight - appKitPoint.y)
    }

    private func cancelCollapseTimer() {
        if let token = pendingCollapseToken {
            scheduler.cancel(token)
            pendingCollapseToken = nil
        }
    }

    private func cancelRecheckTimer() {
        if let token = recheckToken {
            scheduler.cancel(token)
            recheckToken = nil
        }
    }

    private func cancelOutsideClickTimer() {
        if let token = outsideClickToken {
            scheduler.cancel(token)
            outsideClickToken = nil
        }
    }

    private func cancelAllTimers() {
        cancelCollapseTimer()
        cancelRecheckTimer()
        cancelOutsideClickTimer()
    }
}
