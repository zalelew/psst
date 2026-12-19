import AppKit
import CoreGraphics
import Foundation
import OSLog
import ScreenCaptureKit

/// 纯函数菜单栏图标像素去背与紧致裁切处理器（无 UI 依赖，完整可单测）。
public enum GlyphCutoutProcessor {
    public struct ProcessedGlyph {
        public let cgImage: CGImage
        public let isMonochromeTemplate: Bool
        public let trimmedPointWidth: CGFloat
        public let scale: CGFloat
    }

    private static let noiseFloor = 0.08
    private static let emptyTileDistance = 10.0
    private static let visibleAlpha: UInt8 = 18
    private static let solidAlpha: UInt8 = 160
    private static let extremeChannelMargin = 60

    /// 计算单个状态项在菜单栏窄条截图中的像素裁剪框。
    public static func pixelCropRect(itemCGFrame: CGRect, stripCGFrame: CGRect, scale: CGFloat) -> CGRect? {
        let clipped = itemCGFrame.intersection(stripCGFrame)
        guard !clipped.isNull, clipped.width >= max(6, itemCGFrame.width * 0.75) else {
            return nil
        }
        return CGRect(
            x: ((clipped.minX - stripCGFrame.minX) * scale).rounded(.down),
            y: ((clipped.minY - stripCGFrame.minY) * scale).rounded(.down),
            width: (clipped.width * scale).rounded(.up),
            height: (clipped.height * scale).rounded(.up)
        )
    }

