import AppKit
import CoreGraphics
import Foundation
import PsstCore

// MARK: - 轻量零依赖断言引擎（适配纯 CommandLineTools 环境）

private var totalTests = 0
private var failedTests = 0

private func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: Int = #line) {
    if !condition() {
        fputs("  [FAIL] line \(line): \(message)\n", stderr)
        failedTests += 1
    }
}

private func expectEqual<T: Equatable>(_ lhs: T, _ rhs: T, _ message: String = "", line: Int = #line) {
    if lhs != rhs {
        fputs("  [FAIL] line \(line): \(message) (actual=\(lhs), expected=\(rhs))\n", stderr)
        failedTests += 1
    }
}

private func runCase(_ name: String, _ body: () -> Void) {
    totalTests += 1
    let before = failedTests
    body()
    if failedTests == before {
        print("  [PASS] \(name)")
    } else {
        print("  [FAIL] \(name)")
    }
}

// MARK: - 测试替身

private final class FakeScheduler: TimerScheduling {
    final class Entry {
        let fireTime: TimeInterval
        let block: () -> Void
        var cancelled = false
        init(fireTime: TimeInterval, block: @escaping () -> Void) {
            self.fireTime = fireTime
            self.block = block
        }
    }

    var currentTime: TimeInterval = 0
    private var entries: [Entry] = []

    func schedule(after delay: TimeInterval, block: @escaping () -> Void) -> AnyObject {
        let e = Entry(fireTime: currentTime + delay, block: block)
        entries.append(e)
        return e
    }

    func cancel(_ token: AnyObject) {
        (token as? Entry)?.cancelled = true
    }

    func advance(by delta: TimeInterval) {
        let target = currentTime + delta
        while true {
            let next = entries
                .filter { !$0.cancelled && $0.fireTime <= target + 0.0001 }
                .min { $0.fireTime < $1.fireTime }
            guard let due = next else { break }
            due.cancelled = true
            currentTime = due.fireTime
            due.block()
        }
        currentTime = target
    }
}

private final class FakeEventMonitor: GlobalEventMonitoring {
    func addGlobalMonitor(mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> Void) -> Any? { NSObject() }
    func addLocalMonitor(mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) -> Any? { NSObject() }
    func removeMonitor(_ token: Any) {}
}

private final class FakeWindowProvider: OnScreenWindowProviding {
    var windows: [OnScreenWindowInfo] = []
    func onScreenWindows() -> [OnScreenWindowInfo] { windows }
}

private final class FakeVisibilityHandle: NativeVisibilityHandle {
    let id: Int
    var invalidated = false
    let onInvalidate: (Int) -> Void

    init(id: Int, onInvalidate: @escaping (Int) -> Void) {
        self.id = id
        self.onInvalidate = onInvalidate
    }

    func invalidate() {
        guard !invalidated else { return }
        invalidated = true
        onInvalidate(id)
    }
}

private final class FakeVisibilityProvider: NativeVisibilityProviding {
    var isAvailable: Bool = true
    var nextError: Error?
    private var nextID = 1
    var activeHandleIDs: Set<Int> = []
    var totalActivations = 0
    var totalInvalidations = 0
    var lastAllowedBundles: [String] = []

    func activate(
        allowedSystemItems: [Int],
        allowedBundleIdentifiers: [String],
        completion: @escaping (Result<NativeVisibilityHandle, Error>) -> Void
    ) {
        totalActivations += 1
        lastAllowedBundles = allowedBundleIdentifiers
        if let err = nextError {
            completion(.failure(err))
            return
        }
        let id = nextID
        nextID += 1
        activeHandleIDs.insert(id)
        let handle = FakeVisibilityHandle(id: id) { [weak self] hid in
            self?.activeHandleIDs.remove(hid)
            self?.totalInvalidations += 1
        }
        completion(.success(handle))
    }
}

private final class FakeInventory: MenuBarInventoryProviding {
    var isAuthorized: Bool = true
    var accessTier: AccessibilityAccessTier { isAuthorized ? .full : .none }
    var items: [MenuBarItemSnapshot] = []
    var menuBarHidden: Bool = false

    func requestAuthorization(prompt: Bool) {}
    func snapshot(completion: @escaping ([MenuBarItemSnapshot], Bool) -> Void) { completion(items, menuBarHidden) }
    func systemItemFrames() -> [SystemMenuItemHit] { [] }
}

private final class FakeTrustChecker: AccessibilityTrustChecking {
    var osVersion = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
    var anyTrusted = false
    var allTrusted = false
    var allowedTargets: Set<String> = []
    var promptedTargetsHistory: [[String]] = []

    func isAnyProcessTrusted() -> Bool { anyTrusted }

    func isTrusted(forTargets targets: [String], prompt: Bool) -> Bool {
        if prompt {
            promptedTargetsHistory.append(targets)
        }
        if allTrusted { return true }
        guard anyTrusted else { return false }
        return targets.allSatisfy { allowedTargets.contains($0) }
    }

    func isTrustedForAllApplications() -> Bool { allTrusted }
}

// MARK: - 单元测试执行

let singleDisplay = DisplayGeometry(
    appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
    primaryDisplayHeight: 1080,
    menuBarHeight: 30
)

print("==> Running PsstCore Container & Interaction Tests")

// 1. 容器存储：拖入、指定位置插入、内部排序、拖出恢复、重启持久化
runCase("容器存储：拖入追加、指定插入、内部排序、拖出恢复与重启持久化") {
    let suite = "com.psst.tests.container.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let store1 = SectionStore(defaults: defaults)
    expect(store1.insertIntoContainer(bundleIdentifier: "app.a", displayName: "A", preferredWidth: 32), "插入 A")
    expect(store1.insertIntoContainer(bundleIdentifier: "app.b", displayName: "B", preferredWidth: 44), "插入 B")
    expect(store1.insertIntoContainer(bundleIdentifier: "app.c", displayName: "C", preferredWidth: 30, at: 1), "在索引 1 插入 C")
    expectEqual(store1.storedItems.map(\.bundleIdentifier), ["app.a", "app.c", "app.b"])

    // 内部排序：把 B 从 2 移到 0
    expect(store1.moveInContainer(from: 2, to: 0), "移动 B 到首位")
    expectEqual(store1.storedItems.map(\.bundleIdentifier), ["app.b", "app.a", "app.c"])

    // 拖出 A 恢复常驻
    expect(store1.removeFromContainer(bundleIdentifier: "app.a"), "移除 A")
    expectEqual(store1.storedItems.map(\.bundleIdentifier), ["app.b", "app.c"])

    // 模拟重启恢复
    let store2 = SectionStore(defaults: defaults)
    expectEqual(store2.storedItems.map(\.bundleIdentifier), ["app.b", "app.c"])
    expectEqual(store2.storedItems.first?.preferredWidth, 44)
}

