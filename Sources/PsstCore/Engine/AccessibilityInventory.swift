import AppKit
import ApplicationServices
import Foundation

/// 菜单栏状态项扫描提供者协议（便于在单元测试中替换为确定性替身）。
public protocol MenuBarInventoryProviding: AnyObject {
    var isAuthorized: Bool { get }
    var accessTier: AccessibilityAccessTier { get }
    func requestAuthorization(prompt: Bool)
    func snapshot(completion: @escaping ([MenuBarItemSnapshot], Bool) -> Void)
    func systemItemFrames() -> [SystemMenuItemHit]
}

public extension MenuBarInventoryProviding {
    var accessTier: AccessibilityAccessTier {
        isAuthorized ? .full : .none
    }
}

/// 单个系统菜单栏控件（时钟、Wi-Fi、控制中心、电池等）的实时位置信息。
public struct SystemMenuItemHit: Equatable, Sendable {
    public let identifier: String
    /// Accessibility / CoreGraphics 坐标系（左上角原点）。
    public let frame: CGRect
    public let ownerBundleID: String

    public init(identifier: String, frame: CGRect, ownerBundleID: String) {
        self.identifier = identifier
        self.frame = frame
        self.ownerBundleID = ownerBundleID
    }
}

/// 菜单栏时钟控件的实时定位结果（仅用于时钟单点通知中心触发，绝不扩展至其他系统或第三方图标）。
public struct ClockMenuBarTarget: @unchecked Sendable {
    public let element: AXUIElement?
    /// Accessibility / CoreGraphics 坐标系（左上角原点）。
    public let frame: CGRect
    public let identifier: String

    public init(element: AXUIElement?, frame: CGRect, identifier: String) {
        self.element = element
        self.frame = frame
        self.identifier = identifier
    }
}

/// 通过 macOS 公开 Accessibility API 读取菜单栏状态项的实现：
/// - 优先采用最小权限通道：仅读取单个宿主进程 `com.apple.MenuBarAgent` 的窗口树，一次读取即可获取所有可见图标的归属 PID 与实时坐标，无需访问全机 100+ 个进程；
/// - 在受限访问模式下若无法读取宿主，则仅定向扫描已获授权的目标应用，不骚扰未授权应用；
/// - 在完整访问或 macOS <= 26 环境下自动回退并发扫描各进程 `AXExtrasMenuBar`。
public final class AccessibilityInventory: MenuBarInventoryProviding {
    private static let fastTimeout: Float = 0.1
    private static let retryTimeout: Float = 0.45
    private static let systemOwners: Set<String> = ["com.apple.MenuBarAgent", "com.apple.controlcenter"]

    private let permissionManager: PermissionManager
    private var hasPromptedThisLaunch = false
    private let lock = NSLock()
    private var cachedSystemItems: [SystemMenuItemHit] = []

    public init(permissionManager: PermissionManager = PermissionManager()) {
        self.permissionManager = permissionManager
    }

    public var isAuthorized: Bool {
        permissionManager.currentTier.isUsableForSomeApps
    }

    public var accessTier: AccessibilityAccessTier {
        permissionManager.currentTier
    }

    public func requestAuthorization(prompt: Bool) {
        guard prompt, !hasPromptedThisLaunch else { return }
        hasPromptedThisLaunch = true
        permissionManager.requestRestrictedAccess()
    }

    public func systemItemFrames() -> [SystemMenuItemHit] {
        lock.lock()
        defer { lock.unlock() }
        return cachedSystemItems
    }

