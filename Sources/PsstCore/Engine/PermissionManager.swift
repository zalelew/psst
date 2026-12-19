import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Foundation
import OSLog

/// macOS 27.3+ 辅助功能 / 系统与 App 保护覆盖的三档权限状态。
public enum AccessibilityAccessTier: Equatable, Sendable {
    /// 零权限：快速收纳、展开、排序、恢复 100% 可用；无法跨进程读取顶部菜单栏坐标或转发原生点击。
    case none
    /// 按应用授权：已授权部分指定的菜单栏软件，可对其执行交互与管理。
    case restricted
    /// 完整授权：已开启全局访问权限，支持 ⌘ 拖入任意图标及收纳框原位左/右键交互。
    case full

    public var isUsableForSomeApps: Bool {
        self != .none
    }

    public var isFullAccess: Bool {
        self == .full
    }
}

/// 授权指引面板的结构化文案模型（便于单元测试校验双路径表述完整不回退）。
public struct AuthorizationGuideContent: Equatable, Sendable {
    public let title: String
    public let steps: [String]
    public let footnote: String

    public init(title: String, steps: [String], footnote: String) {
        self.title = title
        self.steps = steps
        self.footnote = footnote
    }

    public static func resolve(
        for tier: AccessibilityAccessTier,
        isProtectionOverridePane: Bool
    ) -> AuthorizationGuideContent {
        let recent = SystemPrivacyLocalization.recentlyRequestedAction
        let chooseApps = SystemPrivacyLocalization.chooseAppsAction
        let overrideAction = SystemPrivacyLocalization.overrideProtectionsAction
        let allowAction = SystemPrivacyLocalization.allowOverrideAction
        let entireMac = SystemPrivacyLocalization.controlEntireMacSwitch

        if !isProtectionOverridePane {
            return AuthorizationGuideContent(
                title: "开启辅助功能权限（解锁 ⌘ 拖入与原位单击/右键）",
                steps: [
                    "1. 在上方列表中找到 Psst!（若未显示，点击左下角「+」添加 /Applications/Psst!.app）",
                    "2. 打开 Psst! 右侧开关并验证密码或触控 ID 完成完全访问授权（macOS 27.3+ 另支持按菜单栏软件单独授权）",
                    "3. 授权生效后本指引会自动关闭"
                ],
                footnote: "暂不授权可直接关闭；右键「快速收纳应用（免授权）」随时立即可用"
            )
        }

        if tier == .restricted {
            return AuthorizationGuideContent(
                title: "当前为按应用授权（可继续添加菜单栏软件，或开启完全访问）",
                steps: [
                    "1. 在上方列表中点击 Psst! 右侧的「ⓘ」图标打开访问范围设置",
                    "2. 方式一（按菜单栏软件添加）：继续勾选菜单栏中需要收纳或操作的软件",
                    "3. 方式二（完全访问权限）：打开「\(entireMac)」并确认，一步支持所有软件的 ⌘ 拖入与原位交互"
                ],
                footnote: "选定所需方式后关闭即可；未添加的软件仍可通过右键「快速收纳应用（免授权）」收纳"
            )
        }

        return AuthorizationGuideContent(
            title: "开启交互授权（两种授权方式任选其一）",
            steps: [
                "1. 点击列表左下角「+」→ 在「\(recent)」或“应用程序”中选中 Psst!",
                "2. 方式一（按菜单栏软件添加）：选择「\(chooseApps)」，仅添加菜单栏上需要使用的软件",
                "3. 方式二（完全访问权限）：点击「\(overrideAction)」→ 确认「\(allowAction)」，一步解锁所有软件 ⌘ 拖入与原位交互"
            ],
            footnote: "暂不授权可直接关闭；右键「快速收纳应用（免授权）」零权限立即可用"
        )
    }
}

/// 权限探测底层接口（便于单元测试注入确定性状态）。
public protocol AccessibilityTrustChecking: AnyObject {
    var osVersion: OperatingSystemVersion { get }
    func isAnyProcessTrusted() -> Bool
    func isTrusted(forTargets targets: [String], prompt: Bool) -> Bool
    func isTrustedForAllApplications() -> Bool
}

