; Meridian V1.5.0 — Windows x64 Inno Setup Installer Script
; Developer: TheWYJ
; License: GPL-3.0 (preserves all upstream notices and corresponding-source links)

#define MyAppName "Meridian"
#ifndef MyAppVersion
  #define MyAppVersion "2.0.0"
#endif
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
AppMutex=Local\sub.thewyj.uk.meridian.SingleInstance
CloseApplications=yes
RestartApplications=yes
VersionInfoVersion={#MyAppVersion}.0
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
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "Meridian"; ValueData: """{app}\{#MyAppExeName}"" --autostart"; Flags: uninsdeletevalue; Tasks: autostart

[Run]
; Scoped Windows Firewall compatibility for Meridian LAN Sync (admin installs only).
; Strictly limited to Meridian.exe + Private/Domain profiles + LocalSubnet (never global/public-any).
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""Meridian LAN Sync (TCP LocalSubnet)"" program=""{app}\{#MyAppExeName}"""; Flags: runhidden waituntilterminated; Check: IsAdminInstallMode
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""Meridian LAN Sync (UDP LocalSubnet)"" program=""{app}\{#MyAppExeName}"""; Flags: runhidden waituntilterminated; Check: IsAdminInstallMode
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""Meridian LAN Sync (TCP LocalSubnet)"" dir=in action=allow program=""{app}\{#MyAppExeName}"" enable=yes profile=private,domain remoteip=localsubnet protocol=tcp"; Flags: runhidden waituntilterminated; Check: IsAdminInstallMode
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""Meridian LAN Sync (UDP LocalSubnet)"" dir=in action=allow program=""{app}\{#MyAppExeName}"" enable=yes profile=private,domain remoteip=localsubnet protocol=udp localport=47913"; Flags: runhidden waituntilterminated; Check: IsAdminInstallMode
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent runasoriginaluser

[UninstallRun]
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""Meridian LAN Sync (TCP LocalSubnet)"" program=""{app}\{#MyAppExeName}"""; Flags: runhidden waituntilterminated; RunOnceId: "DelMeridianLanTcpRule"; Check: IsAdminInstallMode
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""Meridian LAN Sync (UDP LocalSubnet)"" program=""{app}\{#MyAppExeName}"""; Flags: runhidden waituntilterminated; RunOnceId: "DelMeridianLanUdpRule"; Check: IsAdminInstallMode

[UninstallDelete]
; Never delete user config/subscriptions in %APPDATA%\Meridian automatically on upgrade/uninstall.
Type: files; Name: "{app}\*.log"

[Code]
function InitializeSetup(): Boolean;
var
  HklmInstallDir: String;
begin
  Result := True;
  if (not IsAdminInstallMode) and (not WizardSilent) then
  begin
    if RegQueryStringValue(HKLM, 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{8D6B5F2E-7C91-4B18-9F42-5E1A930C2026}_is1', 'InstallLocation', HklmInstallDir) then
    begin
      if DirExists(HklmInstallDir) then
      begin
        if MsgBox(
          '检测到系统目录已存在管理员安装的 Meridian：' + #13#10 + HklmInstallDir + #13#10#13#10 +
          '当前为普通用户安装模式，继续安装可能会写入其他目录并导致旧版快捷方式仍启动旧版本。' + #13#10 +
          '建议点击“否”退出，并在安装向导中选择“为所有用户安装”（或右键以管理员身份运行）。' + #13#10#13#10 +
          '仍要继续当前用户安装吗？',
          mbConfirmation,
          MB_YESNO or MB_DEFBUTTON2
        ) <> IDYES then
        begin
          Result := False;
        end;
      end;
    end;
  end;
end;

function InitializeUninstall(): Boolean;
begin
  Result := True;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  DataDir: String;
  RunValue: String;
  AppExePath: String;
  PromptText: String;
begin
  if CurUninstallStep = usPostUninstall then
  begin
    // Remove HKCU Run entry even if the user enabled autostart in-app without
    // selecting the installer's autostart task during setup.
    AppExePath := LowerCase(ExpandConstant('{app}\{#MyAppExeName}'));
    if RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'Meridian', RunValue) then
    begin
      if Pos(AppExePath, LowerCase(RunValue)) > 0 then
      begin
        RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'Meridian');
      end;
    end;

    DataDir := ExpandConstant('{userappdata}\Meridian');
    if DirExists(DataDir) then
    begin
      if not UninstallSilent then
      begin
        PromptText := '是否同时删除 Meridian 的本地配置与订阅缓存？' + #13#10 + DataDir;
        if IsAdminInstallMode then
        begin
          PromptText := PromptText + #13#10 + '（当前以管理员模式卸载，以上路径属于当前执行卸载的账户配置文件）';
        end;
        PromptText := PromptText + #13#10#13#10 + '删除后订阅链接与配置将无法自动恢复；若仅需升级版本，请直接运行新版安装包覆盖安装，无需卸载。' + #13#10 + '（选择"否"可保留配置以便日后重装或升级；不会影响其他代理客户端）';
        if MsgBox(PromptText, mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES then
        begin
          DelTree(DataDir, True, True, True);
        end;
      end;
    end;
  end;
end;
