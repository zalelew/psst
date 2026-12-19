import AppKit
import CoreGraphics
import Foundation

/// 屏幕在屏窗口的轻量描述（CoreGraphics 坐标系：左上原点，Y 向下递增）。
public struct OnScreenWindowInfo: Equatable, Sendable {
    public let windowNumber: Int
    public let ownerPID: pid_t
    public let layer: Int
    public let frame: CGRect

    public init(windowNumber: Int, ownerPID: pid_t, layer: Int, frame: CGRect) {
        self.windowNumber = windowNumber
        self.ownerPID = ownerPID
        self.layer = layer
        self.frame = frame
    }
}

/// 窗口列表读取接口（便于在单元测试中模拟菜单、二级菜单、Popover、常驻面板等复杂场景）。
public protocol OnScreenWindowProviding: AnyObject {
    func onScreenWindows() -> [OnScreenWindowInfo]
}

/// 使用公开 CoreGraphics API 读取在屏窗口元数据（无需屏幕录制权限）。
public final class SystemOnScreenWindowProvider: OnScreenWindowProviding {
    public init() {}

    public func onScreenWindows() -> [OnScreenWindowInfo] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return list.compactMap { entry in
            guard let num = entry[kCGWindowNumber as String] as? Int,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict) else {
                return nil
            }
            return OnScreenWindowInfo(windowNumber: num, ownerPID: pid, layer: layer, frame: rect)
        }
    }
}

/// 阻塞自动折叠的交互原因。
public enum CollapseBlockReason: Equatable, Sendable {
    case ownMenuOpen
    case draggingOrCommandHeld
    case mouseButtonPressed
    case activeMenuOrPopup(ownerPID: pid_t, layer: Int)
    case notificationCenterOpen
}

/// 五重防误折叠守卫：
/// 在用户操作下拉菜单、二级菜单、软件自定义 Popover 弹窗、按住鼠标或 Command 拖动图标时，
/// 准确识别活跃交互并阻止提前折叠，直至操作结束后再恢复自动收纳。
public final class InteractionGuard {
    public static let popUpMenuLayer = Int(CGWindowLevelForKey(.popUpMenuWindow))
    public static let statusWindowLayer = Int(CGWindowLevelForKey(.statusWindow))
    public static let mainMenuLayer = Int(CGWindowLevelForKey(.mainMenuWindow))
    public static let bandTolerance: CGFloat = 12
    public static let minimumPopupDimension: CGFloat = 10
    public static let maxDeferralCap: TimeInterval = 600
    public static let notificationCenterBundleID = "com.apple.notificationcenterui"

    private let windowProvider: OnScreenWindowProviding
    private let displaysProvider: () -> [DisplayGeometry]
    private let bundleIDProvider: (pid_t) -> String?
    private let knownMenuBarBundlesProvider: () -> Set<String>
    private let pressedMouseButtonsProvider: () -> Int
    private let ownPID: pid_t
    private let nowProvider: () -> TimeInterval

    /// 展开瞬间拍摄的屏幕既有窗口基线，用于排除常驻顶部工具条等固定窗口。
    private var expansionBaselineWindowNumbers: Set<Int>?
    private var deferringSince: TimeInterval?

    public var isOwnMenuOpen: Bool = false
    public var isDraggingMenuBarItem: Bool = false
    public var isCommandKeyHeldInMenuBar: Bool = false
    /// 可选：已展开收纳框在 CoreGraphics 坐标系中的区域，用于保护重定位至收纳框下方的第三方弹窗不被误折叠。
    public var expandedTrayFrameCGProvider: () -> CGRect? = { nil }

