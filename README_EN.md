<p align="center">
  <a href="./README.md">简体中文</a> · <strong>English</strong>
</p>

<p align="center">
  <img src="./Resources/PsstV2Assets/Assets.xcassets/AppIcon.appiconset/AppIcon-128@2x.png" width="96" height="96" alt="Psst! app icon">
</p>

<h1 align="center">Psst!</h1>

<p align="center">
  Hide rarely used Mac menu bar icons in a compact frosted tray and bring them back with one click.
</p>

<p align="center">
  <a href="https://github.com/zalelew/psst/releases/latest/download/Psst.zip"><strong>Download for macOS (Psst.zip)</strong></a> ·
  <a href="https://github.com/zalelew/psst/releases/latest">Latest Release</a> ·
  <a href="#build-from-source">Build from Source</a> ·
  <a href="./LICENSE">MIT License</a>
</p>

<p align="center">
  <sub>macOS 13+ (native container engine on macOS 27+) · Apple Silicon (<code>arm64</code>) · Ad-hoc signed (not notarized) · Local-only</sub>
</p>

---

## See It in Action

<p align="center">
  <img src="./docs/assets/hero-showcase.png" width="880" alt="Psst! menu bar workflow showing a cluttered macOS menu bar before stowing, a quiet menu bar with only the Psst! paw icon after stowing 6 apps, and the adaptive frosted glass tray expanded right below the menu bar">
</p>

1. **Before**: Everyday utilities crowd the top-right menu bar and compete for space next to the notch.
2. **Stowed**: Only the apps you explicitly stow disappear behind the fixed-width Psst! paw icon; system items and other running utilities remain untouched.
3. **One Click to Reveal**: Click Psst! to open an adaptive frosted tray right below the menu bar. Left- and right-click items to open their original menus and popovers, hold `⌘` to reorder or drag items back out, and move away to auto-collapse.

---

## Why Psst!

- **Container-style stowing without breaking native behavior**
  Instead of shifting third-party app windows across your screen, Psst! opens a compact floating tray anchored below the menu bar and routes native clicks cleanly. A five-layer interaction guard keeps the tray open while you navigate submenus or popovers.
- **Zero permissions to start, flexible authorization when you want more**
  Out of the box, right-click Psst! → **Quick Stow Apps** (or click `+` in the empty tray) to hide, restore, and reorder menu bar apps with zero system privacy permissions. When you want `⌘`-drag stowing and direct in-tray clicks, Psst! lets you choose either **per-app menu bar access** (macOS 27.3+) or **full access** with step-by-step guidance right below System Settings.
- **Selective hiding with instant crash-safe recovery**
  Psst! collects the full running process tree (including background helpers and system extras) so only apps you explicitly stow are hidden, and automatically preserves macOS **Fast User Switching** while restrictions are active. On macOS 27+, visibility assertions are bound to the process XPC lifecycle—even after `kill -9`, macOS restores every menu bar icon immediately.

### Current Scope & Limitations

- **Manual organization only**: Psst! stows apps you drag in or check in **Quick Stow Apps**; rule-based automatic grouping is not implemented.
- **Apple Silicon builds**: Official prebuilt releases target `arm64` (Apple Silicon). Intel Macs can build locally from source.
- **Signing status**: Official releases are **ad-hoc signed** and **not Apple notarized** (no paid Developer ID certificate yet).
- **macOS 27.3 Control Center policy**: While native visibility restriction is active on macOS 27.3, macOS suppresses Control Center's `FocusModes`, `AirDrop`, and `NowPlaying` status items. `UserSwitcher` (Fast User Switching) is automatically preserved by Psst!.
- **macOS 13–26 compatibility**: Uses a dynamic menu bar spacer fallback instead of the macOS 27+ native container visibility engine.

---

## Install & First Success