    /// 异步扫描当前菜单栏可见图标。
    /// 回调参数：(状态项快照列表, 菜单栏当前是否疑似处于隐藏/锁屏态)。
    public func snapshot(completion: @escaping ([MenuBarItemSnapshot], Bool) -> Void) {
        let tier = permissionManager.currentTier
        guard tier != .none else {
            DispatchQueue.main.async {
                completion([], false)
            }
            return
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let runningApps = NSWorkspace.shared.runningApplications
        var appByPID: [pid_t: AppCandidate] = [:]
        var candidates: [AppCandidate] = []
        var menuBarAgentPID: pid_t?

        for app in runningApps {
            let candidate = AppCandidate(
                pid: app.processIdentifier,
                bundleIdentifier: app.bundleIdentifier,
                name: app.localizedName,
                runsOutsideApplications: Self.runsOutsideApplicationsFolder(app.bundleURL)
            )
            appByPID[app.processIdentifier] = candidate
            if app.bundleIdentifier == PermissionManager.menuBarHostBundleID {
                menuBarAgentPID = app.processIdentifier
            }
            guard app.processIdentifier != ownPID else { continue }
            guard Self.mayOwnMenuBarItem(bundleURL: app.bundleURL, bundleID: app.bundleIdentifier) else {
                continue
            }
            // 受限访问模式下，回退扫描仅包含已获单点授权的目标应用，避免触发未授权拒绝噪音
            if tier == .restricted,
               let bid = app.bundleIdentifier,
               !permissionManager.isTrusted(for: bid) {
                continue
            }
            candidates.append(candidate)
        }

        let canReadHost = (menuBarAgentPID != nil) && (tier == .full || permissionManager.canReadMenuBarHost)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var items: [MenuBarItemSnapshot] = []
            var usedSingleHostScan = false

            // 1. 优先尝试单进程读取 MenuBarAgent 窗口（最小权限、极低开销、一次读取全部可见图标）
            if canReadHost, let agentPID = menuBarAgentPID,
               let hostItems = Self.scanViaMenuBarHostWindow(
                   agentPID: agentPID,
                   ownPID: ownPID,
                   appByPID: appByPID
               ),
               !hostItems.isEmpty {
                items = hostItems
                usedSingleHostScan = true
            }

            // 2. 回退：并发扫描（完整访问扫全部，受限访问仅扫已授权目标）
            if !usedSingleHostScan {
                items = Self.scanConcurrently(candidates: candidates)
            }

            let ownListed = Self.hasListedStatusItems(pid: ownPID)
            let thirdPartyReadable = items.contains {
                !$0.isUnreadable && ($0.bundleIdentifier.map { !Self.systemOwners.contains($0) } ?? false)
            }
            let menuBarAppearsHidden = (ownListed == false) && !thirdPartyReadable

            let sysHits: [SystemMenuItemHit] = items.compactMap { item in
                guard let bundleID = item.bundleIdentifier,
                      Self.systemOwners.contains(bundleID),
                      !item.isUnreadable,
                      item.frame.width > 0,
                      let sysID = item.systemIdentifier else {
                    return nil
                }
                return SystemMenuItemHit(identifier: sysID, frame: item.frame, ownerBundleID: bundleID)
            }

            if let self {
                self.lock.lock()
                if !sysHits.isEmpty {
                    self.cachedSystemItems = sysHits
                }
                self.lock.unlock()
            }

            DispatchQueue.main.async {
                completion(items, menuBarAppearsHidden)
            }
        }
    }

    /// 单进程读取 `com.apple.MenuBarAgent` 窗口中的可见图标布局（仅发 IPC 给 1 个宿主进程）。
    private static func scanViaMenuBarHostWindow(
        agentPID: pid_t,
        ownPID: pid_t,
        appByPID: [pid_t: AppCandidate]
    ) -> [MenuBarItemSnapshot]? {
        let axAgent = AXUIElementCreateApplication(agentPID)
        AXUIElementSetMessagingTimeout(axAgent, 0.25)

        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axAgent, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement],
              !windows.isEmpty else {
            return nil
        }

