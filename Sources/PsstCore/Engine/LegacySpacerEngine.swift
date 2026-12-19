import AppKit
import Foundation

/// 面向 macOS 13–26 的传统动态分隔项引擎。
/// 通过调整左侧分隔项的占用宽度将收纳区图标推至屏幕外隐藏，展开时还原为极简边界，
/// 无需任何辅助功能权限，退出或崩溃时系统自动移除分隔项并恢复所有图标。
public final class LegacySpacerEngine: MenuBarHidingEngine {
    public static let expandedSpacerWidth: CGFloat = 12

    private weak var host: StatusBarItemHost?
    private let screenWidthsProvider: () -> [CGFloat]

    public private(set) var state: EngineState = .expanded {
        didSet {
            if oldValue != state {
                onStateChanged?(state)
            }
        }
    }

    public var currentLayout: PartitionLayout? { nil }
    public var isRestrictionActive: Bool { state == .collapsed }
    public var storedAppCount: Int { 0 }
    public var onStateChanged: ((EngineState) -> Void)?

    public init(
        host: StatusBarItemHost,
        screenWidthsProvider: @escaping () -> [CGFloat] = { NSScreen.screens.map { $0.frame.width } }
    ) {
        self.host = host
        self.screenWidthsProvider = screenWidthsProvider
    }

    private var collapsedSpacerWidth: CGFloat {
        let maxWidth = screenWidthsProvider().max() ?? 1920
        return max(500, min(maxWidth * 2, 10_000))
    }

    public func collapse(completion: ((CollapseOutcome) -> Void)? = nil) {
        guard let spacer = host?.legacySpacerItem else {
            state = .unavailable(.apiUnavailable)
            completion?(.deferred(.apiUnavailable))
            return
        }
        spacer.isVisible = true
        spacer.length = collapsedSpacerWidth
        spacer.button?.isEnabled = false
        spacer.button?.image = nil
        state = .collapsed
        completion?(.collapsed(storedCount: 0))
    }

    public func expand() {
        if let spacer = host?.legacySpacerItem {
            spacer.isVisible = true
            spacer.length = Self.expandedSpacerWidth
            spacer.button?.isEnabled = true
            spacer.button?.image = StatusBarGlyphs.boundaryDividerImage()
        }
        state = .expanded
    }

    public func refreshAfterDragOrLayoutChange() {}

    public func handleScreenOrSpaceChange() {
        if state == .collapsed {
            host?.legacySpacerItem?.length = collapsedSpacerWidth
        }
    }

    public func releaseAll() {
        expand()
    }

    public func suspendRestrictionTemporarily() -> Bool {
        false
    }

    public func resumeSuspendedRestriction() {}
}
