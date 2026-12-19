import AppKit
import Foundation
import ServiceManagement

/// 基于 macOS 原生 `SMAppService.mainApp` 的极简开机自启管理（无需独立 Helper 进程）。
public final class LaunchAtLoginManager {
    public init() {}

    public var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    public func setEnabled(_ enabled: Bool) throws {
        if enabled {
            if SMAppService.mainApp.status != .enabled {
                try SMAppService.mainApp.register()
            }
        } else {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        }
    }
}

/// 可零权限快速收纳的运行中应用候选项。
public struct QuickStorableApp: Equatable, Sendable {
    public let bundleIdentifier: String
    public let displayName: String
    public let isStored: Bool

    public init(bundleIdentifier: String, displayName: String, isStored: Bool) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.isStored = isStored
    }
}

/// 枚举当前运行中适合收纳的第三方应用（零系统权限，纯 `NSWorkspace.runningApplications`）。
public enum RunningStorableAppDiscovery {
    private static let ignoredSuffixes = [
        ".helper", ".renderer", ".gpu", ".plugin", ".xpc", ".findersync",
        ".quicklook", ".widget", ".extension", ".updater", ".launcher"
    ]

    public static func discover(
        runningApplications: [NSRunningApplication] = NSWorkspace.shared.runningApplications,
        storedBundleIDs: Set<String>,
        ownBundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) -> [QuickStorableApp] {
        var byBundle: [String: QuickStorableApp] = [:]

        for app in runningApplications {
            guard !app.isTerminated,
                  let bid = app.bundleIdentifier,
                  !bid.isEmpty,
                  bid != ownBundleIdentifier,
                  !bid.hasPrefix("com.apple.") else {
                continue
            }
            if let ext = app.bundleURL?.pathExtension.lowercased(), ext == "xpc" || ext == "appex" {
                continue
            }
            let lower = bid.lowercased()
            let isStored = storedBundleIDs.contains(bid)
            if !isStored {
                if app.activationPolicy == .prohibited { continue }
                if ignoredSuffixes.contains(where: { lower.hasSuffix($0) || lower.contains("\($0).") }) {
                    continue
                }
                if let path = app.bundleURL?.path, path.contains("/Frameworks/") || path.contains("/PlugIns/") || path.contains("/XPCServices/") {
                    continue
                }
            }
            let name = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = (name?.isEmpty == false) ? name! : bid
            if byBundle[bid] == nil {
                byBundle[bid] = QuickStorableApp(bundleIdentifier: bid, displayName: displayName, isStored: isStored)
            }
        }

        // 确保已在收纳容器里但暂未运行的记忆应用也能在菜单中取消收纳
        for bid in storedBundleIDs where byBundle[bid] == nil {
            byBundle[bid] = QuickStorableApp(bundleIdentifier: bid, displayName: bid, isStored: true)
        }

        return byBundle.values.sorted { lhs, rhs in
            if lhs.isStored != rhs.isStored {
                return lhs.isStored && !rhs.isStored
            }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }
}

/// 右键极简设置菜单构建器（清晰二元体验：零权限「快速收纳应用」 + 一键直达「完整授权」引导）。
public final class StatusMenuBuilder: NSObject, NSMenuDelegate {
    private let settings: PsstSettings
    private let launchAtLogin: LaunchAtLoginManager
    private let statusSummaryProvider: () -> String
    private let accessTierProvider: () -> AccessibilityAccessTier
    private let storableAppsProvider: () -> [QuickStorableApp]
    private let needsApplicationsFolderWarningProvider: () -> Bool
    private let automaticallyChecksForUpdatesProvider: () -> Bool

    public var onMenuWillOpen: (() -> Void)?
    public var onMenuDidClose: (() -> Void)?
    public var onRequestFullAccess: (() -> Void)?
    public var onOpenAccessibilitySettings: (() -> Void)?
    public var onToggleAppStored: ((String, String) -> Void)?
    public var onCheckForUpdates: (() -> Void)?
    public var onToggleAutomaticallyChecksForUpdates: ((Bool) -> Void)?
    public var onShowAbout: (() -> Void)?
    public var onQuitRequested: (() -> Void)?

