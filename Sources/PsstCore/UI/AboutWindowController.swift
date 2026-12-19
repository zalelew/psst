import AppKit
import Foundation

/// 「关于 Psst!」元数据模型（从应用包 Info.plist 动态解析，带确定性兜底值以便单元测试）。
public struct AboutAppMetadata: Equatable, Sendable {
    public static let repositoryURLString = "https://github.com/zalelew/psst"
    public static let releasesURLString = "https://github.com/zalelew/psst/releases"

    public let appName: String
    public let shortVersion: String
    public let buildNumber: String
    public let tagline: String
    public let developer: String
    public let copyrightNotice: String
    public let licenseSummary: String
    public let repositoryURL: URL

    public init(
        appName: String,
        shortVersion: String,
        buildNumber: String,
        tagline: String,
        developer: String,
        copyrightNotice: String,
        licenseSummary: String,
        repositoryURL: URL
    ) {
        self.appName = appName
        self.shortVersion = shortVersion
        self.buildNumber = buildNumber
        self.tagline = tagline
        self.developer = developer
        self.copyrightNotice = copyrightNotice
        self.licenseSummary = licenseSummary
        self.repositoryURL = repositoryURL
    }

    public var formattedVersionLine: String {
        if buildNumber.isEmpty {
            return "v\(shortVersion)"
        }
        return "v\(shortVersion)  ·  Build \(buildNumber)"
    }

