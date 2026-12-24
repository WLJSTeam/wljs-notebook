This optional C-cell toolchain includes Zig and its standard library. If your C-cells already compile, you can keep using your existing compiler.

Choose the download matching the notebook kernel's `$SystemID`. For a remote kernel, install on the machine running that kernel.

| Kernel | Installation |
| --- | --- |
| `Windows-x86-64` | Run the signed `.exe` as your normal user. |
| `MacOSX-ARM64` or `MacOSX-x86-64` | Open the signed and notarized `.pkg` for your architecture. |
| `Linux-ARM64` or `Linux-x86-64` | Run `sudo sh ./<downloaded-filename>.run`, substituting the name of the downloaded installer. |

Run the C-cell again after installation. WLJS first tries `zig cc` on the kernel's `PATH`, then the installed toolchain. You can also invoke this Zig directly at `%LOCALAPPDATA%\Programs\WLJS\Zig\zig.exe` on Windows or `/opt/wljs/zig/<SystemID>/zig` on macOS and Linux.

To verify a download's signed GitHub build provenance, run `gh attestation verify <downloaded-filename> --repo WLJSTeam/wljs-notebook`.

To uninstall on Windows, remove **WLJS Zig C toolchain** from Installed apps. On macOS, remove the corresponding `/opt/wljs/zig/<SystemID>` directory and run `sudo pkgutil --forget io.wljs.zig.<SystemID>`. On Linux, remove the `/opt/wljs/zig/<SystemID>` symlink and the version directories for that architecture under `/opt/wljs/zig`.

[Code signing policy](https://github.com/WLJSTeam/wljs-notebook#code-signing)
