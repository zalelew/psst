import AppKit
import Darwin
import Foundation
import OpenDirectory
import OSLog

/// macOS 菜单栏“快速用户切换”显示样式（对应系统偏好 `userMenuExtraStyle`）。
public enum FastUserSwitcherStyle: Int, Equatable, Sendable {
    case fullName = 0
    case accountName = 1
    case icon = 2
}

/// 从系统控制中心与全局偏好解析出的“快速用户切换”显示配置。
public struct FastUserSwitcherPreferences: Equatable, Sendable {
    public let isShownInMenuBar: Bool
    public let style: FastUserSwitcherStyle

    public init(isShownInMenuBar: Bool, style: FastUserSwitcherStyle) {
        self.isShownInMenuBar = isShownInMenuBar
        self.style = style
    }

    /// 纯函数解析控制中心偏好位掩码与多用户开关：
    /// - `MultipleSessionEnabled == false` 时强制关闭；
    /// - `com.apple.controlcenter` ByHost 中 `UserSwitcher` 位 `0x02` 置位（常见值 `2` 仅菜单栏、`18` 菜单栏+控制中心）且非 `8`（隐藏）时视为开启。
    public static func parse(
        controlCenterRawValue: Int?,
        multipleSessionEnabled: Bool?,
        rawStyle: Int?
    ) -> FastUserSwitcherPreferences {
        let style = rawStyle.flatMap(FastUserSwitcherStyle.init(rawValue:)) ?? .icon
        if multipleSessionEnabled == false {
            return FastUserSwitcherPreferences(isShownInMenuBar: false, style: style)
        }
        guard let raw = controlCenterRawValue else {
            return FastUserSwitcherPreferences(isShownInMenuBar: false, style: style)
        }
        let shown = (raw != 8) && ((raw & 0x02) != 0)
        return FastUserSwitcherPreferences(isShownInMenuBar: shown, style: style)
    }

    /// 通过 macOS 官方 CFPreferences API 读取当前系统的快速用户切换偏好（零额外权限）。
    public static func readCurrent() -> FastUserSwitcherPreferences {
        let ccDomain = "com.apple.controlcenter" as CFString
        CFPreferencesAppSynchronize(ccDomain)
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)

        let rawCC = (CFPreferencesCopyValue(
            "UserSwitcher" as CFString,
            ccDomain,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        ) as? NSNumber)?.intValue

        let multiSession = (CFPreferencesCopyValue(
            "MultipleSessionEnabled" as CFString,
            kCFPreferencesAnyApplication,
            kCFPreferencesAnyUser,
            kCFPreferencesCurrentHost
        ) as? NSNumber)?.boolValue

        let rawStyle = (CFPreferencesCopyValue(
            "userMenuExtraStyle" as CFString,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? NSNumber)?.intValue

        return parse(
            controlCenterRawValue: rawCC,
            multipleSessionEnabled: multiSession,
            rawStyle: rawStyle
        )
    }
}

/// 本机可切换用户账号信息（来自 OpenDirectory 公开框架）。
public struct LocalUserAccount: Equatable {
    public let uid: Int
    public let shortName: String
    public let fullName: String
    public let isCurrent: Bool
    public let recordDetails: [AnyHashable: Any]?

    public static func == (lhs: LocalUserAccount, rhs: LocalUserAccount) -> Bool {
        lhs.uid == rhs.uid
            && lhs.shortName == rhs.shortName
            && lhs.fullName == rhs.fullName
            && lhs.isCurrent == rhs.isCurrent
    }

