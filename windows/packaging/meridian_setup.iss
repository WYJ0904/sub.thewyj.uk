; Meridian V1.0.1 — Windows x64 Inno Setup Installer Script
; Developer: TheWYJ
; License: GPL-3.0 (preserves all upstream notices and corresponding-source links)

#define MyAppName "Meridian"
#define MyAppVersion "1.0.1"
#define MyAppPublisher "TheWYJ"
#define MyAppURL "https://github.com/WYJ0904/sub.thewyj.uk"
#define MyAppExeName "Meridian.exe"

#ifndef StageDir
  #define StageDir "stage"
#endif
#ifndef OutputDir
  #define OutputDir "dist"
#endif

[Setup]
AppId={{8D6B5F2E-7C91-4B18-9F42-5E1A930C2026}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppURL}
AppUpdatesURL={#MyAppURL}/releases
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
AllowNoIcons=yes
LicenseFile={#StageDir}\LICENSES\GPL-3.0.txt
OutputDir={#OutputDir}
OutputBaseFilename=Meridian-{#MyAppVersion}-windows-x64-setup
SetupIconFile={#StageDir}\meridian.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
UninstallDisplayName={#MyAppName} {#MyAppVersion}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
CloseApplications=yes
RestartApplications=no
VersionInfoVersion=1.0.1.0
VersionInfoCompany={#MyAppPublisher}
VersionInfoDescription={#MyAppName} Installer
VersionInfoProductName={#MyAppName}
VersionInfoProductVersion={#MyAppVersion}
; Preserve existing user data on upgrade (stored in %APPDATA%\Meridian, untouched by installer).
UsePreviousAppDir=yes

[Languages]
Name: "chinesesimplified"; MessagesFile: "ChineseSimplified.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"
Name: "autostart"; Description: "开机自动启动 Meridian"; GroupDescription: "启动选项:"; Flags: unchecked

[Files]
Source: "{#StageDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; IconFilename: "{app}\{#MyAppExeName}"
Name: "{group}\卸载 {#MyAppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; IconFilename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Registry]
; Optional per-user autostart (never touches Clash Party or system proxy settings)
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "Meridian"; ValueData: """{app}\{#MyAppExeName}"""; Flags: uninsdeletevalue; Tasks: autostart

[Run]
; Scoped Windows Firewall compatibility for Meridian LAN Sync (admin installs only).
; Strictly limited to Meridian.exe + Private/Domain profiles + LocalSubnet (never global/public-any).
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""Meridian LAN Sync (TCP LocalSubnet)"""; Flags: runhidden waituntilterminated; Check: IsAdminInstallMode
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""Meridian LAN Sync (UDP LocalSubnet)"""; Flags: runhidden waituntilterminated; Check: IsAdminInstallMode
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""Meridian LAN Sync (TCP LocalSubnet)"" dir=in action=allow program=""{app}\{#MyAppExeName}"" enable=yes profile=private,domain remoteip=localsubnet protocol=tcp"; Flags: runhidden waituntilterminated; Check: IsAdminInstallMode
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""Meridian LAN Sync (UDP LocalSubnet)"" dir=in action=allow program=""{app}\{#MyAppExeName}"" enable=yes profile=private,domain remoteip=localsubnet protocol=udp"; Flags: runhidden waituntilterminated; Check: IsAdminInstallMode
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""Meridian LAN Sync (TCP LocalSubnet)"""; Flags: runhidden waituntilterminated; RunOnceId: "DelMeridianLanTcpRule"; Check: IsAdminInstallMode
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""Meridian LAN Sync (UDP LocalSubnet)"""; Flags: runhidden waituntilterminated; RunOnceId: "DelMeridianLanUdpRule"; Check: IsAdminInstallMode

[UninstallDelete]
; Never delete user config/subscriptions in %APPDATA%\Meridian automatically on upgrade/uninstall.
Type: files; Name: "{app}\*.log"

[Code]
function InitializeUninstall(): Boolean;
begin
  Result := True;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  DataDir: String;
begin
  if CurUninstallStep = usPostUninstall then
  begin
    DataDir := ExpandConstant('{userappdata}\Meridian');
    if DirExists(DataDir) then
    begin
      if not UninstallSilent then
      begin
        if MsgBox('是否同时删除 Meridian 的本地配置与订阅缓存？' + #13#10 + DataDir + #13#10#13#10 + '（选择"否"可保留配置以便日后重装或升级；不会影响其他代理客户端）', mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES then
        begin
          DelTree(DataDir, True, True, True);
        end;
      end;
    end;
  end;
end;
