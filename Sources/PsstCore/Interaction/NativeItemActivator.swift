import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Foundation
import OSLog

/// 单次收纳框点击的激活策略记录（用于自学习加速与真机验收遥测）。
public enum ActivationPath: String, Equatable, Sendable {
    /// 隐藏态直接 AXShowMenu（图标全程不跳回顶部菜单栏）
    case inPlaceShowMenu
    /// 临时单应用放行并转发原生鼠标事件（含 Electron/Tauri 无反应时补发绘制态 AXPress/AXShowMenu）
    case revealAndForward
    /// 未获完整授权兜底：临时展现原图标供直接点击（左键常规应用同步在原位唤醒主界面）
    case temporaryRevealOnly
    /// 未检测到菜单栏状态项时的应用唤醒兜底
    case appActivateFallback
}

public struct ActivationReport: Equatable, Sendable {
    public let bundleIdentifier: String
    public let mouseButton: UInt32
    public let path: ActivationPath
    public let iconRemainedHidden: Bool
    public let openedWindowLayer: Int?

    public init(
        bundleIdentifier: String,
        mouseButton: UInt32,
        path: ActivationPath,
        iconRemainedHidden: Bool,
        openedWindowLayer: Int?
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.mouseButton = mouseButton
        self.path = path
        self.iconRemainedHidden = iconRemainedHidden
        self.openedWindowLayer = openedWindowLayer
    }
}

/// 收纳框点击上下文。
public struct TrayClickContext: Equatable, Sendable {
    public let bundleIdentifier: String
    public let mouseButton: CGMouseButton
    public let modifierFlags: NSEvent.ModifierFlags
    public let slotFrameCG: CGRect?
    public let trayFrameCG: CGRect?

    public init(
        bundleIdentifier: String,
        mouseButton: CGMouseButton,
        modifierFlags: NSEvent.ModifierFlags,
        slotFrameCG: CGRect? = nil,
        trayFrameCG: CGRect? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.mouseButton = mouseButton
        self.modifierFlags = modifierFlags
        self.slotFrameCG = slotFrameCG
        self.trayFrameCG = trayFrameCG
    }
}

/// 路径 B 的安全触发策略（优先零 HID 事件的绘制态无障碍动作，杜绝污染 WindowServer 手势状态机）。
public enum ForwardClickStrategy: Equatable, Sendable {
    /// 优先调用已绘制上栏元素的 `AXPress`/`AXShowMenu`，仅无反应时才回退至安全会话级点击。
    case drawnAXFirst
    /// 带特殊修饰键或未拿到可操作无障碍元素时，直接走安全会话级点击。
    case sessionEventOnly

    public static func preferred(
        mouseButton: CGMouseButton,
        modifierFlags: NSEvent.ModifierFlags,
        hasAXElement: Bool,
        supportsShowMenu: Bool = false
    ) -> ForwardClickStrategy {
        let specialMods: NSEvent.ModifierFlags = [.option, .shift, .control, .command]
        guard hasAXElement, modifierFlags.intersection(specialMods).isEmpty else {
            return .sessionEventOnly
        }
        if mouseButton == .right {
            // 右键仅在元素明确支持 AXShowMenu 时走绘制态 AX，绝不拿 AXPress 冒充右键点击
            return supportsShowMenu ? .drawnAXFirst : .sessionEventOnly
        }
        return .drawnAXFirst
    }
}

