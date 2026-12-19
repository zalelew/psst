import AppKit
import Foundation

/// Psst! 菜单栏极简单色模板图标生成器（透光跃步实心猫爪规范）：
/// - 全部使用 `isTemplate = true`，完美适配 macOS 深色/浅色模式、Liquid Glass 毛玻璃壁纸与系统选中反色；
/// - 优先加载应用包内打包的 `@1x / @2x` 原版光栅化模板图（`MenuCollapsed` / `MenuExpanded`）；
/// - 在无 `.app` 资源包环境（如命令行单元测试）下自动使用精确等价的 5 路径矢量贝塞尔模板兜底；
/// - 默认折叠态朝右（`MenuCollapsed`），展开态精确水平镜像朝左（`MenuExpanded`）。
public enum StatusBarGlyphs {
    public static let menuIconSize = NSSize(width: 18, height: 18)

    /// 默认折叠态单色模板猫爪（朝右）。
    public static func collapsedPawImage() -> NSImage {
        if let bundled = loadBundledTemplateImage(baseName: "MenuCollapsed") {
            return bundled
        }
        return renderVectorPawTemplate(mirroredLeft: false)
    }

    /// 展开态单色模板猫爪（精确水平镜像朝左）。
    public static func expandedPawImage() -> NSImage {
        if let bundled = loadBundledTemplateImage(baseName: "MenuExpanded") {
            return bundled
        }
        return renderVectorPawTemplate(mirroredLeft: true)
    }

    /// 向后兼容别名（传统分支/旧调用方使用）。
    public static func collapsedArrowImage() -> NSImage {
        collapsedPawImage()
    }

    /// 向后兼容别名（传统分支/旧调用方使用）。
    public static func expandedBoundaryArrowImage() -> NSImage {
        expandedPawImage()
    }