// 2. Command 跨进程拖入检测：预反馈、拖离取消、松手收纳、以及拖入已展开收纳框
runCase("原型① Command 跨进程拖入检测（进区预反馈 / 拖离取消 / 松手收纳 / 拖入展开框）") {
    let inventory = FakeInventory()
    let glyphStore = MenuBarGlyphStore()
    let iconFrame = CGRect(x: 1460, y: 1050, width: 28, height: 30)
    var trayFrame: CGRect? = nil
    var fakeNow: TimeInterval = 100

    let tracker = MenuBarDragTracker(
        inventory: inventory,
        glyphStore: glyphStore,
        ownBundleIdentifier: "com.psst.menubar",
        toggleIconAppKitFrameProvider: { iconFrame },
        expandedTrayAppKitFrameProvider: { trayFrame },
        displaysProvider: { [singleDisplay] },
        mouseLocationProvider: { CGPoint(x: 1380, y: 1065) },
        nowProvider: { fakeNow }
    )
    tracker.injectHotVisibleItemsForTesting([
        MenuBarItemSnapshot(bundleIdentifier: "com.tencent.xinWeChat", frame: CGRect(x: 1366, y: 0, width: 28, height: 30), ownerName: "WeChat"),
        MenuBarItemSnapshot(bundleIdentifier: "notion.id", frame: CGRect(x: 1404, y: 0, width: 28, height: 30), ownerName: "Notion")
    ])

    var highlights: [Bool] = []
    var accepted: [(String, Bool)] = []
    var trayHovers = 0
    tracker.onIconDropHighlightChanged = { highlights.append($0) }
    tracker.onDropAccepted = { app, _, onTray in accepted.append((app.bundleIdentifier, onTray)) }
    tracker.onExternalDragOverTray = { pt, _ in if pt != nil { trayHovers += 1 } }

    // 场景 A：拖入接收区 -> 拖离取消 -> 松手不收纳
    tracker.handleGlobalMouseDown(at: CGPoint(x: 1380, y: 1065), modifierFlags: [.command])
    expect(tracker.isTrackingExternalDrag, "应识别微信起拖")
    tracker.handleGlobalMouseDragged(at: CGPoint(x: 1474, y: 1065), modifierFlags: [.command])
    expectEqual(highlights, [true], "进入 Psst! 图标接收区应触发 1.10x 放大预反馈")
    fakeNow += 0.3
    tracker.handleGlobalMouseDragged(at: CGPoint(x: 1300, y: 1065), modifierFlags: [.command])
    expectEqual(highlights, [true, false], "拖离接收区应恢复正常状态")
    tracker.handleGlobalMouseUp(at: CGPoint(x: 1300, y: 1065))
    expect(accepted.isEmpty, "拖离后松手不应收纳")

    // 场景 B：拖到 Psst! 图标上直接松手 -> 自动收纳
    tracker.handleGlobalMouseDown(at: CGPoint(x: 1418, y: 1065), modifierFlags: [.command])
    tracker.handleGlobalMouseDragged(at: CGPoint(x: 1472, y: 1062), modifierFlags: [.command])
    tracker.handleGlobalMouseUp(at: CGPoint(x: 1472, y: 1062))
    expectEqual(accepted.count, 1)
    expectEqual(accepted.first?.0, "notion.id")
    expectEqual(accepted.first?.1, false)

    // 场景 C：收纳框已展开时直接拖入收纳框
    trayFrame = CGRect(x: 1400, y: 1008, width: 148, height: 38)
    tracker.handleGlobalMouseDown(at: CGPoint(x: 1380, y: 1065), modifierFlags: [.command])
    tracker.handleGlobalMouseDragged(at: CGPoint(x: 1450, y: 1024), modifierFlags: [.command])
    expect(trayHovers > 0, "拖入展开收纳框应触发插入预览")
    tracker.handleGlobalMouseUp(at: CGPoint(x: 1450, y: 1024))
    expectEqual(accepted.count, 2)
    expectEqual(accepted.last?.0, "com.tencent.xinWeChat")
    expectEqual(accepted.last?.1, true)
}

// 3. 容器图标动效与固定宽度零抖动
runCase("原型② 容器图标缩放预反馈、回弹计数与减少动态效果适配") {
    let view = StatusContainerButtonView(frame: CGRect(x: 0, y: 0, width: 28, height: 22))
    view.isReduceMotionEnabled = { false }
    expectEqual(view.currentTargetScale, 1.0)
    view.setDropTargetHighlighted(true)
    expectEqual(view.currentTargetScale, StatusContainerButtonView.preFeedbackScale)
    view.playAbsorbFeedback()
    expectEqual(view.currentTargetScale, 1.0)
    expectEqual(view.absorbAnimationCount, 1)
    expectEqual(view.frame.width, StatusContainerButtonView.fixedItemLength, "动画不应改变外层固定宽度，确保零抖动")
}

