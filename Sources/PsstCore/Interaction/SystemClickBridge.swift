import AppKit
import CoreGraphics
import Foundation
import OSLog

/// 纯函数时钟点击命中策略（严格限定在系统时钟及紧邻屏幕顶角留白内，绝不波及控制中心、蓝牙、第三方日历或其他外层图标）。
public enum ClockClickHitPolicy {
    public static let maxTapMovement: CGFloat = 8.0
    public static let maxTapDuration: TimeInterval = 1.2
    public static let cornerEdgeThreshold: CGFloat = 40.0

    public static func hitBand(clockFrame: CGRect, display: DisplayGeometry) -> CGRect {
        let minY = display.cgMenuBarBand.minY - 1
        let maxY = max(display.cgMenuBarBand.maxY, clockFrame.maxY) + 2
        var minX = clockFrame.minX - 2
        var maxX = clockFrame.maxX + 2
        if clockFrame.maxX >= display.cgFrame.maxX - cornerEdgeThreshold {
            maxX = max(maxX, display.cgFrame.maxX + 1)
        } else if clockFrame.minX <= display.cgFrame.minX + cornerEdgeThreshold {
            minX = min(minX, display.cgFrame.minX - 1)
        }
        return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    public static func containsInclusive(_ point: CGPoint, in rect: CGRect) -> Bool {
        point.x >= rect.minX && point.x <= rect.maxX && point.y >= rect.minY && point.y <= rect.maxY
    }

    public static func isValidClockTap(
        downCGPoint: CGPoint,
        upCGPoint: CGPoint,
        clockFrame: CGRect,
        display: DisplayGeometry,
        modifierFlags: NSEvent.ModifierFlags
    ) -> Bool {
        guard clockFrame.width > 4, clockFrame.height > 4 else { return false }
        guard modifierFlags.intersection([.command, .control, .shift]).isEmpty else { return false }
        let band = hitBand(clockFrame: clockFrame, display: display)
        guard containsInclusive(downCGPoint, in: band), containsInclusive(upCGPoint, in: band) else {
            return false
        }
        return hypot(upCGPoint.x - downCGPoint.x, upCGPoint.y - downCGPoint.y) <= maxTapMovement
    }
}

/// 时钟微脉冲时序配置（默认生产值把限制空窗压缩在单帧级 ~12ms；单元测试可注入极短耗时）。
public struct ClockPulseTiming: Sendable {
    /// 首次脉冲暂停限制后等待 ControlCenter 收到 inactive 的时间（实测 MenuBarAgent 仅需 1–2ms）。
    public let fastPrePressDelayNs: UInt64
    /// 限制已恢复后，静默核验通知中心是否已展开的最大等待时长（期间图标保持隐藏、零闪烁）。
    public let postResumeVerifyBudgetNs: UInt64
    public let verifyPollIntervalNs: UInt64
    /// 极少数高负载下首次 10ms 未命中时的单次重试等待时长。
    public let retryPrePressDelayNs: UInt64
    /// Option+点击时钟切换专注模式时的暂停等待时长。
    public let optionPreClickDelayNs: UInt64

    public static let production = ClockPulseTiming(
        fastPrePressDelayNs: 28_000_000,
        postResumeVerifyBudgetNs: 160_000_000,
        verifyPollIntervalNs: 20_000_000,
        retryPrePressDelayNs: 45_000_000,
        optionPreClickDelayNs: 28_000_000
    )

