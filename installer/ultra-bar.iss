; Version and payload are supplied by scripts/package.ps1. Stable identity across upgrades.
#ifndef AppVersion
  #error AppVersion is required
#endif
#ifdef IsolationTest
  #define ProductName "Ultra Bar Installer Test"
  #define ProductId "{{B90D83EE-2C79-459E-8D36-96033E55D8DC}"
  #define AssociationArgs " --installer-test"
  #define LaunchArgs '--installer-test --plugins ""{app}\plugins"" --profile-root ""{app}\..\Profile""'
#else
  #define ProductName "Ultra Bar"
  #define ProductId "{{DB47F301-83D2-48A2-A3F7-47299DC2F93E}"
  #define AssociationArgs ""
  #define LaunchArgs ""
#endif
[Setup]
AppId={#ProductId}
AppName={#ProductName}
AppVersion={#AppVersion}
AppPublisher=Emssion
AppPublisherURL=https://github.com/adoin/ultra-bar
DefaultDirName={localappdata}\Programs\{#ProductName}
DefaultGroupName={#ProductName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputDir={#OutputPath}
OutputBaseFilename={#OutputName}
SetupIconFile=..\assets\ultra-bar.ico
UninstallDisplayIcon={app}\ultra-bar.exe
VersionInfoVersion={#AppVersion}
VersionInfoProductName={#ProductName}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ChangesAssociations=yes
CloseApplications=no
RestartApplications=no
UsePreviousAppDir=yes
UsePreviousTasks=yes
DisableDirPage=no
Uninstallable=yes
SetupLogging=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "chinesesimplified"; MessagesFile: "languages\ChineseSimplified.isl"
[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked
[Dirs]
Name: "{app}\plugins"
[Files]
Source: "{#Payload}\ultra-bar.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\vcruntime140.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\build-info.json"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Payload}\THIRD-PARTY-NOTICES.txt"; DestDir: "{app}"; Flags: ignoreversion
[Icons]
Name: "{group}\{#ProductName}"; Filename: "{app}\ultra-bar.exe"; WorkingDir: "{app}"; AppUserModelID: "com.emssion.ultra-bar"
Name: "{autodesktop}\{#ProductName}"; Filename: "{app}\ultra-bar.exe"; WorkingDir: "{app}"; Tasks: desktopicon; AppUserModelID: "com.emssion.ultra-bar"
[Run]
Filename: "{app}\ultra-bar.exe"; Parameters: "{#LaunchArgs}"; WorkingDir: "{app}"; Flags: nowait runasoriginaluser; Check: ResumeAfterUpgrade; AfterInstall: VerifyLaunch
Filename: "{app}\ultra-bar.exe"; Parameters: "{#LaunchArgs}"; WorkingDir: "{app}"; Description: "{cm:LaunchProgram,{#ProductName}}"; Flags: nowait postinstall skipifsilent unchecked; Check: not ResumeAfterUpgrade; AfterInstall: VerifyLaunch

[Code]
var
  ResumePath: String;

function NextBar(Parent, After: HWND; ClassName: String; Title: Integer): HWND;
  external 'FindWindowExW@user32.dll stdcall';
function WindowProcess(Window: HWND; var PID: Cardinal): Cardinal;
  external 'GetWindowThreadProcessId@user32.dll stdcall';
function OpenForQuery(Access: Cardinal; Inherit: Boolean; PID: Cardinal): THandle;
  external 'OpenProcess@kernel32.dll stdcall';
function ImagePath(Process: THandle; Flags: Cardinal; Buffer: String; var Size: Cardinal): Boolean;
  external 'QueryFullProcessImageNameW@kernel32.dll stdcall';
function CloseProcessHandle(Process: THandle): Boolean;
  external 'CloseHandle@kernel32.dll stdcall';

function InstalledBarRunning(Exe: String): Boolean;
var
  Window: HWND;
  PID, Size: Cardinal;
  Process: THandle;
  Buffer: String;
begin
  Result := False;
  Window := NextBar(0, 0, 'UltraBar.Window', 0);
  while Window <> 0 do begin
    if WindowProcess(Window, PID) <> 0 then begin
      Process := OpenForQuery($1000, False, PID);
      if Process <> 0 then begin
        try
          Size := 32768;
          SetLength(Buffer, Size);
          if ImagePath(Process, 0, Buffer, Size) then
            Result := CompareText(Copy(Buffer, 1, Size), Exe) = 0;
        finally
          CloseProcessHandle(Process);
        end;
        if Result then exit;
      end;
    end;
    Window := NextBar(0, Window, 'UltraBar.Window', 0);
  end;
end;

function ResumeAfterUpgrade: Boolean;
begin
  Result := CompareText(ResumePath, ExpandConstant('{app}\ultra-bar.exe')) = 0;
end;

// Through 1.4.1 the updater exited immediately after opening the cached
// installer. Only infer a handoff for that cache and registered install.
function LegacyHandoff(Exe: String): Boolean;
var MajorMinor, BuildRevision: Cardinal;
  Location, Cache: String;
begin
  Result := False;
  if not GetVersionNumbers(Exe, MajorMinor, BuildRevision) then exit;
  if (MajorMinor > $00010004) or
     ((MajorMinor = $00010004) and (BuildRevision > $00010000)) then exit;
  Cache := GetEnv('LOCALAPPDATA') + '\UltraBar\plugin-system\updates\';
  if CompareText(ExtractFilePath(ExpandConstant('{srcexe}')), Cache) <> 0 then exit;
  if not RegQueryStringValue(HKCU,
    ExpandConstant('Software\Microsoft\Windows\CurrentVersion\Uninstall\{#ProductId}_is1'),
    'InstallLocation', Location) then exit;
  Result := CompareText(AddBackslash(Location) + 'ultra-bar.exe', Exe) = 0;
end;

procedure VerifyLaunch;
var I: Integer;
begin
  for I := 1 to 100 do begin
    if InstalledBarRunning(ExpandConstant('{app}\ultra-bar.exe')) then begin
      Log('Ultra Bar main window detected after launch.');
      exit;
    end;
    Sleep(100);
  end;
  Log('Ultra Bar main window not detected after launch.');
  SuppressibleMsgBox('Ultra Bar did not start. Please open it from Start. / 未检测到 Ultra Bar 启动，请从开始菜单打开。', mbError, MB_OK, IDOK);
end;

function StopInstalledApp: Boolean;
var Exe: String; Code: Integer;
begin
  Exe := ExpandConstant('{app}\ultra-bar.exe');
  Result := not FileExists(Exe);
  if not Result then
    Result := Exec(Exe, '--request-exit', ExpandConstant('{app}'), SW_HIDE, ewWaitUntilTerminated, Code) and (Code = 0);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var Exe: String;
begin
  Result := '';
  Exe := ExpandConstant('{app}\ultra-bar.exe');
  if InstalledBarRunning(Exe) or LegacyHandoff(Exe) then begin
    ResumePath := Exe;
    Log('Will resume running Ultra Bar after upgrade: ' + Exe);
  end;
  if not StopInstalledApp then
    Result := 'Please save and close Ultra Bar editors, dialogs or plugin installations, then retry. / 请保存并关闭 Ultra Bar 编辑器、对话框或插件安装，然后重试。';
end;

procedure CurStepChanged(CurStep: TSetupStep);
var Code: Integer;
begin
  if CurStep = ssPostInstall then begin
    if not Exec(ExpandConstant('{app}\ultra-bar.exe'), '--register-plugin-association{#AssociationArgs}', ExpandConstant('{app}'), SW_HIDE, ewWaitUntilTerminated, Code) or (Code <> 0) then
      RaiseException('Unable to register plugin packages. / 无法注册插件包文件关联。');
    if not Exec(ExpandConstant('{app}\ultra-bar.exe'), '--sync-startup{#AssociationArgs}', ExpandConstant('{app}'), SW_HIDE, ewWaitUntilTerminated, Code) or (Code <> 0) then
      RaiseException('Unable to configure logon startup. / 无法设置开机启动。');
  end;
end;

function InitializeUninstall: Boolean;
var Code: Integer;
begin
  Result := StopInstalledApp;
  if not Result then begin
    if not UninstallSilent then MsgBox('Please save and close Ultra Bar editors or dialogs, then retry. / 请保存并关闭 Ultra Bar 编辑器或对话框，然后重试。', mbError, MB_OK);
    exit;
  end;
  if FileExists(ExpandConstant('{app}\ultra-bar.exe')) then
    if not Exec(ExpandConstant('{app}\ultra-bar.exe'), '--unregister-startup{#AssociationArgs}', ExpandConstant('{app}'), SW_HIDE, ewWaitUntilTerminated, Code) or (Code <> 0) then
      Log('Unable to remove owned startup entry.');
  if FileExists(ExpandConstant('{app}\ultra-bar.exe')) then
    if not Exec(ExpandConstant('{app}\ultra-bar.exe'), '--unregister-plugin-association{#AssociationArgs}', ExpandConstant('{app}'), SW_HIDE, ewWaitUntilTerminated, Code) or (Code <> 0) then
      Log('File association belongs to another installation or could not be removed; leaving it untouched.');
end;