/// 系统公开 ApplicationServices / macOS 27.3 权限检查实现。
/// 说明：使用稳定字符串字面量键，兼容 macOS 13–27.3+ 全系列 SDK 编译，运行时行为与 27.3 常量完全一致。
public final class SystemAccessibilityTrustChecker: AccessibilityTrustChecking {
    public static let targetBundleKey = "AXTrustedCheckOptionTargetBundleIdentifier"
    public static let allApplicationsTarget = "*"

    public init() {}

    public var osVersion: OperatingSystemVersion {
        ProcessInfo.processInfo.operatingSystemVersion
    }

    public func isAnyProcessTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    public func isTrusted(forTargets targets: [String], prompt: Bool) -> Bool {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let v = osVersion
        if (v.majorVersion, v.minorVersion) >= (27, 3) {
            var options: [String: Any] = [promptKey: prompt]
            if targets.count == 1, let only = targets.first {
                options[Self.targetBundleKey] = only
            } else if !targets.isEmpty {
                options[Self.targetBundleKey] = targets as CFArray
            }
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        } else {
            return AXIsProcessTrustedWithOptions([promptKey: prompt] as CFDictionary)
        }
    }

    public func isTrustedForAllApplications() -> Bool {
        let v = osVersion
        if (v.majorVersion, v.minorVersion) >= (27, 3) {
            return AXIsProcessTrustedWithOptions([Self.targetBundleKey: Self.allApplicationsTarget] as CFDictionary)
        } else {
            return AXIsProcessTrusted()
        }
    }
}

/// Psst! 清晰授权管理器：
/// - 零权限模式下「快速收纳应用」直接可用；
/// - 点击授权入口后自动向系统登记请求（写入「最近请求」）、打开系统设置，
///   并在设置窗口正下方展示非抢焦点悬浮指引，清晰说明「按菜单栏软件添加」与「完全访问权限」两种可选方式。
public final class PermissionManager {
    public static let menuBarHostBundleID = "com.apple.MenuBarAgent"
    public static let privacyAccessibilityURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    )

    private let logger = Logger(subsystem: "com.psst.menubar", category: "PermissionManager")
    private let checker: AccessibilityTrustChecking
    private let guidePanel = AccessGuidePanel()

    public init(checker: AccessibilityTrustChecking = SystemAccessibilityTrustChecker()) {
        self.checker = checker
    }

    /// 当前系统是否采用 macOS 27.3+ 系统与 App 保护覆盖面板。
    public var supportsPerAppRestrictedAccess: Bool {
        let v = checker.osVersion
        return (v.majorVersion, v.minorVersion) >= (27, 3)
    }

    /// 实时查询当前权限档位（遵循官方文档建议，不长期缓存结果）。
    public var currentTier: AccessibilityAccessTier {
        guard checker.isAnyProcessTrusted() else {
            return .none
        }
        guard supportsPerAppRestrictedAccess else {
            return .full
        }
        return checker.isTrustedForAllApplications() ? .full : .restricted
    }

    /// 是否已获得完整授权（开启 ⌘ 拖入任意图标与收纳框原位单击/右键交互）。
    public var isFullAccessGranted: Bool {
        currentTier == .full
    }

    /// 检查是否对指定目标 App 具备访问权限。
    public func isTrusted(for bundleIdentifier: String) -> Bool {
        guard !bundleIdentifier.isEmpty else { return false }
        guard supportsPerAppRestrictedAccess else {
            return checker.isAnyProcessTrusted()
        }
        return checker.isTrusted(forTargets: [bundleIdentifier], prompt: false)
    }

    /// 是否能够直接读取系统菜单栏宿主 `com.apple.MenuBarAgent`。
    public var canReadMenuBarHost: Bool {
        isTrusted(for: Self.menuBarHostBundleID)
    }

    /// 从给定应用列表中筛出尚未获得授权的应用。
    public func unauthorizedBundles(in bundleIdentifiers: [String]) -> [String] {
        guard currentTier != .full else { return [] }
        var result: [String] = []
        var seen = Set<String>()
        for bid in bundleIdentifiers where !bid.isEmpty && seen.insert(bid).inserted {
            if !isTrusted(for: bid) {
                result.append(bid)
            }
        }
        return result
    }

    /// 生成当前状态对应的授权引导内容（支持按菜单栏软件添加与完全访问两种方式）。
    public func currentGuideContent() -> AuthorizationGuideContent {
        AuthorizationGuideContent.resolve(
            for: currentTier,
            isProtectionOverridePane: supportsPerAppRestrictedAccess
        )
    }

    /// 打开授权引导：登记系统请求、打开系统设置隐私面板，并展示双路径悬浮指引。
    public func requestFullAccess(onAuthorized: (() -> Void)? = nil) {
        let tier = currentTier
        if tier == .full {
            onAuthorized?()
            return
        }

        logger.notice("Requesting accessibility authorization (currentTier=\(String(describing: tier), privacy: .public), macOS27_3=\(self.supportsPerAppRestrictedAccess))")
        // 触发一次请求以便 macOS 27.3 将 Psst! 写入“最近请求”列表，旧版系统则弹出经典授权提示
        _ = checker.isTrusted(forTargets: [SystemAccessibilityTrustChecker.allApplicationsTarget], prompt: true)

        openPrivacySettings()
        guidePanel.present(
            isProtectionOverridePane: supportsPerAppRestrictedAccess,
            initialTier: tier,
            tierProvider: { [weak self] in
                self?.currentTier ?? .none
            },
            onGranted: {
                onAuthorized?()
            }
        )
    }

    /// 仅展示悬浮引导预览（供诊断/界面核验使用，不触发系统设置跳转）。
    public func presentGuidePreview(forceProtectionOverridePane: Bool? = nil) {
        let useOverride = forceProtectionOverridePane ?? supportsPerAppRestrictedAccess
        guidePanel.presentPreview(
            isProtectionOverridePane: useOverride,
            tier: currentTier
        )
    }

    /// 向后兼容旧名称调用。
    public func requestRestrictedAccess(
        targetBundles: [String] = [],
        onAuthorized: (() -> Void)? = nil
    ) {
        requestFullAccess(onAuthorized: onAuthorized)
    }

    public func openPrivacySettings() {
        if let url = Self.privacyAccessibilityURL {
            NSWorkspace.shared.open(url)
        }
    }

    public func dismissGuide() {
        guidePanel.dismiss()
    }
}

