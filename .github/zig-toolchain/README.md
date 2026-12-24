# Releasing the WLJS Zig toolchain

Run **Build Zig C toolchain** from GitHub Actions on the release commit. It packages each supported architecture, installs the resulting package on a matching runner, and compiles and runs a C11 program. A successful run stages all five installers in a draft release named `zig-toolchain-<version>`. Publish the draft with **Set as the latest release** unchecked so notebook update checks continue to find notebook releases.

## Signing setup

- **Windows** uses the existing SignPath project `wolfram-js-frontend`, policy `release-signing` and secret `SIGNPATH_API_TOKEN`. Add an artifact configuration with slug `zig-installer` using [signpath.xml](signpath.xml). If the project restricts signing to specific workflows, allow `.github/workflows/zig-toolchain.yml`. SignPath signs the Inno Setup executable containing the verified upstream Zig distribution.
- **macOS** uses the notebook workflow's Developer ID Application certificate, keychain password and Apple notarization credentials. Add `INSTALLER_CERTIFICATE_BASE64` (base64-encoded Developer ID Installer PKCS#12 including its private key) and `INSTALLER_CERTIFICATE_PASSWORD` for the same team.
- **Linux** uses a self-extracting installer and GitHub's signed build provenance. Verification and installation commands are in the [release notes](release-notes.md).

## Updating Zig

Set `ZIG_VERSION` in the [WXFC packager](../../modules/wljs-c-support/Packages/WXFC/scripts/package_release.py) and add a corresponding `<version>.json` here with the five SHA-256 values from the [upstream release index](https://ziglang.org/download/index.json). The staging script checks the index against these pinned values and verifies the downloaded archive before unpacking it.

To stage a single distribution locally with Python 3.12 or newer, run `python3 .github/zig-toolchain/stage.py MacOSX-ARM64 /tmp/wljs-zig-stage` from the repository root.
