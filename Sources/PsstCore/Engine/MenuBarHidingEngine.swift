import AppKit
import Foundation

/// 提供状态栏控制项给引擎的抽象协议。
public protocol StatusBarItemHost: AnyObject {
    var toggleItem: NSStatusItem { get }
    var legacySpacerItem: NSStatusItem? { get }
}

/// 菜单栏收纳隐藏引擎统一协议（屏蔽 macOS 27 原生机制与传统宽度占位机制的差异）。
public protocol MenuBarHidingEngine: AnyObject {
    var state: EngineState { get }
    var currentLayout: PartitionLayout? { get }
    var isRestrictionActive: Bool { get }
    var storedAppCount: Int { get }
    var onStateChanged: ((EngineState) -> Void)? { get set }

    func collapse(completion: ((CollapseOutcome) -> Void)?)
    func expand()
    func refreshAfterDragOrLayoutChange()
    func handleScreenOrSpaceChange()
    func releaseAll()

    /// 折叠态下为点击系统菜单栏项短暂抬起限制；返回是否成功进入抬起状态。
    func suspendRestrictionTemporarily() -> Bool
    /// 恢复被短暂抬起的折叠态限制。
    func resumeSuspendedRestriction()

    /// 折叠态下仅为点击时钟微脉冲短暂抬起限制（静默保活快速用户切换伴随图标，零闪烁）。
    func suspendRestrictionForClockPulse() -> Bool
    /// 结束时钟微脉冲并立即恢复折叠态限制。
    func resumeAfterClockPulse()
}

public extension MenuBarHidingEngine {
    func suspendRestrictionForClockPulse() -> Bool {
        suspendRestrictionTemporarily()
    }

    func resumeAfterClockPulse() {
        resumeSuspendedRestriction()
    }
}

/// 根据当前 macOS 版本自动选择最合适的隐藏引擎。
public enum MenuBarEngineFactory {
    public static func makeEngine(
        host: StatusBarItemHost,
        sectionStore: SectionStore,
        osMajorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    ) -> MenuBarHidingEngine {
        if osMajorVersion >= 27 {
            return MacOS27VisibilityEngine(host: host, sectionStore: sectionStore)
        } else {
            return LegacySpacerEngine(host: host)
        }
    }
}
