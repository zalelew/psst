import Darwin
import Foundation
import ObjectiveC

/// 原生可见性限制句柄；调用 invalidate() 或进程退出时自动释放限制并恢复图标。
public protocol NativeVisibilityHandle: AnyObject {
    func invalidate()
}

/// macOS 27+ 菜单栏原生可见性控制桥接接口。
public protocol NativeVisibilityProviding: AnyObject {
    var isAvailable: Bool { get }
    func activate(
        allowedSystemItems: [Int],
        allowedBundleIdentifiers: [String],
        completion: @escaping (Result<NativeVisibilityHandle, Error>) -> Void
    )
}

/// 原生可见性桥接错误类型。
public enum NativeVisibilityError: Error, LocalizedError, Equatable {
    case frameworkUnavailable
    case allocationFailed
    case timedOut
    case rejectedByOS(domain: String, code: Int, message: String)
    case activationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .frameworkUnavailable:
            return "当前系统不支持原生菜单栏可见性限制接口"
        case .allocationFailed:
            return "无法创建可见性限制配置对象"
        case .timedOut:
            return "菜单栏服务响应超时"
        case .rejectedByOS(_, _, let message):
            return "系统策略拒绝可见性限制：\(message)"
        case .activationFailed(let message):
            return "激活可见性限制失败：\(message)"
        }
    }

    /// 判断是否为系统策略级永久拒绝（例如未来版本增加强制 entitlement 校验）。
    public static func isPermanentOSRefusal(_ error: NSError, depth: Int = 0) -> Bool {
        let knownRefusals: [(String, Int)] = [
            ("MenuBarClientCore.VisibilityRestrictionError", 1),
            ("MenuBarCore.VisibilityRestrictionXPCServerError", 2)
        ]
        if knownRefusals.contains(where: { $0.0 == error.domain && $0.1 == error.code }) {
            return true
        }
        guard depth < 4 else { return false }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError,
           isPermanentOSRefusal(underlying, depth: depth + 1) {
            return true
        }
        if let multiple = error.userInfo[NSMultipleUnderlyingErrorsKey] as? [NSError],
           multiple.contains(where: { isPermanentOSRefusal($0, depth: depth + 1) }) {
            return true
        }
        return false
    }
}

/// 运行时动态加载 MenuBarClientCore.framework 的桥接实现。
/// 采用运行时符号解析，避免强链接私有框架导致旧版或新版系统启动崩溃。
public final class NativeVisibilityBridge: NativeVisibilityProviding {
    private static let frameworkPath = "/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore"
    private static let configClassName = "MBAssessmentModeConfiguration"
    private static let assertionClassName = "MBAssessmentModeAssertion"
    private static let initSelector = NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:")
    private static let activateSelector = NSSelectorFromString("activateWithConfiguration:completionHandler:")
    private static let invalidateSelector = NSSelectorFromString("invalidate")
    private static let activationTimeout: TimeInterval = 3.0

    private static let resolvedClasses: (configuration: AnyClass, assertion: AnyClass)? = {
        guard dlopen(frameworkPath, RTLD_NOW | RTLD_LOCAL) != nil,
              let configClass = NSClassFromString(configClassName),
              let assertionClass = NSClassFromString(assertionClassName),
              configClass.instancesRespond(to: initSelector),
              assertionClass.instancesRespond(to: activateSelector),
              assertionClass.instancesRespond(to: invalidateSelector) else {
            return nil
        }
        return (configClass, assertionClass)
    }()

    public init() {}

    public var isAvailable: Bool {
        Self.resolvedClasses != nil
    }

    public func activate(
        allowedSystemItems: [Int],
        allowedBundleIdentifiers: [String],
        completion: @escaping (Result<NativeVisibilityHandle, Error>) -> Void
    ) {
        let finish: (Result<NativeVisibilityHandle, Error>) -> Void = { result in
            if Thread.isMainThread {
                completion(result)
            } else {
                DispatchQueue.main.async { completion(result) }
            }
        }

        guard let classes = Self.resolvedClasses else {
            finish(.failure(NativeVisibilityError.frameworkUnavailable))
            return
        }

        // 两个参数都必须是不可变 NSArray，框架内部会按索引访问。
        let systemArray = allowedSystemItems.map { NSNumber(value: $0) } as NSArray
        let bundleArray = allowedBundleIdentifiers as NSArray

        guard let config = (classes.configuration.alloc() as AnyObject)
            .perform(Self.initSelector, with: systemArray, with: bundleArray)?
            .takeUnretainedValue(),
              let assertion = (classes.assertion.alloc() as AnyObject)
            .perform(NSSelectorFromString("init"))?
            .takeUnretainedValue() else {
            finish(.failure(NativeVisibilityError.allocationFailed))
            return
        }

        let guardGate = OneShotGate()
        let block: @convention(block) (Any?) -> Void = { rawError in
            guard guardGate.claim() else { return }
            if let error = rawError as? NSError {
                _ = assertion.perform(Self.invalidateSelector)
                if NativeVisibilityError.isPermanentOSRefusal(error) {
                    finish(.failure(NativeVisibilityError.rejectedByOS(
                        domain: error.domain,
                        code: error.code,
                        message: error.localizedDescription
                    )))
                } else {
                    finish(.failure(NativeVisibilityError.activationFailed(error.localizedDescription)))
                }
            } else if let rawError {
                _ = assertion.perform(Self.invalidateSelector)
                finish(.failure(NativeVisibilityError.activationFailed(String(describing: rawError))))
            } else {
                finish(.success(AssertionHandle(rawObject: assertion)))
            }
        }

        _ = assertion.perform(Self.activateSelector, with: config, with: block)

        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + Self.activationTimeout) {
            guard guardGate.claim() else { return }
            _ = assertion.perform(Self.invalidateSelector)
            finish(.failure(NativeVisibilityError.timedOut))
        }
    }

    private final class OneShotGate: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false

        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !claimed else { return false }
            claimed = true
            return true
        }
    }

    private final class AssertionHandle: NativeVisibilityHandle {
        private let lock = NSLock()
        private var rawObject: AnyObject?

        init(rawObject: AnyObject) {
            self.rawObject = rawObject
        }

        func invalidate() {
            lock.lock()
            let object = rawObject
            rawObject = nil
            lock.unlock()
            guard let object else { return }
            _ = object.perform(NativeVisibilityBridge.invalidateSelector)
        }

        deinit {
            invalidate()
        }
    }
}
