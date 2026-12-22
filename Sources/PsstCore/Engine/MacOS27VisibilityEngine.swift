import AppKit
import Foundation
import OSLog

/// macOS 27+ 原生菜单栏可见性隐藏引擎（容器模式升级版）。
/// - 彻底修复初始化阶段弱引用失效问题，支持直接按容器清单精准隐藏收纳应用；
/// - 支持单应用临时放行（点击独立收纳框中的图标时仅放行该 1 个应用，其他已收纳应用零闪烁）；
/// - 正常退出或被强制 SIGKILL 终止时由系统 XPC 自动释放限制，绝无图标永久丢失。
public final class MacOS27VisibilityEngine: MenuBarHidingEngine {
    /// 保留的系统菜单项编号范围（时钟、Wi-Fi、电池、控制中心、声音、蓝牙、屏幕镜像等）。
    public static let allowedSystemItemIDs = Array(0..<64)
    /// 始终默认放行的系统额外宿主（用户在容器内显式收纳的项仍会在此之后被扣减）。
    /// 覆盖控制中心、传统菜单项、时钟、时间机器、VPN、隔空播放、屏幕共享、无障碍、输入法、Siri/Siri AI、天气及系统代理，防止未收纳的系统图标被误藏。
    public static let alwaysAllowedSystemBundles: Set<String> = [
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
        "com.apple.TextInputMenuAgent",
        "com.apple.TextInputSwitcher",
        "com.apple.Spotlight",
        "com.apple.Siri",
        "com.apple.campo",
        "com.apple.ClockAngel",
        "com.apple.menuextra.TimeMachine",
        "com.apple.menuextra.vpn",
        "com.apple.menuextra.eject",
        "com.apple.menuextra.dwellcontrol",
        "com.apple.menuextra.SafeEjectGPU",
        "com.apple.menuextra.airport",
        "com.apple.AirPlayUIAgent",
        "com.apple.airplay.receiver",
        "com.apple.Sharing.AirDropUI",
        "com.apple.MediaRemoteUI",
        "com.apple.MediaRemoteUIService",
        "com.apple.NowPlayingTouchUI",
        "com.apple.musicrecognition.mac",
        "com.apple.InCallService",
        "com.apple.ScreenSharingAgent",
        "com.apple.AccessibilityUIServer",
        "com.apple.accessibility.AXVisualSupportAgent",
        "com.apple.accessibility.universalAccessAuthWarn",
        "com.apple.DwellControl",
        "com.apple.UniversalAccessControl",
        "com.apple.WindowManager",
        "com.apple.screenshot.launcher",
        "com.apple.NotificationCenter",
        "com.apple.notificationcenterui",
        "com.apple.UserNotificationCenter",
        "com.apple.CoreLocationAgent",
        "com.apple.WiFiAgent",
        "com.apple.wifi.WiFiAgent",
        "com.apple.BluetoothUIServer",
        "com.apple.BluetoothUIService",
        "com.apple.Batteries",
        "com.apple.OSDUIHelper",
        "com.apple.PIPAgent",
        "com.apple.RapportUIAgent",
        "com.apple.ScreenTimeWidgetApplication",
        "com.apple.ScriptMenuApp",
        "com.apple.shortcuts.events",
        "com.apple.universalcontrol",
        "com.apple.weather",
        "com.apple.weather.menu"
    ]

    private let logger = Logger(subsystem: "com.psst.menubar", category: "MacOS27Engine")

    private let sectionStore: SectionStore
    private let inventory: MenuBarInventoryProviding
    private let visibility: NativeVisibilityProviding
    private let ownBundleIdentifier: String?
    private let displaysProvider: () -> [DisplayGeometry]
    private let runningBundlesProvider: () -> Set<String>
    private let arrowFrameProvider: () -> CGRect?
    private let isLTRProvider: () -> Bool

    public private(set) var state: EngineState = .expanded {
        didSet {
            if oldValue != state {
                onStateChanged?(state)
            }
        }
    }

    public private(set) var currentLayout: PartitionLayout?
    public var onStateChanged: ((EngineState) -> Void)?
    /// 可见性限制真正激活/解除变化回调（供快速用户切换伴随状态项严格同步，杜绝重复图标）。
    public var onRestrictionActiveChanged: ((Bool) -> Void)?

