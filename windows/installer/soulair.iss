; Sunshine for Windows installer (Inno Setup 6). Built by scripts\build-installer.ps1, which passes the defines below.
; Per-user install into %LOCALAPPDATA%\Programs\Soulair: no admin prompt, and it starts monitoring when it finishes.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef NumericVersion
  #define NumericVersion "0.0.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\dist\Soulair"
#endif
#ifndef OutputDir
  #define OutputDir "..\dist"
#endif

[Setup]
; Never change AppId: it's how upgrades find the existing install.
AppId={{8F3C2A61-5D4B-4E7A-9C1E-2B6F0D9A7E35}
AppName=Sunshine
AppVersion={#AppVersion}
AppVerName=Sunshine {#AppVersion}
AppPublisher=Grafted Software
AppPublisherURL=https://sunshine.graftedsoftware.com
VersionInfoVersion={#NumericVersion}
DefaultDirName={autopf}\Soulair
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Windows 10 1809: Desktop Duplication, Windows.Media.Ocr and WebView2 all work from here.
MinVersion=10.0.17763
OutputDir={#OutputDir}
OutputBaseFilename=SunshineSetup-{#AppVersion}
SetupIconFile={#SourceDir}\soulair.ico
UninstallDisplayIcon={app}\soulair.ico
UninstallDisplayName=Sunshine
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
; The agent is stopped by PrepareToInstall below, not by Restart Manager.
CloseApplications=no
#ifdef SignTool
SignTool={#SignTool}
#endif

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs

[InstallDelete]
; The Start menu entry was "Soulair" before 0.1.0-beta.10 (the rebrand); the exe, its folders and the AppId keep that name.
Type: files; Name: "{autoprograms}\Soulair.lnk"

[Icons]
Name: "{autoprograms}\Sunshine"; Filename: "{app}\Soulair.exe"; Parameters: "--settings"; IconFilename: "{app}\soulair.ico"

[Run]
; Start (or restart, after an update) the agent. It registers its own autostart and opens Sunshine when nobody is
; signed in yet.
Filename: "{app}\Soulair.exe"; Flags: nowait

[UninstallRun]
; Uninstalling is a deliberate "off": partners are emailed, as with Quit. Also removes autostart and the URL scheme.
Filename: "{app}\Soulair.exe"; Parameters: "--uninstall"; Flags: runhidden waituntilterminated; RunOnceId: "ReportUninstall"

[Code]
// An update: ask the running agent to send what's queued and exit, so its files can be replaced.
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Code: Integer;
begin
  Result := '';
  if FileExists(ExpandConstant('{app}\Soulair.exe')) then
    Exec(ExpandConstant('{app}\Soulair.exe'), '--stop-for-update', '', SW_HIDE, ewWaitUntilTerminated, Code);
end;
