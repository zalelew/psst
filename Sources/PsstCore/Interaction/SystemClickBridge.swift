import AppKit
import Foundation

/// 外层系统菜单栏点击隔离桥（已停用全局劫持与合成点击）。
///
/// 实机排查（macOS 27.3）确认：
/// 1. 此前在折叠态监听全局左键并在命中系统项或右侧 240pt 区域时调用 `suspendRestrictionTemporarily()`，
///    会导致点击蓝牙、第三方日历等外层未收纳图标时全部隐藏图标瞬间展开、位置乱跳、结束后又折叠；
/// 2. 此前在物理左键仍按住期间向 `.cghidEventTap` 注入 `.hidSystemState` 合成左键点击，
///    会破坏 WindowServer 的 HID 手势状态机并触发 `Gestures:Critical`，进而导致依赖
///    `performWindowDragWithEvent:` 的自定义标题栏应用（如微信、Notion 等）前台窗口无法左键拖动。
///
/// 因此本组件保留最小兼容接口但保持完全静默：不安装任何全局事件监听、不撤销可见性限制、不注入任何合成鼠标事件，
/// 让所有未收纳的外层系统项与第三方图标保持 100% 原生交互与零位置抖动。
public final class SystemClickBridge {
    private weak var engine: MenuBarHidingEngine?

    public var isWatching: Bool { false }

    public init(
        engine: MenuBarHidingEngine,
        inventory: MenuBarInventoryProviding,
        interactionGuard: InteractionGuard,
        displaysProvider: @escaping () -> [DisplayGeometry] = DisplayGeometry.currentDisplays,
        ownStatusFramesProvider: @escaping () -> [CGRect] = { [] }
    ) {
        self.engine = engine
    }

    public func startWatching() {
        // 严禁在点击外层菜单栏图标时撤销隐藏限制或向 .cghidEventTap 注入合成点击。
    }

    public func stopWatching() {
        // 零监听器、零后台开销。
    }
}