    /// 去除半透明菜单栏背景（按每行左右边缘线性插值背景色抗渐变壁纸），保留锐利图标与彩色状态徽标，
    /// 并紧致裁剪两侧多余留白。
    public static func extractGlyph(from tile: CGImage, scale: CGFloat) -> ProcessedGlyph? {
        let width = tile.width
        let height = tile.height
        guard width >= 4, height >= 4 else { return nil }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.draw(tile, in: CGRect(x: 0, y: 0, width: width, height: height))

        // 1. 统计四边出现频次最高的像素作为基准背景色
        let baseBG = edgeDominantBackground(pixels: pixels, width: width, height: height)

        // 2. 逐行估计左右边缘背景色，兼容菜单栏垂直/水平渐变壁纸
        var leftBG = [(r: Double, g: Double, b: Double)]()
        var rightBG = [(r: Double, g: Double, b: Double)]()
        leftBG.reserveCapacity(height)
        rightBG.reserveCapacity(height)
        for y in 0..<height {
            leftBG.append(rowEdgeColor(pixels: pixels, width: width, row: y, cols: [0, min(1, width - 1)], fallback: baseBG))
            rightBG.append(rowEdgeColor(pixels: pixels, width: width, row: y, cols: [max(0, width - 2), width - 1], fallback: baseBG))
        }

        // 3. 计算每像素与局域背景色的最大通道差值，找出前景最大对比度
        var maxDist = 0.0
        var dists = [Double](repeating: 0, count: width * height)
        for y in 0..<height {
            let lb = leftBG[y]
            let rb = rightBG[y]
            let span = Double(max(1, width - 1))
            for x in 0..<width {
                let idx = (y * width + x) * 4
                let t = Double(x) / span
                let bgR = lb.r + (rb.r - lb.r) * t
                let bgG = lb.g + (rb.g - lb.g) * t
                let bgB = lb.b + (rb.b - lb.b) * t
                let d = max(
                    abs(Double(pixels[idx]) - bgR),
                    max(abs(Double(pixels[idx + 1]) - bgG), abs(Double(pixels[idx + 2]) - bgB))
                )
                dists[y * width + x] = d
                if d > maxDist { maxDist = d }
            }
        }

        guard maxDist > emptyTileDistance else { return nil }

        // 4. 反混合背景生成带 Alpha 通道的前景像素，并判断是否为单色模板图标
        var output = [UInt8](repeating: 0, count: width * height * 4)
        var solidPixels = 0
        var nearMonoPixels = 0

        for y in 0..<height {
            let lb = leftBG[y]
            let rb = rightBG[y]
            let span = Double(max(1, width - 1))
            for x in 0..<width {
                let pIndex = y * width + x
                let idx = pIndex * 4
                let opacity = min(1.0, dists[pIndex] / maxDist)
                guard opacity > noiseFloor else { continue }

                let t = Double(x) / span
                let bgR = lb.r + (rb.r - lb.r) * t
                let bgG = lb.g + (rb.g - lb.g) * t
                let bgB = lb.b + (rb.b - lb.b) * t

                let uR = min(255.0, max(0.0, (Double(pixels[idx]) - bgR * (1.0 - opacity)) / opacity))
                let uG = min(255.0, max(0.0, (Double(pixels[idx + 1]) - bgG * (1.0 - opacity)) / opacity))
                let uB = min(255.0, max(0.0, (Double(pixels[idx + 2]) - bgB * (1.0 - opacity)) / opacity))
                let a = UInt8((opacity * 255.0).rounded())

                output[idx] = UInt8(uR.rounded())
                output[idx + 1] = UInt8(uG.rounded())
                output[idx + 2] = UInt8(uB.rounded())
                output[idx + 3] = a

                if a >= solidAlpha {
                    solidPixels += 1
                    let spread = max(uR, max(uG, uB)) - min(uR, min(uG, uB))
                    if spread < 36 && (uR > Double(255 - extremeChannelMargin) || uR < Double(extremeChannelMargin)) {
                        nearMonoPixels += 1
                    }
                }
            }
        }

        guard solidPixels >= 8 else { return nil }
        let isMono = Double(nearMonoPixels) >= Double(solidPixels) * 0.85

        // 若识别为单色图标，统一转为纯黑带原 Alpha（交由 AppKit isTemplate = true 自动适配深浅色毛玻璃）
        if isMono {
            for idx in stride(from: 0, to: output.count, by: 4) {
                output[idx] = 0
                output[idx + 1] = 0
                output[idx + 2] = 0
            }
        }

        // 5. 紧致裁剪水平两侧空白列，计算真实视觉宽度
        guard let colRange = visibleColumnRange(pixels: output, width: width, height: height) else {
            return nil
        }

        let padPx = Int((2 * scale).rounded())
        let cropMinX = max(0, colRange.lowerBound - padPx)
        let cropMaxX = min(width - 1, colRange.upperBound + padPx)
        let cropWidth = cropMaxX - cropMinX + 1
        guard cropWidth >= 4 else { return nil }

        // 转为 premultiplied RGBA 写回 CGImage
        var cropped = [UInt8](repeating: 0, count: cropWidth * height * 4)
        for y in 0..<height {
            for x in 0..<cropWidth {
                let srcIdx = (y * width + (cropMinX + x)) * 4
                let dstIdx = (y * cropWidth + x) * 4
                let a = Double(output[srcIdx + 3]) / 255.0
                cropped[dstIdx] = UInt8((Double(output[srcIdx]) * a).rounded())
                cropped[dstIdx + 1] = UInt8((Double(output[srcIdx + 1]) * a).rounded())
                cropped[dstIdx + 2] = UInt8((Double(output[srcIdx + 2]) * a).rounded())
                cropped[dstIdx + 3] = output[srcIdx + 3]
            }
        }

        guard let outCtx = CGContext(
            data: &cropped,
            width: cropWidth,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: cropWidth * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let finalCG = outCtx.makeImage() else {
            return nil
        }

        let pointWidth = CGFloat(colRange.upperBound - colRange.lowerBound + 1) / max(scale, 1)
        return ProcessedGlyph(
            cgImage: finalCG,
            isMonochromeTemplate: isMono,
            trimmedPointWidth: pointWidth,
            scale: scale
        )
    }

    private static func edgeDominantBackground(pixels: [UInt8], width: Int, height: Int) -> (r: Double, g: Double, b: Double) {
        var counts: [UInt32: Int] = [:]
        func sample(_ x: Int, _ y: Int) {
            let idx = (y * width + x) * 4
            let key = (UInt32(pixels[idx] & 0xFC) << 16) | (UInt32(pixels[idx + 1] & 0xFC) << 8) | UInt32(pixels[idx + 2] & 0xFC)
            counts[key, default: 0] += 1
        }
        for x in 0..<width { sample(x, 0); sample(x, height - 1) }
        for y in 0..<height { sample(0, y); sample(width - 1, y) }
        guard let top = counts.max(by: { $0.value < $1.value })?.key else { return (0, 0, 0) }
        return (Double((top >> 16) & 0xFF), Double((top >> 8) & 0xFF), Double(top & 0xFF))
    }

    private static func rowEdgeColor(
        pixels: [UInt8],
        width: Int,
        row: Int,
        cols: [Int],
        fallback: (r: Double, g: Double, b: Double)
    ) -> (r: Double, g: Double, b: Double) {
        var best = fallback
        var bestDrift = Double.infinity
        for x in cols where x >= 0 && x < width {
            let idx = (row * width + x) * 4
            let r = Double(pixels[idx])
            let g = Double(pixels[idx + 1])
            let b = Double(pixels[idx + 2])
            let drift = max(abs(r - fallback.r), max(abs(g - fallback.g), abs(b - fallback.b)))
            if drift < bestDrift {
                bestDrift = drift
                best = (r, g, b)
            }
        }
        return bestDrift <= 42.0 ? best : fallback
    }

    private static func visibleColumnRange(pixels: [UInt8], width: Int, height: Int) -> ClosedRange<Int>? {
        var first: Int?
        var last: Int?
        for x in 0..<width {
            var hit = false
            for y in 0..<height {
                if pixels[(y * width + x) * 4 + 3] > visibleAlpha {
                    hit = true
                    break
                }
            }
            if hit {
                if first == nil { first = x }
                last = x
            }
        }
        guard let first, let last else { return nil }
        return first...last
    }
}

/// 菜单栏高清图标缓存仓库：
/// 优先通过 ScreenCaptureKit 截取并去背提取真实菜单栏原版图腾；
/// 在无录屏权限或暂无快照时优雅回退为应用图标，确保收纳框永不空白。
public final class MenuBarGlyphStore {
    public struct CachedGlyph {
        public let image: NSImage
        public let preferredSlotWidth: CGFloat
        public let isCapturedFromMenuBar: Bool
    }

