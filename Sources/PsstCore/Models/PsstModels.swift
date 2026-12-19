import AppKit
import Foundation

/// 菜单栏分区归属：常显区或收纳区。
public enum MenuBarPartition: String, Codable, CaseIterable, Equatable, Sendable {
    /// 位于控制箭头右侧（LTR），始终显示。
    case visible
    /// 位于控制箭头左侧（LTR），折叠时收纳隐藏。
    case stored
}

/// 单个菜单栏状态项的瞬时快照。
public struct MenuBarItemSnapshot: Equatable, Sendable {
    public let bundleIdentifier: String?
    /// Accessibility 坐标系下的屏幕位置（左上角原点，Y 向下递增）。
    public let frame: CGRect
    public let ownerName: String?
    public let systemIdentifier: String?
    public let isUnreadable: Bool
    public let runsOutsideApplications: Bool

    public init(
        bundleIdentifier: String?,
        frame: CGRect,
        ownerName: String? = nil,
        systemIdentifier: String? = nil,
        isUnreadable: Bool = false,
        runsOutsideApplications: Bool = false
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.frame = frame
        self.ownerName = ownerName
        self.systemIdentifier = systemIdentifier
        self.isUnreadable = isUnreadable
        self.runsOutsideApplications = runsOutsideApplications
    }
}

/// 单个显示器的几何信息，同时提供 AppKit（左下原点）与 Accessibility/CG（左上原点）坐标。
public struct DisplayGeometry: Equatable, Sendable {
    /// AppKit 坐标系下的完整屏幕区域。
    public let appKitFrame: CGRect
    /// Accessibility / CoreGraphics 坐标系下的完整屏幕区域。
    public let cgFrame: CGRect
    /// AppKit 坐标系下的菜单栏区域。
    public let appKitMenuBarBand: CGRect
    /// CoreGraphics 坐标系下的菜单栏区域。
    public let cgMenuBarBand: CGRect
    /// 刘海水平范围（若该屏幕无刘海则为 nil）。
    public let notchRangeX: ClosedRange<CGFloat>?

    public init(
        appKitFrame: CGRect,
        primaryDisplayHeight: CGFloat,
        menuBarHeight: CGFloat,
        notchRangeX: ClosedRange<CGFloat>? = nil
    ) {
        self.appKitFrame = appKitFrame
        let cgTop = primaryDisplayHeight - appKitFrame.maxY
        self.cgFrame = CGRect(x: appKitFrame.minX, y: cgTop, width: appKitFrame.width, height: appKitFrame.height)
        let resolvedBarHeight = max(menuBarHeight, 24)
        self.appKitMenuBarBand = CGRect(
            x: appKitFrame.minX,
            y: appKitFrame.maxY - resolvedBarHeight,
            width: appKitFrame.width,
            height: resolvedBarHeight
        )
        self.cgMenuBarBand = CGRect(
            x: appKitFrame.minX,
            y: cgTop,
            width: appKitFrame.width,
            height: resolvedBarHeight
        )
        self.notchRangeX = notchRangeX
    }

    /// 采集当前全部在线显示器的几何信息。
    public static func currentDisplays() -> [DisplayGeometry] {
        let screens = NSScreen.screens
        guard let primaryHeight = screens.first?.frame.maxY else { return [] }
        let fallbackBarHeight = max(NSStatusBar.system.thickness, 24)
        return screens.map { screen in
            let topInset = screen.frame.maxY - screen.visibleFrame.maxY
            let safeTop = screen.safeAreaInsets.top
            let barHeight = max(topInset, safeTop, fallbackBarHeight)
            var notch: ClosedRange<CGFloat>?
            if let left = screen.auxiliaryTopLeftArea,
               let right = screen.auxiliaryTopRightArea,
               left.maxX <= right.minX {
                notch = left.maxX...right.minX
            }
            return DisplayGeometry(
                appKitFrame: screen.frame,
                primaryDisplayHeight: primaryHeight,
                menuBarHeight: barHeight,
                notchRangeX: notch
            )
        }
    }

    public static func display(containingAppKitPoint point: CGPoint, in displays: [DisplayGeometry]) -> DisplayGeometry? {
        displays.first { $0.appKitFrame.contains(point) }
    }

    public static func display(containingAppKitFrame frame: CGRect, in displays: [DisplayGeometry]) -> DisplayGeometry? {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return display(containingAppKitPoint: center, in: displays)
    }

    public static func display(containingCGFrame frame: CGRect, in displays: [DisplayGeometry]) -> DisplayGeometry? {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return displays.first { $0.cgFrame.contains(center) }
    }
}

/// 由展开态实时扫描解算出的分区布局结果。
public struct PartitionLayout: Equatable, Sendable {
    /// 每个应用包标识对应的分区归属。
    public var partitions: [String: MenuBarPartition]
    /// 扫描到的第三方应用按从左到右（LTR）排列的顺序。
    public var orderedBundleIDs: [String]
    /// 展开态收纳区在菜单栏上的水平边界范围（AppKit 坐标 X）。
    public var storedRegionRangeX: ClosedRange<CGFloat>?
    /// 当前菜单栏是否因空间不足而发生溢出（导致部分图标未出现在扫描结果中）。
    public var isIncomplete: Bool
    /// 位于常显区但无法被系统白名单单独保活的非 `/Applications` 应用名称。
    public var unkeepableVisibleAppNames: [String]

    public init(
        partitions: [String: MenuBarPartition] = [:],
        orderedBundleIDs: [String] = [],
        storedRegionRangeX: ClosedRange<CGFloat>? = nil,
        isIncomplete: Bool = false,
        unkeepableVisibleAppNames: [String] = []
    ) {
        self.partitions = partitions
        self.orderedBundleIDs = orderedBundleIDs
        self.storedRegionRangeX = storedRegionRangeX
        self.isIncomplete = isIncomplete
        self.unkeepableVisibleAppNames = unkeepableVisibleAppNames
    }

    public func bundles(in partition: MenuBarPartition) -> [String] {
        partitions.filter { $0.value == partition }.map(\.key).sorted()
    }
}

/// 隐藏引擎当前状态。
public enum EngineState: Equatable, Sendable {
    case collapsed
    case expanded
    case transitioning
    case unavailable(UnavailableReason)
}

/// 引擎不可用或拒绝收纳时的具体原因。
public enum UnavailableReason: Equatable, Sendable {
    case accessibilityPermissionRequired
    case apiUnavailable
    case blockedByOS
    case arrowNotPlaced
    case outsideApplicationsWarning
}

/// 折叠操作的结果。
public enum CollapseOutcome: Equatable, Sendable {
    case collapsed(storedCount: Int)
    case nothingToHide
    case deferred(UnavailableReason)
    case failed(String)
}
