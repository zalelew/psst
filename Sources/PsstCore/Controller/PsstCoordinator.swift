import AppKit
import Darwin
import Foundation
import OSLog

/// Psst! 容器式菜单栏收纳主协调器：
/// - 固定宽度菜单栏容器图标（零抖动）+ 拖入 1.10x 预反馈 + 收纳成功缩放回弹；
/// - 跨进程 Command 拖入直接收纳（无需先展开收纳框）；
/// - 点击图标紧贴菜单栏下方展开独立自适应毛玻璃收纳框，宽度随图标平滑过渡；
/// - 收纳框内支持真实原生左/右键/Option 菜单与二级菜单交互、Command 内部实时让位排序与拖出恢复；
/// - 完整沿用五重防误折叠守卫、折叠态系统点击透传与异常退出毫秒级恢复。
public final class PsstCoordinator: NSObject, StatusBarItemHost {
    public static let toggleAutosaveName = "com.psst.menubar.toggle"
    public static let legacySpacerAutosaveName = "com.psst.menubar.spacer"
    public static let diagnosticCommandNotification = Notification.Name("com.psst.menubar.diagnostic.command")
    public static let diagnosticResponseNotification = Notification.Name("com.psst.menubar.diagnostic.response")

    private let logger = Logger(subsystem: "com.psst.menubar", category: "Coordinator")

    public let settings: PsstSettings
    public let sectionStore: SectionStore
    public let toggleItem: NSStatusItem
    public let legacySpacerItem: NSStatusItem?

    private let osMajorVersion: Int
    private let permissionManager: PermissionManager
    private let inventory: AccessibilityInventory
    private let glyphStore: MenuBarGlyphStore
    private let interactionGuard: InteractionGuard
    private let engine: MenuBarHidingEngine
    private let mac27Engine: MacOS27VisibilityEngine?
    private let autoCollapse: AutoCollapseController
    private let systemClickBridge: SystemClickBridge?
    private let dragTracker: MenuBarDragTracker
    private let itemActivator: NativeItemActivator?
    private let fastUserSwitcherCompanion: FastUserSwitcherCompanion?
    private let trayPanel: AdaptiveTrayPanel
    private let containerButtonView: StatusContainerButtonView
    private let menuBuilder: StatusMenuBuilder
    private let aboutWindowController: AboutWindowController
    private let updateManager: AppUpdateControlling
    private let legacyHostAdapter: DirectHostAdapter?

    private var workspaceObservers: [NSObjectProtocol] = []
    private var defaultObservers: [NSObjectProtocol] = []
    private var signalSources: [DispatchSourceSignal] = []

    /// 供真机验收与状态检查统计。
    public private(set) var toggleCount: Int = 0
    public private(set) var collapseCount: Int = 0
    public private(set) var expandCount: Int = 0