    public init(
        windowProvider: OnScreenWindowProviding = SystemOnScreenWindowProvider(),
        displaysProvider: @escaping () -> [DisplayGeometry] = DisplayGeometry.currentDisplays,
        bundleIDProvider: @escaping (pid_t) -> String? = { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier },
        knownMenuBarBundlesProvider: @escaping () -> Set<String> = { [] },
        pressedMouseButtonsProvider: @escaping () -> Int = { NSEvent.pressedMouseButtons },
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        nowProvider: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.windowProvider = windowProvider
        self.displaysProvider = displaysProvider
        self.bundleIDProvider = bundleIDProvider
        self.knownMenuBarBundlesProvider = knownMenuBarBundlesProvider
        self.pressedMouseButtonsProvider = pressedMouseButtonsProvider
        self.ownPID = ownPID
        self.nowProvider = nowProvider
    }

    /// 菜单栏展开时调用，记录展开前已存在的常驻窗口基线。
    public func captureExpansionBaseline() {
        deferringSince = nil
        expansionBaselineWindowNumbers = Set(windowProvider.onScreenWindows().map(\.windowNumber))
    }

    /// 菜单栏折叠后清空延迟状态。
    public func resetDeferral() {
        deferringSince = nil
    }

    /// 判断当前是否应当阻止自动折叠，并返回具体阻塞原因。
    public func activeBlockingReason() -> CollapseBlockReason? {
        if isOwnMenuOpen {
            return .ownMenuOpen
        }
        if isDraggingMenuBarItem || isCommandKeyHeldInMenuBar {
            return .draggingOrCommandHeld
        }
        if pressedMouseButtonsProvider() != 0 {
            return .mouseButtonPressed
        }
        if let popup = detectActivePopupOrMenuWindow() {
            let now = nowProvider()
            if deferringSince == nil {
                deferringSince = now
            }
            if let since = deferringSince, now - since >= Self.maxDeferralCap {
                return nil
            }
            if bundleIDProvider(popup.ownerPID) == Self.notificationCenterBundleID {
                return .notificationCenterOpen
            }
            return .activeMenuOrPopup(ownerPID: popup.ownerPID, layer: popup.layer)
        }
        deferringSince = nil
        return nil
    }

    /// 判断某个 CoreGraphics 坐标点是否正落在任意活跃下拉菜单、二级菜单或菜单栏弹窗内。
    public func isPointInsideActivePopup(_ cgPoint: CGPoint) -> Bool {
        let candidates = activePopupAndMenuWindows()
        return candidates.contains { $0.frame.insetBy(dx: -4, dy: -4).contains(cgPoint) }
    }

    /// 当前是否有任一菜单栏弹窗、下拉菜单或系统面板处于打开状态。
    public func hasActivePopupOrMenu() -> Bool {
        detectActivePopupOrMenuWindow() != nil
    }

    private func detectActivePopupOrMenuWindow() -> OnScreenWindowInfo? {
        activePopupAndMenuWindows().first
    }