/// 读取当前 macOS 系统设置本地化文案，确保悬浮指引文字与用户系统界面保持一致。
public enum SystemPrivacyLocalization {
    private static let privacyBundle = Bundle(
        path: "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex"
    )

    public static func string(forKey key: String, table: String = "Localizable", fallback: String) -> String {
        guard let value = privacyBundle?.localizedString(forKey: key, value: "", table: table),
              !value.isEmpty, value != key else {
            return fallback
        }
        return value
    }

    public static var paneTitle: String {
        string(forKey: "ACCESSIBILITY", fallback: "系统与App保护覆盖")
    }

    public static var chooseAppsAction: String {
        string(forKey: "ACCESSIBILITY_ADD_MENU_CHOOSE_APPS", fallback: "选取App（受限访问）")
    }

    public static var overrideProtectionsAction: String {
        string(forKey: "ACCESSIBILITY_ADD_BYPASS", fallback: "覆盖系统保护")
    }

    public static var allowOverrideAction: String {
        string(forKey: "ACCESSIBILITY_BYPASS_ALLOW", fallback: "允许系统与App保护覆盖")
    }

    public static var controlEntireMacSwitch: String {
        string(forKey: "ACCESSIBILITY_DESTINATIONS_GLOBAL_SWITCH", fallback: "控制整台Mac和所有App")
    }

    public static var recentlyRequestedAction: String {
        string(forKey: "ACCESSIBILITY_ADD_MENU_RECENTLY_REQUESTED", fallback: "最近请求")
    }
}

// MARK: - 系统设置窗口正下方的非抢焦点双路径授权悬浮指引条

private final class AccessGuidePanel {
    private static let settingsBundleID = "com.apple.systempreferences"

    private var panel: NSPanel?
    private var titleLabel: NSTextField?
    private var stepLabels: [NSTextField] = []
    private var footnoteLabel: NSTextField?
    private var pollTimer: Timer?
    private var ticksWithoutSettings = 0
    private var isProtectionOverridePane = true
    private var initialTier: AccessibilityAccessTier = .none
    private var notifiedRestrictedUpgrade = false
    private var tierProvider: (() -> AccessibilityAccessTier)?
    private var onGranted: (() -> Void)?
    private var lastDisplayedTier: AccessibilityAccessTier?