// 4. 独立收纳框自适应尺寸、屏幕边缘钳位、多屏与溢出滚动计算
runCase("原型⑤ 独立收纳框自适应尺寸、边缘钳位、多显示器与溢出滚动") {
    let anchor = CGRect(x: 1860, y: 1050, width: 28, height: 30) // 贴近右边缘
    let emptyLayout = TrayLayoutCalculator.compute(slotWidths: [], anchorAppKitFrame: anchor, displays: [singleDisplay])
    expectEqual(emptyLayout.panelFrame.width, TrayLayoutCalculator.emptyTrayWidth)
    expect(emptyLayout.panelFrame.maxX <= singleDisplay.appKitFrame.maxX - TrayLayoutCalculator.screenEdgeMargin + 1, "贴近右边缘时必须自动左移防溢出")
    expectEqual(emptyLayout.panelFrame.maxY, singleDisplay.appKitMenuBarBand.minY - TrayLayoutCalculator.gapBelowMenuBar, "必须紧贴菜单栏下方")

    let oneItem = TrayLayoutCalculator.compute(slotWidths: [32], anchorAppKitFrame: anchor, displays: [singleDisplay])
    let threeItems = TrayLayoutCalculator.compute(slotWidths: [32, 56, 30], anchorAppKitFrame: anchor, displays: [singleDisplay])
    expect(threeItems.panelFrame.width > oneItem.panelFrame.width, "增加图标后容器应自动变宽")
    let expectedThreeWidth: CGFloat = 142
    expectEqual(threeItems.panelFrame.width, expectedThreeWidth, "容器宽度应精确匹配内容无多余空白")
    expect(!threeItems.isOverflowScrolling)

    // 超宽溢出保护（60 个图标）
    let overflow = TrayLayoutCalculator.compute(slotWidths: Array(repeating: 44, count: 60), anchorAppKitFrame: anchor, displays: [singleDisplay])
    expect(overflow.isOverflowScrolling, "超宽时应启用横向滚动溢出")
    expect(overflow.panelFrame.width <= singleDisplay.appKitFrame.width - TrayLayoutCalculator.screenEdgeMargin * 2)
    expect(overflow.contentWidth > overflow.panelFrame.width)

    // 插入索引计算
    expectEqual(TrayLayoutCalculator.insertionIndex(forContentX: 12, slotFrames: threeItems.slotFrames), 0)
    expectEqual(TrayLayoutCalculator.insertionIndex(forContentX: 60, slotFrames: threeItems.slotFrames), 1)
    expectEqual(TrayLayoutCalculator.insertionIndex(forContentX: 200, slotFrames: threeItems.slotFrames), 3)
}

// 5. 高清图腾像素去背与紧致裁切算法测试
runCase("原型③ 高清菜单栏图腾像素去背、单色模板判定与紧致裁切") {
    let w = 64, h = 60
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    // 构造深色渐变背景 + 中央白色 20x20 单色图标
    for y in 0..<h {
        let bg = UInt8(24 + y / 4)
        for x in 0..<w {
            let idx = (y * w + x) * 4
            let inGlyph = (x >= 22 && x < 42 && y >= 20 && y < 40)
            pixels[idx] = inGlyph ? 250 : bg
            pixels[idx + 1] = inGlyph ? 250 : bg
            pixels[idx + 2] = inGlyph ? 250 : bg
            pixels[idx + 3] = 255
        }
    }
    let cs = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let tile = ctx.makeImage()!

    let processed = GlyphCutoutProcessor.extractGlyph(from: tile, scale: 2.0)
    expect(processed != nil, "应成功提取清晰图标")
    expectEqual(processed?.isMonochromeTemplate, true, "白色单色菜单栏图标应识别为模板图标")
    expect(abs((processed?.trimmedPointWidth ?? 0) - 10.0) <= 1.0, "紧致裁切后逻辑宽度应约 10pt (20px @ 2x)")
}

// 6. 防误折叠与独立收纳框有效区联合测试
runCase("防误折叠：移入独立收纳框不误折叠、弹窗保护、弹窗关闭后恢复自动收起") {
    let suite = "com.psst.tests.trayguard.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let settings = PsstSettings(defaults: defaults)
    settings.autoCollapseEnabled = true
    settings.autoCollapseDelay = 0.5

    let windows = FakeWindowProvider()
    let guardObj = InteractionGuard(
        windowProvider: windows,
        displaysProvider: { [singleDisplay] },
        bundleIDProvider: { _ in "com.tencent.xinWeChat" },
        knownMenuBarBundlesProvider: { ["com.tencent.xinWeChat"] },
        pressedMouseButtonsProvider: { 0 },
        ownPID: 100
    )
    let scheduler = FakeScheduler()
    var currentMouse = CGPoint(x: 1470, y: 1020) // 位于独立收纳框内部

    let controller = AutoCollapseController(
        settings: settings,
        interactionGuard: guardObj,
        scheduler: scheduler,
        eventMonitor: FakeEventMonitor(),
        displaysProvider: { [singleDisplay] },
        mouseLocationProvider: { currentMouse }
    )
    controller.anchorFrameProvider = { CGRect(x: 1460, y: 1050, width: 28, height: 30) }
    controller.expandedTrayFrameProvider = { CGRect(x: 1400, y: 1008, width: 148, height: 38) }

    var collapses = 0
    controller.onRequestCollapse = { collapses += 1 }
    controller.beginMonitoringExpandedBar()

    // 鼠标停在独立收纳框内部 -> 不得触发折叠
    controller.handlePointerMoved(to: currentMouse)
    scheduler.advance(by: 1.0)
    expectEqual(collapses, 0, "鼠标位于独立收纳框内不应折叠")

    // 鼠标离开收纳框且打开二级子菜单 -> 不得提前折叠
    windows.windows = [
        OnScreenWindowInfo(windowNumber: 88, ownerPID: 300, layer: InteractionGuard.popUpMenuLayer, frame: CGRect(x: 1320, y: 140, width: 200, height: 180))
    ]
    currentMouse = CGPoint(x: 1360, y: 880)
    controller.handlePointerMoved(to: currentMouse)
    scheduler.advance(by: 0.6)
    expectEqual(collapses, 0, "二级菜单打开时绝不能提前折叠")

    // 菜单关闭 -> 自动恢复折叠
    windows.windows = []
    scheduler.advance(by: 0.8)
    expectEqual(collapses, 1, "操作结束后应自动折叠")
}