    private var activeHandle: NativeVisibilityHandle? {
        didSet {
            let oldActive = (oldValue != nil)
            let newActive = (activeHandle != nil)
            if oldActive != newActive, !suppressRestrictionCallback {
                onRestrictionActiveChanged?(newActive)
            }
        }
    }
    private var suspendedForSystemClick = false
    private var suspendedForClockPulse = false
    private var suppressRestrictionCallback = false
    /// 时钟微脉冲前缓存的白名单快照（恢复时直接复用，只发一次 XPC，不重新扫描全机进程）。
    private var pulseSnapshot: (allowed: [String], allowedSet: Set<String>, hidden: Set<String>)?
    private var activeAllowedBundles: [String] = []
    private var activeAllowedBundleSet = Set<String>()
    private var activeHiddenBundles = Set<String>()
    private var generation: Int = 0
    private var isBlockedByOS = false
    private var hasHarvestedInitialMenuBarBundles = false

    /// 点击收纳框图标时临时放行回系统菜单栏的单应用计数表。
    private var temporarilyRevealedCounts: [String: Int] = [:]
    /// 从菜单栏扫描中观测到但未必出现在 NSWorkspace.runningApplications 的额外后台常驻进程（如 LaunchAgent）。
    private var observedExternalBundles = Set<String>()
    private var workspaceObservers: [NSObjectProtocol] = []
    private var pendingCompletions: [(CollapseOutcome) -> Void] = []
    private var workspaceDebounceItem: DispatchWorkItem?

    public var isRestrictionActive: Bool {
        activeHandle != nil
    }

    public var storedAppCount: Int {
        sectionStore.storedItems.count
    }

    public var temporarilyRevealedBundles: Set<String> {
        Set(temporarilyRevealedCounts.keys)
    }

    public init(
        host: StatusBarItemHost? = nil,
        sectionStore: SectionStore,
        inventory: MenuBarInventoryProviding = AccessibilityInventory(),
        visibility: NativeVisibilityProviding = NativeVisibilityBridge(),
        ownBundleIdentifier: String? = Bundle.main.bundleIdentifier,
        displaysProvider: @escaping () -> [DisplayGeometry] = DisplayGeometry.currentDisplays,
        runningBundlesProvider: @escaping () -> Set<String> = {
            RunningProcessBundleCollector.collectAllRunningBundleIDs()
        },
        arrowFrameProvider: (() -> CGRect?)? = nil,
        isLTRProvider: @escaping () -> Bool = {
            NSApp?.userInterfaceLayoutDirection != .rightToLeft
        },
        observeWorkspace: Bool = true
    ) {
        self.sectionStore = sectionStore
        self.inventory = inventory
        self.visibility = visibility
        self.ownBundleIdentifier = ownBundleIdentifier
        self.displaysProvider = displaysProvider
        self.runningBundlesProvider = runningBundlesProvider
        self.arrowFrameProvider = arrowFrameProvider ?? { [weak host] in
            host?.toggleItem.button?.window?.frame
        }
        self.isLTRProvider = isLTRProvider

        if observeWorkspace {
            installWorkspaceObservers()
        }
    }

    deinit {
        releaseAll()
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { center.removeObserver($0) }
    }

    // MARK: - 容器式隐藏主入口

    /// 记录通过 AX 扫描观测到的所有第三方菜单栏宿主（确保 LaunchAgent 等常驻图标不被遗漏出白名单）。
    public func registerObservedMenuBarBundles(_ bundles: Set<String>) {
        observedExternalBundles.formUnion(bundles)
    }