    private let logger = Logger(subsystem: "com.psst.menubar", category: "GlyphStore")
    private let cacheDirectory: URL
    private let lock = NSLock()
    private var memoryCache: [String: CachedGlyph] = [:]
    private var lastStripCaptureTime: TimeInterval = 0

    public init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.cacheDirectory = base.appendingPathComponent("com.psst.menubar/glyphs", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    /// 是否有屏幕录制权限（仅用于高清菜单栏原版图腾提取，无权限时自动降级为应用图标）。
    public var hasScreenCapturePermission: Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// 读取指定应用的展示图标与推荐槽位宽度（优先菜单栏真图 -> 磁盘缓存 -> 应用图标兜底）。
    public func glyph(for bundleIdentifier: String) -> CachedGlyph {
        lock.lock()
        if let cached = memoryCache[bundleIdentifier] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        if let disk = loadFromDisk(bundleIdentifier: bundleIdentifier) {
            lock.lock()
            memoryCache[bundleIdentifier] = disk
            lock.unlock()
            return disk
        }

        return fallbackAppIcon(for: bundleIdentifier)
    }

    /// 从当前可见的菜单栏截取并批量提取各常显第三方图标（低频按需调用，不轮询）。
    public func captureVisibleItems(_ items: [MenuBarItemSnapshot], force: Bool = false, completion: (([String: CGFloat]) -> Void)? = nil) {
        guard hasScreenCapturePermission else {
            completion?([:])
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if !force && now - lastStripCaptureTime < 0.8 {
            completion?([:])
            return
        }
        lastStripCaptureTime = now

        guard #available(macOS 14.0, *) else {
            completion?([:])
            return
        }

        let displays = DisplayGeometry.currentDisplays()
        guard let primary = displays.first else {
            completion?([:])
            return
        }

        let stripRect = primary.cgMenuBarBand
        let candidates = items.filter { item in
            guard let bid = item.bundleIdentifier,
                  !PartitionResolver.systemOwners.contains(bid),
                  !item.isUnreadable,
                  item.frame.width >= 6 else { return false }
            return !item.frame.intersection(stripRect).isNull
        }
        guard !candidates.isEmpty else {
            completion?([:])
            return
        }

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            var updatedWidths: [String: CGFloat] = [:]
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                let ownPID = ProcessInfo.processInfo.processIdentifier
                guard let display = content.displays.first else {
                    DispatchQueue.main.async { completion?([:]) }
                    return
                }
                let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownPID }
                let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
                let scale = CGFloat(filter.pointPixelScale)
                let cfg = SCStreamConfiguration()
                cfg.sourceRect = stripRect
                cfg.width = max(1, Int((stripRect.width * scale).rounded()))
                cfg.height = max(1, Int((stripRect.height * scale).rounded()))
                cfg.showsCursor = false

                let stripImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)