- **Direct download (latest stable)**: [Download Psst.zip](https://github.com/zalelew/psst/releases/latest/download/Psst.zip) (`arm64` Apple Silicon; do not pick *Source code*)
- **Release notes & SHA-256 checksums**: [View Latest Release](https://github.com/zalelew/psst/releases/latest)

### Prerequisites

| Requirement | Details |
|---|---|
| Operating system | macOS 13.0+ (macOS 27+ recommended for the native container engine) |
| Architecture | Apple Silicon (`arm64`) for prebuilt archives |
| Code signing | Ad-hoc signed, **not** Developer ID signed or notarized |
| Network / Telemetry | None. Only connects to GitHub Releases when you check for updates |

### Installing a Release Build

1. Download **`Psst.zip`** directly via the [latest download link](https://github.com/zalelew/psst/releases/latest/download/Psst.zip) (or from the Assets section of the [Latest Release](https://github.com/zalelew/psst/releases/latest); do not download *Source code*).
2. Unzip `Psst.zip` and move **`Psst!.app`** into **`/Applications`**.
   - On macOS 27+, `MenuBarAgent` tracks menu bar policies by bundle identifier only for apps located inside `/Applications`.
3. Launch **`Psst!.app`**. A small paw icon appears in the menu bar (no Dock icon or main window is created).
4. **If macOS warns that the developer cannot be verified**:
   - First verify that you downloaded `Psst.zip` from `https://github.com/zalelew/psst/releases` and check its SHA-256 against the release notes.
   - Follow [Apple's guidance for opening an unverified app](https://support.apple.com/en-us/102445): after attempting to open it, go to **System Settings → Privacy & Security** and click **Open Anyway**.
   - Stop immediately if macOS reports the app as damaged, malicious, or if checksum verification fails. Do not disable Gatekeeper or strip quarantine attributes.
5. **First stowing test**: Right-click the Psst! paw icon → **Quick Stow Apps (No Permission)** → check any running menu bar app. It hides immediately from the top bar and appears when you click the Psst! icon.

### Permissions & Privacy

| Permission | Purpose | If Denied / Skipped |
|---|---|---|
| **None (default)** | Quick-stow/restore running apps from the menu, open tray, `⌘` reorder, drag out to restore, persist order across restarts. | Everything above works immediately. |
| **Accessibility / System & App Protection Override** | Enables `⌘`-dragging external menu bar icons onto Psst! and forwarding native left/right clicks from inside the tray. On macOS 27.3+, you may choose either **only specific menu bar apps** or **full access**. | Clicking a stowed item temporarily reveals that single icon on the top bar so you can click it directly. |
| **Screen Recording (optional)** | Captures crisp monochrome menu bar glyphs (including live status text) for display inside the tray. | Psst! cleanly displays each app's standard application icon instead. |

> **Updating ad-hoc builds**: Because prebuilt releases are ad-hoc signed, each update changes the binary hash. macOS may require toggling Psst! off and back on in **System Settings → Privacy & Security → Accessibility / System & App Protection Override** after updating.

### In-App Updates & Uninstalling

- **Signed in-app updates**: Right-click Psst! → **Check for Updates…** or toggle **Automatically Check for Updates**. Updates use Sparkle 2 with EdDSA archive verification (`SUVerifyUpdateBeforeExtraction`), signed appcast feeds (`SURequireSignedFeed`), and bundle identifier binding (`SURequireFeedBundleIdentifier`). Note that EdDSA signatures verify subsequent updates from this project; they do not replace Apple Developer ID notarization for first-time downloads.
- **Uninstall**: Right-click Psst! → **Quit Psst!** (all hidden icons restore immediately), drag `/Applications/Psst!.app` to the Trash, and optionally clear saved preferences:
  ```bash
  defaults delete com.psst.menubar
  ```

---

## Everyday Usage

### Stow Icons Without Opening the Tray
- **With authorization**: Hold **`⌘ (Command)`** and drag any third-party menu bar icon onto the Psst! paw icon. Psst! scales smoothly to `1.10×` without shifting neighboring icons; release to stow. Drag away to cancel.
- **Zero-permission**: Right-click Psst! → **Quick Stow Apps**, or click **`+`** in an empty tray and toggle any app.

### Open, Reorder & Restore From the Adaptive Tray
- **Reveal**: Left-click the Psst! paw icon (it mirrors left when expanded). The frosted tray auto-sizes to fit icons, avoids screen edges and notches, supports multiple displays, and scrolls horizontally when overflowing.
- **Interact**: Left- or right-click any stowed icon to trigger its native menu or popover. Regular app windows always open in their normal desktop position.
- **Reorder**: Hold **`⌘`** and drag icons horizontally inside the tray; neighbors smoothly make room and the new order persists across restarts.
- **Restore to top bar**: Hold **`⌘`** and drag an icon upward back to the menu bar (or outside the tray edge).

### Minimal Context Menu & About Window
Right-click (or `Control`-click) the Psst! icon to access:
- Authorization status & dual-path setup guide
- **Quick Stow Apps** submenu
- **Auto-Collapse** toggle & delay presets (`300ms`, `500ms` default, `1s`, `2s`, `3s`)
- **Launch at Login** (native `SMAppService.mainApp`)
- **Check for Updates…** & **Automatically Check for Updates**
- **About Psst!…** (version, build, copyright, GitHub link, and offline `LICENSE` & `NOTICE` viewer)
- **Quit Psst!**

---

## Build from Source

Requires macOS 13+ with Xcode or Xcode Command Line Tools (`swift`, `iconutil`, `codesign`, `rsync`). Commands below apply to `main` and release tags `v*`.

```bash
git clone https://github.com/zalelew/psst.git
cd psst

# Run all 19 unit test suites
./scripts/run_tests.sh

# Build a Release bundle into ./build/Psst!.app
./scripts/build_app.sh
```

### Key Entry Points

| Path | Responsibility |
|---|---|
| `Sources/Psst/main.swift` | `.accessory` app entry point and kernel single-instance lock |
| `Sources/PsstCore/Controller/PsstCoordinator.swift` | Main coordinator wiring tray, engine, drag tracker, menu, updater, and About window |
| `Sources/PsstCore/Engine/MacOS27VisibilityEngine.swift` | macOS 27+ selective visibility engine, process allowlist, and single-item reveal |
| `Sources/PsstCore/Engine/PermissionManager.swift` | Accessibility / protection override tier detection and dual-path floating guide |
| `Sources/PsstCore/UI/AdaptiveTrayPanel.swift` | Adaptive frosted tray geometry, `⌘` reorder, drag-out, and overflow scrolling |
| `Sources/PsstCore/UI/AboutWindowController.swift` | About window and offline `LICENSE` / `NOTICE` viewer |
| `Sources/PsstCore/Update/UpdateManager.swift` | Sparkle 2 signed update integration and version/build validation |
| `version.env` | Single source of truth for version, build number, Sparkle feed URL, and public EdDSA key |

> **Derivative distributions**: If you fork and distribute your own builds with automatic updates enabled, replace `PSST_BUNDLE_ID`, `PSST_FEED_URL`, and `PSST_PUBLIC_ED_KEY` in `version.env` with your own identity and EdDSA key pair so your builds do not update back to upstream releases.

See [CONTRIBUTING.md](./CONTRIBUTING.md) for pull request guidelines and [SECURITY.md](./SECURITY.md) for private security reporting.

---

## License, Attribution & Feedback

Psst! is released under the [MIT License](./LICENSE). Bundled third-party notices (including Sparkle) are documented in [NOTICE](./NOTICE) and embedded inside `Psst!.app/Contents/Resources/`.

> Include the original copyright and permission notices in all copies or substantial portions of the software. Bundling the full MIT license is a simple way to do this. A link back to the original repository is appreciated.

**Feedback**: If a stowed menu bar app does not respond to clicks as expected, please [open an issue](https://github.com/zalelew/psst/issues/new/choose) with your macOS version, Psst! version/build, the affected app name, and reproduction steps.
