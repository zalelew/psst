import AppKit
import Darwin
import Foundation

/// 全机运行进程 Bundle ID 收集器（免额外权限）。
/// 用于补齐 `NSWorkspace.shared.runningApplications` 遗漏的后台 LaunchAgent、LoginItem Helper、
/// XPC 与输入法进程，确保未收纳的第三方及系统菜单栏图标绝不会被误藏。
public enum RunningProcessBundleCollector {
    private static let bundleExtensions: Set<String> = ["app", "appex", "menu", "bundle", "xpc"]
    private static let cacheLock = NSLock()
    /// 进程可执行文件路径 -> 所属（含外层宿主 .app）的 Bundle ID 列表缓存。
    private static var pathCache: [String: [String]] = [:]
    private static let maxCacheEntries = 2048

    /// 收集当前系统所有运行中进程的 Bundle ID（合并 `NSWorkspace.runningApplications` 与全量进程表）。
    public static func collectAllRunningBundleIDs() -> Set<String> {
        var result = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))

        let estimated = proc_listallpids(nil, 0)
        guard estimated > 0 else { return result }

        let capacity = Int(estimated) + 128
        var pids = [pid_t](repeating: 0, count: capacity)
        let actualCount = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size))
        guard actualCount > 0 else { return result }

        let count = min(Int(actualCount), capacity)
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)

        for i in 0..<count {
            let pid = pids[i]
            guard pid > 0 else { continue }
            let len = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
            guard len > 0 else { continue }
            let execPath = String(cString: pathBuffer)
            for bid in cachedBundleIdentifiers(forExecutablePath: execPath) {
                result.insert(bid)
            }
        }
        return result
    }

    /// 针对指定 PID 解析主 Bundle ID（先查 `NSRunningApplication`，再按可执行文件路径回退）。
    public static func bundleIdentifier(forPID pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        if let appBid = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier {
            return appBid
        }
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        guard len > 0 else { return nil }
        let execPath = String(cString: pathBuffer)
        return cachedBundleIdentifiers(forExecutablePath: execPath).first
    }

    /// 从可执行文件路径向上解析所属 Bundle ID（同时收集内层 Helper 与外层宿主 `.app`，纯 plist 读取不常驻 CFBundle 缓存）。
    public static func bundleIdentifiers(
        forExecutablePath path: String,
        infoPlistReader: (URL) -> String? = readBundleIdentifier(atBundleURL:)
    ) -> [String] {
        guard !path.isEmpty else { return [] }
        var url = URL(fileURLWithPath: path)
        var found: [String] = []
        var seen = Set<String>()

        while url.pathComponents.count > 1 {
            let ext = url.pathExtension.lowercased()
            if bundleExtensions.contains(ext) {
                if let bid = infoPlistReader(url), !bid.isEmpty, seen.insert(bid).inserted {
                    found.append(bid)
                }
            }
            url.deleteLastPathComponent()
        }
        return found
    }

    /// 轻量化读取 Bundle 的 `Info.plist` 中的 `CFBundleIdentifier`，避免 `Bundle(url:)` 永久持有内存缓存。
    public static func readBundleIdentifier(atBundleURL bundleURL: URL) -> String? {
        let candidates = [
            bundleURL.appendingPathComponent("Contents/Info.plist", isDirectory: false),
            bundleURL.appendingPathComponent("Info.plist", isDirectory: false)
        ]
        for plistURL in candidates {
            if let dict = NSDictionary(contentsOf: plistURL),
               let bid = dict["CFBundleIdentifier"] as? String,
               !bid.isEmpty {
                return bid
            }
        }
        return nil
    }

    private static func cachedBundleIdentifiers(forExecutablePath path: String) -> [String] {
        cacheLock.lock()
        if let cached = pathCache[path] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let resolved = bundleIdentifiers(forExecutablePath: path)

        cacheLock.lock()
        if pathCache.count >= maxCacheEntries {
            pathCache.removeAll(keepingCapacity: true)
        }
        pathCache[path] = resolved
        cacheLock.unlock()
        return resolved
    }
}