// 7. macOS 27 容器隐藏引擎：定向隐藏 + 单应用临时放行（不闪烁其他收纳项）+ 50 次循环零泄漏
runCase("macOS 27 容器隐藏引擎：精准隐藏、单应用临时放行与 50 次压测零泄漏") {
    let suite = "com.psst.tests.containerengine.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = SectionStore(defaults: defaults)
    store.insertIntoContainer(bundleIdentifier: "app.a", displayName: "A")
    store.insertIntoContainer(bundleIdentifier: "app.b", displayName: "B")
    store.insertIntoContainer(bundleIdentifier: "app.c", displayName: "C")

    let vis = FakeVisibilityProvider()
    let engine = MacOS27VisibilityEngine(
        sectionStore: store,
        inventory: FakeInventory(),
        visibility: vis,
        ownBundleIdentifier: "com.psst.menubar",
        displaysProvider: { [singleDisplay] },
        runningBundlesProvider: { ["app.a", "app.b", "app.c", "app.keep", "com.psst.menubar"] },
        arrowFrameProvider: { CGRect(x: 1460, y: 1050, width: 28, height: 30) },
        observeWorkspace: false
    )

    // 同步容器限制：仅 app.a/b/c 被藏起，app.keep 与自身放行
    var out: CollapseOutcome?
    engine.syncContainerRestriction { out = $0 }
    expectEqual(out, .collapsed(storedCount: 3))
    expect(vis.lastAllowedBundles.contains("app.keep"), "常显应用必须保留")
    expect(vis.lastAllowedBundles.contains("com.psst.menubar"), "自身必须保留")
    expect(!vis.lastAllowedBundles.contains("app.a") && !vis.lastAllowedBundles.contains("app.b") && !vis.lastAllowedBundles.contains("app.c"), "已收纳应用必须隐藏")

    // 点击收纳框中的 app.b -> 仅临时放行 app.b，app.a 与 app.c 保持隐藏！
    engine.beginTemporaryReveal(bundleIdentifier: "app.b")
    expect(vis.lastAllowedBundles.contains("app.b"), "点击目标 app.b 应临时放行")
    expect(!vis.lastAllowedBundles.contains("app.a") && !vis.lastAllowedBundles.contains("app.c"), "其他收纳应用应保持隐藏不闪烁")
    expectEqual(vis.activeHandleIDs.count, 1, "新限制激活后旧限制应立即释放")

    // 操作结束收回 app.b
    engine.endTemporaryReveal(bundleIdentifier: "app.b")
    expect(!vis.lastAllowedBundles.contains("app.b"), "操作结束后 app.b 应重新隐藏")

    // 连续 50 次拖入/拖出压测，验证零句柄泄漏
    for _ in 1...50 {
        engine.expand()
        engine.syncContainerRestriction(completion: nil)
    }
    expectEqual(vis.activeHandleIDs.count, 1)
    engine.releaseAll()
    expectEqual(vis.activeHandleIDs.count, 0, "退出释放后必须 0 句柄残留")
}

// 8. macOS 27.3 清晰二元授权状态识别（免授权 / 部分受限待升级 / 完整授权）
runCase("macOS 27.3 完整授权判定（未授权 / 部分受限待升级 / 完整授权）") {
    let checker = FakeTrustChecker()
    let pm = PermissionManager(checker: checker)
    expect(pm.supportsPerAppRestrictedAccess, "macOS 27.3 应识别为保护覆盖面板")
    expectEqual(pm.currentTier, .none, "初始应为未授权")
    expect(!pm.isFullAccessGranted)

    // 若用户曾误选为仅部分 App 受限访问：应清晰识别为 .restricted 且 isFullAccessGranted == false，以引导一键升级为完整授权
    checker.anyTrusted = true
    checker.allTrusted = false
    checker.allowedTargets = [PermissionManager.menuBarHostBundleID, "com.example.appA"]
    expectEqual(pm.currentTier, .restricted, "仅授权特定 App 时应识别为未完整授权")
    expect(!pm.isFullAccessGranted, "未开启完整授权前 isFullAccessGranted 必须为 false")
    expect(pm.canReadMenuBarHost)

    // 开启完整授权
    checker.allTrusted = true
    expectEqual(pm.currentTier, .full)
    expect(pm.isFullAccessGranted, "开启完整授权后 isFullAccessGranted 必须为 true")
    expect(pm.unauthorizedBundles(in: ["com.example.appB"]).isEmpty)
}

// 9. 透光跃步猫爪深浅色显式着色光栅化校验（确保在纯黑与纯白菜单栏均清晰可见）
runCase("透光跃步猫爪深浅色着色光栅化：验证纯白与纯黑像素均非空输出") {
    let collapsed = StatusBarGlyphs.collapsedPawImage()
    let whiteCG = StatusContainerButtonView.renderTintedPawCGImage(from: collapsed, color: .white, scale: 2.0)
    let blackCG = StatusContainerButtonView.renderTintedPawCGImage(from: collapsed, color: .black, scale: 2.0)
    expect(whiteCG != nil && whiteCG!.width == 36 && whiteCG!.height == 36, "2x 深色模式纯白猫爪应为 36x36px")
    expect(blackCG != nil && blackCG!.width == 36 && blackCG!.height == 36, "2x 浅色模式纯黑猫爪应为 36x36px")

    // 验证实际渲染出非零可见像素（排除全透明隐身回归）
    func nonTransparentPixelCount(_ cg: CGImage) -> Int {
        guard let provider = cg.dataProvider, let data = provider.data else { return 0 }
        let ptr = CFDataGetBytePtr(data)!
        let total = cg.width * cg.height
        var count = 0
        for i in 0..<total {
            if ptr[i * 4 + 3] > 32 { count += 1 }
        }
        return count
    }
    expect(nonTransparentPixelCount(whiteCG!) >= 150, "深色菜单栏纯白猫爪可见像素必须充足")
    expect(nonTransparentPixelCount(blackCG!) >= 150, "浅色菜单栏纯黑猫爪可见像素必须充足")
}

// 10. 重定位至收纳框下方的第三方弹窗防误折叠守卫
runCase("防误折叠升级：重定位至收纳框正下方的 Popover 弹窗全程受保护") {
    let windows = FakeWindowProvider()
    let guardObj = InteractionGuard(
        windowProvider: windows,
        displaysProvider: { [singleDisplay] },
        bundleIDProvider: { _ in "com.example.appB" },
        knownMenuBarBundlesProvider: { ["com.example.appB"] },
        pressedMouseButtonsProvider: { 0 },
        ownPID: 100
    )
    let trayCG = CGRect(x: 1360, y: 34, width: 160, height: 38)
    guardObj.expandedTrayFrameCGProvider = { trayCG }
    guardObj.captureExpansionBaseline()

    // 模拟第三方普通层级 Popover 被重定位到收纳框正下方 (y = 76，距离顶部菜单栏底缘 46pt > 旧 12pt 容差)
    windows.windows = [
        OnScreenWindowInfo(windowNumber: 501, ownerPID: 400, layer: 0, frame: CGRect(x: 1320, y: 76, width: 280, height: 320))
    ]
    expect(guardObj.activeBlockingReason() != nil, "悬挂在收纳框正下方的重定位弹窗必须阻止提前折叠")
    expect(guardObj.isPointInsideActivePopup(CGPoint(x: 1400, y: 200)), "点击重定位弹窗内部不应触发外部点击折叠")
}

