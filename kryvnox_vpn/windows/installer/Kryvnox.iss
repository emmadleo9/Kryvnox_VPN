; Kryvnox VPN installer (Inno Setup 6)
; Build: ISCC.exe Kryvnox.iss   (requires a Flutter Windows Release build first)
;
; Installs the UI + daemon + drivers, registers the KryvnoxDaemon Windows
; service (runs as SYSTEM, starts automatically), generates the IPC token,
; and grants interactive users start/stop rights so the UI never needs UAC
; after installation.

#define MyAppName "Kryvnox VPN"
#define MyAppVersion "1.0.1"
#define MyAppExeName "kryvnox_vpn.exe"
#define MyDaemonExeName "kryvnox_daemon.exe"
#define MyServiceName "KryvnoxDaemon"

[Setup]
AppId={{A7C3E9B2-4D5F-4E8A-B61C-2F9D0A53E817}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher=Kryvnox
DefaultDirName={autopf}\Kryvnox VPN
DefaultGroupName=Kryvnox VPN
DisableProgramGroupPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\..\..
OutputBaseFilename=KryvnoxSetup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
CloseApplications=force

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\..\..\daemon\go\{#MyDaemonExeName}"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\runner\kryvnox_core.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\..\daemon\go\wintun.dll"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autodesktop}\Kryvnox VPN"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon
Name: "{group}\Kryvnox VPN"; Filename: "{app}\{#MyAppExeName}"
Name: "{group}\{cm:UninstallProgram,Kryvnox VPN}"; Filename: "{uninstallexe}"

[Code]
function ExecWait(const Filename, Params: String): Integer;
var
  ResultCode: Integer;
begin
  ResultCode := 0;
  if Exec(Filename, Params, '', SW_HIDE, ewWaitUntilTerminated, ResultCode) then
    Result := ResultCode
  else
    Result := -1;
end;

procedure StopAndDeleteService;
begin
  ExecWait('sc.exe', 'stop {#MyServiceName}');
  Sleep(2500);
  ExecWait('sc.exe', 'delete {#MyServiceName}');
  Sleep(2000);
end;

procedure InstallService;
var
  App: String;
  Rc: Integer;
begin
  App := ExpandConstant('{app}');
  // Generate the IPC token (%ProgramData%\Kryvnox\ipc-token) if missing.
  ExecWait(App + '\{#MyDaemonExeName}', '--gen-token');
  // Restrict IPC token ACL to SYSTEM (full), Administrators (full), and
  // Interactive Users (read-only) so the unprivileged desktop UI can
  // authenticate without exposing the token to non-interactive/guest accounts.
  ExecWait('icacls.exe',
    '"' + ExpandConstant('{commonappdata}\Kryvnox\ipc-token') +
    '" /inheritance:r /grant:r "*S-1-5-18:(F)" "*S-1-5-32-544:(F)" "*S-1-5-4:(R)"');

  StopAndDeleteService;

  // Inner-quote the daemon executable path so paths with spaces (e.g.
  // C:\Program Files\Kryvnox VPN\...) are not vulnerable to unquoted service
  // path resolution while running as SYSTEM.
  Rc := ExecWait('sc.exe',
    'create {#MyServiceName} binPath= "\"' + App + '\{#MyDaemonExeName}\" --service" ' +
    'start= auto DisplayName= "Kryvnox VPN Daemon"');
  if Rc <> 0 then
  begin
    // Service already exists (upgrade): just repoint it.
    ExecWait('sc.exe',
      'config {#MyServiceName} binPath= "\"' + App + '\{#MyDaemonExeName}\" --service" start= auto');
  end;
  ExecWait('sc.exe', 'description {#MyServiceName} "Kryvnox VPN background daemon (auto-start)"');
  // Grant Authenticated Users query/start/stop so the UI needs no UAC.
  ExecWait('sc.exe',
    'sdset {#MyServiceName} D:(A;;CCLCSWRPWPDTLOCRRC;;;SY)(A;;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;BA)(A;;CCLCSWRPWPDTLOCRRC;;;AU)');
  ExecWait('sc.exe', 'start {#MyServiceName}');
  Sleep(2000);
  // Second attempt covers the race where the previous instance was
  // still exiting when the first start was issued.
  ExecWait('sc.exe', 'start {#MyServiceName}');
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then
    InstallService;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
  begin
    StopAndDeleteService;
    DelTree(ExpandConstant('{commonappdata}\Kryvnox'), True, True, True);
  end;
end;
