import CoreGraphics
import Foundation

/// 收纳容器中的单个应用记录（有序持久化）。
public struct StoredAppRecord: Codable, Equatable, Sendable {
    public let bundleIdentifier: String
    public var displayName: String
    /// 该图标在收纳框中的建议槽位宽度（按实际裁切图标宽度自动更新）。
    public var preferredWidth: CGFloat
    public let addedAt: TimeInterval

    public init(
        bundleIdentifier: String,
        displayName: String,
        preferredWidth: CGFloat = 30,
        addedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.preferredWidth = max(28, min(preferredWidth, 84))
        self.addedAt = addedAt
    }
}

/// 持久化管理容器式收纳清单与精确排列顺序，重启后完整恢复。
public final class SectionStore {
    public enum Keys {
        public static let containerItemsV2 = "psst.container.items.v2"
        public static let partitions = "psst.layout.partitions.v1"
        public static let itemOrder = "psst.layout.itemOrder.v1"
    }

    private let defaults: UserDefaults
    public var onChange: (() -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        migrateLegacyPartitionsIfNeeded()
    }

    // MARK: - 容器式收纳清单 API（v2 主存储）

    /// 按显示顺序排列的已收纳应用列表。
    public var storedItems: [StoredAppRecord] {
        get {
            guard let data = defaults.data(forKey: Keys.containerItemsV2),
                  let decoded = try? JSONDecoder().decode([StoredAppRecord].self, from: data) else {
                return []
            }
            return decoded
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Keys.containerItemsV2)
            }
            // 同步更新旧键视图，保持诊断与向后兼容一致
            var legacyMap = savedPartitions
            let newStoredSet = Set(newValue.map(\.bundleIdentifier))
            for key in legacyMap.keys where !newStoredSet.contains(key) {
                legacyMap[key] = .visible
            }
            for item in newValue {
                legacyMap[item.bundleIdentifier] = .stored
            }
            defaults.set(legacyMap.mapValues(\.rawValue), forKey: Keys.partitions)
            defaults.set(newValue.map(\.bundleIdentifier), forKey: Keys.itemOrder)
            onChange?()
        }
    }

    public var storedBundleIDs: Set<String> {
        Set(storedItems.map(\.bundleIdentifier))
    }

    public func contains(_ bundleIdentifier: String) -> Bool {
        storedItems.contains { $0.bundleIdentifier == bundleIdentifier }
    }

    /// 将应用拖入容器（支持追加至末尾或插入到已展开收纳框的指定位置）。
    @discardableResult
    public func insertIntoContainer(
        bundleIdentifier: String,
        displayName: String? = nil,
        preferredWidth: CGFloat = 30,
        at index: Int? = nil
    ) -> Bool {
        var list = storedItems
        let resolvedName = (displayName?.isEmpty == false ? displayName! : bundleIdentifier)
        if let existingIdx = list.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) {
            // 若已在容器中且指定了新位置，直接移动
            guard let targetIndex = index else { return false }
            let clamped = max(0, min(targetIndex, list.count - 1))
            if existingIdx != clamped {
                let record = list.remove(at: existingIdx)
                list.insert(record, at: clamped)
                storedItems = list
                return true
            }
            return false
        }

        let record = StoredAppRecord(
            bundleIdentifier: bundleIdentifier,
            displayName: resolvedName,
            preferredWidth: preferredWidth
        )
        if let index {
            let clamped = max(0, min(index, list.count))
            list.insert(record, at: clamped)
        } else {
            list.append(record)
        }
        storedItems = list
        return true
    }

    /// 容器内部按住 Command 拖动重新排序。
    @discardableResult
    public func moveInContainer(from sourceIndex: Int, to destinationIndex: Int) -> Bool {
        var list = storedItems
        guard list.indices.contains(sourceIndex) else { return false }
        let clampedDest = max(0, min(destinationIndex, list.count - 1))
        guard sourceIndex != clampedDest else { return false }
        let item = list.remove(at: sourceIndex)
        list.insert(item, at: clampedDest)
        storedItems = list
        return true
    }

    /// 将应用从容器拖出恢复常驻显示。
    @discardableResult
    public func removeFromContainer(bundleIdentifier: String) -> Bool {
        var list = storedItems
        let before = list.count
        list.removeAll { $0.bundleIdentifier == bundleIdentifier }
        guard list.count != before else { return false }
        storedItems = list
        return true
    }

    /// 当截取到更精确的高清图标时更新其建议槽位宽度。
    public func updatePreferredWidth(_ width: CGFloat, for bundleIdentifier: String) {
        var list = storedItems
        guard let idx = list.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) else { return }
        let clamped = max(28, min(width, 84))
        guard abs(list[idx].preferredWidth - clamped) > 1.0 else { return }
        list[idx].preferredWidth = clamped
        storedItems = list
    }

    // MARK: - 兼容旧分区接口（供平滑迁移与单元测试复用）

    public var savedPartitions: [String: MenuBarPartition] {
        get {
            guard let raw = defaults.dictionary(forKey: Keys.partitions) as? [String: String] else {
                return [:]
            }
            return raw.compactMapValues { MenuBarPartition(rawValue: $0) }
        }
        set {
            defaults.set(newValue.mapValues(\.rawValue), forKey: Keys.partitions)
        }
    }

    public var savedOrder: [String] {
        get { defaults.stringArray(forKey: Keys.itemOrder) ?? [] }
        set { defaults.set(newValue, forKey: Keys.itemOrder) }
    }

    @discardableResult
    public func mergeObservedLayout(
        _ layout: PartitionLayout,
        newlyLaunchedBundles: Set<String> = []
    ) -> [String: MenuBarPartition] {
        var current = savedPartitions
        for (bundleID, observedPartition) in layout.partitions {
            if newlyLaunchedBundles.contains(bundleID) {
                if current[bundleID] == nil {
                    current[bundleID] = .visible
                }
            } else {
                current[bundleID] = observedPartition
            }
        }
        savedPartitions = current

        if !layout.orderedBundleIDs.isEmpty {
            savedOrder = mergeOrder(existing: savedOrder, observed: layout.orderedBundleIDs)
        }
        return current
    }

    public func effectivePartitions(forRunningBundleIDs running: Set<String>) -> [String: MenuBarPartition] {
        let containerSet = storedBundleIDs
        let saved = savedPartitions
        var result: [String: MenuBarPartition] = [:]
        for bundleID in running {
            if containerSet.contains(bundleID) {
                result[bundleID] = .stored
            } else {
                result[bundleID] = saved[bundleID] ?? .visible
            }
        }
        return result
    }

    public func setPartition(_ partition: MenuBarPartition, for bundleID: String) {
        switch partition {
        case .stored:
            insertIntoContainer(bundleIdentifier: bundleID)
        case .visible:
            removeFromContainer(bundleIdentifier: bundleID)
        }
    }

    public func resetAllToVisible() {
        storedItems = []
    }

    private func migrateLegacyPartitionsIfNeeded() {
        guard defaults.data(forKey: Keys.containerItemsV2) == nil else { return }
        let legacy = savedPartitions
        let legacyStored = legacy.filter { $0.value == .stored }.map(\.key)
        guard !legacyStored.isEmpty else { return }
        let order = savedOrder
        let ordered = order.filter { legacyStored.contains($0) }
            + legacyStored.filter { !order.contains($0) }.sorted()
        let records = ordered.map { StoredAppRecord(bundleIdentifier: $0, displayName: $0) }
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: Keys.containerItemsV2)
        }
    }

    private func mergeOrder(existing: [String], observed: [String]) -> [String] {
        var dedupObserved: [String] = []
        var seen = Set<String>()
        for id in observed where seen.insert(id).inserted {
            dedupObserved.append(id)
        }
        let observedSet = Set(dedupObserved)
        let missingFromCurrent = existing.filter { !observedSet.contains($0) }
        return dedupObserved + missingFromCurrent
    }
}