    public init(
        fastPrePressDelayNs: UInt64,
        postResumeVerifyBudgetNs: UInt64,
        verifyPollIntervalNs: UInt64,
        retryPrePressDelayNs: UInt64,
        optionPreClickDelayNs: UInt64
    ) {
        self.fastPrePressDelayNs = fastPrePressDelayNs
        self.postResumeVerifyBudgetNs = postResumeVerifyBudgetNs
        self.verifyPollIntervalNs = verifyPollIntervalNs
        self.retryPrePressDelayNs = retryPrePressDelayNs
        self.optionPreClickDelayNs = optionPreClickDelayNs
    }
}

/// 单次时钟微脉冲结果（供诊断与单元测试核验）。
public struct ClockPulseReport: Equatable, Sendable {
    public let outcome: String
    public let wasOpenBefore: Bool
    public let isOpenAfter: Bool
    public let usedAXPress: Bool
    public let usedSessionFallback: Bool
    public let didSuspendRestriction: Bool
    public let restrictionOffMs: Int
}

/// 极简时钟通知中心桥接器（macOS 27+ 专用）。
///
/// 第一性原理设计：
/// 1. 通知中心已展开时点击时钟，`NotificationCenter` 会在 `mouseDown` 瞬间原生关闭自己——因此只在 `mouseDown`
///    记录其展开状态，若当时已展开则完全不触发脉冲（0ms 暂停、零闪烁、不误重开）；
/// 2. 通知中心未展开时点击时钟，先把 AX 元素解析挪到暂停限制**之前**，随后仅在 `~10–14ms`（小于单帧 60Hz 刷新周期）
///    的极短空窗内释放限制 → 同步 `AXPress` 触发 `ControlCenter` → 零轮询、零延时立刻用缓存白名单恢复限制；
/// 3. 限制恢复后再静默核验通知中心是否已展开，仅极少数高负载未命中时才做一次兜底重试。
public final class SystemClickBridge {
    private static let syntheticEventTag: Int64 = 0x50535354 // "PSST"

    private let logger = Logger(subsystem: "com.psst.menubar", category: "ClockClickBridge")
    private weak var engine: MenuBarHidingEngine?
    private let displaysProvider: () -> [DisplayGeometry]
    private let ownStatusFramesProvider: () -> [CGRect]
    private let clockTargetProvider: (DisplayGeometry) -> ClockMenuBarTarget?
    private let clockPressProvider: (ClockMenuBarTarget) -> Bool
    private let notificationCenterVisibleProvider: () -> Bool
    private let sessionClickProvider: @MainActor (CGPoint, NSEvent.ModifierFlags) async -> Void
    private let timing: ClockPulseTiming

    public var onBeforeClockPulse: (() -> Void)?
    private var globalMonitor: Any?
    private var lastMenuBarMouseDown: (cgPoint: CGPoint, timestamp: TimeInterval, wasNotificationCenterOpen: Bool)?
    private var isPulsing = false
    private var activePulseTask: Task<Void, Never>?

    public var isWatching: Bool { globalMonitor != nil }

    public init(
        engine: MenuBarHidingEngine,
        inventory: MenuBarInventoryProviding,
        interactionGuard: InteractionGuard,
        displaysProvider: @escaping () -> [DisplayGeometry] = DisplayGeometry.currentDisplays,
        ownStatusFramesProvider: @escaping () -> [CGRect] = { [] },
        clockTargetProvider: @escaping (DisplayGeometry) -> ClockMenuBarTarget? = { display in
            let isLTR = NSApp?.userInterfaceLayoutDirection != .rightToLeft
            return AccessibilityInventory.locateClockItem(in: display, isLTR: isLTR)
        },
        clockPressProvider: @escaping (ClockMenuBarTarget) -> Bool = { target in
            if let element = target.element {
                return AccessibilityInventory.pressAXElement(element)
            }
            let center = CGPoint(x: target.frame.midX, y: target.frame.midY)
            return AccessibilityInventory.pressClockElement(at: center, fallbackElement: nil)
        },
        notificationCenterVisibleProvider: @escaping () -> Bool = {
            SystemClickBridge.isNotificationCenterPanelVisible()
        },
        sessionClickProvider: (@MainActor (CGPoint, NSEvent.ModifierFlags) async -> Void)? = nil,
        onBeforeClockPulse: (() -> Void)? = nil,
        timing: ClockPulseTiming = .production
    ) {
        _ = inventory
        _ = interactionGuard
        self.engine = engine
        self.displaysProvider = displaysProvider
        self.ownStatusFramesProvider = ownStatusFramesProvider
        self.clockTargetProvider = clockTargetProvider
        self.clockPressProvider = clockPressProvider
        self.notificationCenterVisibleProvider = notificationCenterVisibleProvider
        self.sessionClickProvider = sessionClickProvider ?? { cgPoint, modifiers in
            await SystemClickBridge.postSafeSessionLeftClick(at: cgPoint, modifiers: modifiers)
        }
        self.onBeforeClockPulse = onBeforeClockPulse
        self.timing = timing
    }