    private func activePopupAndMenuWindows() -> [OnScreenWindowInfo] {
        let displays = displaysProvider()
        let windows = windowProvider.onScreenWindows().filter { $0.ownerPID != ownPID }
        guard !displays.isEmpty, !windows.isEmpty else { return [] }

        let bands = displays.map(\.cgMenuBarBand).filter { !$0.isEmpty }
        let minDisplayHeight = displays.map(\.cgFrame.height).min() ?? 0
        let knownMenuApps = knownMenuBarBundlesProvider()

        var bundleCache: [pid_t: String?] = [:]
        func bundleID(of pid: pid_t) -> String? {
            if let cached = bundleCache[pid] { return cached }
            let resolved = bundleIDProvider(pid)
            bundleCache[pid] = resolved
            return resolved
        }

        // macOS <= 26 兼容：识别菜单栏内状态窗口的归属 PID
        let legacyStatusOwners = Set(windows.filter { win in
            win.layer == Self.statusWindowLayer && bands.contains { $0.insetBy(dx: 0, dy: -2).contains(win.frame) }
        }.map(\.ownerPID))

        var matched: [OnScreenWindowInfo] = []

        for win in windows {
            guard win.frame.width >= Self.minimumPopupDimension,
                  win.frame.height >= Self.minimumPopupDimension else {
                continue
            }

            let bid = bundleID(of: win.ownerPID)

            // 1. 通知中心高面板
            if bid == Self.notificationCenterBundleID,
               win.layer >= 0,
               minDisplayHeight > 0,
               win.frame.height >= minDisplayHeight * 0.5 {
                // 若在展开基线里已有此窗口（例如横幅通知或常驻面板），仅当新出现时计数
                if expansionBaselineWindowNumbers?.contains(win.windowNumber) != true {
                    matched.append(win)
                    continue
                }
            }

            let isAppleSystem = bid?.hasPrefix("com.apple.") == true
            let wasInBaseline = expansionBaselineWindowNumbers?.contains(win.windowNumber) == true

            // 2. 原生下拉菜单、右键菜单与二级子菜单（popUpMenuLayer 及以上，注意二级子菜单往往不在菜单栏正下方而是向左右展开！）
            if win.layer >= Self.popUpMenuLayer && win.layer < Int(CGWindowLevelForKey(.cursorWindow)) {
                if !wasInBaseline || isAppleSystem {
                    // 排除全屏覆盖的透明遮罩或非交互层
                    let spansEntireScreen = displays.contains { d in
                        win.frame.width >= d.cgFrame.width - 2 && win.frame.height >= d.cgFrame.height - 2
                    }
                    if !spansEntireScreen {
                        matched.append(win)
                        continue
                    }
                }
            }

            // 3. 悬挂在菜单栏下缘或已展开收纳框下缘的软件自定义弹窗 / Popover / 控制中心面板
            let trayAnchorCG = expandedTrayFrameCGProvider()
            let hangsBelowTray = trayAnchorCG.map { Self.hangsFromMenuBar(win.frame, band: $0) } ?? false
            let hangingBand = bands.first(where: { Self.hangsFromMenuBar(win.frame, band: $0) })
            guard hangingBand != nil || hangsBelowTray else {
                // 也允许来自已知菜单栏应用的新浮层窗口（例如二级配置弹框或 Detached Popover）
                if !wasInBaseline,
                   win.layer >= Self.statusWindowLayer,
                   let bid, knownMenuApps.contains(bid) {
                    matched.append(win)
                }
                continue
            }

            // 排除展开前已存在的第三方常驻家具窗口（如悬浮条、刘海美化条）
            if wasInBaseline && !isAppleSystem {
                continue
            }

            if win.layer == Self.popUpMenuLayer || win.layer == Self.statusWindowLayer {
                matched.append(win)
                continue
            }

            // 普通窗口层级的自定义 Popover（如 SwiftUI MenuBarExtra、Electron 托盘弹窗等）
            let refWidth = hangingBand?.width ?? displays.first?.cgFrame.width ?? 1920
            guard win.layer >= 0, win.frame.width <= refWidth * 0.6 else { continue }
            if displays.contains(where: { Self.spansFullHeight(win.frame, display: $0) }) { continue }

            if legacyStatusOwners.contains(win.ownerPID) {
                matched.append(win)
                continue
            }
            if let bid, knownMenuApps.contains(bid) {
                matched.append(win)
                continue
            }
            // 展开后紧贴菜单栏下方新弹出的紧凑窗口，一律按软件弹窗保护
            if !wasInBaseline {
                matched.append(win)
            }
        }

        return matched
    }

    /// 判断窗口是否紧贴或悬挂在菜单栏下缘（包含 Popover 小箭头造成的微小间隙）。
    public static func hangsFromMenuBar(_ frame: CGRect, band: CGRect) -> Bool {
        let reach = CGRect(x: band.minX, y: band.minY, width: band.width, height: band.height + bandTolerance)
        return frame.intersects(reach) && frame.maxY > band.maxY + 1
    }

    /// 判断窗口是否从屏幕顶部贯穿到底部（通常是侧栏或文档窗口，而非菜单栏 Popover）。
    public static func spansFullHeight(_ frame: CGRect, display: DisplayGeometry) -> Bool {
        let band = display.cgMenuBarBand
        return frame.minX < band.maxX && frame.maxX > band.minX
            && frame.minY <= band.minY + 2
            && frame.maxY >= band.minY + display.cgFrame.height - 2
    }
}
