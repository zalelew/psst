# Changelog

All notable changes to **Psst!** are documented in this file and mirrored on [GitHub Releases](https://github.com/zalelew/psst/releases).

## [1.4.1] - 2026-12-19

First published GitHub Release (`Build 7`) with signed Sparkle 2 appcast verification and Simplified Chinese default repository homepage.

### Changed
- Set Simplified Chinese (`README.md`) as the default repository homepage with English (`README_EN.md`) cross-link and localized visual showcase.
- Verified end-to-end automated release pipeline (`Psst.zip` + signed `appcast.xml` with channel-level `sparkle:bundleIdentifier` and draft asset digest checks).

## [1.4.0] - 2026-12-19

First public open-source release under the MIT License.

### Added
- **Container-style menu bar organization**: Drag menu bar icons with `⌘` onto the Psst! icon (or pick them zero-permission via **Quick Stow Apps**) to tuck them into a floating frosted tray right below the menu bar.
- **Adaptive floating tray**: Automatically resizes to fit stored icons, clamps to screen edges and notches, supports multi-display setups and horizontal overflow scrolling, and allows `⌘` drag-to-reorder and drag-out restoration.
- **Dual-path authorization guidance**: Clear non-activating floating guidance below System Settings explaining both per-app menu bar access and full access modes, while keeping zero-permission quick stowing always available.
- **Native interaction & anti-false-collapse**: Supports native left/right-click menus and popovers without relocating third-party app windows, backed by five-layer interaction guards and configurable auto-collapse delay.
- **Anti-accidental-hiding & Fast User Switching companion (macOS 27+)**: Scans full running process bundles (including background helpers and system extras) so only explicitly stowed apps are hidden, and preserves Fast User Switching when active in Control Center.
- **About Psst! window**: Displays app icon, version/build info, developer credit (`Zale`), copyright notice, direct GitHub repository link, and offline-readable `LICENSE` & `NOTICE` documents bundled inside the app.
- **Signed in-app updates**: Integrated Sparkle 2.11.0 with EdDSA archive verification, signed appcast feeds (`SURequireSignedFeed`), bundle identifier enforcement, manual **Check for Updates…**, and toggleable automatic checks.