    /// 枚举本机人类用户账号（UID 500..65533，排除 `_` 系统账号与隐藏账号）。
    public static func discoverLocalUsers() -> [LocalUserAccount] {
        let currentUID = Int(getuid())
        guard let node = try? ODNode(session: .default(), type: ODNodeType(kODNodeTypeLocalNodes)),
              let query = try? ODQuery(
                node: node,
                forRecordTypes: kODRecordTypeUsers,
                attribute: nil,
                matchType: ODMatchType(kODMatchAny),
                queryValues: nil,
                returnAttributes: kODAttributeTypeStandardOnly,
                maximumResults: 0
              ),
              let records = try? query.resultsAllowingPartial(false) as? [ODRecord] else {
            let fallbackFull = NSFullUserName().isEmpty ? NSUserName() : NSFullUserName()
            return [LocalUserAccount(uid: currentUID, shortName: NSUserName(), fullName: fallbackFull, isCurrent: true, recordDetails: nil)]
        }

        var accounts: [LocalUserAccount] = []
        for record in records {
            guard let uidString = ((try? record.values(forAttribute: kODAttributeTypeUniqueID)) as? [String])?.first,
                  let uid = Int(uidString),
                  uid >= 500 && uid < 65534 else {
                continue
            }
            let shortName = ((try? record.values(forAttribute: kODAttributeTypeRecordName)) as? [String])?.first ?? ""
            guard !shortName.isEmpty, !shortName.hasPrefix("_") else { continue }

            let hiddenFlag = ((try? record.values(forAttribute: "dsAttrTypeStandard:IsHidden")) as? [String])?.first
            if hiddenFlag == "1" { continue }

            let fullNameRaw = ((try? record.values(forAttribute: kODAttributeTypeFullName)) as? [String])?.first ?? shortName
            let fullName = fullNameRaw.isEmpty ? shortName : fullNameRaw
            let details = try? record.recordDetails(forAttributes: nil)
            accounts.append(LocalUserAccount(
                uid: uid,
                shortName: shortName,
                fullName: fullName,
                isCurrent: uid == currentUID,
                recordDetails: details
            ))
        }

        accounts.sort { lhs, rhs in
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            return lhs.fullName.localizedStandardCompare(rhs.fullName) == .orderedAscending
        }
        return accounts
    }
}

/// 系统会话切换桥接（动态加载系统 login.framework，与控制中心原生快速用户切换调用同一会话服务）。
public enum LoginSessionBridge {
    private typealias VoidSessionCall = @convention(c) () -> Int32
    private typealias SwitchUserCall = @convention(c) (AnyObject) -> Int32

    private static let frameworkPath = "/System/Library/PrivateFrameworks/login.framework/login"

    private static let handle: UnsafeMutableRawPointer? = dlopen(frameworkPath, RTLD_NOW | RTLD_LOCAL)

    private static let lockScreenFn: VoidSessionCall? = resolve("SACLockScreenImmediate", as: VoidSessionCall.self)
    private static let loginWindowFn: VoidSessionCall? = resolve("SACSwitchToLoginWindow", as: VoidSessionCall.self)
    private static let switchToUserFn: SwitchUserCall? = resolve("SACSwitchToUser", as: SwitchUserCall.self)

    private static func resolve<T>(_ symbol: String, as _: T.Type) -> T? {
        guard let handle, let ptr = dlsym(handle, symbol) else { return nil }
        return unsafeBitCast(ptr, to: T.self)
    }

    public static var canLockScreen: Bool { lockScreenFn != nil }
    public static var canSwitchToLoginWindow: Bool { loginWindowFn != nil }
    public static var canSwitchToUser: Bool { switchToUserFn != nil }

    @discardableResult
    public static func lockScreen() -> Bool {
        guard let fn = lockScreenFn else { return false }
        return fn() == 0
    }

    @discardableResult
    public static func switchToLoginWindow() -> Bool {
        guard let fn = loginWindowFn else { return false }
        return fn() == 0
    }

    /// 切换至指定本地用户；若底层接口不可用或返回非 0，自动优雅回退至登录窗口。
    @discardableResult
    public static func switchToUser(recordDetails: [AnyHashable: Any]?) -> Bool {
        if let fn = switchToUserFn, let recordDetails, !recordDetails.isEmpty {
            let status = fn(recordDetails as NSDictionary)
            if status == 0 { return true }
        }
        return switchToLoginWindow()
    }
}