    public init(
        settings: PsstSettings = PsstSettings(),
        sectionStore: SectionStore = SectionStore(),
        osMajorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
        updateManager: AppUpdateControlling = SparkleUpdateManager()
    ) {
        self.settings = settings
        self.sectionStore = sectionStore
        self.osMajorVersion = osMajorVersion
        self.updateManager = updateManager
        self.aboutWindowController = AboutWindowController()
        let permManager = PermissionManager()
        self.permissionManager = permManager
        self.inventory = AccessibilityInventory(permissionManager: permManager)
        self.glyphStore = MenuBarGlyphStore()
        self.trayPanel = AdaptiveTrayPanel()

        // 固定宽度 28pt 的菜单栏容器图标，确保内部缩放微动效绝不引起相邻图标抖动
        let toggle = NSStatusBar.system.statusItem(withLength: StatusContainerButtonView.fixedItemLength)
        toggle.autosaveName = Self.toggleAutosaveName
        self.toggleItem = toggle

        let buttonView = StatusContainerButtonView(frame: NSRect(x: 0, y: 0, width: StatusContainerButtonView.fixedItemLength, height: 22))
        self.containerButtonView = buttonView

        // 仅 macOS <= 26 使用传统动态分隔项
        if osMajorVersion < 27 {
            let spacer = NSStatusBar.system.statusItem(withLength: LegacySpacerEngine.expandedSpacerWidth)
            spacer.autosaveName = Self.legacySpacerAutosaveName
            self.legacySpacerItem = spacer
        } else {
            self.legacySpacerItem = nil
        }

        // 五重防误折叠守卫
        let guardObj = InteractionGuard(knownMenuBarBundlesProvider: {
            sectionStore.storedBundleIDs
        })
        self.interactionGuard = guardObj
        self.autoCollapse = AutoCollapseController(settings: settings, interactionGuard: guardObj)

        // 强持有箭头坐标闭包（彻底杜绝局部弱引用悬空 Bug）
        let arrowFrameProvider: () -> CGRect? = { [weak toggle] in
            toggle?.button?.window?.frame
        }

        if osMajorVersion >= 27 {
            let m27 = MacOS27VisibilityEngine(
                sectionStore: sectionStore,
                inventory: inventory,
                arrowFrameProvider: arrowFrameProvider
            )
            let userCompanion = FastUserSwitcherCompanion()
            self.mac27Engine = m27
            self.engine = m27
            self.fastUserSwitcherCompanion = userCompanion
            // 仅针对系统时钟启用零 HID 微脉冲桥接（严禁波及控制中心、蓝牙、第三方日历或其他外层图标）
            self.systemClickBridge = SystemClickBridge(
                engine: m27,
                inventory: inventory,
                interactionGuard: guardObj,
                ownStatusFramesProvider: { [weak toggle, weak userCompanion] in
                    var frames: [CGRect] = []
                    if let f = toggle?.button?.window?.frame, f.width > 0, f.height > 0 {
                        frames.append(f)
                    }
                    if let f = userCompanion?.statusItemFrameAppKit, f.width > 0, f.height > 0 {
                        frames.append(f)
                    }
                    return frames
                }
            )
            self.itemActivator = NativeItemActivator(
                engine: m27,
                permissionManager: permManager,
                interactionGuard: guardObj,
                glyphStore: glyphStore,
                onGlyphUpdated: { [weak sectionStore] bid, width in
                    sectionStore?.updatePreferredWidth(width, for: bid)
                }
            )
            self.legacyHostAdapter = nil
        } else {
            let adapter = DirectHostAdapter(toggleItem: toggle, legacySpacerItem: self.legacySpacerItem)
            self.legacyHostAdapter = adapter
            self.mac27Engine = nil
            self.fastUserSwitcherCompanion = nil
            self.engine = LegacySpacerEngine(host: adapter)
            self.systemClickBridge = nil
            self.itemActivator = nil
        }

        self.dragTracker = MenuBarDragTracker(
            inventory: inventory,
            glyphStore: glyphStore,
            toggleIconAppKitFrameProvider: arrowFrameProvider,
            expandedTrayAppKitFrameProvider: { [weak trayPanel] in
                guard let trayPanel, trayPanel.isTrayVisible else { return nil }
                return trayPanel.frame
            }
        )

        let m27Ref = self.mac27Engine
        let trayRef = self.trayPanel
        let updaterRef = self.updateManager
        self.menuBuilder = StatusMenuBuilder(
            settings: settings,
            statusSummaryProvider: { [weak sectionStore, weak m27Ref, weak trayRef, permManager, osMajorVersion] in
                let count = sectionStore?.storedItems.count ?? 0
                if let m27Ref, case .unavailable(.blockedByOS) = m27Ref.state {
                    return "Psst! · 当前系统策略已限制收纳"
                }
                let tier = (osMajorVersion >= 27) ? permManager.currentTier : .full
                let modeTag: String
                switch tier {
                case .none: modeTag = "免授权模式"
                case .restricted: modeTag = "按应用授权"
                case .full: modeTag = ""
                }
                let prefix = modeTag.isEmpty ? "Psst!" : "Psst! · \(modeTag)"
                if count == 0 {
                    return tier == .full ? "\(prefix) · 按住 ⌘ 拖入图标即可收纳" : "\(prefix) · 点击「快速收纳应用」免授权使用"
                }
                let stateText = (trayRef?.isTrayVisible == true) ? "收纳框已展开" : "已收纳 \(count) 个应用"
                return "\(prefix) · \(stateText)"
            },
            accessTierProvider: { [permManager, osMajorVersion] in
                osMajorVersion >= 27 ? permManager.currentTier : .full
            },
            storableAppsProvider: { [weak sectionStore] in
                RunningStorableAppDiscovery.discover(
                    storedBundleIDs: sectionStore?.storedBundleIDs ?? [],
                    ownBundleIdentifier: Bundle.main.bundleIdentifier
                )
            },
            needsApplicationsFolderWarningProvider: { [osMajorVersion] in
                guard osMajorVersion >= 27 else { return false }
                return !AccessibilityInventory.isInsideApplicationsFolder(Bundle.main.bundleURL)
            },
            automaticallyChecksForUpdatesProvider: { [weak updaterRef] in
                updaterRef?.automaticallyChecksForUpdates ?? false
            }
        )

        super.init()

        configureStatusButton()
        wireCallbacks()
        installSystemObservers()
        installSignalHandlers()
        dragTracker.start()
        updateContainerIconState()

        // 启动后延迟 0.45s 自动同步已持久化的容器收纳状态（默认收起收纳框）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            self?.syncHiddenApps(reason: "initial-launch")
        }
    }

    deinit {
        cleanupAndRelease()
    }

    // MARK: - 独立收纳框展开 / 收起与容器同步

    public func toggleTray() {
        toggleCount += 1
        if trayPanel.isTrayVisible {
            closeTray(reason: "user-toggle")
        } else {
            openTray(reason: "user-toggle")
        }
    }

    public func openTray(reason: String) {
        expandCount += 1
        let models = buildTrayModels()
        let anchor = resolvedAnchorFrame()
        trayPanel.show(items: models, anchorAppKitFrame: anchor)
        updateContainerIconState()
        autoCollapse.beginMonitoringExpandedBar()
        logger.debug("Tray opened (\(reason, privacy: .public)) with \(models.count) item(s)")
    }

    public func closeTray(reason: String, animated: Bool = true) {
        collapseCount += 1
        autoCollapse.stopMonitoring()
        trayPanel.dismiss(animated: animated)
        updateContainerIconState()
        logger.debug("Tray closed (\(reason, privacy: .public))")
    }

    /// 同步容器内所有已收纳应用的隐藏状态（macOS 27 原生限制或旧版分隔项）。
    public func syncHiddenApps(reason: String, completion: ((CollapseOutcome) -> Void)? = nil) {
        if let mac27Engine {
            mac27Engine.syncContainerRestriction { [weak self] outcome in
                guard let self else {
                    completion?(outcome)
                    return
                }
                self.updateSystemClickBridgeState()
                self.updateContainerIconState()
                self.logger.debug("SyncHidden(\(reason, privacy: .public)) -> \(String(describing: outcome), privacy: .public)")
                completion?(outcome)
            }
        } else {
            engine.collapse { [weak self] outcome in
                self?.updateContainerIconState()
                completion?(outcome)
            }
        }
    }

    public func cleanupAndRelease() {
        permissionManager.dismissGuide()
        aboutWindowController.close()
        dragTracker.stop()
        autoCollapse.stopMonitoring()
        systemClickBridge?.stopWatching()
        trayPanel.dismiss(animated: false)
        engine.releaseAll()
        fastUserSwitcherCompanion?.teardown()

        let wsCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { wsCenter.removeObserver($0) }
        workspaceObservers.removeAll()

        defaultObservers.forEach { NotificationCenter.default.removeObserver($0) }
        defaultObservers.removeAll()

        DistributedNotificationCenter.default().removeObserver(self)

        signalSources.forEach { $0.cancel() }
        signalSources.removeAll()
    }

    // MARK: - 菜单栏容器按钮配置与点击

    private func configureStatusButton() {
        guard let button = toggleItem.button else { return }
        button.title = ""
        button.image = nil
        button.target = self
        button.action = #selector(handleStatusButtonClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.toolTip = nil

        containerButtonView.frame = button.bounds
        containerButtonView.autoresizingMask = [.width, .height]
        button.addSubview(containerButtonView)
    }

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            toggleTray()
            return
        }
        let isRightClick = event.type == .rightMouseUp
            || (event.type == .leftMouseUp && event.modifierFlags.contains(.control))

        if isRightClick {
            presentContextMenu()
        } else {
            toggleTray()
        }
    }

    private func presentContextMenu() {
        let menu = menuBuilder.buildMenu()
        toggleItem.menu = menu
        toggleItem.button?.performClick(nil)
        toggleItem.menu = nil
    }

    private func presentQuickPickMenu(fromUnidentifiedDrag: Bool) {
        let menu = menuBuilder.buildQuickPickMenu(fromUnidentifiedDrag: fromUnidentifiedDrag)
        toggleItem.menu = menu
        toggleItem.button?.performClick(nil)
        toggleItem.menu = nil
    }

    /// 零权限直接切换应用的收纳/恢复状态（用于右键菜单快速收纳与空收纳框 `+` 入口）。
    public func toggleAppStored(bundleIdentifier: String, displayName: String) {
        if sectionStore.storedBundleIDs.contains(bundleIdentifier) {
            if sectionStore.removeFromContainer(bundleIdentifier: bundleIdentifier) {
                syncHiddenApps(reason: "quick-pick-remove")
            }
        } else {
            let cachedGlyph = glyphStore.glyph(for: bundleIdentifier)
            let inserted = sectionStore.insertIntoContainer(
                bundleIdentifier: bundleIdentifier,
                displayName: displayName,
                preferredWidth: cachedGlyph.preferredSlotWidth
            )
            containerButtonView.playAbsorbFeedback()
            if inserted {
                syncHiddenApps(reason: "quick-pick-insert")
            }
        }
    }

    private func updateContainerIconState() {
        containerButtonView.updateState(
            trayExpanded: trayPanel.isTrayVisible,
            storedCount: sectionStore.storedItems.count
        )
        toggleItem.button?.setAccessibilityLabel(trayPanel.isTrayVisible ? "Psst! 收起收纳框" : "Psst! 展开收纳框")
    }

    private func updateSystemClickBridgeState() {
        guard let mac27Engine else { return }
        if mac27Engine.isRestrictionActive {
            systemClickBridge?.startWatching()
        } else {
            systemClickBridge?.stopWatching()
        }
    }

    private func resolvedAnchorFrame() -> CGRect {
        if let frame = toggleItem.button?.window?.frame, frame.width > 0, frame.height > 0 {
            return frame
        }
        // 若窗口坐标暂未回报（如刚切显示器瞬间），回退至当前主屏右上方安全锚点
        let display = DisplayGeometry.currentDisplays().first
            ?? DisplayGeometry(appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080), primaryDisplayHeight: 1080, menuBarHeight: 30)
        return CGRect(
            x: display.appKitFrame.maxX - 320,
            y: display.appKitMenuBarBand.minY,
            width: StatusContainerButtonView.fixedItemLength,
            height: display.appKitMenuBarBand.height
        )
    }

    private func buildTrayModels() -> [TrayItemModel] {
        sectionStore.storedItems.map { record in
            let cached = glyphStore.glyph(for: record.bundleIdentifier)
            let width = cached.isCapturedFromMenuBar ? cached.preferredSlotWidth : record.preferredWidth
            return TrayItemModel(
                bundleIdentifier: record.bundleIdentifier,
                displayName: record.displayName,
                image: cached.image,
                slotWidth: width
            )
        }
    }

    private func refreshOpenTrayIfNeeded(animated: Bool = true) {
        guard trayPanel.isTrayVisible else { return }
        trayPanel.updateItems(buildTrayModels(), anchorAppKitFrame: resolvedAnchorFrame(), animated: animated)
    }

    // MARK: - 回调连线

    private func wireCallbacks() {
        interactionGuard.expandedTrayFrameCGProvider = { [weak trayPanel] in
            trayPanel?.trayFrameCG
        }
        autoCollapse.expandedTrayFrameProvider = { [weak trayPanel] in
            guard let trayPanel, trayPanel.isTrayVisible else { return nil }
            return trayPanel.frame
        }
        autoCollapse.anchorFrameProvider = { [weak self] in
            self?.toggleItem.button?.window?.frame
        }
        autoCollapse.onRequestCollapse = { [weak self] in
            self?.closeTray(reason: "auto-collapse")
        }

        // 0. macOS 27 原生可见性限制状态与快速用户切换伴随图标、时钟微脉冲桥接严格联动
        mac27Engine?.onRestrictionActiveChanged = { [weak self] active in
            self?.fastUserSwitcherCompanion?.update(restrictionActive: active)
            if active {
                self?.systemClickBridge?.startWatching()
            } else {
                self?.systemClickBridge?.stopWatching()
            }
        }
        systemClickBridge?.onBeforeClockPulse = { [weak self] in
            if self?.trayPanel.isTrayVisible == true {
                self?.closeTray(reason: "clock-pulse", animated: false)
            }
        }
        fastUserSwitcherCompanion?.onMenuVisibilityChanged = { [weak self] open in
            if open {
                self?.closeTray(reason: "user-switcher-menu", animated: false)
            }
            self?.interactionGuard.isOwnMenuOpen = open
        }

        // 1. 跨进程 Command 拖入检测连线
        dragTracker.onObservedMenuBarBundles = { [weak self] bundles in
            self?.mac27Engine?.registerObservedMenuBarBundles(bundles)
        }

        dragTracker.onIconDropHighlightChanged = { [weak self] highlighted in
            self?.containerButtonView.setDropTargetHighlighted(highlighted)
        }

        dragTracker.onExternalDragOverTray = { [weak self] point, draggedApp in
            guard let self else { return }
            if let point, let draggedApp {
                let w = self.glyphStore.glyph(for: draggedApp.bundleIdentifier).preferredSlotWidth
                self.trayPanel.updateExternalDropPreview(atAppKitPoint: point, width: w)
            } else {
                self.trayPanel.updateExternalDropPreview(atAppKitPoint: nil)
            }
        }

        dragTracker.onDropAccepted = { [weak self] draggedApp, dropPoint, droppedOnTray in
            guard let self else { return }
            let cachedGlyph = self.glyphStore.glyph(for: draggedApp.bundleIdentifier)
            let insertIdx: Int? = (droppedOnTray && dropPoint != nil)
                ? self.trayPanel.insertionIndex(forAppKitPoint: dropPoint!)
                : nil

            let inserted = self.sectionStore.insertIntoContainer(
                bundleIdentifier: draggedApp.bundleIdentifier,
                displayName: draggedApp.displayName,
                preferredWidth: cachedGlyph.preferredSlotWidth,
                at: insertIdx
            )

            // 播放收纳成功缩放回弹反馈，并立刻将原图标从系统菜单栏隐藏
            self.containerButtonView.playAbsorbFeedback()
            if inserted {
                self.syncHiddenApps(reason: "drop-accepted")
                self.refreshOpenTrayIfNeeded(animated: true)
            }
        }

        dragTracker.onUnidentifiedDropRequested = { [weak self] in
            self?.presentQuickPickMenu(fromUnidentifiedDrag: true)
        }

        // 2. 独立收纳框内部交互、原地右键菜单、排序与拖出恢复连线
        itemActivator?.onActiveSlotChanged = { [weak trayPanel] activeBID in
            trayPanel?.setActiveBundleID(activeBID)
        }
        itemActivator?.onRequestDismissTray = { [weak self] in
            self?.closeTray(reason: "activator-avoid-overlap", animated: true)
        }

        trayPanel.onItemClicked = { [weak self] bundleID, button, modifiers, slotFrameCG, trayFrameCG in
            guard let self else { return }
            let context = TrayClickContext(
                bundleIdentifier: bundleID,
                mouseButton: button,
                modifierFlags: modifiers,
                slotFrameCG: slotFrameCG,
                trayFrameCG: trayFrameCG
            )
            // 不再无条件预先关掉收纳框：由 NativeItemActivator 优先隐藏态原地弹出或重定位弹窗至槽位正下方，
            // 仅当原生菜单与收纳框视觉重叠时再温和收起。
            self.itemActivator?.activate(context: context)
        }

        trayPanel.onQuickPickRequested = { [weak self] in
            self?.presentQuickPickMenu(fromUnidentifiedDrag: false)
        }

        trayPanel.onItemReordered = { [weak self] fromIdx, toIdx in
            guard let self else { return }
            if self.sectionStore.moveInContainer(from: fromIdx, to: toIdx) {
                self.refreshOpenTrayIfNeeded(animated: true)
            }
        }

        trayPanel.onItemDraggedOut = { [weak self] bundleID in
            guard let self else { return }
            if self.sectionStore.removeFromContainer(bundleIdentifier: bundleID) {
                self.syncHiddenApps(reason: "dragged-out-to-menubar")
                self.refreshOpenTrayIfNeeded(animated: true)
            }
        }

        trayPanel.onInternalDragStateChanged = { [weak self] dragging in
            self?.interactionGuard.isDraggingMenuBarItem = dragging
        }

        // 3. 右键极简设置与完整授权连线
        menuBuilder.onMenuWillOpen = { [weak self] in
            self?.interactionGuard.isOwnMenuOpen = true
        }
        menuBuilder.onMenuDidClose = { [weak self] in
            self?.interactionGuard.isOwnMenuOpen = false
        }
        menuBuilder.onRequestFullAccess = { [weak self] in
            guard let self else { return }
            self.permissionManager.requestFullAccess { [weak self] in
                self?.dragTracker.warmupCache(force: true)
                self?.updateContainerIconState()
            }
        }
        menuBuilder.onOpenAccessibilitySettings = { [weak self] in
            self?.permissionManager.openPrivacySettings()
        }
        menuBuilder.onToggleAppStored = { [weak self] bid, name in
            self?.toggleAppStored(bundleIdentifier: bid, displayName: name)
        }
        menuBuilder.onCheckForUpdates = { [weak self] in
            self?.closeTray(reason: "check-updates", animated: false)
            self?.updateManager.checkForUpdates()
        }
        menuBuilder.onToggleAutomaticallyChecksForUpdates = { [weak self] enabled in
            self?.updateManager.automaticallyChecksForUpdates = enabled
        }
        menuBuilder.onShowAbout = { [weak self] in
            self?.closeTray(reason: "show-about", animated: false)
            self?.aboutWindowController.show()
        }
        menuBuilder.onQuitRequested = { [weak self] in
            self?.cleanupAndRelease()
            NSApp.terminate(nil)
        }

        // 容器记录更新（如补拍高清图标更新宽度）时同步刷新已展开的收纳框尺寸
        sectionStore.onChange = { [weak self] in
            self?.updateContainerIconState()
            self?.refreshOpenTrayIfNeeded(animated: true)
        }
    }

    // MARK: - 系统事件与信号监听

    private func installSystemObservers() {
        let ws = NSWorkspace.shared.notificationCenter

        workspaceObservers.append(ws.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.closeTray(reason: "will-sleep", animated: false)
        })

        for wakeName in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            workspaceObservers.append(ws.addObserver(
                forName: wakeName,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    self?.engine.handleScreenOrSpaceChange()
                    self?.fastUserSwitcherCompanion?.refreshPreferences()
                    self?.dragTracker.warmupCache(force: true)
                }
            })
        }

        workspaceObservers.append(ws.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.closeTray(reason: "space-changed", animated: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self?.engine.handleScreenOrSpaceChange()
            }
        })

        defaultObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshOpenTrayIfNeeded(animated: false)
            self?.engine.handleScreenOrSpaceChange()
            self?.fastUserSwitcherCompanion?.refreshPreferences()
        })

        defaultObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.cleanupAndRelease()
        })

        let dist = DistributedNotificationCenter.default()
        dist.addObserver(
            self,
            selector: #selector(handleScreenUnlockedNotification(_:)),
            name: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        dist.addObserver(
            self,
            selector: #selector(handleDiagnosticCommand(_:)),
            name: Self.diagnosticCommandNotification,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
    }

    @objc private func handleScreenUnlockedNotification(_ note: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.engine.handleScreenOrSpaceChange()
            self?.fastUserSwitcherCompanion?.refreshPreferences()
            self?.dragTracker.warmupCache(force: true)
        }
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.cleanupAndRelease()
                NSApp.terminate(nil)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: - 自动化真机验收诊断通道（零日常开销）

    @objc private func handleDiagnosticCommand(_ note: Notification) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.handleDiagnosticCommand(note)
            }
            return
        }
        let cmd = (note.object as? String) ?? ""
        switch cmd {
        case "status":
            postDiagnosticResponse(tag: "status")
        case "clock-info":
            let displays = DisplayGeometry.currentDisplays()
            let isLTR = NSApp?.userInterfaceLayoutDirection != .rightToLeft
            let clockSummary: String
            if let display = displays.first, let target = AccessibilityInventory.locateClockItem(in: display, isLTR: isLTR) {
                clockSummary = "\(target.identifier)@\(Int(target.frame.minX)),\(Int(target.frame.minY))+\(Int(target.frame.width))x\(Int(target.frame.height))"
            } else {
                clockSummary = "none"
            }
            let payload = "tag=clock-info;watching=\(systemClickBridge?.isWatching ?? false);clock=\(clockSummary);ncVisible=\(SystemClickBridge.isNotificationCenterPanelVisible())"
            DistributedNotificationCenter.default().postNotificationName(
                Self.diagnosticResponseNotification,
                object: payload,
                userInfo: nil,
                deliverImmediately: true
            )
        case "test-clock":
            if let bridge = systemClickBridge {
                bridge.triggerClockPulseForDiagnostics { detail in
                    DistributedNotificationCenter.default().postNotificationName(
                        Self.diagnosticResponseNotification,
                        object: "tag=test-clock;\(detail)",
                        userInfo: nil,
                        deliverImmediately: true
                    )
                }
            } else {
                postDiagnosticResponse(tag: "test-clock-unavailable")
            }
        case "list-visible":
            inventory.snapshot { [weak self] items, appearsHidden in
                guard self != nil else { return }
                let summary = items
                    .sorted { $0.frame.minX < $1.frame.minX }
                    .map { item in
                        let bid = item.bundleIdentifier ?? "unknown"
                        let sid = item.systemIdentifier ?? ""
                        let x = Int(item.frame.minX.rounded())
                        let w = Int(item.frame.width.rounded())
                        return sid.isEmpty ? "\(bid)@\(x)+\(w)" : "\(bid)[\(sid)]@\(x)+\(w)"
                    }
                    .joined(separator: ",")
                let payload = "tag=list-visible;hidden=\(appearsHidden);count=\(items.count);items=\(summary)"
                DistributedNotificationCenter.default().postNotificationName(
                    Self.diagnosticResponseNotification,
                    object: payload,
                    userInfo: nil,
                    deliverImmediately: true
                )
            }
        case "toggle":
            toggleTray()
            postDiagnosticResponse(tag: "toggle")
        case "open-tray":
            openTray(reason: "diagnostic")
            postDiagnosticResponse(tag: "open-tray")
        case "close-tray":
            closeTray(reason: "diagnostic", animated: false)
            postDiagnosticResponse(tag: "close-tray")
        case "open-about":
            closeTray(reason: "diagnostic-about", animated: false)
            aboutWindowController.show()
            postDiagnosticResponse(tag: "open-about")
        case "close-about":
            aboutWindowController.close()
            postDiagnosticResponse(tag: "close-about")
        case "open-auth-guide":
            permissionManager.presentGuidePreview(forceProtectionOverridePane: true)
            postDiagnosticResponse(tag: "open-auth-guide")
        case "close-auth-guide":
            permissionManager.dismissGuide()
            postDiagnosticResponse(tag: "close-auth-guide")
        case "check-updates":
            closeTray(reason: "diagnostic-update", animated: false)
            updateManager.checkForUpdates()
            postDiagnosticResponse(tag: "check-updates")
        case "drop-preview-on":
            containerButtonView.setDropTargetHighlighted(true)
            postDiagnosticResponse(tag: "drop-preview-on")
        case "drop-preview-off":
            containerButtonView.setDropTargetHighlighted(false)
            postDiagnosticResponse(tag: "drop-preview-off")
        case "expand":
            engine.expand()
            postDiagnosticResponse(tag: "expand")
        case "collapse":
            syncHiddenApps(reason: "diagnostic") { [weak self] _ in
                self?.postDiagnosticResponse(tag: "collapse")
            }
        case "reset-partitions":
            sectionStore.resetAllToVisible()
            syncHiddenApps(reason: "diagnostic-reset") { [weak self] _ in
                self?.refreshOpenTrayIfNeeded(animated: false)
                self?.postDiagnosticResponse(tag: "reset-partitions")
            }
        default:
            if cmd.hasPrefix("simulate-drop:") {
                let parts = String(cmd.dropFirst("simulate-drop:".count)).split(separator: "|", maxSplits: 1).map(String.init)
                let bid = parts.first ?? ""
                let name = parts.count > 1 ? parts[1] : bid
                if !bid.isEmpty {
                    containerButtonView.setDropTargetHighlighted(true)
                    let width = glyphStore.glyph(for: bid).preferredSlotWidth
                    sectionStore.insertIntoContainer(bundleIdentifier: bid, displayName: name, preferredWidth: width)
                    containerButtonView.playAbsorbFeedback()
                    syncHiddenApps(reason: "diagnostic-drop") { [weak self] _ in
                        self?.refreshOpenTrayIfNeeded(animated: true)
                        self?.postDiagnosticResponse(tag: "simulate-drop")
                    }
                }
            } else if cmd.hasPrefix("eject:") {
                let bid = String(cmd.dropFirst("eject:".count))
                _ = sectionStore.removeFromContainer(bundleIdentifier: bid)
                syncHiddenApps(reason: "diagnostic-eject") { [weak self] _ in
                    self?.refreshOpenTrayIfNeeded(animated: true)
                    self?.postDiagnosticResponse(tag: "eject")
                }
            } else if cmd.hasPrefix("reorder:") {
                let nums = String(cmd.dropFirst("reorder:".count)).split(separator: ",").compactMap { Int($0) }
                if nums.count == 2 {
                    _ = sectionStore.moveInContainer(from: nums[0], to: nums[1])
                    refreshOpenTrayIfNeeded(animated: true)
                }
                postDiagnosticResponse(tag: "reorder")
            } else if cmd.hasPrefix("seed-stored:") {
                let list = String(cmd.dropFirst("seed-stored:".count))
                    .split(separator: ",")
                    .map(String.init)
                    .filter { !$0.isEmpty }
                for bid in list {
                    sectionStore.insertIntoContainer(bundleIdentifier: bid, displayName: bid)
                }
                syncHiddenApps(reason: "diagnostic-seed") { [weak self] _ in
                    self?.refreshOpenTrayIfNeeded(animated: false)
                    self?.postDiagnosticResponse(tag: "seed-stored")
                }
            } else if cmd.hasPrefix("activate-item:") {
                let bid = String(cmd.dropFirst("activate-item:".count))
                let ctx = TrayClickContext(
                    bundleIdentifier: bid,
                    mouseButton: .left,
                    modifierFlags: [],
                    slotFrameCG: trayPanel.trayFrameCG,
                    trayFrameCG: trayPanel.trayFrameCG
                )
                itemActivator?.activate(context: ctx)
                postDiagnosticResponse(tag: "activate-item")
            } else if cmd.hasPrefix("activate-right:") {
                let bid = String(cmd.dropFirst("activate-right:".count))
                let ctx = TrayClickContext(
                    bundleIdentifier: bid,
                    mouseButton: .right,
                    modifierFlags: [],
                    slotFrameCG: trayPanel.trayFrameCG,
                    trayFrameCG: trayPanel.trayFrameCG
                )
                itemActivator?.activate(context: ctx)
                postDiagnosticResponse(tag: "activate-right")
            } else if cmd.hasPrefix("quick-toggle:") {
                let parts = String(cmd.dropFirst("quick-toggle:".count)).split(separator: "|", maxSplits: 1).map(String.init)
                if let bid = parts.first, !bid.isEmpty {
                    let name = parts.count > 1 ? parts[1] : bid
                    toggleAppStored(bundleIdentifier: bid, displayName: name)
                }
                postDiagnosticResponse(tag: "quick-toggle")
            }
        }
    }

    private func postDiagnosticResponse(tag: String) {
        let trayW = trayPanel.isTrayVisible ? Int(trayPanel.frame.width.rounded()) : 0
        let trayX = trayPanel.isTrayVisible ? Int(trayPanel.frame.minX.rounded()) : 0
        let trayY = trayPanel.isTrayVisible ? Int(trayPanel.frame.minY.rounded()) : 0
        let order = sectionStore.storedItems.map(\.bundleIdentifier).joined(separator: ",")
        let anchorW = Int((toggleItem.button?.window?.frame.width ?? 0).rounded())
        let scale = String(format: "%.2f", containerButtonView.currentTargetScale)
        let absorbs = containerButtonView.absorbAnimationCount
        let tier = permissionManager.currentTier
        let lastAct: String
        if let r = itemActivator?.lastReport {
            lastAct = "\(r.bundleIdentifier):\(r.path.rawValue):hidden=\(r.iconRemainedHidden):layer=\(r.openedWindowLayer ?? -1)"
        } else {
            lastAct = "none"
        }
        let expandedGlyph = containerButtonView.isShowingExpandedGlyph
        let userSwitcherActive = fastUserSwitcherCompanion?.isCompanionVisible ?? false
        let clockBridgeWatching = systemClickBridge?.isWatching ?? false
        let aboutMeta = AboutAppMetadata.resolve()
        let payload = "tag=\(tag);version=\(aboutMeta.shortVersion);build=\(aboutMeta.buildNumber);updater=\(updateManager.isConfigured);autoUpdate=\(updateManager.automaticallyChecksForUpdates);aboutVisible=\(aboutWindowController.isVisible);tier=\(tier);state=\(engine.state);restricted=\(engine.isRestrictionActive);userSwitcher=\(userSwitcherActive);clockBridge=\(clockBridgeWatching);stored=\(engine.storedAppCount);trayVisible=\(trayPanel.isTrayVisible);trayFrame=\(trayX),\(trayY),\(trayW);anchorW=\(anchorW);iconScale=\(scale);expandedGlyph=\(expandedGlyph);absorbs=\(absorbs);order=\(order);lastAct=\(lastAct)"
        DistributedNotificationCenter.default().postNotificationName(
            Self.diagnosticResponseNotification,
            object: payload,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}

private final class DirectHostAdapter: StatusBarItemHost {
    let toggleItem: NSStatusItem
    let legacySpacerItem: NSStatusItem?

    init(toggleItem: NSStatusItem, legacySpacerItem: NSStatusItem?) {
        self.toggleItem = toggleItem
        self.legacySpacerItem = legacySpacerItem
    }
}