    func present(
        isProtectionOverridePane: Bool,
        initialTier: AccessibilityAccessTier,
        tierProvider: @escaping () -> AccessibilityAccessTier,
        onGranted: @escaping () -> Void
    ) {
        self.isProtectionOverridePane = isProtectionOverridePane
        self.initialTier = initialTier
        self.notifiedRestrictedUpgrade = false
        self.tierProvider = tierProvider
        self.onGranted = onGranted
        self.ticksWithoutSettings = 0
        self.lastDisplayedTier = nil

        if panel == nil {
            buildPanel()
        }
        refreshGuideCopy(for: tierProvider())
        repositionBelowSettingsIfPossible()
        panel?.orderFrontRegardless()

        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    func presentPreview(isProtectionOverridePane: Bool, tier: AccessibilityAccessTier) {
        pollTimer?.invalidate()
        pollTimer = nil
        self.isProtectionOverridePane = isProtectionOverridePane
        self.initialTier = tier
        self.lastDisplayedTier = nil
        if panel == nil {
            buildPanel()
        }
        refreshGuideCopy(for: tier)
        if let screen = NSScreen.main?.visibleFrame, let p = panel {
            let x = screen.midX - p.frame.width / 2
            let y = screen.midY - p.frame.height / 2
            p.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
        }
        panel?.orderFrontRegardless()
    }

    func dismiss() {
        pollTimer?.invalidate()
        pollTimer = nil
        panel?.orderOut(nil)
        tierProvider = nil
        onGranted = nil
        lastDisplayedTier = nil
        notifiedRestrictedUpgrade = false
    }

    private func tick() {
        let tier = tierProvider?() ?? .none
        if tier == .full {
            pollTimer?.invalidate()
            pollTimer = nil
            titleLabel?.stringValue = "完全访问权限已生效，⌘ 拖入与收纳框原位交互已就绪"
            titleLabel?.textColor = .systemGreen
            for lbl in stepLabels { lbl.isHidden = true }
            footnoteLabel?.stringValue = "本提示将自动关闭"
            let cb = onGranted
            onGranted = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                self?.dismiss()
                cb?()
            }
            return
        }

        // 若用户从零权限选择了“方式一（按菜单栏软件添加）”，刷新提示并立即通知回调，不强迫立刻关闭以便继续勾选更多软件
        if initialTier == .none && tier == .restricted && !notifiedRestrictedUpgrade {
            notifiedRestrictedUpgrade = true
            onGranted?()
        }

        if tier != lastDisplayedTier {
            refreshGuideCopy(for: tier)
        }

        if let settingsFrame = currentSettingsWindowFrame() {
            ticksWithoutSettings = 0
            let frontIsSettings = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.settingsBundleID
            if frontIsSettings {
                placeBelow(settingsFrame)
                panel?.orderFrontRegardless()
            } else {
                panel?.orderOut(nil)
            }
        } else {
            ticksWithoutSettings += 1
            if ticksWithoutSettings > 40 {
                dismiss()
            }
        }
    }

    private func buildPanel() {
        let width: CGFloat = 528
        let height: CGFloat = 178
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isMovable = true
        p.level = .floating
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]

        let fx = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        fx.material = .popover
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 16
        fx.layer?.masksToBounds = true
        fx.layer?.borderWidth = 0.5
        fx.layer?.borderColor = NSColor.separatorColor.cgColor

        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(wrappingLabelWithString: "")
        title.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .labelColor
        title.maximumNumberOfLines = 2
        title.translatesAutoresizingMaskIntoConstraints = false
        self.titleLabel = title

