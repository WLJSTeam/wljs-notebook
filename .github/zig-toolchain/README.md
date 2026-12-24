# Releasing the WLJS Zig toolchain

Run **Build Zig C toolchain** from GitHub Actions on the release commit. It packages each supported architecture, installs the resulting package on a matching runner, and compiles and runs a C11 program. For a new version, a successful run stages all five installers in a draft release named `zig-toolchain-<version>`. Publish the draft with **Set as the latest release** unchecked so notebook update checks continue to find notebook releases.

To replace an already published, mutable toolchain release for the same Zig version, select **Overwrite published release** when starting the workflow. It uploads all five new installers before switching the downloads, refreshes the title and notes, and retires the previous installer filenames. The published tag stays on its original commit. The new build attestations identify the replacement binaries' source commit.

## Signing setup

- **Windows** uses the existing SignPath project `wolfram-js-frontend`, policy `release-signing` and secret `SIGNPATH_API_TOKEN`. Add an artifact configuration with slug `zig-installer` using [signpath.xml](signpath.xml). If the project restricts signing to specific workflows, allow `.github/workflows/zig-toolchain.yml`. The signing request keeps the configured WLJS installer filename and product metadata. The workflow publishes that same signed executable as `zig-<version>-Windows-x86-64.exe`. The user-facing installer name is Zig.
- **macOS** signs Zig and its DMG with the notebook workflow's Developer ID Application certificate. The workflow reuses the notebook's keychain password and Apple notarization credentials, staples the ticket to the DMG, and tests the toolchain copied from the mounted image.
- **Linux** uses a self-extracting installer and GitHub's signed build provenance. Verification and installation commands are in the [release notes](release-notes.md).

## Updating Zig

Set `ZIG_VERSION` in the [WXFC packager](../../modules/wljs-c-support/Packages/WXFC/scripts/package_release.py) and add a corresponding `<version>.json` here with the five SHA-256 values from the [upstream release index](https://ziglang.org/download/index.json). The staging script checks the index against these pinned values and verifies the downloaded archive before unpacking it.

To stage a single distribution locally with Python 3.12 or newer, run `python3 .github/zig-toolchain/stage.py MacOSX-ARM64 /tmp/wljs-zig-stage` from the repository root.