// 11. 零权限下按住 Command 拖入 Psst! 图标的兜底引导反馈
runCase("零权限兜底：未授权时 Command 拖入 Psst! 图标仍提供放大反馈并弹出快速收纳引导") {
    let inventory = FakeInventory()
    inventory.isAuthorized = false
    let glyphStore = MenuBarGlyphStore()
    let iconFrame = CGRect(x: 1460, y: 1050, width: 28, height: 30)
    let fakeNow: TimeInterval = 200

    let tracker = MenuBarDragTracker(
        inventory: inventory,
        glyphStore: glyphStore,
        ownBundleIdentifier: "com.psst.menubar",
        toggleIconAppKitFrameProvider: { iconFrame },
        expandedTrayAppKitFrameProvider: { nil },
        displaysProvider: { [singleDisplay] },
        mouseLocationProvider: { CGPoint(x: 1380, y: 1065) },
        nowProvider: { fakeNow }
    )

    var highlights: [Bool] = []
    var unidentifiedDrops = 0
    tracker.onIconDropHighlightChanged = { highlights.append($0) }
    tracker.onUnidentifiedDropRequested = { unidentifiedDrops += 1 }

    // 零权限下从菜单栏按住 Command 拖动并落在 Psst! 图标上
    tracker.handleGlobalMouseDown(at: CGPoint(x: 1380, y: 1065), modifierFlags: [.command])
    expect(tracker.isTrackingExternalDrag, "零权限下仍应跟踪菜单栏 Command 拖动轨迹")
    tracker.handleGlobalMouseDragged(at: CGPoint(x: 1474, y: 1065), modifierFlags: [.command])
    expectEqual(highlights, [true], "拖入 Psst! 图标区应触发放大预反馈")
    tracker.handleGlobalMouseUp(at: CGPoint(x: 1474, y: 1065))
    expectEqual(highlights, [true, false], "松手后应复位图标缩放")
    expectEqual(unidentifiedDrops, 1, "零权限拖入松手应触发快速收纳/受限访问引导，杜绝毫无反应")
}

// 12. 透光跃步菜单栏猫爪模板图（折叠朝右 / 展开镜像朝左 + 深浅色模板标志 + 状态视图切换）
runCase("透光跃步猫爪模板图标：折叠朝右 / 展开镜像朝左与模板渲染标志验证") {
    let collapsed = StatusBarGlyphs.collapsedPawImage()
    let expanded = StatusBarGlyphs.expandedPawImage()
    expect(collapsed.isTemplate, "折叠态猫爪必须为 template 模板图以自适应深浅色")
    expect(expanded.isTemplate, "展开态猫爪必须为 template 模板图以自适应深浅色")
    expectEqual(collapsed.size, StatusBarGlyphs.menuIconSize)
    expectEqual(expanded.size, StatusBarGlyphs.menuIconSize)

    // 确认折叠态与展开态确实存在像素内容且二者为不同的水平镜像
    let cData = collapsed.tiffRepresentation
    let eData = expanded.tiffRepresentation
    expect(cData != nil && !(cData!.isEmpty), "折叠态猫爪渲染像素不能为空")
    expect(eData != nil && !(eData!.isEmpty), "展开态猫爪渲染像素不能为空")
    expect(cData != eData, "展开态猫爪应水平镜像朝左，像素不能与折叠态一致")

    let btnView = StatusContainerButtonView(frame: CGRect(x: 0, y: 0, width: 28, height: 22))
    btnView.isReduceMotionEnabled = { true }
    expect(!btnView.isShowingExpandedGlyph, "初始应展示折叠态猫爪")
    btnView.updateState(trayExpanded: true, storedCount: 3)
    expect(btnView.isShowingExpandedGlyph, "展开收纳框后应切换为朝左镜像猫爪")
    btnView.updateState(trayExpanded: false, storedCount: 3)
    expect(!btnView.isShowingExpandedGlyph, "收起收纳框后应切回朝右折叠猫爪")
}

// 13. 全量进程白名单防误藏：后台 Helper 解析、隐藏前抢收可见菜单栏宿主、系统模块放行与显式收纳优先
runCase("全量进程白名单防误藏：后台代理识别、隐藏前抢收与显式收纳优先级验证") {
    let nestedPath = "/Applications/Demo.app/Contents/Library/LoginItems/DemoStatus.app/Contents/MacOS/DemoStatus"
    let resolved = RunningProcessBundleCollector.bundleIdentifiers(forExecutablePath: nestedPath) { url in
        if url.lastPathComponent == "DemoStatus.app" { return "com.demo.status" }
        if url.lastPathComponent == "Demo.app" { return "com.demo.main" }
        return nil
    }
    expectEqual(resolved, ["com.demo.status", "com.demo.main"], "应同时解析内层 Helper 与外层宿主 .app Bundle ID")

    let liveAll = RunningProcessBundleCollector.collectAllRunningBundleIDs()
    let liveWS = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    expect(liveAll.isSuperset(of: liveWS), "全量进程收集结果必须是 NSWorkspace 运行列表的超集")

    // 验证隐藏引擎在首次隐藏前自动抢收菜单栏宿主，不遗漏后台代理，且显式收纳项依然生效
    let suite = "com.psst.tests.allowlist.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = SectionStore(defaults: defaults)
    store.insertIntoContainer(bundleIdentifier: "com.example.stored", displayName: "Stored")
    store.insertIntoContainer(bundleIdentifier: "com.apple.accessibility.AXVisualSupportAgent", displayName: "无障碍")

    let inv = FakeInventory()
    inv.isAuthorized = true
    inv.items = [
        MenuBarItemSnapshot(bundleIdentifier: "com.hidden.launchagent", frame: CGRect(x: 1200, y: 0, width: 24, height: 30), ownerName: "Agent")
    ]
    let vis = FakeVisibilityProvider()
    let engine = MacOS27VisibilityEngine(
        sectionStore: store,
        inventory: inv,
        visibility: vis,
        ownBundleIdentifier: "com.psst.menubar",
        displaysProvider: { [singleDisplay] },
        runningBundlesProvider: { ["com.example.stored", "com.example.visible"] },
        arrowFrameProvider: { CGRect(x: 1460, y: 1050, width: 28, height: 30) },
        observeWorkspace: false
    )

    engine.syncContainerRestriction(completion: nil)
    expect(vis.lastAllowedBundles.contains("com.hidden.launchagent"), "首次隐藏前应抢收菜单栏后台代理进白名单，防止消失")
    expect(vis.lastAllowedBundles.contains("com.apple.menuextra.TimeMachine"), "常见系统菜单栏附加宿主应默认保留")
    expect(vis.lastAllowedBundles.contains("com.apple.ClockAngel"), "系统时钟代理应默认保留")
    expect(!vis.lastAllowedBundles.contains("com.example.stored"), "显式收纳的第三方应用必须隐藏")
    expect(!vis.lastAllowedBundles.contains("com.apple.accessibility.AXVisualSupportAgent"), "用户主动收纳的系统项必须服从用户意愿隐藏")
}

