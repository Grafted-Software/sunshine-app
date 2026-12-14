; Sunshine for Windows installer (Inno Setup 6). Built by scripts\build-installer.ps1, which passes the defines below.
; Per-user install into %LOCALAPPDATA%\Programs\Sunshine: no admin prompt, and it starts monitoring when it finishes.
; Installs from before 0.1.0-beta.16 are in Programs\Soulair, and an update stays there (Inno reuses the previous folder).

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef NumericVersion
  #define NumericVersion "0.0.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\dist\Sunshine"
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
AppPublisherURL=https://freesunshine.app
VersionInfoVersion={#NumericVersion}
DefaultDirName={autopf}\Sunshine
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Windows 10 1809: Desktop Duplication, Windows.Media.Ocr and WebView2 all work from here.
MinVersion=10.0.17763
OutputDir={#OutputDir}
OutputBaseFilename=SunshineSetup-{#AppVersion}
SetupIconFile={#SourceDir}\sunshine.ico
UninstallDisplayIcon={app}\sunshine.ico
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
; The Start menu entry was "Soulair" before 0.1.0-beta.10 (the rebrand). The AppId keeps the old install's identity.
Type: files; Name: "{autoprograms}\Soulair.lnk"
; The exe and icon were Soulair.exe and soulair.ico up to 0.1.0-beta.15. PrepareToInstall has stopped the old agent;
; the new one removes the old autostart entry when it starts, and moves %LOCALAPPDATA%\Soulair to ...\Sunshine.
Type: files; Name: "{app}\Soulair.exe"
Type: files; Name: "{app}\soulair.ico"

[Icons]
Name: "{autoprograms}\Sunshine"; Filename: "{app}\Sunshine.exe"; Parameters: "--settings"; IconFilename: "{app}\sunshine.ico"

[Run]
; Start (or restart, after an update) the agent. It registers its own autostart and opens Sunshine when nobody is
; signed in yet.
Filename: "{app}\Sunshine.exe"; Flags: nowait

[UninstallRun]
; Uninstalling is a deliberate "off": partners are emailed, as with Quit. Also removes autostart and the URL scheme.
Filename: "{app}\Sunshine.exe"; Parameters: "--uninstall"; Flags: runhidden waituntilterminated; RunOnceId: "ReportUninstall"

[Code]
var
  StoppedExe: String;
  Installed: Boolean;

// An update: ask the running agent to send what's queued and exit, so its files can be replaced. Before 0.1.0-beta.16
// the exe was Soulair.exe; it's the one asked when it's there (both share the agent mutex, so either can stop it).
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Code: Integer;
  Exe: String;
begin
  Result := '';
  Exe := ExpandConstant('{app}\Soulair.exe');
  if not FileExists(Exe) then
    Exe := ExpandConstant('{app}\Sunshine.exe');
  if FileExists(Exe) then
  begin
    Exec(Exe, '--stop-for-update', '', SW_HIDE, ewWaitUntilTerminated, Code);
    StoppedExe := Exe;
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then
    Installed := True;
end;

// An update that stopped the agent and then failed or was cancelled starts it again, so a broken update (the
// automatic one runs silently) never leaves monitoring off. After a good install [Run] starts the new one instead.
procedure DeinitializeSetup();
var
  Code: Integer;
  Exe: String;
begin
  if Installed or (StoppedExe = '') or CheckForMutexes('Local\SoulairAgent') then
    exit;
  Exe := ExpandConstant('{app}\Sunshine.exe');
  if not FileExists(Exe) then
    Exe := StoppedExe;
  if FileExists(Exe) then
    Exec(Exe, '', '', SW_SHOWNORMAL, ewNoWait, Code);
end;