    deinit { stopWatching() }

    public func startWatching() {
        guard globalMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            self?.handleGlobalMouseEvent(event)
        }
    }

    public func stopWatching() {
        if let monitor = globalMonitor {
            NSEvent.removeMonitor(monitor)
            globalMonitor = nil
        }
        lastMenuBarMouseDown = nil
        activePulseTask?.cancel()
        activePulseTask = nil
        isPulsing = false
    }

    private func handleGlobalMouseEvent(_ event: NSEvent) {
        guard !isPulsing,
              event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Self.syntheticEventTag else {
            return
        }
        let displays = displaysProvider()
        guard let cgPoint = Self.appKitToCG(NSEvent.mouseLocation, displays: displays) else { return }
        switch event.type {
        case .leftMouseDown:
            handleMouseDown(cgPoint: cgPoint, timestamp: ProcessInfo.processInfo.systemUptime)
        case .leftMouseUp:
            handleMouseUp(cgPoint: cgPoint, modifierFlags: event.modifierFlags, timestamp: ProcessInfo.processInfo.systemUptime)
        default:
            break
        }
    }

    public func handleMouseDown(cgPoint: CGPoint, timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !isPulsing else { return }
        let displays = displaysProvider()
        guard let display = Self.displayInMenuBarBand(containingCGPoint: cgPoint, in: displays) else {
            lastMenuBarMouseDown = nil
            return
        }
        // 仅在点击落在菜单栏末端 260pt 时采样通知中心展开状态，避免非时钟菜单点击产生任何额外查询
        let nearEdge = cgPoint.x >= display.cgFrame.maxX - 260 || cgPoint.x <= display.cgFrame.minX + 260
        let wasNCOpen = nearEdge ? notificationCenterVisibleProvider() : false
        lastMenuBarMouseDown = (cgPoint: cgPoint, timestamp: timestamp, wasNotificationCenterOpen: wasNCOpen)
    }

    @discardableResult
    public func handleMouseUp(
        cgPoint: CGPoint,
        modifierFlags: NSEvent.ModifierFlags = [],
        timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime,
        completion: ((ClockPulseReport) -> Void)? = nil
    ) -> Bool {
        guard !isPulsing, let down = lastMenuBarMouseDown else {
            lastMenuBarMouseDown = nil
            return false
        }
        lastMenuBarMouseDown = nil

        guard timestamp - down.timestamp <= ClockClickHitPolicy.maxTapDuration,
              modifierFlags.intersection([.command, .control, .shift]).isEmpty,
              hypot(cgPoint.x - down.cgPoint.x, cgPoint.y - down.cgPoint.y) <= ClockClickHitPolicy.maxTapMovement,
              let engine, engine.state == .collapsed, engine.isRestrictionActive else {
            return false
        }

        let displays = displaysProvider()
        guard let display = Self.displayInMenuBarBand(containingCGPoint: cgPoint, in: displays) else { return false }

        let ownCGFrames = ownStatusFramesProvider().compactMap { Self.appKitRectToCG($0, displays: displays) }
        if ownCGFrames.contains(where: { ClockClickHitPolicy.containsInclusive(cgPoint, in: $0.insetBy(dx: -2, dy: -2)) }) {
            return false
        }

        guard cgPoint.x >= display.cgFrame.maxX - 260 || cgPoint.x <= display.cgFrame.minX + 260 else { return false }

        guard let target = clockTargetProvider(display),
              ClockClickHitPolicy.isValidClockTap(
                  downCGPoint: down.cgPoint,
                  upCGPoint: cgPoint,
                  clockFrame: target.frame,
                  display: display,
                  modifierFlags: modifierFlags
              ) else {
            return false
        }

        // 若按下时通知中心已展开且非 Option 点击：NotificationCenter 已在 mouseDown 原生关闭自己，零暂停直接返回
        if down.wasNotificationCenterOpen && !modifierFlags.contains(.option) {
            let report = ClockPulseReport(
                outcome: "native-dismissed",
                wasOpenBefore: true,
                isOpenAfter: false,
                usedAXPress: false,
                usedSessionFallback: false,
                didSuspendRestriction: false,
                restrictionOffMs: 0
            )
            completion?(report)
            return true
        }

        startClockPulse(target: target, modifierFlags: modifierFlags, completion: completion)
        return true
    }