// 14. 快速用户切换系统偏好解析（控制中心掩码 / 多用户开关 / 显示样式）
runCase("快速用户切换系统偏好解析：掩码位判定、多用户总开关与三种显示样式") {
    let menuBarAndCC = FastUserSwitcherPreferences.parse(controlCenterRawValue: 18, multipleSessionEnabled: true, rawStyle: 2)
    expect(menuBarAndCC.isShownInMenuBar, "18 (0x12) 表示在菜单栏和控制中心显示")
    expectEqual(menuBarAndCC.style, .icon)

    let menuBarOnly = FastUserSwitcherPreferences.parse(controlCenterRawValue: 2, multipleSessionEnabled: true, rawStyle: 1)
    expect(menuBarOnly.isShownInMenuBar, "2 (0x02) 表示仅在菜单栏显示")
    expectEqual(menuBarOnly.style, .accountName)

    let fullNameStyle = FastUserSwitcherPreferences.parse(controlCenterRawValue: 18, multipleSessionEnabled: nil, rawStyle: 0)
    expect(fullNameStyle.isShownInMenuBar, "多用户未显式关闭且控制中心置位 0x02 时应视为开启")
    expectEqual(fullNameStyle.style, .fullName)

    let hiddenCC = FastUserSwitcherPreferences.parse(controlCenterRawValue: 8, multipleSessionEnabled: true, rawStyle: 2)
    expect(!hiddenCC.isShownInMenuBar, "8 表示在菜单栏隐藏")

    let ccOnly = FastUserSwitcherPreferences.parse(controlCenterRawValue: 16, multipleSessionEnabled: true, rawStyle: 2)
    expect(!ccOnly.isShownInMenuBar, "16 表示仅在控制中心显示，不在菜单栏显示")

    let disabledGlobal = FastUserSwitcherPreferences.parse(controlCenterRawValue: 18, multipleSessionEnabled: false, rawStyle: 2)
    expect(!disabledGlobal.isShownInMenuBar, "系统关闭 MultipleSessionEnabled 时不应显示")

    // 验证本机 OpenDirectory 返回包含完整切换字段的账号详情
    let users = LocalUserAccount.discoverLocalUsers()
    expect(!users.isEmpty, "应至少发现当前登录账号")
    if let current = users.first(where: { $0.isCurrent }), let details = current.recordDetails {
        expect(details["dsAttrTypeStandard:UniqueID"] != nil, "用户切换字典必须包含 UniqueID")
        expect(details["dsAttrTypeStandard:AppleMetaNodeLocation"] != nil, "用户切换字典必须包含 AppleMetaNodeLocation")
    }
}

// 15. 可见性限制激活回调无闪烁联动验证（确保快速用户切换伴随图标绝不重复）
runCase("可见性限制激活联动：单应用临时放行不抖动，完全释放后立即关闭伴随状态") {
    let suite = "com.psst.tests.syncsignal.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = SectionStore(defaults: defaults)
    store.insertIntoContainer(bundleIdentifier: "app.a", displayName: "A")
    store.insertIntoContainer(bundleIdentifier: "app.b", displayName: "B")

    let vis = FakeVisibilityProvider()
    let engine = MacOS27VisibilityEngine(
        sectionStore: store,
        inventory: FakeInventory(),
        visibility: vis,
        ownBundleIdentifier: "com.psst.menubar",
        displaysProvider: { [singleDisplay] },
        runningBundlesProvider: { ["app.a", "app.b", "app.keep"] },
        arrowFrameProvider: { CGRect(x: 1460, y: 1050, width: 28, height: 30) },
        observeWorkspace: false
    )

    var transitions: [Bool] = []
    engine.onRestrictionActiveChanged = { transitions.append($0) }

    engine.syncContainerRestriction(completion: nil)
    expectEqual(transitions, [true], "首次生效限制应触发一次 true")

    // 单应用临时放行（仍有 app.b 被隐藏，限制持续有效）-> 绝不能反复触发 false/true 导致用户切换图标闪烁
    engine.beginTemporaryReveal(bundleIdentifier: "app.a")
    engine.endTemporaryReveal(bundleIdentifier: "app.a")
    expectEqual(transitions, [true], "切换白名单期间限制持续存在，不应抖动伴随状态")

    // 全部放开限制 -> 立即触发 false 移除伴随图标，把位置还给系统自带图标
    engine.releaseAll()
    expectEqual(transitions, [true, false], "释放限制后应立即通知关闭伴随图标")
}