    public static func resolve(bundle: Bundle = .main) -> AboutAppMetadata {
        let info = bundle.infoDictionary ?? [:]
        let rawName = (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
        let appName = (rawName?.isEmpty == false && rawName != "PsstTestRunner") ? rawName! : "Psst!"
        let shortVersion = (info["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "1.4.0"
        let buildNumber = (info["CFBundleVersion"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "6"

        return AboutAppMetadata(
            appName: appName,
            shortVersion: shortVersion,
            buildNumber: buildNumber,
            tagline: "轻盈隐匿，一点即现的 macOS 菜单栏收纳工具",
            developer: "Zale (zalelew)",
            copyrightNotice: "Copyright © 2026 zalelew",
            licenseSummary: "MIT License · 再分发须保留原版权与许可声明",
            repositoryURL: URL(string: repositoryURLString)!
        )
    }
}

/// 从应用包资源目录加载完整开源许可与第三方声明文本（供「关于」窗口离线查阅）。
public enum LicenseDocumentLoader {
    public struct BundleDocuments: Equatable, Sendable {
        public let licenseText: String
        public let noticeText: String
        public let loadedFromBundle: Bool

        public var combinedDisplayText: String {
            """
            ======================================================================
            MIT LICENSE
            ======================================================================

            \(licenseText.trimmingCharacters(in: .whitespacesAndNewlines))


            ======================================================================
            NOTICE & THIRD-PARTY LICENSES
            ======================================================================

            \(noticeText.trimmingCharacters(in: .whitespacesAndNewlines))
            """
        }
    }

    public static func load(bundle: Bundle = .main) -> BundleDocuments {
        let licenseFromBundle = readResourceText(named: "LICENSE", in: bundle)
        let noticeFromBundle = readResourceText(named: "NOTICE", in: bundle)
        let hasBundleFiles = (licenseFromBundle != nil && noticeFromBundle != nil)
        return BundleDocuments(
            licenseText: licenseFromBundle ?? fallbackMITLicense,
            noticeText: noticeFromBundle ?? fallbackNotice,
            loadedFromBundle: hasBundleFiles
        )
    }

    private static func readResourceText(named name: String, in bundle: Bundle) -> String? {
        let candidates: [URL?] = [
            bundle.url(forResource: name, withExtension: nil),
            bundle.url(forResource: name, withExtension: "txt"),
            bundle.resourceURL?.appendingPathComponent(name)
        ]
        for url in candidates.compactMap({ $0 }) {
            if let text = try? String(contentsOf: url, encoding: .utf8),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
        }
        return nil
    }

    public static let fallbackMITLicense = """
    MIT License

    Copyright (c) 2026 zalelew

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.
    """

    public static let fallbackNotice = """
    Psst!
    Copyright (c) 2026 zalelew
    Source Repository: https://github.com/zalelew/psst

    This software is licensed under the MIT License. Please retain the original
    copyright and permission notices when redistributing copies or substantial
    portions of this software.

    Includes Sparkle (https://sparkle-project.org/) under the MIT License and
    its bundled third-party licenses (bsdiff, sais-lite, ed25519, SUSignatureVerifier).
    """
}

// MARK: - 弥散柔光质感「关于 Psst!」原生弹窗

/// 「关于 Psst!」独立弹窗控制器：
/// - 高明度中性基底 + 顶部大圆角暖橙柔光聚焦主卡（与透光琥珀猫爪图标一脉相承）；
/// - 展示应用图标、名称、版本与构建号、开发者（Zale）、版权声明、开源许可与 GitHub 主页跳转；
/// - 内置离线可查阅完整 MIT 许可与第三方声明窗口，并自适应 macOS 深浅色外观。
public final class AboutWindowController: NSObject, NSWindowDelegate {
    private let metadata: AboutAppMetadata
    private let documents: LicenseDocumentLoader.BundleDocuments
    private let urlOpener: (URL) -> Void

    private var window: NSWindow?
    private var licenseWindow: NSWindow?

    public var isVisible: Bool {
        window?.isVisible == true
    }

    public init(
        metadata: AboutAppMetadata = .resolve(),
        documents: LicenseDocumentLoader.BundleDocuments = LicenseDocumentLoader.load(),
        urlOpener: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        self.metadata = metadata
        self.documents = documents
        self.urlOpener = urlOpener
        super.init()
    }

    public func show() {
        let win = ensureWindow()
        win.center()
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    public func close() {
        licenseWindow?.close()
        window?.close()
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window {
            return existing
        }

        let width: CGFloat = 392
        let height: CGFloat = 446
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "关于 \(metadata.appName)"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.standardWindowButton(.miniaturizeButton)?.isHidden = true
        win.standardWindowButton(.zoomButton)?.isHidden = true
        win.level = .floating
        win.delegate = self

        let root = AboutCanvasView(
            frame: NSRect(x: 0, y: 0, width: width, height: height),
            metadata: metadata,
            appIcon: resolveAppIcon(),
            onOpenGitHub: { [weak self] in
                guard let self else { return }
                self.urlOpener(self.metadata.repositoryURL)
            },
            onOpenLicense: { [weak self] in
                self?.presentLicenseWindow()
            }
        )
        win.contentView = root
        self.window = win
        return win
    }

    private func resolveAppIcon() -> NSImage {
        if let icnsURL = Bundle.main.url(forResource: "Psst", withExtension: "icns"),
           let image = NSImage(contentsOf: icnsURL) {
            return image
        }
        if let icon = NSApp.applicationIconImage, icon.size.width > 0 {
            return icon
        }
        return StatusBarGlyphs.collapsedPawImage()
    }

    private func presentLicenseWindow() {
        if let existing = licenseWindow {
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 420),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "\(metadata.appName) · 开源许可与第三方声明"
        win.minSize = NSSize(width: 420, height: 300)
        win.isReleasedWhenClosed = false
        win.level = .floating

        let scroll = NSScrollView(frame: win.contentView?.bounds ?? .zero)
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder

        let textView = NSTextView(frame: scroll.bounds)
        textView.autoresizingMask = [.width]
        textView.isEditable = false
        textView.isSelectable = true
        textView.textContainerInset = NSSize(width: 20, height: 18)
        textView.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        textView.textColor = .labelColor
        textView.backgroundColor = .textBackgroundColor
        textView.string = documents.combinedDisplayText

        scroll.documentView = textView
        win.contentView = scroll
        win.center()
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        self.licenseWindow = win
    }

    public func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === window {
            licenseWindow?.close()
        }
    }
}

// MARK: - 视觉视图组件（高明度中性基底 + 单焦点暖橙弥散柔光卡）

private final class AboutCanvasView: NSView {
    private let metadata: AboutAppMetadata
    private let onOpenGitHub: () -> Void
    private let onOpenLicense: () -> Void

    private let heroCard: WarmDiffusedHeroCard
    private let metaCard: NeutralSurfaceCard
    private let primaryButton: RoundedActionButton
    private let secondaryButton: RoundedActionButton
    private let footerLinkLabel: NSTextField

    init(
        frame frameRect: NSRect,
        metadata: AboutAppMetadata,
        appIcon: NSImage,
        onOpenGitHub: @escaping () -> Void,
        onOpenLicense: @escaping () -> Void
    ) {
        self.metadata = metadata
        self.onOpenGitHub = onOpenGitHub
        self.onOpenLicense = onOpenLicense
        self.heroCard = WarmDiffusedHeroCard(metadata: metadata, appIcon: appIcon)
        self.metaCard = NeutralSurfaceCard(metadata: metadata)
        self.primaryButton = RoundedActionButton(title: "访问 GitHub 项目主页", style: .primary)
        self.secondaryButton = RoundedActionButton(title: "许可与声明", style: .secondary)
        self.footerLinkLabel = NSTextField(labelWithString: "github.com/zalelew/psst")
        super.init(frame: frameRect)

        wantsLayer = true
        setupLayout()
        applyTheme()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupLayout() {
        heroCard.translatesAutoresizingMaskIntoConstraints = false
        metaCard.translatesAutoresizingMaskIntoConstraints = false

        primaryButton.target = self
        primaryButton.action = #selector(handleOpenGitHub)
        secondaryButton.target = self
        secondaryButton.action = #selector(handleOpenLicense)

        let actionsStack = NSStackView(views: [primaryButton, secondaryButton])
        actionsStack.orientation = .horizontal
        actionsStack.distribution = .fill
        actionsStack.spacing = 10
        actionsStack.translatesAutoresizingMaskIntoConstraints = false

        footerLinkLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        footerLinkLabel.alignment = .center
        footerLinkLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(heroCard)
        addSubview(metaCard)
        addSubview(actionsStack)
        addSubview(footerLinkLabel)

        NSLayoutConstraint.activate([
            heroCard.topAnchor.constraint(equalTo: topAnchor, constant: 34),
            heroCard.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            heroCard.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            heroCard.heightAnchor.constraint(equalToConstant: 200),

            metaCard.topAnchor.constraint(equalTo: heroCard.bottomAnchor, constant: 12),
            metaCard.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            metaCard.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),

            actionsStack.topAnchor.constraint(equalTo: metaCard.bottomAnchor, constant: 14),
            actionsStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            actionsStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            actionsStack.heightAnchor.constraint(equalToConstant: 38),

            primaryButton.heightAnchor.constraint(equalToConstant: 38),
            secondaryButton.heightAnchor.constraint(equalToConstant: 38),
            primaryButton.widthAnchor.constraint(equalTo: actionsStack.widthAnchor, multiplier: 0.58),
            secondaryButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 112),

            footerLinkLabel.topAnchor.constraint(equalTo: actionsStack.bottomAnchor, constant: 10),
            footerLinkLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            footerLinkLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -12)
        ])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    private func applyTheme() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = isDark
            ? NSColor(calibratedWhite: 0.11, alpha: 1.0).cgColor
            : NSColor(calibratedRed: 0.968, green: 0.968, blue: 0.961, alpha: 1.0).cgColor
        footerLinkLabel.textColor = isDark
            ? NSColor(calibratedWhite: 0.56, alpha: 1.0)
            : NSColor(calibratedWhite: 0.55, alpha: 1.0)
        heroCard.applyTheme(isDark: isDark)
        metaCard.applyTheme(isDark: isDark)
        primaryButton.applyTheme(isDark: isDark)
        secondaryButton.applyTheme(isDark: isDark)
    }

    @objc private func handleOpenGitHub() {
        onOpenGitHub()
    }

    @objc private func handleOpenLicense() {
        onOpenLicense()
    }
}

/// 顶部单一彩色视觉焦点卡片：暖白表面承载克制的暖橙弥散光场，与透光琥珀猫爪图标一致。
private final class WarmDiffusedHeroCard: NSView {
    private let nameLabel: NSTextField
    private let versionLabel: NSTextField
    private let taglineLabel: NSTextField
    private let statusDot = NSView()
    private var isDarkTheme = false

    init(metadata: AboutAppMetadata, appIcon: NSImage) {
        self.nameLabel = NSTextField(labelWithString: metadata.appName)
        self.versionLabel = NSTextField(labelWithString: metadata.formattedVersionLine)
        self.taglineLabel = NSTextField(wrappingLabelWithString: metadata.tagline)
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 18
        layer?.masksToBounds = true

        let iconView = NSImageView(image: appIcon)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = NSFont.systemFont(ofSize: 22, weight: .medium)
        nameLabel.alignment = .center
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 3
        statusDot.layer?.backgroundColor = NSColor(calibratedRed: 0.99, green: 0.44, blue: 0.12, alpha: 0.92).cgColor
        statusDot.translatesAutoresizingMaskIntoConstraints = false

        versionLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        versionLabel.translatesAutoresizingMaskIntoConstraints = false

        let versionRow = NSStackView(views: [statusDot, versionLabel])
        versionRow.orientation = .horizontal
        versionRow.alignment = .centerY
        versionRow.spacing = 6
        versionRow.translatesAutoresizingMaskIntoConstraints = false

        taglineLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .regular)
        taglineLabel.alignment = .center
        taglineLabel.maximumNumberOfLines = 2
        taglineLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(nameLabel)
        addSubview(versionRow)
        addSubview(taglineLabel)

        NSLayoutConstraint.activate([
            iconView.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 74),
            iconView.heightAnchor.constraint(equalToConstant: 74),

            nameLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 8),
            nameLabel.centerXAnchor.constraint(equalTo: centerXAnchor),

            statusDot.widthAnchor.constraint(equalToConstant: 6),
            statusDot.heightAnchor.constraint(equalToConstant: 6),

            versionRow.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 5),
            versionRow.centerXAnchor.constraint(equalTo: centerXAnchor),

            taglineLabel.topAnchor.constraint(equalTo: versionRow.bottomAnchor, constant: 10),
            taglineLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            taglineLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme(isDark: Bool) {
        isDarkTheme = isDark
        nameLabel.textColor = isDark
            ? NSColor(calibratedWhite: 0.96, alpha: 1.0)
            : NSColor(calibratedWhite: 0.08, alpha: 1.0)
        versionLabel.textColor = isDark
            ? NSColor(calibratedWhite: 0.68, alpha: 1.0)
            : NSColor(calibratedWhite: 0.44, alpha: 1.0)
        taglineLabel.textColor = isDark
            ? NSColor(calibratedWhite: 0.78, alpha: 1.0)
            : NSColor(calibratedWhite: 0.34, alpha: 1.0)
        layer?.borderWidth = 0.5
        layer?.borderColor = isDark
            ? NSColor.white.withAlphaComponent(0.08).cgColor
            : NSColor.black.withAlphaComponent(0.05).cgColor
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // 1. 柔和哑光底面
        let baseColor = isDarkTheme
            ? NSColor(calibratedRed: 0.145, green: 0.145, blue: 0.155, alpha: 1.0)
            : NSColor(calibratedWhite: 1.0, alpha: 1.0)
        ctx.setFillColor(baseColor.cgColor)
        ctx.fill(bounds)

        // 2. 单色系暖橙弥散柔光（偏心自然漫反射，限制在主卡内部）
        let cs = CGColorSpaceCreateDeviceRGB()
        let glowColors: [CGColor] = isDarkTheme
            ? [
                NSColor(calibratedRed: 1.0, green: 0.42, blue: 0.12, alpha: 0.24).cgColor,
                NSColor(calibratedRed: 1.0, green: 0.60, blue: 0.24, alpha: 0.08).cgColor,
                NSColor(calibratedRed: 1.0, green: 0.60, blue: 0.24, alpha: 0.0).cgColor
            ]
            : [
                NSColor(calibratedRed: 1.0, green: 0.45, blue: 0.14, alpha: 0.20).cgColor,
                NSColor(calibratedRed: 1.0, green: 0.66, blue: 0.30, alpha: 0.09).cgColor,
                NSColor(calibratedRed: 1.0, green: 0.76, blue: 0.45, alpha: 0.0).cgColor
            ]
        let locations: [CGFloat] = [0.0, 0.48, 1.0]
        if let gradient = CGGradient(colorsSpace: cs, colors: glowColors as CFArray, locations: locations) {
            let center = CGPoint(x: bounds.midX - 22, y: bounds.maxY - 48)
            ctx.drawRadialGradient(
                gradient,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: max(bounds.width, bounds.height) * 0.66,
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
    }
}

/// 次级安静中性信息卡：承载开发者、版权声明与 MIT 开源许可摘要。
private final class NeutralSurfaceCard: NSView {
    private var keyLabels: [NSTextField] = []
    private var valueLabels: [NSTextField] = []
    private var dividers: [NSView] = []

    init(metadata: AboutAppMetadata) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 15
        layer?.masksToBounds = true

        let rows: [(String, String)] = [
            ("开发者", metadata.developer),
            ("版权声明", metadata.copyrightNotice),
            ("开源许可", metadata.licenseSummary)
        ]

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])

        for (index, row) in rows.enumerated() {
            let rowContainer = NSView()
            rowContainer.translatesAutoresizingMaskIntoConstraints = false

            let keyLbl = NSTextField(labelWithString: row.0)
            keyLbl.font = NSFont.systemFont(ofSize: 12, weight: .regular)
            keyLbl.translatesAutoresizingMaskIntoConstraints = false

            let valLbl = NSTextField(labelWithString: row.1)
            valLbl.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            valLbl.alignment = .right
            valLbl.lineBreakMode = .byTruncatingTail
            valLbl.translatesAutoresizingMaskIntoConstraints = false

            rowContainer.addSubview(keyLbl)
            rowContainer.addSubview(valLbl)
            NSLayoutConstraint.activate([
                rowContainer.heightAnchor.constraint(equalToConstant: 36),
                keyLbl.leadingAnchor.constraint(equalTo: rowContainer.leadingAnchor),
                keyLbl.centerYAnchor.constraint(equalTo: rowContainer.centerYAnchor),
                valLbl.leadingAnchor.constraint(greaterThanOrEqualTo: keyLbl.trailingAnchor, constant: 12),
                valLbl.trailingAnchor.constraint(equalTo: rowContainer.trailingAnchor),
                valLbl.centerYAnchor.constraint(equalTo: rowContainer.centerYAnchor)
            ])

            keyLabels.append(keyLbl)
            valueLabels.append(valLbl)
            stack.addArrangedSubview(rowContainer)
            rowContainer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            if index < rows.count - 1 {
                let line = NSView()
                line.wantsLayer = true
                line.translatesAutoresizingMaskIntoConstraints = false
                stack.addArrangedSubview(line)
                NSLayoutConstraint.activate([
                    line.heightAnchor.constraint(equalToConstant: 0.5),
                    line.widthAnchor.constraint(equalTo: stack.widthAnchor)
                ])
                dividers.append(line)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme(isDark: Bool) {
        layer?.backgroundColor = isDark
            ? NSColor(calibratedWhite: 0.15, alpha: 1.0).cgColor
            : NSColor(calibratedWhite: 1.0, alpha: 1.0).cgColor
        layer?.borderWidth = 0.5
        layer?.borderColor = isDark
            ? NSColor.white.withAlphaComponent(0.07).cgColor
            : NSColor.black.withAlphaComponent(0.045).cgColor
        let keyColor = isDark
            ? NSColor(calibratedWhite: 0.58, alpha: 1.0)
            : NSColor(calibratedWhite: 0.52, alpha: 1.0)
        let valColor = isDark
            ? NSColor(calibratedWhite: 0.90, alpha: 1.0)
            : NSColor(calibratedWhite: 0.14, alpha: 1.0)
        let divColor = isDark
            ? NSColor.white.withAlphaComponent(0.07).cgColor
            : NSColor.black.withAlphaComponent(0.05).cgColor
        for lbl in keyLabels { lbl.textColor = keyColor }
        for lbl in valueLabels { lbl.textColor = valColor }
        for d in dividers { d.layer?.backgroundColor = divColor }
    }
}

/// 柔和圆角操作按钮（自绘垂直居中标签，确保在 AppKit 无边框模式下饱满居中）。
private final class RoundedActionButton: NSControl {
    enum Style {
        case primary
        case secondary
    }

    private let buttonStyle: Style
    private let titleLabel: NSTextField
    private var isPressed = false {
        didSet { alphaValue = isPressed ? 0.78 : 1.0 }
    }

    init(title: String, style: Style) {
        self.buttonStyle = style
        self.titleLabel = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.alignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme(isDark: Bool) {
        switch buttonStyle {
        case .primary:
            let bg = isDark
                ? NSColor(calibratedWhite: 0.94, alpha: 1.0)
                : NSColor(calibratedWhite: 0.11, alpha: 1.0)
            let fg = isDark
                ? NSColor(calibratedWhite: 0.08, alpha: 1.0)
                : NSColor(calibratedWhite: 0.98, alpha: 1.0)
            layer?.backgroundColor = bg.cgColor
            layer?.borderWidth = 0
            titleLabel.textColor = fg
        case .secondary:
            let bg = isDark
                ? NSColor(calibratedWhite: 0.20, alpha: 1.0)
                : NSColor(calibratedRed: 0.933, green: 0.933, blue: 0.925, alpha: 1.0)
            let fg = isDark
                ? NSColor(calibratedWhite: 0.88, alpha: 1.0)
                : NSColor(calibratedWhite: 0.18, alpha: 1.0)
            layer?.backgroundColor = bg.cgColor
            layer?.borderWidth = 0.5
            layer?.borderColor = isDark
                ? NSColor.white.withAlphaComponent(0.08).cgColor
                : NSColor.black.withAlphaComponent(0.05).cgColor
            titleLabel.textColor = fg
        }
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        isPressed = false
        if bounds.contains(point), let action {
            sendAction(action, to: target)
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}