                for item in candidates {
                    guard let bid = item.bundleIdentifier,
                          let crop = GlyphCutoutProcessor.pixelCropRect(itemCGFrame: item.frame, stripCGFrame: stripRect, scale: scale),
                          let tile = stripImage.cropping(to: crop),
                          let processed = GlyphCutoutProcessor.extractGlyph(from: tile, scale: scale) else {
                        continue
                    }

                    let pointSize = NSSize(
                        width: CGFloat(processed.cgImage.width) / max(scale, 1),
                        height: CGFloat(processed.cgImage.height) / max(scale, 1)
                    )
                    let nsImage = NSImage(cgImage: processed.cgImage, size: pointSize)
                    nsImage.isTemplate = processed.isMonochromeTemplate

                    let slotWidth = max(30, min(processed.trimmedPointWidth + 14, 84))
                    let entry = CachedGlyph(image: nsImage, preferredSlotWidth: slotWidth, isCapturedFromMenuBar: true)

                    self.storeInMemory(entry, for: bid)

                    self.saveToDisk(cgImage: processed.cgImage, isTemplate: processed.isMonochromeTemplate, slotWidth: slotWidth, bundleIdentifier: bid)
                    updatedWidths[bid] = slotWidth
                }
            } catch {
                self.logger.debug("Menu bar glyph strip capture skipped: \(error.localizedDescription, privacy: .public)")
            }

            DispatchQueue.main.async {
                completion?(updatedWidths)
            }
        }
    }

    private func storeInMemory(_ entry: CachedGlyph, for bundleIdentifier: String) {
        lock.withLock {
            memoryCache[bundleIdentifier] = entry
        }
    }

    // MARK: - 磁盘持久化与兜底图标

    private struct DiskMeta: Codable {
        let isTemplate: Bool
        let slotWidth: CGFloat
    }

    private func fileStem(for bundleIdentifier: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in bundleIdentifier.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return String(format: "%016llx", hash)
    }

    private func saveToDisk(cgImage: CGImage, isTemplate: Bool, slotWidth: CGFloat, bundleIdentifier: String) {
        let stem = fileStem(for: bundleIdentifier)
        let pngURL = cacheDirectory.appendingPathComponent("\(stem).png")
        let metaURL = cacheDirectory.appendingPathComponent("\(stem).json")
        let rep = NSBitmapImageRep(cgImage: cgImage)
        if let pngData = rep.representation(using: .png, properties: [:]) {
            try? pngData.write(to: pngURL, options: .atomic)
        }
        if let metaData = try? JSONEncoder().encode(DiskMeta(isTemplate: isTemplate, slotWidth: slotWidth)) {
            try? metaData.write(to: metaURL, options: .atomic)
        }
    }

    private func loadFromDisk(bundleIdentifier: String) -> CachedGlyph? {
        let stem = fileStem(for: bundleIdentifier)
        let pngURL = cacheDirectory.appendingPathComponent("\(stem).png")
        let metaURL = cacheDirectory.appendingPathComponent("\(stem).json")
        guard let metaData = try? Data(contentsOf: metaURL),
              let meta = try? JSONDecoder().decode(DiskMeta.self, from: metaData),
              let image = NSImage(contentsOf: pngURL) else {
            return nil
        }
        image.isTemplate = meta.isTemplate
        return CachedGlyph(image: image, preferredSlotWidth: meta.slotWidth, isCapturedFromMenuBar: true)
    }

    private func fallbackAppIcon(for bundleIdentifier: String) -> CachedGlyph {
        let icon: NSImage
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first,
           let appIcon = app.icon {
            icon = appIcon
        } else if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            icon = NSWorkspace.shared.icon(forFile: appURL.path)
        } else {
            icon = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: bundleIdentifier) ?? NSImage()
            icon.isTemplate = true
        }
        let sized = (icon.copy() as? NSImage) ?? icon
        sized.size = NSSize(width: 18, height: 18)
        return CachedGlyph(image: sized, preferredSlotWidth: 32, isCapturedFromMenuBar: false)
    }
}