/// 快速用户切换伴随状态项管理器：
/// 在 macOS 27+ 启用原生可见性限制期间，系统控制中心会自动隐藏自带的“快速用户切换”模块。
/// 本模块严格同步限制状态：
/// - 仅在限制生效且用户系统设置已开启菜单栏快速用户切换时自动显示原生风格的快速用户切换图标；
/// - 限制一旦解除或应用退出立即移除，确保绝不出现重复图标，且平时零后台轮询。
public final class FastUserSwitcherCompanion: NSObject, NSMenuDelegate {
    public static let autosaveName = "com.psst.menubar.companion.userswitcher"

    private let logger = Logger(subsystem: "com.psst.menubar", category: "UserSwitcherCompanion")
    private let preferencesProvider: () -> FastUserSwitcherPreferences
    private let usersProvider: () -> [LocalUserAccount]

    private var statusItem: NSStatusItem?
    private var menu: NSMenu?
    private var lastRestrictionActive = false
    private var cachedAccounts: [LocalUserAccount] = []
    private var distObservers: [NSObjectProtocol] = []

    /// 菜单展开/关闭回调（供外部避免与收纳框冲突）。
    public var onMenuVisibilityChanged: ((Bool) -> Void)?

    public var isCompanionVisible: Bool {
        statusItem != nil
    }

    public var statusItemFrameAppKit: CGRect? {
        statusItem?.button?.window?.frame
    }

    public init(
        preferencesProvider: @escaping () -> FastUserSwitcherPreferences = FastUserSwitcherPreferences.readCurrent,
        usersProvider: @escaping () -> [LocalUserAccount] = LocalUserAccount.discoverLocalUsers
    ) {
        self.preferencesProvider = preferencesProvider
        self.usersProvider = usersProvider
        super.init()
        installPreferenceObservers()
    }

    deinit {
        teardown()
    }

    /// 与隐藏引擎的限制激活状态严格同步。
    public func update(restrictionActive: Bool) {
        lastRestrictionActive = restrictionActive
        let prefs = preferencesProvider()
        let shouldShow = restrictionActive && prefs.isShownInMenuBar

        if shouldShow {
            ensureStatusItemVisible(style: prefs.style)
        } else {
            removeStatusItemIfNeeded()
        }
    }

    /// 系统设置变化、休眠唤醒或屏幕解锁后重新读取偏好并同步。
    public func refreshPreferences() {
        update(restrictionActive: lastRestrictionActive)
    }

    /// 退出或清理时立即释放状态项与通知监听。
    public func teardown() {
        removeStatusItemIfNeeded()
        let dist = DistributedNotificationCenter.default()
        for token in distObservers {
            dist.removeObserver(token)
        }
        distObservers.removeAll()
    }

    // MARK: - NSMenuDelegate

