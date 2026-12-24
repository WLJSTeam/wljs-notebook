[Setup]
AppId=WLJS.Zig.x64
AppName=WLJS Zig C toolchain
AppVersion={#ZigVersion}
AppPublisher=WLJS Team
VersionInfoProductName=WLJS Zig C toolchain
VersionInfoVersion={#ZigVersion}.0
VersionInfoProductVersion={#ZigVersion}.0
VersionInfoTextVersion={#ZigVersion}.0
VersionInfoProductTextVersion={#ZigVersion}.0
DefaultDirName={localappdata}\Programs\WLJS\Zig
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
DisableDirPage=yes
DisableProgramGroupPage=yes
OutputDir={#Output}
OutputBaseFilename=wljs-zig-{#ZigVersion}-Windows-x86-64
Compression=lzma2
SolidCompression=yes

[Files]
Source: "{#Payload}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