    public init(
        settings: PsstSettings,
        launchAtLogin: LaunchAtLoginManager = LaunchAtLoginManager(),
        statusSummaryProvider: @escaping () -> String,
        accessTierProvider: @escaping () -> AccessibilityAccessTier,
        storableAppsProvider: @escaping () -> [QuickStorableApp] = { [] },
        needsApplicationsFolderWarningProvider: @escaping () -> Bool,
        automaticallyChecksForUpdatesProvider: @escaping () -> Bool = { false }
    ) {
        self.settings = settings
        self.launchAtLogin = launchAtLogin
        self.statusSummaryProvider = statusSummaryProvider
        self.accessTierProvider = accessTierProvider
        self.storableAppsProvider = storableAppsProvider
        self.needsApplicationsFolderWarningProvider = needsApplicationsFolderWarningProvider
        self.automaticallyChecksForUpdatesProvider = automaticallyChecksForUpdatesProvider
    }

    public func buildMenu() -> NSMenu {
        let menu = NSMenu(title: "Psst!")
        menu.delegate = self

        // 顶部状态摘要（不可点击）
        let summaryItem = NSMenuItem(title: statusSummaryProvider(), action: nil, keyEquivalent: "")
        summaryItem.isEnabled = false
        menu.addItem(summaryItem)

        // 未获完整授权时，提供一步直达系统设置 + 双方式悬浮指引的入口（已获完整授权则隐藏）
        let tier = accessTierProvider()
        switch tier {
        case .none:
            let authItem = NSMenuItem(
                title: "开启交互授权（按菜单栏软件或完全访问）…",
                action: #selector(handleRequestFullAccess),
                keyEquivalent: ""
            )
            authItem.target = self
            menu.addItem(authItem)

        case .restricted:
            let upgradeItem = NSMenuItem(
                title: "调整访问授权（当前按应用授权）…",
                action: #selector(handleRequestFullAccess),
                keyEquivalent: ""
            )
            upgradeItem.target = self
            menu.addItem(upgradeItem)

        case .full:
            break
        }

        // 若在 macOS 27+ 上未放置在 /Applications，给出温和提示
        if needsApplicationsFolderWarningProvider() {
            let pathHint = NSMenuItem(
                title: "提示：建议将 Psst!.app 移入“应用程序”文件夹",
                action: nil,
                keyEquivalent: ""
            )
            pathHint.isEnabled = false
            menu.addItem(pathHint)
        }

        menu.addItem(.separator())

        // 零权限即刻可用的快速收纳应用子菜单
        let quickRoot = NSMenuItem(title: "快速收纳应用（免授权）", action: nil, keyEquivalent: "")
        quickRoot.submenu = buildStorableAppsSubmenu(includeFullAccessHeader: false)
        menu.addItem(quickRoot)

        menu.addItem(.separator())

        // 自动折叠开关
        let autoCollapseItem = NSMenuItem(
            title: "自动折叠",
            action: #selector(handleToggleAutoCollapse),
            keyEquivalent: ""
        )
        autoCollapseItem.target = self
        autoCollapseItem.state = settings.autoCollapseEnabled ? .on : .off
        menu.addItem(autoCollapseItem)

        // 延迟时间子菜单
        let delayRoot = NSMenuItem(title: "自动折叠延迟", action: nil, keyEquivalent: "")
        let delaySubmenu = NSMenu(title: "自动折叠延迟")
        for preset in PsstSettings.delayPresets {
            let item = NSMenuItem(
                title: preset.title,
                action: #selector(handleSelectDelay(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = NSNumber(value: preset.seconds)
            item.state = abs(settings.autoCollapseDelay - preset.seconds) < 0.05 ? .on : .off
            item.isEnabled = settings.autoCollapseEnabled
            delaySubmenu.addItem(item)
        }
        delayRoot.submenu = delaySubmenu
        delayRoot.isEnabled = settings.autoCollapseEnabled
        menu.addItem(delayRoot)

        // 开机自启动
        let launchItem = NSMenuItem(
            title: "开机自启动",
            action: #selector(handleToggleLaunchAtLogin),
            keyEquivalent: ""
        )
        launchItem.target = self
        launchItem.state = launchAtLogin.isEnabled ? .on : .off
        menu.addItem(launchItem)

        menu.addItem(.separator())

        // 应用内更新入口
        let checkUpdateItem = NSMenuItem(
            title: "检查更新…",
            action: #selector(handleCheckForUpdates),
            keyEquivalent: ""
        )
        checkUpdateItem.target = self
        menu.addItem(checkUpdateItem)

        let autoUpdateItem = NSMenuItem(
            title: "自动检查更新",
            action: #selector(handleToggleAutoUpdate),
            keyEquivalent: ""
        )
        autoUpdateItem.target = self
        autoUpdateItem.state = automaticallyChecksForUpdatesProvider() ? .on : .off
        menu.addItem(autoUpdateItem)

        menu.addItem(.separator())

        // 关于 Psst!
        let aboutItem = NSMenuItem(
            title: "关于 Psst!…",
            action: #selector(handleShowAbout),
            keyEquivalent: ""
        )
        aboutItem.target = self
        menu.addItem(aboutItem)

        // 退出
        let quitItem = NSMenuItem(
            title: "退出 Psst!",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    /// 构建轻量级“零权限快速收纳 / 一键完整授权”弹出菜单（用于空收纳框 `+` 按钮及未授权 ⌘ 拖入兜底）。
    public func buildQuickPickMenu(fromUnidentifiedDrag: Bool) -> NSMenu {
        let menu = buildStorableAppsSubmenu(includeFullAccessHeader: true, fromUnidentifiedDrag: fromUnidentifiedDrag)
        menu.delegate = self
        return menu
    }

    private func buildStorableAppsSubmenu(includeFullAccessHeader: Bool, fromUnidentifiedDrag: Bool = false) -> NSMenu {
        let submenu = NSMenu(title: "快速收纳应用")

        if includeFullAccessHeader {
            let tier = accessTierProvider()
            if tier != .full {
                let hint = NSMenuItem(
                    title: fromUnidentifiedDrag
                        ? "未开启完整授权：可直接勾选要收纳的应用，或点击下方一键引导授权"
                        : "免授权即时收纳：勾选下方应用即可收入或移出收纳框",
                    action: nil,
                    keyEquivalent: ""
                )
                hint.isEnabled = false
                submenu.addItem(hint)

                let authItem = NSMenuItem(
                    title: tier == .restricted
                        ? "调整访问授权（添加菜单栏软件或完全访问）…"
                        : "开启交互授权（按菜单栏软件或完全访问）…",
                    action: #selector(handleRequestFullAccess),
                    keyEquivalent: ""
                )
                authItem.target = self
                submenu.addItem(authItem)
                submenu.addItem(.separator())
            }
        }

        let apps = storableAppsProvider()
        if apps.isEmpty {
            let empty = NSMenuItem(title: "未检测到运行中的第三方应用", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            submenu.addItem(empty)
        } else {
            for app in apps {
                let item = NSMenuItem(
                    title: app.displayName,
                    action: #selector(handleToggleAppStored(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.state = app.isStored ? .on : .off
                item.representedObject = [app.bundleIdentifier, app.displayName]
                if let icon = resolvedSmallAppIcon(for: app.bundleIdentifier) {
                    item.image = icon
                }
                submenu.addItem(item)
            }
        }
        return submenu
    }

    private func resolvedSmallAppIcon(for bundleID: String) -> NSImage? {
        let icon: NSImage?
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
           let raw = app.icon {
            icon = raw
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            icon = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            icon = nil
        }
        guard let copy = icon?.copy() as? NSImage else { return nil }
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }

    public func menuWillOpen(_ menu: NSMenu) {
        onMenuWillOpen?()
    }

    public func menuDidClose(_ menu: NSMenu) {
        onMenuDidClose?()
    }

    @objc private func handleToggleAutoCollapse() {
        settings.autoCollapseEnabled.toggle()
    }

    @objc private func handleSelectDelay(_ sender: NSMenuItem) {
        guard let num = sender.representedObject as? NSNumber else { return }
        settings.autoCollapseDelay = num.doubleValue
    }

    @objc private func handleToggleLaunchAtLogin() {
        let target = !launchAtLogin.isEnabled
        do {
            try launchAtLogin.setEnabled(target)
        } catch {
            NSLog("Psst!: failed to update launch at login: %@", error.localizedDescription)
        }
    }

    @objc private func handleRequestFullAccess() {
        onRequestFullAccess?()
    }

    @objc private func handleOpenAccessibilitySettings() {
        onOpenAccessibilitySettings?()
    }

    @objc private func handleToggleAppStored(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        onToggleAppStored?(pair[0], pair[1])
    }

    @objc private func handleCheckForUpdates() {
        onCheckForUpdates?()
    }

    @objc private func handleToggleAutoUpdate() {
        let next = !automaticallyChecksForUpdatesProvider()
        onToggleAutomaticallyChecksForUpdates?(next)
    }

    @objc private func handleShowAbout() {
        onShowAbout?()
    }

    @objc private func handleQuit() {
        onQuitRequested?()
    }
}
