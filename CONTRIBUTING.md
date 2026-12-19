# Contributing to Psst!

Thank you for considering contributing to **Psst!**

## Development Environment

- **OS**: macOS 13.0 or later (native visibility engine targets macOS 27+; macOS 13–26 uses the dynamic spacer fallback)
- **Toolchain**: Xcode Command Line Tools or Xcode with Swift 6.0+ (`swift`, `iconutil`, `codesign`, `rsync`)
- **Dependencies**: Managed via Swift Package Manager (`Sparkle 2.11.0`, locked in `Package.swift` / `Package.resolved`)

## Local Build and Test

Run commands from the repository root:

```bash
# Run the full unit test suite
./scripts/run_tests.sh

# Build a Release Psst!.app bundle into ./build/Psst!.app
./scripts/build_app.sh
```

> Note: On macOS 27+, move `build/Psst!.app` into `/Applications/Psst!.app` before running full desktop interaction tests, because `MenuBarAgent` tracks menu bar visibility policies for apps installed under `/Applications`.

## Scope and Design Principles

Please open an issue to discuss significant behavioral or architectural changes before submitting a pull request:

1. **Keep it minimal and native**: Avoid third-party UI frameworks, network telemetry, or unnecessary preference panes.
2. **Never relocate third-party app windows**: Do not write `AXPosition` onto standard windows belonging to other applications.
3. **Preserve crash safety**: Any visibility restriction change must guarantee automatic restoration if Psst! exits unexpectedly.
4. **No secret material or personal data**: Never commit signing keys, private certificates, personal screenshots, or local handoff notes.

## Pull Request Checklist

- Include the macOS version, chip architecture (`arm64` / `x86_64`), and authorization mode tested.
- Attach the output of `./scripts/run_tests.sh` showing all suites passing.
- For UI or interaction changes, include redacted before/after screenshots or a concise reproduction log.
- If creating a derivative distribution with automatic updates, replace the bundle identifier, Sparkle feed URL, and EdDSA public key with your own.