/// 独立收纳框内图标的高可靠原生交互转发器：
/// - 完整尊重所有第三方软件自身的原生窗口与菜单位置，绝不篡改或搬移任何第三方主窗口（如微信等保持在原本位置弹出）；
/// - 完整授权下，右键优先 160ms 快速尝试隐藏态 `AXShowMenu`——支持该动作的软件图标全程不跳回顶部菜单栏；
/// - 左键单击、组合键及右键回退：先避让收纳框防遮挡，再通过「MenuBarAgent 实时窗口 + 目标自身 AXExtrasMenuBar」双通道精准定位；
/// - 图标已真实绘制上栏后，无修饰键时优先执行安全的绘制态 `AXPress`/`AXShowMenu`（零合成鼠标事件，彻底避免触发 macOS 27 WindowServer 手势卡死）；
/// - 仅当绘制态 AX 无响应或携带修饰键时，待物理鼠标按键完全释放后使用 `.privateState` 与 `.cgSessionEventTap` 发送完整时序点击；
/// - 全程五重守卫下拉菜单、二级菜单及弹窗，操作完毕顺手刷新高清图腾并静默收回。
public final class NativeItemActivator {
    private static let pollInterval: TimeInterval = 0.035
    private static let inPlaceReactionTimeout: TimeInterval = 0.16
    private static let publishTimeout: TimeInterval = 2.0
    private static let syntheticReactionTimeout: TimeInterval = 0.26
    private static let postClickSettleDelay: TimeInterval = 0.30
    private static let popupWatchInterval: TimeInterval = 0.22
    private static let maxOpenGuardDuration: TimeInterval = 300
    private static let unauthRevealHoldDuration: TimeInterval = 7.0

    private let logger = Logger(subsystem: "com.psst.menubar", category: "NativeItemActivator")

    private weak var engine: MacOS27VisibilityEngine?
    private let permissionManager: PermissionManager
    private let interactionGuard: InteractionGuard
    private let glyphStore: MenuBarGlyphStore
    private let onGlyphUpdated: ((String, CGFloat) -> Void)?

    /// 通知外部高亮当前正在交互的收纳槽位（nil 表示清除高亮）。
    public var onActiveSlotChanged: ((String?) -> Void)?
    /// 当需要为原生菜单让出顶部空间时通知外部温和收起收纳框。
    public var onRequestDismissTray: (() -> Void)?
    /// 最近一次激活的完整诊断报告（供真机验收查询）。
    public private(set) var lastReport: ActivationReport?

    /// 记忆各应用隐藏态 `AXShowMenu` 不响应（会话内自学习，第二次点击 0ms 跳过试探）。
    private var inPlaceShowMenuFailedBundles = Set<String>()
    private var activeTask: Task<Void, Never>?

    public init(
        engine: MacOS27VisibilityEngine,
        permissionManager: PermissionManager = PermissionManager(),
        interactionGuard: InteractionGuard,
        glyphStore: MenuBarGlyphStore,
        onGlyphUpdated: ((String, CGFloat) -> Void)? = nil
    ) {
        self.engine = engine
        self.permissionManager = permissionManager
        self.interactionGuard = interactionGuard
        self.glyphStore = glyphStore
        self.onGlyphUpdated = onGlyphUpdated
    }

    deinit {
        activeTask?.cancel()
    }

    /// 兼容旧签名调用入口。
    public func activate(
        bundleIdentifier: String,
        mouseButton: CGMouseButton,
        modifierFlags: NSEvent.ModifierFlags
    ) {
        activate(context: TrayClickContext(
            bundleIdentifier: bundleIdentifier,
            mouseButton: mouseButton,
            modifierFlags: modifierFlags
        ))
    }