        var snapshots: [MenuBarItemSnapshot] = []
        for window in windows {
            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let children = childrenRef as? [AXUIElement] else {
                continue
            }
            for child in children {
                guard let frame = readFrame(of: child), frame.width > 0, frame.height > 0 else {
                    continue
                }
                let resolvedPID = resolveOwnerPIDInsideHostWrapper(child, hostPID: agentPID)
                let ownerPID = resolvedPID ?? agentPID
                if ownerPID == ownPID { continue }

                let isHostSystem = (ownerPID == agentPID)
                let candidate = appByPID[ownerPID]
                let directSysID: String? = isHostSystem ? readIdentifier(of: child) : nil
                // 仅当真正拥有明确系统标识符时才将未解析出子 PID 的宿主包装项视作系统项，防止把第三方图标误归为系统项
                let bundleID: String?
                if isHostSystem {
                    bundleID = (directSysID != nil) ? PermissionManager.menuBarHostBundleID : nil
                } else {
                    bundleID = candidate?.bundleIdentifier
                        ?? NSRunningApplication(processIdentifier: ownerPID)?.bundleIdentifier
                        ?? RunningProcessBundleCollector.bundleIdentifier(forPID: ownerPID)
                }
                let name = candidate?.name
                    ?? (isHostSystem ? nil : NSRunningApplication(processIdentifier: ownerPID)?.localizedName)
                let sysID: String? = (bundleID.map { systemOwners.contains($0) } == true)
                    ? (directSysID ?? readIdentifier(of: child))
                    : nil

                snapshots.append(MenuBarItemSnapshot(
                    bundleIdentifier: bundleID,
                    frame: frame,
                    ownerName: name,
                    systemIdentifier: sysID,
                    isUnreadable: false,
                    runsOutsideApplications: candidate?.runsOutsideApplications ?? false
                ))
            }
        }
        return snapshots
    }

    /// 沿 MenuBarAgent 包装层向下查找实际拥有该图标的进程 PID（一旦离开宿主 PID 立即停止，不向第三方进程发 AX IPC）。
    private static func resolveOwnerPIDInsideHostWrapper(_ element: AXUIElement, hostPID: pid_t) -> pid_t? {
        var current = element
        var depth = 0
        while depth < 6 {
            depth += 1
            var pid: pid_t = 0
            guard AXUIElementGetPid(current, &pid) == .success else { return nil }
            if pid != hostPID {
                return pid
            }
            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let next = (childrenRef as? [AXUIElement])?.first else {
                return hostPID
            }
            current = next
        }
        return hostPID
    }

    /// 定位指定显示器上的系统时钟控件（macOS 27.3 下时钟由 `MenuBarAgent` 托管在菜单栏最末端，绝不匹配控制中心、蓝牙或第三方图标）。
    public static func locateClockItem(
        in display: DisplayGeometry,
        isLTR: Bool = true
    ) -> ClockMenuBarTarget? {
        let controlCenterPIDs = Set(
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter")
                .filter { !$0.isTerminated }
                .map(\.processIdentifier)
        )

        // 1. 主路径（macOS 27+）：直接读取 MenuBarAgent 窗口，取紧贴屏幕末端 36pt 内的系统归属最末项（时钟固定在最末端）
        if let agentApp = NSRunningApplication.runningApplications(withBundleIdentifier: PermissionManager.menuBarHostBundleID)
            .first(where: { !$0.isTerminated }) {
            let agentPID = agentApp.processIdentifier
            let axAgent = AXUIElementCreateApplication(agentPID)
            AXUIElementSetMessagingTimeout(axAgent, 0.15)
            var windowsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axAgent, kAXWindowsAttribute as CFString, &windowsRef) == .success,
               let windows = windowsRef as? [AXUIElement] {
                var best: ClockMenuBarTarget?
                for window in windows {
                    var childrenRef: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                          let children = childrenRef as? [AXUIElement] else { continue }
                    for child in children {
                        guard let frame = readFrame(of: child), frame.width > 4, frame.height > 4 else { continue }
                        guard display.cgFrame.contains(CGPoint(x: frame.midX, y: frame.midY)) else { continue }

                        // 时钟恒为系统宿主（MenuBarAgent 或 ControlCenter）拥有，绝非第三方应用
                        let ownerPID = resolveOwnerPIDInsideHostWrapper(child, hostPID: agentPID) ?? agentPID
                        guard ownerPID == agentPID || controlCenterPIDs.contains(ownerPID) else { continue }

                        let atTrailingEdge = isLTR
                            ? (frame.maxX >= display.cgFrame.maxX - 36)
                            : (frame.minX <= display.cgFrame.minX + 36)
                        guard atTrailingEdge else { continue }

                        let isMoreTrailing: Bool
                        if let current = best {
                            isMoreTrailing = isLTR ? (frame.maxX > current.frame.maxX) : (frame.minX < current.frame.minX)
                        } else {
                            isMoreTrailing = true
                        }
                        if isMoreTrailing {
                            let id = readIdentifier(of: child) ?? "menubaragent-clock"
                            best = ClockMenuBarTarget(element: child, frame: frame, identifier: id)
                        }
                    }
                }
                if let best {
                    return best
                }
            }
        }

        // 2. 兼容回退：传统 ControlCenter AXExtrasMenuBar 路径
        for pid in controlCenterPIDs {
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 0.15)
            var barRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, "AXExtrasMenuBar" as CFString, &barRef) == .success,
                  let bar = barRef else { continue }
            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let children = childrenRef as? [AXUIElement] else { continue }
            for child in children {
                guard let frame = readFrame(of: child), frame.width > 4, frame.height > 4 else { continue }
                guard display.cgFrame.contains(CGPoint(x: frame.midX, y: frame.midY)) else { continue }
                let id = readIdentifier(of: child) ?? ""
                if id.lowercased().contains("clock") {
                    return ClockMenuBarTarget(element: child, frame: frame, identifier: id)
                }
            }
        }
        return nil
    }

    /// 在暂停隐藏限制之前预解析时钟的可点击 AX 元素（将坐标查询耗时移出限制空窗）。
    public static func resolveClockPressElement(at cgPoint: CGPoint, fallbackElement: AXUIElement?) -> AXUIElement? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.15)
        var hitElement: AXUIElement?
        if AXUIElementCopyElementAtPosition(systemWide, Float(cgPoint.x), Float(cgPoint.y), &hitElement) == .success,
           let hit = hitElement {
            return hit
        }
        return fallbackElement
    }

    /// 对时钟执行零 HID 的 `AXPress`（若已预解析元素则直接触发，零额外查找开销）。
    public static func pressClockElement(at cgPoint: CGPoint, fallbackElement: AXUIElement?) -> Bool {
        if let resolved = resolveClockPressElement(at: cgPoint, fallbackElement: fallbackElement) {
            return pressAXElement(resolved)
        }
        return false
    }

    /// 对指定的 AX 元素执行零 HID 的 `AXPress` 动作（必要时向下最多 3 层查找可按子元素）。
    public static func pressAXElement(_ element: AXUIElement, maxDepth: Int = 3) -> Bool {
        AXUIElementSetMessagingTimeout(element, 0.15)
        if AXUIElementPerformAction(element, kAXPressAction as CFString) == .success {
            return true
        }
        guard maxDepth > 0 else { return false }
        var subRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &subRef) == .success,
           let children = subRef as? [AXUIElement] {
            for child in children {
                if pressAXElement(child, maxDepth: maxDepth - 1) {
                    return true
                }
            }
        }
        return false
    }

    /// 检查指定系统项当前是否可通过 AXPress 直接触发（如控制中心）。
    public static func pressSystemItem(withIdentifier identifier: String) -> Bool {
        let targets = NSWorkspace.shared.runningApplications.filter {
            guard let bid = $0.bundleIdentifier else { return false }
            return systemOwners.contains(bid)
        }
        for app in targets {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(axApp, 0.25)
            var barRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, "AXExtrasMenuBar" as CFString, &barRef) == .success,
                  let bar = barRef else { continue }
            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let children = childrenRef as? [AXUIElement] else { continue }
            for child in children {
                if Self.readIdentifier(of: child) == identifier {
                    if AXUIElementPerformAction(child, kAXPressAction as CFString) == .success {
                        return true
                    }
                    // 某些宿主视图把可点击元素放在首个子元素上
                    var subRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(child, kAXChildrenAttribute as CFString, &subRef) == .success,
                       let sub = (subRef as? [AXUIElement])?.first {
                        return AXUIElementPerformAction(sub, kAXPressAction as CFString) == .success
                    }
                }
            }
        }
        return false
    }

    // MARK: - 内部并发扫描实现

    private struct AppCandidate {
        let pid: pid_t
        let bundleIdentifier: String?
        let name: String?
        let runsOutsideApplications: Bool
    }

    private enum ReadResult: Equatable {
        case items([MenuBarItemSnapshot])
        case timedOut
        case refused
    }

    private static func mayOwnMenuBarItem(bundleURL: URL?, bundleID: String?) -> Bool {
        guard let url = bundleURL else { return bundleID == nil }
        let ext = url.pathExtension.lowercased()
        return ext != "xpc" && ext != "appex"
    }

    public static func runsOutsideApplicationsFolder(
        _ bundleURL: URL?,
        applicationFolders: [URL] = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask)
    ) -> Bool {
        guard let url = bundleURL else { return false }
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        if resolved.hasPrefix("/System/") || resolved.hasPrefix("/usr/") || resolved.hasPrefix("/Library/Apple/") {
            return false
        }
        return !isInsideApplicationsFolder(url, applicationFolders: applicationFolders)
    }

    public static func isInsideApplicationsFolder(
        _ bundleURL: URL,
        applicationFolders: [URL] = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask)
    ) -> Bool {
        let resolved = bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        return applicationFolders.contains { folder in
            let prefix = folder.resolvingSymlinksInPath().standardizedFileURL.path + "/"
            return resolved.hasPrefix(prefix)
        }
    }

    private static func scanConcurrently(candidates: [AppCandidate]) -> [MenuBarItemSnapshot] {
        guard !candidates.isEmpty else { return [] }
        var results = [ReadResult](repeating: .items([]), count: candidates.count)
        let lock = NSLock()

        DispatchQueue.concurrentPerform(iterations: candidates.count) { index in
            let r = readSingle(candidates[index], timeout: fastTimeout)
            lock.lock()
            results[index] = r
            lock.unlock()
        }

        let timedOutIndices = results.indices.filter { results[$0] == .timedOut }
        if !timedOutIndices.isEmpty {
            DispatchQueue.concurrentPerform(iterations: timedOutIndices.count) { pos in
                let idx = timedOutIndices[pos]
                let r = readSingle(candidates[idx], timeout: retryTimeout)
                lock.lock()
                results[idx] = r
                lock.unlock()
            }
        }

        var collected: [MenuBarItemSnapshot] = []
        for idx in results.indices {
            switch results[idx] {
            case .items(let items):
                collected.append(contentsOf: items)
            case .timedOut, .refused:
                let app = candidates[idx]
                if let bundleID = app.bundleIdentifier {
                    // 无法读取位置的应用默认归为不可读常显项，宁可不藏也不误藏
                    collected.append(MenuBarItemSnapshot(
                        bundleIdentifier: bundleID,
                        frame: .zero,
                        ownerName: app.name,
                        isUnreadable: true,
                        runsOutsideApplications: app.runsOutsideApplications
                    ))
                }
            }
        }
        return collected
    }

    private static func readSingle(_ app: AppCandidate, timeout: Float) -> ReadResult {
        let axApp = AXUIElementCreateApplication(app.pid)
        AXUIElementSetMessagingTimeout(axApp, timeout)

        var barRef: CFTypeRef?
        let barStatus = AXUIElementCopyAttributeValue(axApp, "AXExtrasMenuBar" as CFString, &barRef)
        if barStatus == .cannotComplete {
            return .timedOut
        }
        guard barStatus == .success, let bar = barRef else {
            var namesRef: CFArray?
            if AXUIElementCopyAttributeNames(axApp, &namesRef) == .success,
               let names = namesRef as? [String],
               !names.contains(kAXRoleAttribute as String) {
                return .refused
            }
            return .items([])
        }

        var childrenRef: CFTypeRef?
        let childStatus = AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef)
        if childStatus == .cannotComplete {
            return .timedOut
        }
        guard childStatus == .success, let children = childrenRef as? [AXUIElement] else {
            return .items([])
        }

        let isSystem = app.bundleIdentifier.map { systemOwners.contains($0) } ?? false
        let snapshots: [MenuBarItemSnapshot] = children.map { element in
            guard let frame = readFrame(of: element) else {
                return MenuBarItemSnapshot(
                    bundleIdentifier: app.bundleIdentifier,
                    frame: .zero,
                    ownerName: app.name,
                    isUnreadable: true,
                    runsOutsideApplications: app.runsOutsideApplications
                )
            }
            return MenuBarItemSnapshot(
                bundleIdentifier: app.bundleIdentifier,
                frame: frame,
                ownerName: app.name,
                systemIdentifier: isSystem ? readIdentifier(of: element) : nil,
                isUnreadable: false,
                runsOutsideApplications: app.runsOutsideApplications
            )
        }
        return .items(snapshots)
    }

    private static func hasListedStatusItems(pid: pid_t) -> Bool? {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, retryTimeout)
        var barRef: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(axApp, "AXExtrasMenuBar" as CFString, &barRef)
        if status == .cannotComplete || status == .apiDisabled { return nil }
        guard status == .success, let bar = barRef else { return false }
        var childrenRef: CFTypeRef?
        let childStatus = AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef)
        if childStatus == .cannotComplete { return nil }
        return !((childrenRef as? [AXUIElement])?.isEmpty ?? true)
    }

    private static func readIdentifier(of element: AXUIElement) -> String? {
        if let direct = readString(element, attribute: "AXIdentifier") {
            return direct
        }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let firstChild = (childrenRef as? [AXUIElement])?.first else {
            return nil
        }
        return readString(firstChild, attribute: "AXIdentifier")
    }

    private static func readString(_ element: AXUIElement, attribute: String) -> String? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &valueRef) == .success else {
            return nil
        }
        return valueRef as? String
    }

    private static func readFrame(of element: AXUIElement) -> CGRect? {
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
}