    public func triggerClockPulseForDiagnostics(completion: @escaping (String) -> Void) {
        guard !isPulsing else { completion("busy"); return }
        guard let engine, engine.state == .collapsed, engine.isRestrictionActive else {
            completion("not-collapsed"); return
        }
        guard let display = displaysProvider().first, let target = clockTargetProvider(display) else {
            completion("clock-not-found"); return
        }
        startClockPulse(target: target, modifierFlags: []) { report in
            completion("outcome=\(report.outcome);offMs=\(report.restrictionOffMs);before=\(report.wasOpenBefore);after=\(report.isOpenAfter);ax=\(report.usedAXPress);fallback=\(report.usedSessionFallback);suspended=\(report.didSuspendRestriction)")
        }
    }

    private func startClockPulse(
        target: ClockMenuBarTarget,
        modifierFlags: NSEvent.ModifierFlags,
        completion: ((ClockPulseReport) -> Void)?
    ) {
        isPulsing = true
        lastMenuBarMouseDown = nil
        activePulseTask?.cancel()
        activePulseTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let report = await self.runClockPulse(target: target, modifierFlags: modifierFlags)
            self.lastMenuBarMouseDown = nil
            self.isPulsing = false
            self.activePulseTask = nil
            completion?(report)
        }
    }

    @MainActor
    private func runClockPulse(target: ClockMenuBarTarget, modifierFlags: NSEvent.ModifierFlags) async -> ClockPulseReport {
        let isOptionClick = modifierFlags.contains(.option)
        let wasOpen = notificationCenterVisibleProvider()

        guard !Task.isCancelled, NSEvent.pressedMouseButtons == 0, let engine else {
            return ClockPulseReport(
                outcome: "cancelled", wasOpenBefore: wasOpen, isOpenAfter: notificationCenterVisibleProvider(),
                usedAXPress: false, usedSessionFallback: false, didSuspendRestriction: false, restrictionOffMs: 0
            )
        }

        onBeforeClockPulse?()

        // 在暂停隐藏限制**之前**预解析时钟的可点击 AX 元素，把坐标查找耗时完全移出限制空窗
        let resolvedTarget: ClockMenuBarTarget
        if !isOptionClick, target.element != nil {
            resolvedTarget = await withCheckedContinuation { (cont: CheckedContinuation<ClockMenuBarTarget, Never>) in
                DispatchQueue.global(qos: .userInteractive).async {
                    let center = CGPoint(x: target.frame.midX, y: target.frame.midY)
                    let resolved = AccessibilityInventory.resolveClockPressElement(at: center, fallbackElement: target.element)
                    cont.resume(returning: ClockMenuBarTarget(
                        element: resolved ?? target.element,
                        frame: target.frame,
                        identifier: target.identifier
                    ))
                }
            }
        } else {
            resolvedTarget = target
        }

        // Option+点击时钟（切换专注模式）：走极短安全会话级点击后立即恢复限制
        if isOptionClick {
            let offMs = await performAtomicPulse(engine: engine, preDelayNs: timing.optionPreClickDelayNs) {
                await self.sessionClickProvider(CGPoint(x: resolvedTarget.frame.midX, y: resolvedTarget.frame.midY), modifierFlags)
                return true
            }
            logger.notice("Clock option-click pulse completed in \(offMs)ms")
            return ClockPulseReport(
                outcome: "option-click", wasOpenBefore: wasOpen, isOpenAfter: notificationCenterVisibleProvider(),
                usedAXPress: false, usedSessionFallback: true, didSuspendRestriction: offMs >= 0, restrictionOffMs: max(0, offMs)
            )
        }

        // 主路径：单帧级极速微脉冲（~10ms 等待 + 同步 AXPress + 零等待立刻用缓存白名单恢复限制）
        let press = clockPressProvider
        var axSucceeded = false
        let firstOffMs = await performAtomicPulse(engine: engine, preDelayNs: timing.fastPrePressDelayNs) {
            let ok = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                DispatchQueue.global(qos: .userInteractive).async {
                    cont.resume(returning: press(resolvedTarget))
                }
            }
            axSucceeded = ok
            return ok
        }
        guard firstOffMs >= 0 else {
            return ClockPulseReport(
                outcome: "suspend-skipped", wasOpenBefore: wasOpen, isOpenAfter: notificationCenterVisibleProvider(),
                usedAXPress: false, usedSessionFallback: false, didSuspendRestriction: false, restrictionOffMs: 0
            )
        }

        // 限制此时已恢复（零闪烁）；静默核验通知中心是否已展开
        var opened = false
        if axSucceeded {
            opened = await waitUntilVisible(targetState: !wasOpen, budgetNs: timing.postResumeVerifyBudgetNs)
        }
        var usedSessionFallback = false
        var totalOffMs = firstOffMs

        // 仅在极少数高负载导致首次 10ms 未命中或 AXPress 不可用时，补一次兜底微脉冲
        if !opened && !Task.isCancelled {
            // 若 AX 恢复仍在进行，等待极短时间确保句柄就位后再重试
            if !engine.isRestrictionActive {
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
            let retryOffMs = await performAtomicPulse(engine: engine, preDelayNs: timing.retryPrePressDelayNs) {
                if axSucceeded {
                    return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                        DispatchQueue.global(qos: .userInteractive).async {
                            cont.resume(returning: press(resolvedTarget))
                        }
                    }
                } else {
                    usedSessionFallback = true
                    await self.sessionClickProvider(CGPoint(x: resolvedTarget.frame.midX, y: resolvedTarget.frame.midY), modifierFlags)
                    return true
                }
            }
            if retryOffMs >= 0 {
                totalOffMs += retryOffMs
                opened = await waitUntilVisible(targetState: !wasOpen, budgetNs: timing.postResumeVerifyBudgetNs)
            }
        }

        let isOpenAfter = notificationCenterVisibleProvider()
        let outcome = (opened || isOpenAfter != wasOpen)
            ? (usedSessionFallback ? "toggled-session" : "toggled-ax")
            : "no-change"
        logger.notice("Clock pulse -> \(outcome, privacy: .public) offMs=\(totalOffMs) before=\(wasOpen) after=\(isOpenAfter)")
        return ClockPulseReport(
            outcome: outcome, wasOpenBefore: wasOpen, isOpenAfter: isOpenAfter,
            usedAXPress: axSucceeded, usedSessionFallback: usedSessionFallback,
            didSuspendRestriction: true, restrictionOffMs: totalOffMs
        )
    }

    /// 原子微脉冲执行器：暂停限制 → 短等 → 执行动作 → 立即恢复限制，返回实际关闭限制的毫秒数（未暂停返回 -1）。
    @MainActor
    private func performAtomicPulse(
        engine: MenuBarHidingEngine,
        preDelayNs: UInt64,
        action: @MainActor () async -> Bool
    ) async -> Int {
        guard !Task.isCancelled, engine.suspendRestrictionForClockPulse() else { return -1 }
        let start = DispatchTime.now().uptimeNanoseconds
        defer { engine.resumeAfterClockPulse() }

        if preDelayNs > 0 {
            try? await Task.sleep(nanoseconds: preDelayNs)
        }
        if !Task.isCancelled {
            _ = await action()
        }
        let elapsedNs = DispatchTime.now().uptimeNanoseconds &- start
        return Int(elapsedNs / 1_000_000)
    }

    @MainActor
    private func waitUntilVisible(targetState: Bool, budgetNs: UInt64) async -> Bool {
        if notificationCenterVisibleProvider() == targetState { return true }
        guard budgetNs > 0 else { return false }
        let step = max(timing.verifyPollIntervalNs, 1_000_000)
        var elapsed: UInt64 = 0
        while elapsed < budgetNs && !Task.isCancelled {
            let dt = min(step, budgetNs - elapsed)
            try? await Task.sleep(nanoseconds: dt)
            elapsed += dt
            if notificationCenterVisibleProvider() == targetState { return true }
        }
        return notificationCenterVisibleProvider() == targetState
    }

    /// 检测 `com.apple.notificationcenterui` 当前是否有可见的通知中心主面板窗口（排除短横幅通知）。
    public static func isNotificationCenterPanelVisible() -> Bool {
        let ncPIDs = Set(
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui")
                .filter { !$0.isTerminated }
                .map(\.processIdentifier)
        )
        guard !ncPIDs.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        return list.contains { entry in
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t, ncPIDs.contains(pid),
                  ((entry[kCGWindowLayer as String] as? Int) ?? 0) > 0,
                  ((entry[kCGWindowAlpha as String] as? Double) ?? 1.0) > 0.01,
                  let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else {
                return false
            }
            return rect.width >= 260 && rect.height >= 400
        }
    }

    @MainActor
    private static func postSafeSessionLeftClick(at cgPoint: CGPoint, modifiers: NSEvent.ModifierFlags) async {
        guard let source = CGEventSource(stateID: .privateState) else { return }
        var cgFlags = CGEventFlags()
        if modifiers.contains(.option) { cgFlags.insert(.maskAlternate) }

        if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: cgPoint, mouseButton: .left) {
            move.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            move.post(tap: .cgSessionEventTap)
            try? await Task.sleep(nanoseconds: 6_000_000)
        }
        if let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: cgPoint, mouseButton: .left) {
            down.setIntegerValueField(.mouseEventClickState, value: 1)
            down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            if !cgFlags.isEmpty { down.flags = cgFlags }
            down.post(tap: .cgSessionEventTap)
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
        if let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: cgPoint, mouseButton: .left) {
            up.setIntegerValueField(.mouseEventClickState, value: 1)
            up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            if !cgFlags.isEmpty { up.flags = cgFlags }
            up.post(tap: .cgSessionEventTap)
        }
    }

    private static func appKitToCG(_ point: CGPoint, displays: [DisplayGeometry]) -> CGPoint? {
        guard let ref = displays.first else { return nil }
        return CGPoint(x: point.x, y: ref.cgFrame.minY + ref.appKitFrame.maxY - point.y)
    }

    private static func appKitRectToCG(_ rect: CGRect, displays: [DisplayGeometry]) -> CGRect? {
        guard let ref = displays.first, rect.width > 0, rect.height > 0 else { return nil }
        return CGRect(x: rect.minX, y: ref.cgFrame.minY + ref.appKitFrame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    private static func displayInMenuBarBand(containingCGPoint point: CGPoint, in displays: [DisplayGeometry]) -> DisplayGeometry? {
        displays.first { display in
            let band = CGRect(
                x: display.cgMenuBarBand.minX - 1,
                y: display.cgMenuBarBand.minY - 1,
                width: display.cgMenuBarBand.width + 2,
                height: display.cgMenuBarBand.height + 4
            )
            return ClockClickHitPolicy.containsInclusive(point, in: band)
        }
    }
}
