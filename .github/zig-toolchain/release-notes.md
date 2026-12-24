Zig is developed by the Zig Software Foundation and contributors. The WLJS team packages these installers using the upstream Zig distribution. [Zig project](https://ziglang.org/)

Choose the download matching your notebook kernel's `$SystemID`.

| Kernel | Installation | Optional terminal setup |
| --- | --- | --- |
| `Windows-x86-64` | Run the signed Zig installer as your normal user. | Select **Add Zig to my user PATH**. The installer appends its folder. Open a new terminal to use it. |
| `MacOSX-ARM64` or `MacOSX-x86-64` | Open the DMG for your architecture, drag **ZIG** onto **Applications**, and eject the image. | Follow **Terminal setup.txt** in the DMG to create `/usr/local/bin/zig`. |
| `Linux-ARM64` or `Linux-x86-64` | Run `sudo sh ./<downloaded-filename>.run`. | Answer **y** at the terminal prompt, or pass `-- --add-to-path` after the filename for unattended installation. |

Run the C-cell again. WLJS tries `zig cc` on the kernel's `PATH` first. The default compiler paths are `%LOCALAPPDATA%\Programs\Zig\zig.exe` on Windows, `/Applications/ZIG/zig` on macOS, and `/opt/wljs/zig/<SystemID>/zig` on Linux. Windows upgrades reuse the previous install directory. On macOS, the ZIG folder holds one architecture at a time. Older notebook versions can use the new folders once Zig is on the kernel’s PATH and the notebook has been restarted.

To uninstall on Windows, remove **Zig** from Installed apps. The uninstaller removes the PATH entry it added. On macOS, move **ZIG** from Applications to the Trash. On Linux, remove the `/opt/wljs/zig/<SystemID>` symlink and the version directories for that architecture under `/opt/wljs/zig`. If you enabled terminal access on macOS or Linux, remove `/usr/local/bin/zig` if `readlink /usr/local/bin/zig` points to the toolchain you removed.

[Code signing policy](https://github.com/WLJSTeam/wljs-notebook#code-signing)
