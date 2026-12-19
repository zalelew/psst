import AppKit
import CoreGraphics
import Foundation
import OSLog

/// macOS 27 折叠态系统菜单栏控件（时钟、Wi-Fi、电池、控制中心等）点击透传桥。
/// 在原生可见性限制激活期间，系统会忽略直接发往系统菜单项的点击；
/// 本组件仅在折叠态激活轻量监听：命中系统项时短暂抬起限制、重放原生点击，待系统面板关闭后无缝恢复折叠。
public final class SystemClickBridge {
    private static let liftSettleDelay: TimeInterval = 0.085
    private static let panelWatchInterval: TimeInterval = 0.15
    private static let panelWatchTimeout: TimeInterval = 180
    /// 未扫描到具体系统项坐标时的右端兜底保护宽度（覆盖时钟、控制中心、Wi-Fi、电池）。
    private static let fallbackRightSystemStripWidth: CGFloat = 240

    private let logger = Logger(subsystem: "com.psst.menubar", category: "SystemClickBridge")

    private weak var engine: MenuBarHidingEngine?
    private let inventory: MenuBarInventoryProviding
    private let interactionGuard: InteractionGuard
    private let displaysProvider: () -> [DisplayGeometry]
    private let ownStatusFramesProvider: () -> [CGRect]

    private var clickMonitorToken: Any?
    private var panelWatchTimer: DispatchSourceTimer?
    private var isReplaying = false
    private var watchStartedAt: TimeInterval = 0

    public init(
        engine: MenuBarHidingEngine,
        inventory: MenuBarInventoryProviding,
        interactionGuard: InteractionGuard,
        displaysProvider: @escaping () -> [DisplayGeometry] = DisplayGeometry.currentDisplays,
        ownStatusFramesProvider: @escaping () -> [CGRect] = { [] }
    ) {
        self.engine = engine
        self.inventory = inventory
        self.interactionGuard = interactionGuard
        self.displaysProvider = displaysProvider
        self.ownStatusFramesProvider = ownStatusFramesProvider
    }

    deinit {
        stopWatching()
    }

    /// 折叠态且持有原生限制时启用监听。
    public func startWatching() {
        guard clickMonitorToken == nil else { return }
        clickMonitorToken = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.handleGlobalLeftMouseDown(event)
        }
    }

    /// 展开态或退出时卸载监听与计时器，零后台开销。
    public func stopWatching() {
        if let token = clickMonitorToken {
            NSEvent.removeMonitor(token)
            clickMonitorToken = nil
        }
        stopPanelWatchTimer()
        isReplaying = false
    }

    private func handleGlobalLeftMouseDown(_ event: NSEvent) {
        guard !isReplaying,
              let engine,
              engine.state == .collapsed,
              engine.isRestrictionActive else {
            return
        }

        // 排除 Command 拖动、Control 右键点击等修饰键操作
        let blockingMods: NSEvent.ModifierFlags = [.command, .control]
        guard event.modifierFlags.intersection(blockingMods).isEmpty else { return }

        let appKitPoint = NSEvent.mouseLocation
        // 忽略点击 Psst! 自身状态项（容器猫爪或快速用户切换伴随图标）
        if ownStatusFramesProvider().contains(where: { $0.insetBy(dx: -2, dy: -2).contains(appKitPoint) }) {
            return
        }
        let displays = displaysProvider()
        guard let display = displays.first(where: { $0.appKitMenuBarBand.contains(appKitPoint) }) else {
            return
        }

        let primaryHeight = displays.first?.appKitFrame.maxY ?? display.appKitFrame.maxY
        let cgPoint = CGPoint(x: appKitPoint.x, y: primaryHeight - appKitPoint.y)

        // 检查是否命中系统项（时钟、Wi-Fi、控制中心、电池等）
        let hits = inventory.systemItemFrames()
        let matchedHit = hits.first { $0.frame.insetBy(dx: -3, dy: -3).contains(cgPoint) }

        let isFallbackRightStrip = hits.isEmpty && (display.appKitMenuBarBand.maxX - appKitPoint.x <= Self.fallbackRightSystemStripWidth)
        guard matchedHit != nil || isFallbackRightStrip else {
            return
        }

        // 控制中心可直接用 AXPress 打开，无需抬起限制
        if let hit = matchedHit,
           hit.identifier == "com.apple.menuextra.controlcenter",
           inventory.isAuthorized,
           AccessibilityInventory.pressSystemItem(withIdentifier: hit.identifier) {
            return
        }

        // 若系统面板已处于打开态，这次点击是用于关闭面板的，无需抬起重放
        if interactionGuard.hasActivePopupOrMenu() {
            return
        }

        // 短暂抬起限制，待 MenuBarAgent 解除拦截后重放原生点击
        guard engine.suspendRestrictionTemporarily() else { return }
        isReplaying = true
        logger.debug("Temporarily lifted restriction to forward system menu bar click")

        DispatchQueue.main.asyncAfter(deadline: .now() + Self.liftSettleDelay) { [weak self] in
            guard let self else { return }
            self.postSyntheticLeftClick(at: cgPoint)
            self.watchSystemPanelUntilClosed()
        }
    }

    private func postSyntheticLeftClick(at cgPoint: CGPoint) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: cgPoint, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: cgPoint, mouseButton: .left) else {
            return
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func watchSystemPanelUntilClosed() {
        stopPanelWatchTimer()
        watchStartedAt = ProcessInfo.processInfo.systemUptime
        var sawPanelOpen = false

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.25, repeating: Self.panelWatchInterval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - self.watchStartedAt
            let panelOpen = self.interactionGuard.hasActivePopupOrMenu()

            if panelOpen {
                sawPanelOpen = true
            }

            // 面板已出现并关闭，或超过初始 0.6s 仍无面板，或超过安全上限，恢复折叠限制
            let shouldRestore = (sawPanelOpen && !panelOpen)
                || (!sawPanelOpen && elapsed >= 0.65)
                || elapsed >= Self.panelWatchTimeout

            if shouldRestore {
                self.stopPanelWatchTimer()
                self.isReplaying = false
                self.engine?.resumeSuspendedRestriction()
            }
        }
        timer.resume()
        panelWatchTimer = timer
    }

    private func stopPanelWatchTimer() {
        panelWatchTimer?.cancel()
        panelWatchTimer = nil
    }
}