    public func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu(menu)
    }

    public func menuWillOpen(_ menu: NSMenu) {
        onMenuVisibilityChanged?(true)
    }

    public func menuDidClose(_ menu: NSMenu) {
        onMenuVisibilityChanged?(false)
    }

    // MARK: - 状态项与菜单构建

    private func ensureStatusItemVisible(style: FastUserSwitcherStyle) {
        let item: NSStatusItem
        if let existing = statusItem {
            item = existing
        } else {
            let created = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            created.autosaveName = Self.autosaveName
            let builtMenu = NSMenu(title: "快速用户切换")
            builtMenu.delegate = self
            created.menu = builtMenu
            self.menu = builtMenu
            self.statusItem = created
            item = created
            logger.notice("Showing Fast User Switching companion status item while menu bar restriction is active")
        }

        configureButton(item.button, style: style)
    }

    private func removeStatusItemIfNeeded() {
        guard let item = statusItem else { return }
        statusItem = nil
        menu = nil
        NSStatusBar.system.removeStatusItem(item)
        logger.notice("Removed Fast User Switching companion status item after restriction release")
    }

    private func configureButton(_ button: NSStatusBarButton?, style: FastUserSwitcherStyle) {
        guard let button else { return }
        button.toolTip = nil
        button.setAccessibilityLabel("快速用户切换")

        switch style {
        case .icon:
            let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
            let symbol = NSImage(systemSymbolName: "person.crop.circle", accessibilityDescription: "快速用户切换")?
                .withSymbolConfiguration(config)
            symbol?.isTemplate = true
            button.image = symbol
            button.title = ""
            button.imagePosition = .imageOnly

        case .accountName:
            button.image = nil
            button.title = NSUserName()
            button.font = NSFont.menuBarFont(ofSize: 0)
            button.imagePosition = .noImage

        case .fullName:
            button.image = nil
            let full = NSFullUserName()
            button.title = full.isEmpty ? NSUserName() : full
            button.font = NSFont.menuBarFont(ofSize: 0)
            button.imagePosition = .noImage
        }
    }

    private func rebuildMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        cachedAccounts = usersProvider()

        let currentSymbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        for (index, account) in cachedAccounts.enumerated() {
            let item = NSMenuItem(
                title: account.fullName,
                action: account.isCurrent ? nil : #selector(handleSwitchToUser(_:)),
                keyEquivalent: ""
            )
            item.tag = index
            if account.isCurrent {
                item.state = .on
                item.isEnabled = false
                let img = NSImage(systemSymbolName: "person.crop.circle.fill", accessibilityDescription: nil)?
                    .withSymbolConfiguration(currentSymbolConfig)
                img?.isTemplate = true
                item.image = img
            } else {
                item.target = self
                let img = NSImage(systemSymbolName: "person.crop.circle", accessibilityDescription: nil)?
                    .withSymbolConfiguration(currentSymbolConfig)
                img?.isTemplate = true
                item.image = img
            }
            menu.addItem(item)
        }

        menu.addItem(.separator())

        if LoginSessionBridge.canSwitchToLoginWindow {
            let loginItem = NSMenuItem(
                title: "登录窗口…",
                action: #selector(handleLoginWindow),
                keyEquivalent: ""
            )
            loginItem.target = self
            menu.addItem(loginItem)
        }

        if LoginSessionBridge.canLockScreen {
            let lockItem = NSMenuItem(
                title: "锁定屏幕",
                action: #selector(handleLockScreen),
                keyEquivalent: ""
            )
            lockItem.target = self
            menu.addItem(lockItem)
        }

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "用户与群组设置…",
            action: #selector(handleOpenUsersSettings),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)
    }

    // MARK: - 菜单响应

    @objc private func handleSwitchToUser(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < cachedAccounts.count else { return }
        let account = cachedAccounts[sender.tag]
        logger.notice("Switching user via Fast User Switching companion to uid=\(account.uid)")
        LoginSessionBridge.switchToUser(recordDetails: account.recordDetails)
    }

    @objc private func handleLoginWindow() {
        logger.notice("Switching to Login Window via Fast User Switching companion")
        LoginSessionBridge.switchToLoginWindow()
    }

    @objc private func handleLockScreen() {
        logger.notice("Locking screen via Fast User Switching companion")
        LoginSessionBridge.lockScreen()
    }

    @objc private func handleOpenUsersSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Users-Groups-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private func installPreferenceObservers() {
        let dist = DistributedNotificationCenter.default()
        let names = [
            Notification.Name("com.apple.controlcenter.preferencesChanged"),
            Notification.Name("com.apple.MenuBarExtraPreferencesDidChange")
        ]
        for name in names {
            let token = dist.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refreshPreferences()
            }
            distObservers.append(token)
        }
    }
}
