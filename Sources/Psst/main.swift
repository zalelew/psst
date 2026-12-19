import AppKit
import Darwin
import Foundation
import PsstCore

/// 内核级单实例文件锁：在加载 AppKit 之前毫秒级拦截重复启动，
/// 进程正常退出或被强制 SIGKILL 终止时由内核自动释放，无残留死锁风险。
private final class SingleInstanceLock {
    private var fd: Int32 = -1

    func acquire() -> Bool {
        let lockPath = (NSTemporaryDirectory() as NSString).appendingPathComponent("com.psst.menubar.instance.lock")
        let descriptor = open(lockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { return true }
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            close(descriptor)
            return false
        }
        fd = descriptor
        return true
    }

    deinit {
        if fd >= 0 {
            flock(fd, LOCK_UN)
            close(fd)
        }
    }
}

/// Psst! 应用主代理：纯菜单栏常驻应用，不显示 Dock 图标，不打开主窗口。
final class PsstAppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: PsstCoordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        coordinator = PsstCoordinator()
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.cleanupAndRelease()
        coordinator = nil
    }
}

private let instanceLock = SingleInstanceLock()
guard instanceLock.acquire() else {
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = PsstAppDelegate()
app.delegate = delegate
app.run()