// 16. 双路径授权指引内容校验（支持按菜单栏软件添加与完全访问权限两种方式）
runCase("双路径授权指引：清晰表述按菜单栏软件添加与完全访问两种方式") {
    let checker = FakeTrustChecker()
    checker.osVersion = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
    let pm = PermissionManager(checker: checker)

    // 未授权状态（macOS 27.3+ 系统与 App 保护覆盖）
    let noneGuide = pm.currentGuideContent()
    let noneJoined = ([noneGuide.title] + noneGuide.steps + [noneGuide.footnote]).joined(separator: "\n")
    expect(noneJoined.contains("方式一") && noneJoined.contains("菜单栏"), "未授权指引必须包含按菜单栏软件添加的方式一")
    expect(noneJoined.contains("方式二") && noneJoined.contains("完全访问"), "未授权指引必须包含完全访问权限的方式二")
    expect(noneJoined.contains("快速收纳应用"), "未授权指引应保留免授权快速收纳说明")

    // 已按应用授权状态（.restricted）
    checker.anyTrusted = true
    checker.allTrusted = false
    let restrictedGuide = pm.currentGuideContent()
    let restrictedJoined = ([restrictedGuide.title] + restrictedGuide.steps + [restrictedGuide.footnote]).joined(separator: "\n")
    expect(restrictedJoined.contains("按应用授权"), "按应用授权状态标题应准确正向表述")
    expect(restrictedJoined.contains("方式一") && restrictedJoined.contains("方式二"), "按应用授权状态应同时指引继续添加软件或切换完全访问")

    // 传统辅助功能面板（macOS 13–27.2）
    let legacyGuide = AuthorizationGuideContent.resolve(for: .none, isProtectionOverridePane: false)
    let legacyJoined = ([legacyGuide.title] + legacyGuide.steps + [legacyGuide.footnote]).joined(separator: "\n")
    expect(legacyJoined.contains("完全访问") && legacyJoined.contains("按菜单栏软件"), "传统系统指引也应准确说明权限范围差异")
}

// 17. 「关于 Psst!」元数据、版权归属、GitHub 入口与离线许可加载校验
runCase("关于窗口元数据：应用名、版本、开发者 Zale、版权声明、GitHub 链接与 MIT/NOTICE 加载") {
    let meta = AboutAppMetadata.resolve()
    expectEqual(meta.appName, "Psst!")
    expect(!meta.shortVersion.isEmpty && !meta.buildNumber.isEmpty, "版本号与构建号不能为空")
    expect(meta.developer.contains("Zale"), "开发者应包含 Zale")
    expect(meta.copyrightNotice.contains("2026") && meta.copyrightNotice.contains("zalelew"), "版权声明应包含 2026 与 zalelew")
    expectEqual(meta.repositoryURL.absoluteString, "https://github.com/zalelew/psst")
    expect(meta.formattedVersionLine.contains(meta.shortVersion), "格式化版本行应包含显示版本号")

    let docs = LicenseDocumentLoader.load()
    expect(docs.licenseText.contains("MIT License") && docs.licenseText.contains("Copyright (c) 2026 zalelew"), "应加载完整 MIT 许可声明")
    expect(docs.noticeText.contains("https://github.com/zalelew/psst") && docs.noticeText.contains("Sparkle"), "NOTICE 应包含原仓库链接与 Sparkle 声明")
}

// 18. 右键菜单结构与新入口校验（双路径授权 / 检查更新 / 自动检查更新 / 关于 Psst!）
runCase("右键菜单结构：包含双路径授权、检查更新、自动检查更新与关于 Psst! 入口") {
    let suite = "com.psst.tests.menu.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    var autoUpdateEnabled = true
    let builder = StatusMenuBuilder(
        settings: PsstSettings(defaults: defaults),
        statusSummaryProvider: { "Psst! · 免授权模式" },
        accessTierProvider: { .none },
        storableAppsProvider: { [] },
        needsApplicationsFolderWarningProvider: { false },
        automaticallyChecksForUpdatesProvider: { autoUpdateEnabled }
    )
    let menu = builder.buildMenu()
    let titles = menu.items.map(\.title)

    expect(titles.contains { $0.contains("按菜单栏软件或完全访问") }, "右键菜单未授权时应展示双路径授权入口")
    expect(titles.contains("检查更新…"), "右键菜单必须包含「检查更新…」")
    expect(titles.contains("自动检查更新"), "右键菜单必须包含「自动检查更新」")
    expect(titles.contains("关于 Psst!…"), "右键菜单必须包含「关于 Psst!…」")
    expect(titles.contains("退出 Psst!"), "右键菜单必须包含「退出 Psst!」")

    let autoItem = menu.items.first { $0.title == "自动检查更新" }
    expectEqual(autoItem?.state, .on, "自动检查更新初始状态应同步为勾选")
    autoUpdateEnabled = false
    let menu2 = builder.buildMenu()
    expectEqual(menu2.items.first { $0.title == "自动检查更新" }?.state, .off, "自动检查更新关闭后应同步取消勾选")
}

// 19. 版本号解析、递增校验与构建号防回退校验
runCase("版本与构建号校验：SemVer 严格数字段比较与拒绝降版/同版/非法格式") {
    expect(ReleaseVersionComparator.parseSemVer("1.4.0") != nil, "合法 SemVer 应通过")
    expect(ReleaseVersionComparator.parseSemVer("v1.4.1") != nil, "带 v 前缀 SemVer 应通过")
    expect(ReleaseVersionComparator.parseSemVer("01.4.0") == nil, "带前导零的版本号应被拒绝")
    expect(ReleaseVersionComparator.parseSemVer("1.4") == nil, "两段式版本号应被拒绝")
    expect(ReleaseVersionComparator.parseSemVer("1.4.0-beta.1") == nil, "非正式预发布标签应被正式版校验拒绝")

    expectEqual(ReleaseVersionComparator.compareSemVer("1.4.0", "1.4.1"), -1)
    expectEqual(ReleaseVersionComparator.compareSemVer("1.4.0", "1.4.0"), 0)
    expectEqual(ReleaseVersionComparator.compareSemVer("1.10.0", "1.9.9"), 1, "必须按数字段比较而非字典序")
    expect(ReleaseVersionComparator.isBuildUpgrade(from: "5", to: "6"), "Build 5 -> 6 应为合法递增")
    expect(!ReleaseVersionComparator.isBuildUpgrade(from: "6", to: "6"), "同构建号必须拒绝")
    expect(!ReleaseVersionComparator.isBuildUpgrade(from: "6", to: "5"), "降级构建号必须拒绝")
    expect(!ReleaseVersionComparator.isBuildUpgrade(from: "5", to: "abc"), "非数字构建号必须拒绝")
}