        let closeBtn = NSButton(title: "✕", target: self, action: #selector(handleClose))
        closeBtn.isBordered = false
        closeBtn.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        closeBtn.contentTintColor = .secondaryLabelColor
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        headerRow.addSubview(title)
        headerRow.addSubview(closeBtn)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: headerRow.topAnchor),
            title.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            title.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),
            closeBtn.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 12),
            closeBtn.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            closeBtn.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            closeBtn.widthAnchor.constraint(equalToConstant: 20),
            closeBtn.heightAnchor.constraint(equalToConstant: 20)
        ])

        let bodyStack = NSStackView()
        bodyStack.orientation = .vertical
        bodyStack.alignment = .leading
        bodyStack.spacing = 6
        bodyStack.translatesAutoresizingMaskIntoConstraints = false

        stepLabels.removeAll()
        for _ in 0..<3 {
            let lbl = NSTextField(wrappingLabelWithString: "")
            lbl.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
            lbl.textColor = .secondaryLabelColor
            lbl.maximumNumberOfLines = 2
            lbl.lineBreakMode = .byWordWrapping
            bodyStack.addArrangedSubview(lbl)
            stepLabels.append(lbl)
        }

        let footnote = NSTextField(wrappingLabelWithString: "")
        footnote.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        footnote.textColor = .tertiaryLabelColor
        footnote.maximumNumberOfLines = 2
        footnote.translatesAutoresizingMaskIntoConstraints = false
        self.footnoteLabel = footnote

        let rootStack = NSStackView(views: [headerRow, bodyStack, footnote])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 10
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: fx.topAnchor, constant: 14),
            rootStack.leadingAnchor.constraint(equalTo: fx.leadingAnchor, constant: 18),
            rootStack.trailingAnchor.constraint(equalTo: fx.trailingAnchor, constant: -16),
            rootStack.bottomAnchor.constraint(lessThanOrEqualTo: fx.bottomAnchor, constant: -14),
            headerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            bodyStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            footnote.widthAnchor.constraint(equalTo: rootStack.widthAnchor)
        ])

        p.contentView = fx
        self.panel = p
    }

    private func refreshGuideCopy(for tier: AccessibilityAccessTier) {
        lastDisplayedTier = tier
        let content = AuthorizationGuideContent.resolve(
            for: tier,
            isProtectionOverridePane: isProtectionOverridePane
        )
        titleLabel?.stringValue = content.title
        titleLabel?.textColor = (initialTier == .none && tier == .restricted) ? .systemGreen : .labelColor

        for (idx, lbl) in stepLabels.enumerated() {
            if idx < content.steps.count {
                lbl.stringValue = content.steps[idx]
                lbl.isHidden = false
            } else {
                lbl.isHidden = true
            }
        }
        footnoteLabel?.stringValue = content.footnote
        footnoteLabel?.isHidden = content.footnote.isEmpty

        if let p = panel, let contentView = p.contentView {
            contentView.layoutSubtreeIfNeeded()
            let fitting = contentView.fittingSize
            let targetHeight = max(168, ceil(fitting.height))
            if abs(p.frame.height - targetHeight) > 2 {
                var frame = p.frame
                frame.origin.y += (frame.height - targetHeight)
                frame.size.height = targetHeight
                p.setFrame(frame, display: true)
            }
        }
    }

    @objc private func handleClose() {
        dismiss()
    }

    private func repositionBelowSettingsIfPossible() {
        if let frame = currentSettingsWindowFrame() {
            placeBelow(frame)
        } else if let screen = NSScreen.main?.visibleFrame, let p = panel {
            let x = screen.midX - p.frame.width / 2
            let y = screen.minY + 90
            p.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
        }
    }

    private func placeBelow(_ settingsAppKitFrame: CGRect) {
        guard let p = panel else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: settingsAppKitFrame.midX, y: settingsAppKitFrame.midY)) }?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? settingsAppKitFrame
        let gap: CGFloat = 10
        let x = max(screen.minX + gap, min(settingsAppKitFrame.midX - p.frame.width / 2, screen.maxX - gap - p.frame.width))
        let belowY = settingsAppKitFrame.minY - gap - p.frame.height
        let y = belowY >= screen.minY ? belowY : settingsAppKitFrame.minY + gap
        p.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }

    private func currentSettingsWindowFrame() -> CGRect? {
        guard let settings = NSRunningApplication.runningApplications(withBundleIdentifier: Self.settingsBundleID).first,
              let mainHeight = NSScreen.screens.first?.frame.height,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in list {
            guard info[kCGWindowOwnerPID as String] as? pid_t == settings.processIdentifier,
                  info[kCGWindowLayer as String] as? Int == 0,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: dict),
                  cgRect.width > 200, cgRect.height > 200 else {
                continue
            }
            return CGRect(x: cgRect.minX, y: mainHeight - cgRect.maxY, width: cgRect.width, height: cgRect.height)
        }
        return nil
    }
}
