[Setup]
AppId=MeshDeskStudio
AppName=MeshDesk Studio
AppVersion={#BridgeVersion}
AppPublisher=MeshDesk
VersionInfoVersion={#BridgeVersion}.0
DefaultDirName={localappdata}\Programs\MeshDesk Studio
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
AppMutex=Local\MeshDeskDesktopSingleton
SetupIconFile=..\..\services\bridge\assets\meshdesk.ico
UninstallDisplayIcon={app}\MeshDesk Studio.exe
OutputBaseFilename=MeshDesk-Setup-x64
WizardStyle=modern
Compression=lzma2
SolidCompression=yes

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#PortableExe}"; DestDir: "{app}"; DestName: "MeshDesk Studio.exe"; Flags: ignoreversion

[Icons]
Name: "{userprograms}\MeshDesk Studio"; Filename: "{app}\MeshDesk Studio.exe"; WorkingDir: "{app}"
Name: "{userdesktop}\MeshDesk Studio"; Filename: "{app}\MeshDesk Studio.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[Run]
Filename: "{app}\MeshDesk Studio.exe"; Description: "{cm:LaunchProgram,MeshDesk Studio}"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
Type: files; Name: "{app}\MeshDesk Studio.exe.old"
Type: files; Name: "{app}\MeshDesk Studio.exe.new"

[Code]
// Portable and installed copies share preferences. Only remove our own Run entry.
const
  RunKey = 'Software\Microsoft\Windows\CurrentVersion\Run';

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Current: String;
begin
  if CurUninstallStep = usUninstall then
    if RegQueryStringValue(HKCU, RunKey, 'MeshDesk', Current) then
      if CompareText(Current, '"' + ExpandConstant('{app}\MeshDesk Studio.exe') + '"') = 0 then
        RegDeleteValue(HKCU, RunKey, 'MeshDesk');
end;