/// 纯函数分区解算器：根据箭头坐标和扫描到的图标列表，计算左右分区、顺序与视觉边界。
public enum PartitionResolver {
    public static let systemOwners: Set<String> = ["com.apple.MenuBarAgent", "com.apple.controlcenter"]
    public static let overflowIdentifier = "menu-bar-overflow-indicator"
    public static let notchCrowdingMargin: CGFloat = 76

    /// 判断控制箭头是否已被系统实际排入菜单栏（排除未就位时的 `(0, 0)` 占位帧）。
    public static func isArrowPlaced(arrowAppKitFrame: CGRect, displays: [DisplayGeometry]) -> Bool {
        guard arrowAppKitFrame.width > 0, arrowAppKitFrame.height > 0 else { return false }
        let leftEdge: CGFloat
        if let display = DisplayGeometry.display(containingAppKitFrame: arrowAppKitFrame, in: displays) {
            leftEdge = display.appKitFrame.minX
        } else if displays.isEmpty {
            leftEdge = 0
        } else {
            return false
        }
        return arrowAppKitFrame.minX >= leftEdge + max(arrowAppKitFrame.width, 1)
    }

    /// 将扫描到的菜单栏状态项解算为 `PartitionLayout`。
    public static func resolve(
        items: [MenuBarItemSnapshot],
        arrowAppKitFrame: CGRect,
        displays: [DisplayGeometry],
        isLTR: Bool = true,
        ownBundleIdentifier: String?
    ) -> PartitionLayout {
        var layout = PartitionLayout()
        let arrowDisplay = DisplayGeometry.display(containingAppKitFrame: arrowAppKitFrame, in: displays)

        var positionedThirdParty: [(bundleID: String, midX: CGFloat, frame: CGRect, partition: MenuBarPartition)] = []
        var unkeepableSet = Set<String>()

        for item in items {
            if let own = ownBundleIdentifier, item.bundleIdentifier == own {
                continue
            }

            if let bundleID = item.bundleIdentifier, systemOwners.contains(bundleID) {
                if let sysID = item.systemIdentifier,
                   sysID == overflowIdentifier || sysID == "\(overflowIdentifier)-expanded" {
                    layout.isIncomplete = true
                }
                continue
            }

            guard let bundleID = item.bundleIdentifier else {
                continue
            }

            let partition: MenuBarPartition
            var projectedFrame = item.frame

            if item.isUnreadable || item.frame.width <= 0 {
                // 无法读取位置的应用默认归入常显区，避免误隐藏
                partition = .visible
            } else if let arrowDisplay {
                if let itemDisplay = DisplayGeometry.display(containingCGFrame: item.frame, in: displays) {
                    let projectedArrow = projectFrame(arrowAppKitFrame, from: arrowDisplay, to: itemDisplay, isLTR: isLTR)
                    partition = classify(itemMidX: item.frame.midX, boundaryMidX: projectedArrow.midX, isLTR: isLTR)
                    if itemDisplay == arrowDisplay {
                        projectedFrame = item.frame
                    } else {
                        let dx = arrowDisplay.appKitFrame.maxX - itemDisplay.appKitFrame.maxX
                        projectedFrame = item.frame.offsetBy(dx: dx, dy: 0)
                    }
                } else {
                    partition = .visible
                }
            } else {
                partition = classify(itemMidX: item.frame.midX, boundaryMidX: arrowAppKitFrame.midX, isLTR: isLTR)
            }

            // 同一应用拥有多个图标时，只要任意一个在常显区，则该应用归为常显区（避免误隐藏常显图标）
            if let existing = layout.partitions[bundleID] {
                if existing == .stored && partition == .visible {
                    layout.partitions[bundleID] = .visible
                }
            } else {
                layout.partitions[bundleID] = partition
            }

            if !item.isUnreadable && item.frame.width > 0 {
                positionedThirdParty.append((bundleID, projectedFrame.midX, projectedFrame, partition))
            }

            if item.runsOutsideApplications && partition == .visible {
                unkeepableSet.insert(item.ownerName ?? bundleID)
            }
        }

        // 记录从左到右排列顺序（按每个应用最左侧可读图标排序）
        let sortedItems = positionedThirdParty.sorted { lhs, rhs in
            lhs.midX < rhs.midX
        }
        var ordered: [String] = []
        var seen = Set<String>()
        for entry in sortedItems where seen.insert(entry.bundleID).inserted {
            ordered.append(entry.bundleID)
        }
        layout.orderedBundleIDs = ordered
        layout.unkeepableVisibleAppNames = unkeepableSet.sorted()

        // 计算展开态收纳区域的视觉水平范围
        let storedFrames = positionedThirdParty
            .filter { layout.partitions[$0.bundleID] == .stored }
            .map(\.frame)
        if !storedFrames.isEmpty {
            if isLTR {
                let leftMost = storedFrames.map(\.minX).min() ?? arrowAppKitFrame.minX
                let rightBound = arrowAppKitFrame.minX
                if leftMost < rightBound {
                    layout.storedRegionRangeX = leftMost...rightBound
                }
            } else {
                let rightMost = storedFrames.map(\.maxX).max() ?? arrowAppKitFrame.maxX
                let leftBound = arrowAppKitFrame.maxX
                if leftBound < rightMost {
                    layout.storedRegionRangeX = leftBound...rightMost
                }
            }
        }

        // 检测刘海屏是否拥挤到发生隐式截断
        if let arrowDisplay, let notch = arrowDisplay.notchRangeX {
            let displayFrames = items
                .filter { !$0.isUnreadable && $0.frame.width > 0 }
                .map(\.frame)
                .filter { arrowDisplay.cgFrame.contains(CGPoint(x: $0.midX, y: $0.midY)) }
            if isLTR {
                if let leftMost = displayFrames.filter({ $0.minX >= notch.upperBound }).map(\.minX).min(),
                   leftMost - notch.upperBound <= notchCrowdingMargin {
                    layout.isIncomplete = true
                }
            } else {
                if let rightMost = displayFrames.filter({ $0.maxX <= notch.lowerBound }).map(\.maxX).max(),
                   notch.lowerBound - rightMost <= notchCrowdingMargin {
                    layout.isIncomplete = true
                }
            }
        }

        return layout
    }

    private static func classify(itemMidX: CGFloat, boundaryMidX: CGFloat, isLTR: Bool) -> MenuBarPartition {
        let delta = isLTR ? (itemMidX - boundaryMidX) : (boundaryMidX - itemMidX)
        return delta > 0 ? .visible : .stored
    }

    private static func projectFrame(
        _ frame: CGRect,
        from source: DisplayGeometry,
        to target: DisplayGeometry,
        isLTR: Bool
    ) -> CGRect {
        guard source != target else { return frame }
        let dx = isLTR
            ? (target.appKitFrame.maxX - source.appKitFrame.maxX)
            : (target.appKitFrame.minX - source.appKitFrame.minX)
        return frame.offsetBy(dx: dx, dy: 0)
    }
}