    /// 触发被收纳应用的真实菜单栏图标交互。
    public func activate(context: TrayClickContext) {
        guard let engine else { return }
        activeTask?.cancel()

        let bundleIdentifier = context.bundleIdentifier
        let mouseButton = context.mouseButton
        let modifierFlags = context.modifierFlags

        activeTask = Task { @MainActor [weak self, weak engine] in
            guard let self, let engine else { return }
            self.logger.notice("Activating stored app \(bundleIdentifier, privacy: .public) button=\(mouseButton.rawValue)")
            self.onActiveSlotChanged?(bundleIdentifier)

            defer {
                self.onActiveSlotChanged?(nil)
            }

            // 拍摄交互前窗口基线与前台应用记录
            self.interactionGuard.captureExpansionBaseline()
            let targetPIDs = Self.runningPIDs(for: bundleIdentifier)
            let baselineWinIDs = Self.windowIDs(for: targetPIDs)
            let frontBefore = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

            let canDriveTarget = self.permissionManager.isFullAccessGranted
                || self.permissionManager.isTrusted(for: bundleIdentifier)

            if !canDriveTarget {
                await self.runUnprivilegedFallback(
                    engine: engine,
                    bundleIdentifier: bundleIdentifier,
                    mouseButton: mouseButton
                )
                return
            }

            // =========================================================================
            // 路径 A：纯右键点击 -> 160ms 快速尝试隐藏态 `AXShowMenu`（支持者图标完全不跳回顶部菜单栏）
            // 注：严禁对隐藏未绘制项调用 AXPress，规避 macOS 27 MenuBarAgent 全屏卡死缺陷。
            // =========================================================================
            let pureRightClick = (mouseButton == .right)
                && modifierFlags.intersection([.option, .shift, .control, .command]).isEmpty
            if pureRightClick, !self.inPlaceShowMenuFailedBundles.contains(bundleIdentifier) {
                if let concealedElement = await self.findAppOwnStatusElement(bundleIdentifier: bundleIdentifier),
                   Self.supportsShowMenu(concealedElement.element) {
                    let err = await Self.performAXAction(kAXShowMenuAction, on: concealedElement.element)
                    if err == .success,
                       let opened = await self.waitForNewWindow(
                           pids: targetPIDs,
                           excluding: baselineWinIDs,
                           timeout: Self.inPlaceReactionTimeout
                       ) {
                        if Self.overlapsTray(opened.frame, trayFrameCG: context.trayFrameCG) {
                            self.onRequestDismissTray?()
                        }
                        self.lastReport = ActivationReport(
                            bundleIdentifier: bundleIdentifier,
                            mouseButton: mouseButton.rawValue,
                            path: .inPlaceShowMenu,
                            iconRemainedHidden: true,
                            openedWindowLayer: opened.layer
                        )
                        self.logger.notice(
                            "In-place AXShowMenu succeeded for \(bundleIdentifier, privacy: .public) (layer=\(opened.layer))"
                        )
                        await self.waitUntilPopupCloses()
                        return
                    }
                }
                self.inPlaceShowMenuFailedBundles.insert(bundleIdentifier)
            }

            // =========================================================================
            // 路径 B：高可靠单应用临时放行 + 双通道实时定位 + 真实事件转发 + Electron AX 兜底
            // 绝不修改目标软件任何窗口坐标，完整保留软件自身原生位置与交互。
            // =========================================================================
            self.onRequestDismissTray?()

            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                engine.beginTemporaryReveal(bundleIdentifier: bundleIdentifier) {
                    cont.resume()
                }
            }

            guard !Task.isCancelled else {
                engine.endTemporaryReveal(bundleIdentifier: bundleIdentifier)
                return
            }

            let located = await self.waitForDrawnStatusItem(bundleIdentifier: bundleIdentifier, targetPIDs: targetPIDs)

            guard !Task.isCancelled else {
                engine.endTemporaryReveal(bundleIdentifier: bundleIdentifier)
                return
            }

            var usedActivateFallback = false
            var openedWindow: ObservedWindow?

            if let target = located {
                let canShowMenu = target.element.map(Self.supportsShowMenu) ?? false
                let strategy = ForwardClickStrategy.preferred(
                    mouseButton: mouseButton,
                    modifierFlags: modifierFlags,
                    hasAXElement: target.element != nil,
                    supportsShowMenu: canShowMenu
                )
                let hasValidFrame = target.frame.width > 4 && target.frame.minX > 0

                switch strategy {
                case .drawnAXFirst:
                    if let axElement = target.element {
                        let primaryAction = (mouseButton == .right) ? kAXShowMenuAction : kAXPressAction
                        _ = await Self.performAXAction(primaryAction, on: axElement)
                        openedWindow = await self.waitForNewWindow(
                            pids: targetPIDs,
                            excluding: baselineWinIDs,
                            timeout: 0.18
                        )
                        let frontChanged = (NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleIdentifier)
                            && (frontBefore != bundleIdentifier)

                        // 若绘制态 AX 未引发可见弹窗或前台切换，且存在有效坐标，则回退到隔离的安全会话级点击
                        if openedWindow == nil && !frontChanged && hasValidFrame {
                            let center = CGPoint(x: target.frame.midX, y: target.frame.midY)
                            self.logger.notice("Drawn AX action had no visible reaction for \(bundleIdentifier, privacy: .public); falling back to safe session click")
                            await self.postForwardedClick(at: center, button: mouseButton, modifiers: modifierFlags)
                            openedWindow = await self.waitForNewWindow(
                                pids: targetPIDs,
                                excluding: baselineWinIDs,
                                timeout: 0.30
                            )
                        }
                    }

                case .sessionEventOnly:
                    if hasValidFrame {
                        let center = CGPoint(x: target.frame.midX, y: target.frame.midY)
                        await self.postForwardedClick(at: center, button: mouseButton, modifiers: modifierFlags)
                        openedWindow = await self.waitForNewWindow(
                            pids: targetPIDs,
                            excluding: baselineWinIDs,
                            timeout: Self.syntheticReactionTimeout
                        )
                        let frontChanged = (NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleIdentifier)
                            && (frontBefore != bundleIdentifier)
                        if openedWindow == nil && !frontChanged, let axElement = target.element {
                            let fallbackAction: String? = (mouseButton == .right)
                                ? (canShowMenu ? kAXShowMenuAction : nil)
                                : kAXPressAction
                            if let fallbackAction {
                                _ = await Self.performAXAction(fallbackAction, on: axElement)
                                openedWindow = await self.waitForNewWindow(
                                    pids: targetPIDs,
                                    excluding: baselineWinIDs,
                                    timeout: 0.30
                                )
                            }
                        }
                    } else if let axElement = target.element {
                        let action: String? = (mouseButton == .right)
                            ? (canShowMenu ? kAXShowMenuAction : nil)
                            : kAXPressAction
                        if let action {
                            _ = await Self.performAXAction(action, on: axElement)
                            openedWindow = await self.waitForNewWindow(
                                pids: targetPIDs,
                                excluding: baselineWinIDs,
                                timeout: 0.35
                            )
                        }
                    }
                }
            } else {
                usedActivateFallback = true
                self.logger.notice("Status item for \(bundleIdentifier, privacy: .public) did not appear in time; activating app")
                NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first?.activate(options: [])
            }

            self.lastReport = ActivationReport(
                bundleIdentifier: bundleIdentifier,
                mouseButton: mouseButton.rawValue,
                path: usedActivateFallback ? .appActivateFallback : .revealAndForward,
                iconRemainedHidden: false,
                openedWindowLayer: openedWindow?.layer
            )

            // 全程守卫至下拉菜单、二级菜单或弹窗操作完全结束
            await self.waitUntilPopupCloses()

            // 操作完毕后趁图标短暂仍在菜单栏，顺手刷新高清原版图腾与动态宽度
            if let fresh = await self.locateDrawnStatusItemOnce(bundleIdentifier: bundleIdentifier, targetPIDs: targetPIDs),
               fresh.frame.width > 4 {
                let snapshot = MenuBarItemSnapshot(
                    bundleIdentifier: bundleIdentifier,
                    frame: fresh.frame,
                    ownerName: fresh.ownerName
                )
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    self.glyphStore.captureVisibleItems([snapshot], force: true) { updatedWidths in
                        if let w = updatedWidths[bundleIdentifier] {
                            self.onGlyphUpdated?(bundleIdentifier, w)
                        }
                        cont.resume()
                    }
                }
            }

