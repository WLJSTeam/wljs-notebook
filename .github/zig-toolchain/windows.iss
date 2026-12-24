[Setup]
AppId=WLJS.Zig.x64
AppName=Zig
UninstallDisplayName=Zig
AppVersion={#ZigVersion}
AppPublisher=WLJS Team (installer packaging)
AppPublisherURL=https://github.com/WLJSTeam/wljs-notebook
AppComments=Zig is developed by the Zig Software Foundation and contributors. Installer packaged by the WLJS team.
VersionInfoProductName=WLJS Zig C toolchain
VersionInfoVersion={#ZigVersion}.0
VersionInfoProductVersion={#ZigVersion}.0
VersionInfoTextVersion={#ZigVersion}.0
VersionInfoProductTextVersion={#ZigVersion}.0
DefaultDirName={localappdata}\Programs\Zig
ChangesEnvironment=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
DisableDirPage=yes
DisableProgramGroupPage=yes
OutputDir={#Output}
OutputBaseFilename=wljs-zig-{#ZigVersion}-Windows-x86-64
Compression=lzma2
SolidCompression=yes

[Tasks]
Name: addtopath; Description: "Add Zig to my user PATH"; Flags: unchecked

[Files]
Source: "{#Payload}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

#include "windows-path.iss"
