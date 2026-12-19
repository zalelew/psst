import AppKit
import Foundation
import OSLog
#if canImport(Sparkle)
import Sparkle
#endif

/// 版本号比较与防回退校验工具（纯数字段比较，用于发布与更新校验）。
public enum ReleaseVersionComparator {
    /// 校验严格的 SemVer `MAJOR.MINOR.PATCH`（无前导零，纯数字三段）。
    public static func parseSemVer(_ raw: String) -> (Int, Int, Int)? {
        let trimmed = raw.hasPrefix("v") ? String(raw.dropFirst()) : raw
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var nums: [Int] = []
        for p in parts {
            let s = String(p)
            guard !s.isEmpty, s.allSatisfy(\.isNumber) else { return nil }
            if s.count > 1 && s.hasPrefix("0") { return nil }
            guard let v = Int(s) else { return nil }
            nums.append(v)
        }
        return (nums[0], nums[1], nums[2])
    }

    /// 比较两个语义化版本：lhs < rhs 返回 -1，相等返回 0，lhs > rhs 返回 1。
    public static func compareSemVer(_ lhs: String, _ rhs: String) -> Int? {
        guard let a = parseSemVer(lhs), let b = parseSemVer(rhs) else { return nil }
        if a.0 != b.0 { return a.0 < b.0 ? -1 : 1 }
        if a.1 != b.1 { return a.1 < b.1 ? -1 : 1 }
        if a.2 != b.2 { return a.2 < b.2 ? -1 : 1 }
        return 0
    }

    /// 比较两个构建号（按整数段比较，拒绝降版或同版）。
    public static func isBuildUpgrade(from currentBuild: String, to candidateBuild: String) -> Bool {
        guard let cur = Int(currentBuild.trimmingCharacters(in: .whitespacesAndNewlines)),
              let next = Int(candidateBuild.trimmingCharacters(in: .whitespacesAndNewlines)),
              cur >= 0, next >= 0 else {
            return false
        }
        return next > cur
    }
}

/// 更新配置核验模型（确保 Info.plist 满足 Sparkle 2 安全签清单要求）。
public struct UpdateConfigurationStatus: Equatable, Sendable {
    public let feedURL: URL?
    public let publicEDKey: String?
    public let verifyBeforeExtraction: Bool
    public let requireSignedFeed: Bool
    public let requireFeedBundleIdentifier: Bool
    public let isRunningFromAppBundle: Bool

    public var isFullyConfigured: Bool {
        guard isRunningFromAppBundle,
              let feedURL,
              feedURL.scheme == "https" || feedURL.scheme == "http",
              let key = publicEDKey, !key.isEmpty else {
            return false
        }
        return verifyBeforeExtraction && requireSignedFeed
    }