    /// 按当前容器清单同步系统隐藏限制：
    /// 容器内所有非临时放行的应用被隐藏，其余应用与系统图标全部常驻可见。
    public func syncContainerRestriction(completion: ((CollapseOutcome) -> Void)? = nil) {
        if let completion {
            pendingCompletions.append(completion)
        }

        if isBlockedByOS {
            state = .unavailable(.blockedByOS)
            drainPendingCompletions(with: .deferred(.blockedByOS))
            return
        }
        guard visibility.isAvailable else {
            state = .unavailable(.apiUnavailable)
            drainPendingCompletions(with: .deferred(.apiUnavailable))
            return
        }
        if suspendedForSystemClick {
            drainPendingCompletions(with: .collapsed(storedCount: storedAppCount))
            return
        }

        let storedSet = sectionStore.storedBundleIDs
        let tempShown = Set(temporarilyRevealedCounts.keys)
        let effectivelyHidden = storedSet.subtracting(tempShown)

        // 若当前没有任何需要隐藏的应用，释放系统限制（零限制、零系统副作用）
        if effectivelyHidden.isEmpty {
            releaseHandleOnly()
            activeAllowedBundles = []
            state = .collapsed
            drainPendingCompletions(with: .nothingToHide)
            return
        }

        // 首次从无限制进入隐藏前，若已具备菜单栏读取权限，先抢收一帧当前所有可见菜单栏宿主 Bundle ID，
        // 避免任何冷门后台代理在尚未被拖拽观测到时被遗漏出白名单。
        if activeHandle == nil, !hasHarvestedInitialMenuBarBundles, inventory.isAuthorized {
            hasHarvestedInitialMenuBarBundles = true
            state = .transitioning
            generation += 1
            let harvestGen = generation
            inventory.snapshot { [weak self] snapshots, appearsHidden in
                guard let self, harvestGen == self.generation else { return }
                if !appearsHidden {
                    let harvested = Set(snapshots.compactMap(\.bundleIdentifier).filter { $0 != self.ownBundleIdentifier })
                    self.observedExternalBundles.formUnion(harvested)
                }
                self.applyContainerRestriction(targetGen: harvestGen)
            }
            return
        }

        applyContainerRestriction(targetGen: nil)
    }

    private func applyContainerRestriction(targetGen existingGen: Int?) {
        let storedSet = sectionStore.storedBundleIDs
        let tempShown = Set(temporarilyRevealedCounts.keys)
        let effectivelyHidden = storedSet.subtracting(tempShown)

        if effectivelyHidden.isEmpty {
            releaseHandleOnly()
            activeAllowedBundles = []
            state = .collapsed
            drainPendingCompletions(with: .nothingToHide)
            return
        }

        // 构造完整常显白名单：全量运行进程（含后台 LaunchAgent/Helper）+ 已观测菜单栏宿主 + 系统附加宿主 + 自身，再扣减显式收纳项
        var allowed = runningBundlesProvider()
        allowed.formUnion(observedExternalBundles)
        allowed.formUnion(Self.alwaysAllowedSystemBundles)
        if let own = ownBundleIdentifier {
            allowed.insert(own)
        }
        allowed.subtract(effectivelyHidden)
        allowed.formUnion(tempShown)

        let sortedAllowed = allowed.sorted()

        // 若当前已持有有效限制、隐藏目标集合完全未变、且所有当前需要放行的应用均已被现有限制白名单覆盖，
        // 则跳过无意义的 XPC 断言重建（避免普通应用退出或无关进程变动引发菜单栏微抖动）。
        if activeHandle != nil,
           activeHiddenBundles == effectivelyHidden,
           allowed.isSubset(of: activeAllowedBundleSet) {
            state = .collapsed
            drainPendingCompletions(with: .collapsed(storedCount: effectivelyHidden.count))
            return
        }

        // 若白名单完全一致且限制已经激活，跳过重复激活
        if activeHandle != nil, activeAllowedBundles == sortedAllowed {
            state = .collapsed
            drainPendingCompletions(with: .collapsed(storedCount: effectivelyHidden.count))
            return
        }

        state = .transitioning
        let targetGen: Int
        if let existingGen {
            targetGen = existingGen
        } else {
            generation += 1
            targetGen = generation
        }

        visibility.activate(
            allowedSystemItems: Self.allowedSystemItemIDs,
            allowedBundleIdentifiers: sortedAllowed
        ) { [weak self] result in
            guard let self else {
                if case .success(let staleHandle) = result { staleHandle.invalidate() }
                return
            }
            guard targetGen == self.generation else {
                if case .success(let staleHandle) = result { staleHandle.invalidate() }
                return
            }

            switch result {
            case .success(let newHandle):
                // 先激活新限制再释放旧限制，杜绝切换瞬间其他隐藏图标闪烁
                let oldHandle = self.activeHandle
                self.activeHandle = newHandle
                self.activeAllowedBundles = sortedAllowed
                self.activeAllowedBundleSet = allowed
                self.activeHiddenBundles = effectivelyHidden
                oldHandle?.invalidate()
                self.state = .collapsed
                self.logger.notice("Container hiding synced: hiding \(effectivelyHidden.count) app(s), allowing \(sortedAllowed.count) bundle(s)")
                self.drainPendingCompletions(with: .collapsed(storedCount: effectivelyHidden.count))

            case .failure(let error):
                if case NativeVisibilityError.rejectedByOS = error {
                    self.isBlockedByOS = true
                    self.releaseHandleOnly()
                    self.state = .unavailable(.blockedByOS)
                    self.drainPendingCompletions(with: .deferred(.blockedByOS))
                } else {
                    self.logger.error("Visibility restriction activation failed: \(error.localizedDescription, privacy: .public)")
                    self.releaseHandleOnly()
                    self.state = .expanded
                    self.drainPendingCompletions(with: .failed(error.localizedDescription))
                }
            }
        }
    }