    /// 传统引擎展开态左侧微弱竖线分隔符。
    public static func boundaryDividerImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 8, height: 18), flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setLineCap(.round)
            ctx.setLineWidth(1.2)
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.42).cgColor)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 4.0, y: 3.5))
            ctx.addLine(to: CGPoint(x: 4.0, y: 14.5))
            ctx.strokePath()
            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: - 资源包多分辨率模板图加载

    private static func loadBundledTemplateImage(baseName: String) -> NSImage? {
        let bundle = Bundle.main
        let url1x = bundle.url(forResource: baseName, withExtension: "png")
        let url2x = bundle.url(forResource: "\(baseName)@2x", withExtension: "png")
        guard url1x != nil || url2x != nil else { return nil }

        let image = NSImage(size: menuIconSize)
        var loadedCount = 0

        if let u1 = url1x,
           let data = try? Data(contentsOf: u1),
           let rep = NSBitmapImageRep(data: data) {
            rep.size = menuIconSize
            image.addRepresentation(rep)
            loadedCount += 1
        }
        if let u2 = url2x,
           let data = try? Data(contentsOf: u2),
           let rep = NSBitmapImageRep(data: data) {
            rep.size = menuIconSize
            image.addRepresentation(rep)
            loadedCount += 1
        }

        guard loadedCount > 0 else { return nil }
        image.size = menuIconSize
        image.isTemplate = true
        return image
    }

    // MARK: - 精确矢量贝塞尔兜底（严格对齐 18x18 SVG 掌垫 + 四趾路径）

    private static func renderVectorPawTemplate(mirroredLeft: Bool) -> NSImage {
        let image = NSImage(size: menuIconSize, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            if mirroredLeft {
                ctx.translateBy(x: 18, y: 0)
                ctx.scaleBy(x: -1, y: 1)
            }
            ctx.setFillColor(NSColor.black.cgColor)
            for path in collapsedPawPaths() {
                ctx.addPath(path)
                ctx.fillPath()
            }
            ctx.restoreGState()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func collapsedPawPaths() -> [CGPath] {
        let palm = CGMutablePath()
        palm.move(to: CGPoint(x: 9.843, y: 9.487))
        palm.addCurve(to: CGPoint(x: 4.172, y: 14.170), control1: CGPoint(x: 10.150, y: 11.428), control2: CGPoint(x: 6.445, y: 15.073))
        palm.addCurve(to: CGPoint(x: 3.222, y: 12.357), control1: CGPoint(x: 2.914, y: 13.670), control2: CGPoint(x: 3.353, y: 12.954))
        palm.addCurve(to: CGPoint(x: 2.118, y: 10.692), control1: CGPoint(x: 3.090, y: 11.760), control2: CGPoint(x: 2.316, y: 11.944))
        palm.addCurve(to: CGPoint(x: 2.653, y: 8.768), control1: CGPoint(x: 1.919, y: 9.441), control2: CGPoint(x: 2.712, y: 9.376))
        palm.addCurve(to: CGPoint(x: 2.997, y: 6.750), control1: CGPoint(x: 2.594, y: 8.159), control2: CGPoint(x: 1.955, y: 7.614))
        palm.addCurve(to: CGPoint(x: 9.843, y: 9.487), control1: CGPoint(x: 4.880, y: 5.188), control2: CGPoint(x: 9.535, y: 7.545))
        palm.closeSubpath()

        let toe1 = CGMutablePath()
        toe1.move(to: CGPoint(x: 11.611, y: 2.715))
        toe1.addCurve(to: CGPoint(x: 11.025, y: 4.628), control1: CGPoint(x: 12.003, y: 3.296), control2: CGPoint(x: 11.742, y: 4.102))
        toe1.addCurve(to: CGPoint(x: 8.541, y: 4.785), control1: CGPoint(x: 10.220, y: 5.219), control2: CGPoint(x: 8.816, y: 5.192))
        toe1.addCurve(to: CGPoint(x: 9.617, y: 2.540), control1: CGPoint(x: 8.267, y: 4.378), control2: CGPoint(x: 8.767, y: 3.066))
        toe1.addCurve(to: CGPoint(x: 11.611, y: 2.715), control1: CGPoint(x: 10.373, y: 2.073), control2: CGPoint(x: 11.219, y: 2.133))
        toe1.closeSubpath()

        let toe2 = CGMutablePath()
        toe2.move(to: CGPoint(x: 16.507, y: 5.706))
        toe2.addCurve(to: CGPoint(x: 15.112, y: 7.422), control1: CGPoint(x: 16.693, y: 6.403), control2: CGPoint(x: 16.113, y: 7.110))
        toe2.addCurve(to: CGPoint(x: 12.287, y: 6.837), control1: CGPoint(x: 13.985, y: 7.772), control2: CGPoint(x: 12.414, y: 7.313))
        toe2.addCurve(to: CGPoint(x: 14.441, y: 4.918), control1: CGPoint(x: 12.159, y: 6.361), control2: CGPoint(x: 13.290, y: 5.178))
        toe2.addCurve(to: CGPoint(x: 16.507, y: 5.706), control1: CGPoint(x: 15.464, y: 4.688), control2: CGPoint(x: 16.320, y: 5.009))
        toe2.closeSubpath()

        let toe3 = CGMutablePath()
        toe3.move(to: CGPoint(x: 16.215, y: 10.648))
        toe3.addCurve(to: CGPoint(x: 14.351, y: 11.860), control1: CGPoint(x: 16.148, y: 11.408), control2: CGPoint(x: 15.327, y: 11.906))
        toe3.addCurve(to: CGPoint(x: 12.157, y: 10.293), control1: CGPoint(x: 13.252, y: 11.808), control2: CGPoint(x: 12.108, y: 10.852))
        toe3.addCurve(to: CGPoint(x: 14.589, y: 9.130), control1: CGPoint(x: 12.206, y: 9.733), control2: CGPoint(x: 13.499, y: 8.991))
        toe3.addCurve(to: CGPoint(x: 16.215, y: 10.648), control1: CGPoint(x: 15.559, y: 9.254), control2: CGPoint(x: 16.281, y: 9.888))
        toe3.closeSubpath()

        let toe4 = CGMutablePath()
        toe4.move(to: CGPoint(x: 12.445, y: 14.995))
        toe4.addCurve(to: CGPoint(x: 10.593, y: 15.467), control1: CGPoint(x: 12.176, y: 15.597), control2: CGPoint(x: 11.336, y: 15.763))
        toe4.addCurve(to: CGPoint(x: 9.401, y: 13.639), control1: CGPoint(x: 9.757, y: 15.134), control2: CGPoint(x: 9.193, y: 14.105))
        toe4.addCurve(to: CGPoint(x: 11.557, y: 13.302), control1: CGPoint(x: 9.608, y: 13.174), control2: CGPoint(x: 10.750, y: 12.904))
        toe4.addCurve(to: CGPoint(x: 12.445, y: 14.995), control1: CGPoint(x: 12.274, y: 13.657), control2: CGPoint(x: 12.713, y: 14.392))
        toe4.closeSubpath()

        return [palm, toe1, toe2, toe3, toe4]
    }
}

/// 展开状态下极简克制的收纳区域边界覆盖层。
/// 完全穿透鼠标（`ignoresMouseEvents = true`），绝不抢占前台焦点，不干扰任何原生点击或拖动。
public final class SectionBoundaryOverlay {
    private var panel: NSPanel?

    public init() {}

    deinit {
        hide()
    }

    /// 在展开态收纳区域绘制极轻盈的圆角细边视觉边界。
    public func show(rangeX: ClosedRange<CGFloat>, on display: DisplayGeometry) {
        let width = rangeX.upperBound - rangeX.lowerBound
        guard width >= 18 else {
            hide()
            return
        }

        let band = display.appKitMenuBarBand
        let insetY: CGFloat = 3
        let rect = CGRect(
            x: max(band.minX + 4, rangeX.lowerBound - 4),
            y: band.minY + insetY,
            width: min(band.width - 8, width + 6),
            height: max(16, band.height - insetY * 2)
        )

        let window = ensurePanel()
        window.setFrame(rect, display: true)
        if let view = window.contentView as? BoundaryBorderView {
            view.needsDisplay = true
        }
        window.alphaValue = 0
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            window.animator().alphaValue = 1
        }
    }

    public func hide() {
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel {
            return existing
        }
        let p = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        p.contentView = BoundaryBorderView(frame: .zero)
        panel = p
        return p
    }
}

private final class BoundaryBorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let strokeColor = isDark
            ? NSColor.white.withAlphaComponent(0.24)
            : NSColor.black.withAlphaComponent(0.18)
        let fillColor = isDark
            ? NSColor.white.withAlphaComponent(0.05)
            : NSColor.black.withAlphaComponent(0.035)

        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 5, yRadius: 5)
        fillColor.setFill()
        path.fill()
        strokeColor.setStroke()
        path.lineWidth = 1.0
        path.stroke()
    }
}