    public static func inspect(bundle: Bundle = .main) -> UpdateConfigurationStatus {
        let info = bundle.infoDictionary ?? [:]
        let feedStr = (info["SUFeedURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let feedURL = feedStr.flatMap(URL.init(string:))
        let key = (info["SUPublicEDKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let verify = (info["SUVerifyUpdateBeforeExtraction"] as? Bool) ?? false
        let signedFeed = (info["SURequireSignedFeed"] as? Bool) ?? false
        let requireBundleID = (info["SURequireFeedBundleIdentifier"] as? Bool) ?? false
        let isAppBundle = bundle.bundleURL.pathExtension.lowercased() == "app"

        return UpdateConfigurationStatus(
            feedURL: feedURL,
            publicEDKey: key,
            verifyBeforeExtraction: verify,
            requireSignedFeed: signedFeed,
            requireFeedBundleIdentifier: requireBundleID,
            isRunningFromAppBundle: isAppBundle
        )
    }
}

/// 应用内更新控制器抽象协议（便于菜单与协调器解耦及单测注入）。
public protocol AppUpdateControlling: AnyObject {
    var isConfigured: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
    func checkForUpdates()
    func openReleasesPage()
}

/// 基于 Sparkle 2 的签清单安全更新管理器：
/// - 启用 `SUVerifyUpdateBeforeExtraction`、`SURequireSignedFeed`、`SURequireFeedBundleIdentifier`；
/// - 绝不内置任何 GitHub 凭据，仅公开读取发布清单与 EdDSA 验签；
/// - 在离线、只读位置、无版本或配置缺失时不影响原菜单栏功能，主动检查失败时提供手动前往 Releases 恢复入口。
public final class SparkleUpdateManager: NSObject, AppUpdateControlling {
    private let logger = Logger(subsystem: "com.psst.menubar", category: "Updater")
    private let config: UpdateConfigurationStatus
    private let releasesURL: URL

    #if canImport(Sparkle)
    private var updaterController: SPUStandardUpdaterController?
    #endif

    public var isConfigured: Bool {
        #if canImport(Sparkle)
        return updaterController != nil && config.isFullyConfigured
        #else
        return false
        #endif
    }

    public var automaticallyChecksForUpdates: Bool {
        get {
            #if canImport(Sparkle)
            return updaterController?.updater.automaticallyChecksForUpdates ?? false
            #else
            return false
            #endif
        }
        set {
            #if canImport(Sparkle)
            updaterController?.updater.automaticallyChecksForUpdates = newValue
            #endif
        }
    }

    public init(
        bundle: Bundle = .main,
        releasesURL: URL = URL(string: AboutAppMetadata.releasesURLString)!
    ) {
        self.config = UpdateConfigurationStatus.inspect(bundle: bundle)
        self.releasesURL = releasesURL
        super.init()

        #if canImport(Sparkle)
        guard config.isRunningFromAppBundle,
              let feedURL = config.feedURL,
              let key = config.publicEDKey, !key.isEmpty else {
            logger.notice("Sparkle updater skipped initialization (non-app bundle or missing feed/public key)")
            return
        }

        logger.notice("Initializing Sparkle updater for feed=\(feedURL.absoluteString, privacy: .public)")
        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: self,
            userDriverDelegate: self
        )
        self.updaterController = controller
        #endif
    }

    public func checkForUpdates() {
        #if canImport(Sparkle)
        guard let controller = updaterController else {
            presentManualUpdateFallback(reason: "当前运行包未配置应用内更新签名信息，可前往 GitHub Releases 页面手动下载最新版本。")
            return
        }

        // 若应用位于只读卷（如 DMG 映像或只读外置盘），先友好提醒避免更新替换受阻
        if !isBundleDirectoryWritable() {
            presentManualUpdateFallback(
                reason: "Psst! 当前位于只读目录，无法直接原地替换升级。请先将 Psst!.app 移入“应用程序”文件夹，或前往 Releases 页面手动下载新版。"
            )
            return
        }

        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
        #else
        presentManualUpdateFallback(reason: "当前构建未包含应用内更新组件，请前往 GitHub Releases 页面下载最新版本。")
        #endif
    }

    public func openReleasesPage() {
        NSWorkspace.shared.open(releasesURL)
    }

    private func isBundleDirectoryWritable() -> Bool {
        let parentDir = Bundle.main.bundleURL.deletingLastPathComponent().path
        return FileManager.default.isWritableFile(atPath: parentDir)
    }

    private func presentManualUpdateFallback(reason: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "无法在应用内直接完成更新"
        alert.informativeText = reason
        alert.addButton(withTitle: "打开 GitHub Releases")
        alert.addButton(withTitle: "稍后再说")
        if alert.runModal() == .alertFirstButtonReturn {
            openReleasesPage()
        }
    }
}

#if canImport(Sparkle)
extension SparkleUpdateManager: SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    public func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        if let error {
            logger.warning("Sparkle update cycle finished with error: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        if handleShowingUpdate {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    public func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        NSApp.activate(ignoringOtherApps: true)
    }
}
#endif