    /// 单独临时放行指定应用回系统菜单栏（用于点击独立收纳框中的图标打开原软件真实菜单/弹窗）。
    public func beginTemporaryReveal(bundleIdentifier: String, completion: (() -> Void)? = nil) {
        temporarilyRevealedCounts[bundleIdentifier, default: 0] += 1
        syncContainerRestriction { _ in
            completion?()
        }
    }

    /// 结束单应用临时放行，将其平滑收回容器。
    public func endTemporaryReveal(bundleIdentifier: String, completion: (() -> Void)? = nil) {
        guard let current = temporarilyRevealedCounts[bundleIdentifier] else {
            completion?()
            return
        }
        if current <= 1 {
            temporarilyRevealedCounts.removeValue(forKey: bundleIdentifier)
        } else {
            temporarilyRevealedCounts[bundleIdentifier] = current - 1
        }
        syncContainerRestriction { _ in
            completion?()
        }
    }

    // MARK: - MenuBarHidingEngine 协议实现（向后兼容原位折叠与压测接口）

    public func collapse(completion: ((CollapseOutcome) -> Void)? = nil) {
        suspendedForSystemClick = false

        // 若容器清单非空，直接按容器清单精准隐藏，不依赖箭头坐标或额外权限阻塞
        if !sectionStore.storedItems.isEmpty {
            syncContainerRestriction(completion: completion)
            return
        }

        // 若容器为空，检查是否需要基于原位展开态扫描（兼容旧交互与单元测试）
        if !inventory.isAuthorized {
            inventory.requestAuthorization(prompt: false)
            state = .collapsed
            completion?(.nothingToHide)
            return
        }

        let displays = displaysProvider()
        if let arrowFrame = arrowFrameProvider(),
           PartitionResolver.isArrowPlaced(arrowAppKitFrame: arrowFrame, displays: displays) {
            state = .transitioning
            generation += 1
            let currentGen = generation
            inventory.snapshot { [weak self] snapshots, appearsHidden in
                guard let self, currentGen == self.generation else { return }
                if !appearsHidden {
                    let observedBundles = Set(snapshots.compactMap(\.bundleIdentifier))
                    self.registerObservedMenuBarBundles(observedBundles)
                    let resolved = PartitionResolver.resolve(
                        items: snapshots,
                        arrowAppKitFrame: arrowFrame,
                        displays: self.displaysProvider(),
                        isLTR: self.isLTRProvider(),
                        ownBundleIdentifier: self.ownBundleIdentifier
                    )
                    self.currentLayout = resolved
                    for (bid, part) in resolved.partitions where part == .stored {
                        self.sectionStore.insertIntoContainer(bundleIdentifier: bid)
                    }
                }
                self.syncContainerRestriction(completion: completion)
            }
        } else {
            syncContainerRestriction(completion: completion)
        }
    }

    public func expand() {
        let hadSuppressedTransition = suppressRestrictionCallback && activeHandle == nil
        suppressRestrictionCallback = false
        suspendedForClockPulse = false
        suspendedForSystemClick = false
        pulseSnapshot = nil
        generation += 1
        releaseHandleOnly()
        if hadSuppressedTransition {
            onRestrictionActiveChanged?(false)
        }
        state = .expanded
    }

    public func refreshAfterDragOrLayoutChange() {
        syncContainerRestriction(completion: nil)
    }

    public func handleScreenOrSpaceChange() {
        if !sectionStore.storedItems.isEmpty {
            syncContainerRestriction(completion: nil)
        }
    }

    public func releaseAll() {
        let hadSuppressedTransition = suppressRestrictionCallback && activeHandle == nil
        suppressRestrictionCallback = false
        suspendedForClockPulse = false
        suspendedForSystemClick = false
        pulseSnapshot = nil
        temporarilyRevealedCounts.removeAll()
        generation += 1
        releaseHandleOnly()
        if hadSuppressedTransition {
            onRestrictionActiveChanged?(false)
        }
        state = .expanded
    }