// 20. 系统宿主白名单完整性与增量白名单防抖动（应用退出/重复同步不重建限制，绝不影响外层图标）
runCase("外层稳定性与系统白名单：覆盖 macOS 27.3 全量系统宿主且应用退出/重复同步不重建限制") {
    let requiredSystemBundles = [
        "com.apple.campo",
        "com.apple.Siri",
        "com.apple.Spotlight",
        "com.apple.notificationcenterui",
        "com.apple.wifi.WiFiAgent",
        "com.apple.AccessibilityUIServer",
        "com.apple.weather",
        "com.apple.MediaRemoteUI",
        "com.apple.musicrecognition.mac",
        "com.apple.ScriptMenuApp",
        "com.apple.menuextra.TimeMachine",
        "com.apple.menuextra.vpn"
    ]
    for bid in requiredSystemBundles {
        expect(MacOS27VisibilityEngine.alwaysAllowedSystemBundles.contains(bid), "系统白名单应包含 \(bid)")
    }

    let suite = "com.psst.tests.stableexternal.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = SectionStore(defaults: defaults)
    store.insertIntoContainer(bundleIdentifier: "app.stored", displayName: "Stored")

    var running: Set<String> = ["app.stored", "app.calendar", "app.wechat", "app.temp"]
    let vis = FakeVisibilityProvider()
    let engine = MacOS27VisibilityEngine(
        sectionStore: store,
        inventory: FakeInventory(),
        visibility: vis,
        ownBundleIdentifier: "com.psst.menubar",
        displaysProvider: { [singleDisplay] },
        runningBundlesProvider: { running },
        arrowFrameProvider: { CGRect(x: 1460, y: 1050, width: 28, height: 30) },
        observeWorkspace: false
    )

    engine.syncContainerRestriction(completion: nil)
    expectEqual(vis.totalActivations, 1, "首次折叠应激活 1 次限制")
    expect(vis.lastAllowedBundles.contains("app.calendar") && vis.lastAllowedBundles.contains("app.wechat"), "外层未收纳应用必须放行")

    // 无关应用退出（白名单缩减）-> 不得重建断言，避免外层图标抖动
    running.remove("app.temp")
    engine.syncContainerRestriction(completion: nil)
    expectEqual(vis.totalActivations, 1, "无关进程退出不应触发断言重建")
    expectEqual(vis.totalInvalidations, 0, "无关进程退出不得释放现有限制")

    // 真正有新外层常驻应用启动 -> 增量追加并平滑切换（新激活后释放旧句柄）
    running.insert("app.newexternal")
    engine.syncContainerRestriction(completion: nil)
    expectEqual(vis.totalActivations, 2, "新外层应用启动应增量刷新白名单")
    expect(vis.lastAllowedBundles.contains("app.newexternal"), "新外层应用应进入白名单保持可见")
    expectEqual(vis.activeHandleIDs.count, 1, "平滑替换后仅保留 1 个有效句柄")
}

// 21. SystemClickBridge 静默保护：绝不监听全局左键、绝不撤销限制、绝不造成外层图标展开乱跳
runCase("外层图标零干扰保护：SystemClickBridge 保持静默，不撤销限制、不注入 HID 事件") {
    let suite = "com.psst.tests.noclickbridge.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = SectionStore(defaults: defaults)
    store.insertIntoContainer(bundleIdentifier: "app.hidden", displayName: "Hidden")

    let vis = FakeVisibilityProvider()
    let inv = FakeInventory()
    let engine = MacOS27VisibilityEngine(
        sectionStore: store,
        inventory: inv,
        visibility: vis,
        ownBundleIdentifier: "com.psst.menubar",
        displaysProvider: { [singleDisplay] },
        runningBundlesProvider: { ["app.hidden", "app.calendar"] },
        arrowFrameProvider: { CGRect(x: 1460, y: 1050, width: 28, height: 30) },
        observeWorkspace: false
    )
    engine.syncContainerRestriction(completion: nil)

    let guardObj = InteractionGuard(windowProvider: FakeWindowProvider(), displaysProvider: { [singleDisplay] })
    let bridge = SystemClickBridge(engine: engine, inventory: inv, interactionGuard: guardObj)
    bridge.startWatching()
    expect(!bridge.isWatching, "SystemClickBridge 必须保持静默，不安装全局点击劫持")
    expect(engine.isRestrictionActive, "启动后可见性限制必须保持激活且不被意外撤销")
    expectEqual(vis.totalInvalidations, 0, "不得产生任何限制释放")
    bridge.stopWatching()
}

// 22. 收纳框点击转发安全策略：无修饰键优先零 HID 绘制态 AX，右键不支持 AXShowMenu 时绝不误发 AXPress
runCase("安全点击转发策略：左键与支持 AXShowMenu 的右键优先绘制态 AX，其余走安全会话事件") {
    expectEqual(
        ForwardClickStrategy.preferred(mouseButton: .left, modifierFlags: [], hasAXElement: true),
        .drawnAXFirst,
        "普通左键应优先走绘制态 AX，避免合成鼠标事件"
    )
    expectEqual(
        ForwardClickStrategy.preferred(mouseButton: .right, modifierFlags: [], hasAXElement: true, supportsShowMenu: true),
        .drawnAXFirst,
        "支持 AXShowMenu 的普通右键应优先走绘制态 AXShowMenu"
    )
    expectEqual(
        ForwardClickStrategy.preferred(mouseButton: .right, modifierFlags: [], hasAXElement: true, supportsShowMenu: false),
        .sessionEventOnly,
        "不支持 AXShowMenu 的右键必须直接走安全会话级右键事件，绝不误发 AXPress"
    )
    expectEqual(
        ForwardClickStrategy.preferred(mouseButton: .left, modifierFlags: [.option], hasAXElement: true),
        .sessionEventOnly,
        "按住 Option 点击需保留修饰键语义，走安全会话事件"
    )
    expectEqual(
        ForwardClickStrategy.preferred(mouseButton: .left, modifierFlags: [], hasAXElement: false),
        .sessionEventOnly,
        "无可用 AX 元素时应回退到安全会话事件"
    )
}

print("==> Summary: \(totalTests) suites, \(failedTests) assertion failure(s)")
exit(failedTests == 0 ? 0 : 1)
