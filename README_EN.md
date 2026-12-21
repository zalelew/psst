<p align="center">
  <a href="./README.md">简体中文</a> · <strong>English</strong>
</p>

<p align="center">
  <img src="./Resources/PsstV2Assets/Assets.xcassets/AppIcon.appiconset/AppIcon-128@2x.png" width="96" height="96" alt="Psst! app icon">
</p>

<h1 align="center">Psst!</h1>

<p align="center">
  <strong>Psst! "Shh." Keep your Mac menu bar quiet, without a wall of icons.</strong><br>
  Let the little cat tuck rarely used menu bar icons out of sight. Click the paw whenever you need them.
</p>

<p align="center">
  <a href="https://github.com/zalelew/psst/releases/latest/download/Psst.zip"><strong>Download for macOS (Psst.zip)</strong></a> ·
  <a href="https://github.com/zalelew/psst/releases/latest">Latest Release</a> ·
  <a href="./LICENSE">MIT License</a>
</p>

<p align="center">
  <sub>macOS 13+ (native container hiding on macOS 27+) · Apple Silicon (<code>arm64</code>) · Local-only · Ad-hoc signed (not notarized)</sub>
</p>

---

## 🐾 How It Works

<p align="center">
  <img src="./docs/assets/hero-showcase.png" width="880" alt="Psst! menu bar workflow showing a crowded macOS menu bar before stowing, a clean bar with only the paw icon after stowing 6 apps, and the frosted floating tray right below the menu bar">
</p>

- **Tuck icons away in seconds.** Right-click the cat paw and open **Quick Stow Apps (No Permission)** to hide running menu bar apps right away. Once you grant interactive access, you can also hold `⌘` and drag any top-bar icon straight onto the paw.
- **Click the paw whenever you need them.** Left-click Psst! to open a frosted tray anchored right below the menu bar. Left- and right-clicks open each app's real menu or popover without shifting regular app windows around. The tray stays open while you browse submenus and closes on its own when your cursor leaves.
- **Reorder or restore anytime.** Hold `⌘` inside the tray to drag icons into a new order, or drag one upward to put it back on the top bar. Quit Psst! and macOS restores every hidden icon immediately, even after an unexpected crash.

---

## 🛡️ Hide the macOS 27.3 Blue “System & App Protection Override” Menu Bar Icon

After updating to macOS 27.3, running everyday window managers, clipboard tools, launchers, or input utilities pins a bright **blue “System & App Protection Override” indicator pill** to the menu bar (a dark rounded capsule with a blue stacked-layers cursor icon and an active app counter). Apple offers no switch in System Settings to turn it off, beta Terminal workarounds no longer work in release builds, and turning off Live Activities still leaves behind a static white icon (`AXVisualSupportAgent`).

<p align="center">
  <img src="./docs/assets/protection-override-en.png" width="880" alt="Official macOS 27.3 blue System & App Protection Override menu bar indicator pill compared with a clean menu bar when Psst! container hiding is active">
</p>

Psst! keeps your top bar calm without system hacks.

- **Zero permissions to start, so Psst! never triggers it.** Quick Stow works out of the box without requesting System & App Protection Override permission. If you later turn on interactive access for `⌘`-drag and in-tray clicks, macOS 27.3+ lets you grant **only the specific menu bar apps you need** instead of full-Mac access.
- **The blue Live Activity pill disappears while stowing is active.** When other utilities trigger the blue System & App Protection Override pill on macOS 27.3, stowing any menu bar app with Psst! activates native container hiding and suppresses that blue Live Activity pill from the top bar. No Terminal commands, no disabling SIP, and no revoking permissions from the utilities you rely on. Quit Psst! anytime and macOS restores everything right back.

---

## 📦 Download & Install