    // MARK: - 折叠态点击系统菜单项的临时抬起与恢复

    public func suspendRestrictionTemporarily() -> Bool {
        guard activeHandle != nil else { return false }
        suspendedForSystemClick = true
        releaseHandleOnly()
        return true
    }

    public func resumeSuspendedRestriction() {
        guard suspendedForSystemClick else { return }
        suspendedForSystemClick = false
        syncContainerRestriction(completion: nil)
    }

    public func suspendRestrictionForClockPulse() -> Bool {
        guard activeHandle != nil, !suspendedForSystemClick, !suspendedForClockPulse else { return false }
        pulseSnapshot = (activeAllowedBundles, activeAllowedBundleSet, activeHiddenBundles)
        suspendedForSystemClick = true
        suspendedForClockPulse = true
        suppressRestrictionCallback = true
        releaseHandleOnly()
        return true
    }

    public func resumeAfterClockPulse() {
        guard suspendedForClockPulse else { return }
        suspendedForClockPulse = false
        suspendedForSystemClick = false
        let snapshot = pulseSnapshot
        pulseSnapshot = nil

        // 快速路径：隐藏目标未变时直接用缓存白名单重新激活，把图标可见空窗压到最短
        let effectivelyHidden = sectionStore.storedBundleIDs.subtracting(temporarilyRevealedCounts.keys)
        if let snapshot, !snapshot.allowed.isEmpty, snapshot.hidden == effectivelyHidden,
           !isBlockedByOS, visibility.isAvailable {
            generation += 1
            let targetGen = generation
            visibility.activate(
                allowedSystemItems: Self.allowedSystemItemIDs,
                allowedBundleIdentifiers: snapshot.allowed
            ) { [weak self] result in
                guard let self else {
                    if case .success(let h) = result { h.invalidate() }
                    return
                }
                guard targetGen == self.generation else {
                    // 期间已有展开/释放/重新同步接管，丢弃过期句柄即可
                    if case .success(let h) = result { h.invalidate() }
                    return
                }
                guard case .success(let handle) = result else {
                    // 快速恢复失败：回退完整同步（含系统拒绝等状态处理）
                    self.finishClockPulseResumeWithFullSync()
                    return
                }
                self.activeHandle = handle
                self.activeAllowedBundles = snapshot.allowed
                self.activeAllowedBundleSet = snapshot.allowedSet
                self.activeHiddenBundles = snapshot.hidden
                self.suppressRestrictionCallback = false
                self.state = .collapsed
            }
            return
        }
        finishClockPulseResumeWithFullSync()
    }

    private func finishClockPulseResumeWithFullSync() {
        syncContainerRestriction { [weak self] _ in
            guard let self else { return }
            let wasSuppressed = self.suppressRestrictionCallback
            self.suppressRestrictionCallback = false
            // 若恢复后限制未能重新激活（如容器已清空或系统拒绝），补发一次 false 保证伴随图标同步关闭
            if wasSuppressed, self.activeHandle == nil {
                self.onRestrictionActiveChanged?(false)
            }
        }
    }

    // MARK: - 内部实现

    private func releaseHandleOnly() {
        activeHandle?.invalidate()
        activeHandle = nil
        activeAllowedBundles = []
        activeAllowedBundleSet.removeAll()
        activeHiddenBundles.removeAll()
    }

    private func drainPendingCompletions(with outcome: CollapseOutcome) {
        let callbacks = pendingCompletions
        pendingCompletions.removeAll()
        for cb in callbacks {
            cb(outcome)
        }
    }

    private func scheduleWorkspaceResync() {
        workspaceDebounceItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.sectionStore.storedItems.isEmpty, !self.suspendedForSystemClick else { return }
            self.syncContainerRestriction(completion: nil)
        }
        workspaceDebounceItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: item)
    }

    private func installWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        let launchObs = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundleID = app.bundleIdentifier,
                  bundleID != self.ownBundleIdentifier else {
                return
            }
            // 已收纳应用或已在白名单中的应用重复启动时，无需重建限制，避免菜单栏无谓刷新
            if self.activeHandle != nil {
                if self.sectionStore.storedBundleIDs.contains(bundleID)
                    || self.activeAllowedBundleSet.contains(bundleID) {
                    return
                }
            }
            self.scheduleWorkspaceResync()
        }

        // 进程退出不会导致未收纳图标消失，无需为了缩减白名单反复重建可见性断言
        workspaceObservers = [launchObs]
    }
}
