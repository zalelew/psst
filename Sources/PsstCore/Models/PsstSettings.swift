import Foundation

/// Psst! 极简设置持久化管理。
public final class PsstSettings {
    public enum Keys {
        public static let autoCollapseEnabled = "psst.settings.autoCollapseEnabled"
        public static let autoCollapseDelay = "psst.settings.autoCollapseDelay"
        public static let allowRunningOutsideApplications = "psst.settings.allowRunningOutsideApplications"
    }

    /// 供极简设置菜单选择的可选延迟档位（秒）。
    public static let delayPresets: [(title: String, seconds: TimeInterval)] = [
        ("300 毫秒", 0.3),
        ("500 毫秒（默认）", 0.5),
        ("1 秒", 1.0),
        ("2 秒", 2.0),
        ("3 秒", 3.0)
    ]

    private let defaults: UserDefaults
    public var onChange: (() -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Keys.autoCollapseEnabled: true,
            Keys.autoCollapseDelay: 0.5,
            Keys.allowRunningOutsideApplications: false
        ])
    }

    /// 是否启用鼠标离开收纳区域后自动折叠。
    public var autoCollapseEnabled: Bool {
        get { defaults.bool(forKey: Keys.autoCollapseEnabled) }
        set {
            guard newValue != autoCollapseEnabled else { return }
            defaults.set(newValue, forKey: Keys.autoCollapseEnabled)
            onChange?()
        }
    }

    /// 鼠标离开收纳区域后触发自动折叠的延迟（秒），默认 0.5 秒。
    public var autoCollapseDelay: TimeInterval {
        get {
            let value = defaults.double(forKey: Keys.autoCollapseDelay)
            return value > 0.05 ? value : 0.5
        }
        set {
            let clamped = max(0.1, min(newValue, 10.0))
            guard abs(clamped - autoCollapseDelay) > 0.001 else { return }
            defaults.set(clamped, forKey: Keys.autoCollapseDelay)
            onChange?()
        }
    }
}