            engine.endTemporaryReveal(bundleIdentifier: bundleIdentifier)
        }
    }

    // MARK: - 未授权兜底：临时展露原图标 + 常规应用左键在原位唤醒主界面

    @MainActor
    private func runUnprivilegedFallback(
        engine: MacOS27VisibilityEngine,
        bundleIdentifier: String,
        mouseButton: CGMouseButton
    ) async {
        self.onRequestDismissTray?()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            engine.beginTemporaryReveal(bundleIdentifier: bundleIdentifier) {
                cont.resume()
            }
        }

        // 左键单击常规窗口型应用（如微信、Notion 等）时直接在原位唤醒其主界面，绝不修改窗口坐标
        if mouseButton == .left,
           let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first,
           running.activationPolicy == .regular {
            running.activate(options: [])
        }

        self.lastReport = ActivationReport(
            bundleIdentifier: bundleIdentifier,
            mouseButton: mouseButton.rawValue,
            path: .temporaryRevealOnly,
            iconRemainedHidden: false,
            openedWindowLayer: nil
        )
        self.logger.notice("Unprivileged reveal fallback for \(bundleIdentifier, privacy: .public) (full access not granted)")

        let start = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            if elapsed >= Self.unauthRevealHoldDuration && self.interactionGuard.activeBlockingReason() == nil {
                break
            }
            if elapsed >= Self.maxOpenGuardDuration {
                break
            }
            try? await Task.sleep(nanoseconds: UInt64(Self.popupWatchInterval * 1_000_000_000))
        }
        engine.endTemporaryReveal(bundleIdentifier: bundleIdentifier)
    }

    // MARK: - 弹窗反应监听

    private struct ObservedWindow {
        let windowNumber: Int
        let ownerPID: pid_t
        let layer: Int
        let frame: CGRect
    }

    private func waitForNewWindow(
        pids: Set<pid_t>,
        excluding baselineIDs: Set<Int>,
        timeout: TimeInterval
    ) async -> ObservedWindow? {
        guard !pids.isEmpty else { return nil }
        let start = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled {
            let current = Self.onScreenWindows(for: pids)
            if let newlyOpened = current.first(where: { win in
                !baselineIDs.contains(win.windowNumber)
                    && win.frame.width >= 20
                    && win.frame.height >= 20
                    && win.layer != Int(CGWindowLevelForKey(.statusWindow))
            }) {
                return newlyOpened
            }
            if ProcessInfo.processInfo.systemUptime - start >= timeout {
                return nil
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return nil
    }

    private func waitUntilPopupCloses() async {
        try? await Task.sleep(nanoseconds: UInt64(Self.postClickSettleDelay * 1_000_000_000))
        let watchStart = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled {
            let elapsed = ProcessInfo.processInfo.systemUptime - watchStart
            if elapsed >= Self.maxOpenGuardDuration { break }
            if self.interactionGuard.activeBlockingReason() == nil {
                break
            }
            try? await Task.sleep(nanoseconds: UInt64(Self.popupWatchInterval * 1_000_000_000))
        }
    }

    private static func overlapsTray(_ popupFrameCG: CGRect, trayFrameCG: CGRect?) -> Bool {
        guard let tray = trayFrameCG, !tray.isEmpty else { return true }
        return popupFrameCG.intersects(tray.insetBy(dx: -2, dy: -2))
    }

    private static func runningPIDs(for bundleIdentifier: String) -> Set<pid_t> {
        Set(
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
                .filter { !$0.isTerminated }
                .map(\.processIdentifier)
        )
    }

    private static func onScreenWindows(for pids: Set<pid_t>) -> [ObservedWindow] {
        guard !pids.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return list.compactMap { entry in
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  pids.contains(pid),
                  let num = entry[kCGWindowNumber as String] as? Int,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  let dict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict) else {
                return nil
            }
            return ObservedWindow(windowNumber: num, ownerPID: pid, layer: layer, frame: rect)
        }
    }

    private static func windowIDs(for pids: Set<pid_t>) -> Set<Int> {
        Set(onScreenWindows(for: pids).map(\.windowNumber))
    }

    // MARK: - 双通道实时状态项定位（MenuBarAgent 实时窗口树优先 + 目标自身 AXExtrasMenuBar 兜底）

    private struct LocatedStatusItem {
        let element: AXUIElement?
        let frame: CGRect
        let ownerName: String?
    }

    private func waitForDrawnStatusItem(bundleIdentifier: String, targetPIDs: Set<pid_t>) async -> LocatedStatusItem? {
        let start = ProcessInfo.processInfo.systemUptime
        try? await Task.sleep(nanoseconds: 85_000_000)

        while !Task.isCancelled {
            if let hit = await locateDrawnStatusItemOnce(bundleIdentifier: bundleIdentifier, targetPIDs: targetPIDs),
               hit.frame.width > 2, hit.frame.minX > 0 {
                try? await Task.sleep(nanoseconds: 50_000_000)
                return await locateDrawnStatusItemOnce(bundleIdentifier: bundleIdentifier, targetPIDs: targetPIDs) ?? hit
            }
            if ProcessInfo.processInfo.systemUptime - start >= Self.publishTimeout {
                return await locateDrawnStatusItemOnce(bundleIdentifier: bundleIdentifier, targetPIDs: targetPIDs)
            }
            try? await Task.sleep(nanoseconds: UInt64(Self.pollInterval * 1_000_000_000))
        }
        return nil
    }

    private func locateDrawnStatusItemOnce(bundleIdentifier: String, targetPIDs: Set<pid_t>) async -> LocatedStatusItem? {
        let matchingApps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { !$0.isTerminated }
        let ownerName = matchingApps.first?.localizedName
        let agentPID = NSRunningApplication.runningApplications(withBundleIdentifier: PermissionManager.menuBarHostBundleID)
            .first?.processIdentifier

        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInteractive).async {
                let ownHit = Self.readAppOwnStatusItemSync(apps: matchingApps)

                if let agentPID, !targetPIDs.isEmpty,
                   let hostHit = Self.findDrawnItemInMenuBarAgent(agentPID: agentPID, targetPIDs: targetPIDs) {
                    cont.resume(returning: LocatedStatusItem(
                        element: ownHit?.element ?? hostHit.element,
                        frame: hostHit.frame,
                        ownerName: ownerName ?? ownHit?.ownerName
                    ))
                    return
                }

                if let ownHit {
                    cont.resume(returning: ownHit)
                    return
                }

                cont.resume(returning: nil)
            }
        }
    }

    private func findAppOwnStatusElement(bundleIdentifier: String) async -> (element: AXUIElement, frame: CGRect)? {
        let matchingApps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { !$0.isTerminated }
        guard !matchingApps.isEmpty else { return nil }
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInteractive).async {
                if let hit = Self.readAppOwnStatusItemSync(apps: matchingApps), let el = hit.element {
                    cont.resume(returning: (el, hit.frame))
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    private static func readAppOwnStatusItemSync(apps: [NSRunningApplication]) -> LocatedStatusItem? {
        for app in apps {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(axApp, 0.2)
            var barRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, "AXExtrasMenuBar" as CFString, &barRef) == .success,
                  let bar = barRef else { continue }
            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let children = childrenRef as? [AXUIElement],
                  let first = children.first else { continue }
            let rect = readAXFrame(of: first) ?? .zero
            return LocatedStatusItem(element: first, frame: rect, ownerName: app.localizedName)
        }
        return nil
    }

    private static func findDrawnItemInMenuBarAgent(
        agentPID: pid_t,
        targetPIDs: Set<pid_t>
    ) -> (element: AXUIElement, frame: CGRect)? {
        let axAgent = AXUIElementCreateApplication(agentPID)
        AXUIElementSetMessagingTimeout(axAgent, 0.2)
        var winsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axAgent, kAXWindowsAttribute as CFString, &winsRef) == .success,
              let windows = winsRef as? [AXUIElement] else {
            return nil
        }
        for win in windows {
            var chRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(win, kAXChildrenAttribute as CFString, &chRef) == .success,
                  let children = chRef as? [AXUIElement] else { continue }
            for child in children {
                if let resolved = resolveInnerElementAndPID(child, hostPID: agentPID),
                   targetPIDs.contains(resolved.pid),
                   let frame = readAXFrame(of: child),
                   frame.width > 2, frame.height > 2 {
                    return (resolved.element, frame)
                }
            }
        }
        return nil
    }

    private static func resolveInnerElementAndPID(_ root: AXUIElement, hostPID: pid_t) -> (element: AXUIElement, pid: pid_t)? {
        var current = root
        for _ in 0..<6 {
            var pid: pid_t = 0
            guard AXUIElementGetPid(current, &pid) == .success else { return nil }
            if pid != hostPID {
                return (current, pid)
            }
            var chRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXChildrenAttribute as CFString, &chRef) == .success,
                  let next = (chRef as? [AXUIElement])?.first else {
                return nil
            }
            current = next
        }
        return nil
    }

    private static func readAXFrame(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success else {
            return nil
        }
        var pos = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(posRef as! AXValue, .cgPoint, &pos)
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        return CGRect(origin: pos, size: size)
    }

    /// 安全会话级鼠标点击转发：
    /// - 绝不在物理按键尚未释放时发送，防止与真实 HID 按键事件交错打乱 WindowServer 手势状态机；
    /// - 严格使用 `.privateState` 与 `.cgSessionEventTap`（禁止 `.hidSystemState`、`.cghidEventTap` 与 `CGWarpMouseCursorPosition`）；
    /// - 保持 `mouseMoved -> 12ms -> mouseDown -> 18ms -> mouseUp -> 12ms -> mouseMoved` 完整时序。
    @MainActor
    private func postForwardedClick(at cgPoint: CGPoint, button: CGMouseButton, modifiers: NSEvent.ModifierFlags) async {
        // 等待用户物理鼠标按键完全释放（最长 300ms）
        let releaseDeadline = ProcessInfo.processInfo.systemUptime + 0.30
        while NSEvent.pressedMouseButtons != 0,
              ProcessInfo.processInfo.systemUptime < releaseDeadline,
              !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        guard !Task.isCancelled else { return }

        let originalLocation = CGEvent(source: nil)?.location
        guard let source = CGEventSource(stateID: .privateState) else { return }

        var cgFlags = CGEventFlags()
        if modifiers.contains(.option) { cgFlags.insert(.maskAlternate) }
        if modifiers.contains(.shift) { cgFlags.insert(.maskShift) }
        if modifiers.contains(.control) { cgFlags.insert(.maskControl) }
        if modifiers.contains(.command) { cgFlags.insert(.maskCommand) }

        if let moveToTarget = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: cgPoint, mouseButton: .left) {
            moveToTarget.post(tap: .cgSessionEventTap)
            try? await Task.sleep(nanoseconds: 12_000_000)
        }

        let downType: CGEventType = (button == .right) ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = (button == .right) ? .rightMouseUp : .leftMouseUp

        if let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: cgPoint, mouseButton: button) {
            down.setIntegerValueField(.mouseEventClickState, value: 1)
            if !cgFlags.isEmpty { down.flags = cgFlags }
            down.post(tap: .cgSessionEventTap)
        }
        try? await Task.sleep(nanoseconds: 18_000_000)

        if let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: cgPoint, mouseButton: button) {
            up.setIntegerValueField(.mouseEventClickState, value: 1)
            if !cgFlags.isEmpty { up.flags = cgFlags }
            up.post(tap: .cgSessionEventTap)
        }

        if let originalLocation {
            try? await Task.sleep(nanoseconds: 12_000_000)
            if let moveBack = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: originalLocation, mouseButton: .left) {
                moveBack.post(tap: .cgSessionEventTap)
            }
        }
    }

    private static func supportsShowMenu(_ element: AXUIElement) -> Bool {
        var namesRef: CFArray?
        guard AXUIElementCopyActionNames(element, &namesRef) == .success,
              let names = namesRef as? [String] else {
            return false
        }
        return names.contains(kAXShowMenuAction)
    }

    private static func performAXAction(_ action: String, on element: AXUIElement) async -> AXError {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInteractive).async {
                cont.resume(returning: AXUIElementPerformAction(element, action as CFString))
            }
        }
    }
}
