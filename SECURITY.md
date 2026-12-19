# Security Policy

## Supported Versions

Security fixes are provided for the latest public release on `main`:

| Version | Supported |
|---|---|
| `1.4.x` (latest) | Yes |
| `< 1.4.0` | No |

## Reporting a Vulnerability

Please **do not** report security vulnerabilities through public GitHub Issues.

Instead, submit a private report through GitHub's Private Vulnerability Reporting for this repository:

- [Report a vulnerability privately](https://github.com/zalelew/psst/security/advisories/new)

## What to Include

To help reproduce and assess the issue quickly, please include:

1. Affected Psst! version and build number (visible in **About Psst!**).
2. macOS version and architecture (for example, macOS 27.2 on Apple Silicon).
3. Clear reproduction steps, affected component (such as update verification, accessibility handling, or menu bar engine), and potential security impact.
4. Any redacted logs or proof-of-concept details (please strip personal data and unrelated window titles).

## Scope Notes

- Psst! does not collect analytics, send telemetry, or embed GitHub credentials.
- In-app updates rely on Sparkle 2 with EdDSA archive verification (`SUVerifyUpdateBeforeExtraction`), signed appcast feeds (`SURequireSignedFeed`), and bundle identifier binding (`SURequireFeedBundleIdentifier`).
- Public releases currently use ad-hoc code signing (not Apple Developer ID signed or notarized); first-launch Gatekeeper warnings are a known distribution characteristic rather than a vulnerability.