Grab the latest stable build directly via [Download Psst.zip](https://github.com/zalelew/psst/releases/latest/download/Psst.zip) (Apple Silicon `arm64` only; avoid *Source code*). Release notes and SHA-256 checksums live on the [Latest Release page](https://github.com/zalelew/psst/releases/latest).

1. Unzip `Psst.zip` and drag **`Psst!.app`** into **`/Applications`**. On macOS 27+, menu bar hiding only works for apps placed inside `/Applications`.
2. Open **`Psst!.app`**. A small cat paw appears in the menu bar with no Dock icon and no main window.
3. If macOS warns that the developer cannot be verified, check that `Psst.zip` came from `https://github.com/zalelew/psst/releases` and matches the SHA-256 on the release page. Then follow [Apple's guide for opening an unverified app](https://support.apple.com/en-us/102445) via **System Settings → Privacy & Security → Open Anyway**. Stop right away if macOS flags the file as damaged or a checksum fails. Do not disable Gatekeeper or strip quarantine flags.
4. Right-click the paw → **Quick Stow Apps (No Permission)** and check any running menu bar app. It vanishes from the top bar right away and shows up when you click the paw.

### Permissions (All Optional)

| Permission | What It Unlocks | If You Skip It |
|---|---|---|
| **None (default)** | Quick-stow and restore apps from the menu or empty tray `+`, open the tray, `⌘` reorder, drag out to restore, keep order across restarts. | Everything here works right away. |
| **Accessibility / System & App Protection Override** | `⌘`-dragging external top-bar icons onto Psst! and native left/right clicks inside the tray. On macOS 27.3+, choose either **only specific menu bar apps** or **full access** using the floating guide below System Settings. | Clicking a stowed item briefly reveals that single icon on the top bar so you can click it, then tucks it back. |
| **Screen Recording (optional)** | Captures each app's monochrome menu bar icon and live status text for display inside the tray. | Psst! shows the app's regular application icon instead. |

> Prebuilt downloads are ad-hoc signed without a paid Apple Developer ID certificate or notarization. After updating to a new version, if `⌘`-drag stops responding, toggle Psst! off and back on under **System Settings → Privacy & Security → Accessibility (or System & App Protection Override)**.

### Updates, Uninstall & Scope

- **In-app updates.** Right-click Psst! and pick **Check for Updates…** or enable **Automatically Check for Updates**. Updates run through Sparkle 2 and verify EdDSA signatures and the signed release feed before installing. Note that EdDSA signatures verify future updates from this project; they do not replace Apple Developer ID notarization for first-time downloads.
- **Uninstall cleanly.** Right-click Psst! → **Quit Psst!** so every hidden icon returns right away, then move `/Applications/Psst!.app` to the Trash. To clear saved preferences too, run `defaults delete com.psst.menubar`.
- **Current scope.** Organization is manual (drag or check), without rule-based auto-grouping. Prebuilt archives target Apple Silicon (`arm64`); Intel Macs can build from source below. While native container hiding is active on macOS 27.3, macOS also hides Control Center Live Activities, Focus Modes, AirDrop, and Now Playing items; **Fast User Switching** is preserved automatically by Psst!. On macOS 13 through 26, Psst! falls back to a classic menu bar spacer.

---

<details>
<summary><strong>🛠️ Build from Source & Developers (Intel Macs or Custom Builds)</strong></summary>

Requires macOS 13+ with Xcode or Xcode Command Line Tools (`swift`, `iconutil`, `codesign`, `rsync`). Works on `main` and release tags `v*`.

```bash
git clone https://github.com/zalelew/psst.git
cd psst

# Run all 19 unit test suites
./scripts/run_tests.sh

# Build a Release bundle with Sparkle and notices into ./build/Psst!.app
./scripts/build_app.sh
```

Core logic lives under `Sources/PsstCore/` (visibility engine, drag tracker, floating tray, dual-path permission guide, About window, and Sparkle updater), with version numbers and public keys centralized in `version.env`.

If you fork and ship your own builds with automatic updates enabled, replace `PSST_BUNDLE_ID`, `PSST_FEED_URL`, and `PSST_PUBLIC_ED_KEY` in `version.env` with your own app identity and EdDSA key pair so your users do not update back to upstream releases. See [CONTRIBUTING.md](./CONTRIBUTING.md) for pull requests and [SECURITY.md](./SECURITY.md) for private security reports.

</details>

---

## 📄 License & Feedback

Psst! is open source under the [MIT License](./LICENSE). Third-party notices (including Sparkle) live in [NOTICE](./NOTICE) and inside the app bundle under **About Psst! → Licenses & Notices**.

> Include the original copyright and permission notices in all copies or substantial portions of the software. Bundling the full MIT license is a simple way to do this. A link back to the original repository is appreciated.

If a stowed menu bar app does not respond to clicks as expected, please [open an issue](https://github.com/zalelew/psst/issues/new/choose) with your macOS version, Psst! version and build, and the app name.
