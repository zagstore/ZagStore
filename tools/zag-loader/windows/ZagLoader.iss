[Setup]
SetupIconFile=app\ZagLoader.ico
AppId={{44AAFEDA-AF30-4C04-A89C-4A5F1475C012}
AppName=Zag Loader
AppVersion=1.2.2 (7)
AppPublisher=Zag Store
VersionInfoVersion=1.2.2.7
DefaultDirName={localappdata}\Programs\Zag Loader
DefaultGroupName=Zag Loader
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.19041
OutputBaseFilename=ZagLoader-1.2.2-build.7-windows-x64-unsigned
OutputDir={#Output}
UninstallDisplayIcon={app}\ZagLoader.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
RestartApplications=no
ChangesEnvironment=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked

[Files]
Source: "{#Payload}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Zag Loader"; Filename: "{app}\ZagLoader.exe"
Name: "{autodesktop}\Zag Loader"; Filename: "{app}\ZagLoader.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\ZagLoader.exe"; Description: "Launch Zag Loader"; Flags: nowait postinstall skipifsilent
; Automatic updates run silently with /ZAGRELAUNCH=1 and reopen the app.
Filename: "{app}\ZagLoader.exe"; Flags: nowait; Check: ZagRelaunch

[Code]
function ZagRelaunch: Boolean;
begin
  Result := ExpandConstant('{param:ZAGRELAUNCH|0}') = '1';
end;
