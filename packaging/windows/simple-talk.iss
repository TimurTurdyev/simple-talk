; Установщик Simple Talk для Windows: в профиль пользователя, без прав администратора.
; ISCC /DVersion=0.6.0 /DSource=<папка сборки> /DOutput=<куда> simple-talk.iss
#ifndef Version
  #define Version "0.0.0"
#endif
#ifndef Source
  #define Source "..\..\build\SimpleTalk"
#endif
#ifndef Output
  #define Output "..\..\build"
#endif

[Setup]
AppId={{B6E34AA3-0398-4A35-851E-2E55826E3B08}
AppName=Simple Talk
AppVersion={#Version}
AppVerName=Simple Talk {#Version}
AppPublisher=Simple Talk
VersionInfoVersion={#Version}
DefaultDirName={localappdata}\Programs\Simple Talk
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableReadyPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
OutputDir={#Output}
OutputBaseFilename=SimpleTalk-{#Version}-setup
SetupIconFile=..\..\qt\res\simple-talk.ico
WizardSmallImageFile=wizard-55.bmp,wizard-83.bmp,wizard-110.bmp,wizard-138.bmp
UninstallDisplayIcon={app}\SimpleTalk.exe
UninstallDisplayName=Simple Talk
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
ChangesAssociations=yes

[Languages]
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"

[Tasks]
Name: "desktopicon"; Description: "Значок на рабочем столе"

[Files]
Source: "{#Source}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[InstallDelete]
; Обновление поверх: файлы прежней версии, которых в новой нет, не должны остаться рядом.
Type: filesandordirs; Name: "{app}\engine"
Type: filesandordirs; Name: "{app}\qml"

[Icons]
Name: "{userprograms}\Simple Talk"; Filename: "{app}\SimpleTalk.exe"
Name: "{userdesktop}\Simple Talk"; Filename: "{app}\SimpleTalk.exe"; Tasks: desktopicon

[Registry]
; "Открыть с помощью" для звука и видео: файл встаёт в очередь на расшифровку.
Root: HKCU; Subkey: "Software\Classes\Applications\SimpleTalk.exe"; ValueType: string; ValueName: "FriendlyAppName"; ValueData: "Simple Talk"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\SimpleTalk.exe\shell\open\command"; ValueType: string; ValueData: """{app}\SimpleTalk.exe"" ""%1"""
Root: HKCU; Subkey: "Software\Classes\Applications\SimpleTalk.exe\SupportedTypes"; ValueType: string; ValueName: ".m4a"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.m4a\OpenWithList\SimpleTalk.exe"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\SimpleTalk.exe\SupportedTypes"; ValueType: string; ValueName: ".mp3"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.mp3\OpenWithList\SimpleTalk.exe"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\SimpleTalk.exe\SupportedTypes"; ValueType: string; ValueName: ".wav"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.wav\OpenWithList\SimpleTalk.exe"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\SimpleTalk.exe\SupportedTypes"; ValueType: string; ValueName: ".ogg"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.ogg\OpenWithList\SimpleTalk.exe"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\SimpleTalk.exe\SupportedTypes"; ValueType: string; ValueName: ".oga"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.oga\OpenWithList\SimpleTalk.exe"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\SimpleTalk.exe\SupportedTypes"; ValueType: string; ValueName: ".flac"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.flac\OpenWithList\SimpleTalk.exe"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\SimpleTalk.exe\SupportedTypes"; ValueType: string; ValueName: ".aac"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.aac\OpenWithList\SimpleTalk.exe"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\SimpleTalk.exe\SupportedTypes"; ValueType: string; ValueName: ".amr"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.amr\OpenWithList\SimpleTalk.exe"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\SimpleTalk.exe\SupportedTypes"; ValueType: string; ValueName: ".wma"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.wma\OpenWithList\SimpleTalk.exe"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\SimpleTalk.exe\SupportedTypes"; ValueType: string; ValueName: ".mp4"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.mp4\OpenWithList\SimpleTalk.exe"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\SimpleTalk.exe\SupportedTypes"; ValueType: string; ValueName: ".webm"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.webm\OpenWithList\SimpleTalk.exe"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\SimpleTalk.exe\SupportedTypes"; ValueType: string; ValueName: ".mkv"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.mkv\OpenWithList\SimpleTalk.exe"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\SimpleTalk.exe\SupportedTypes"; ValueType: string; ValueName: ".mov"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.mov\OpenWithList\SimpleTalk.exe"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Simple Talk"; Flags: uninsdeletekey dontcreatekey

[Run]
Filename: "{app}\SimpleTalk.exe"; Description: "Открыть Simple Talk"; Flags: nowait postinstall skipifsilent

[Code]
// Программа живёт в трее: перед заменой файлов и удалением её нужно закрыть, движок выходит вместе с окном.
procedure QuitApp();
var
  Code: Integer;
  Exe: String;
begin
  Exe := ExpandConstant('{app}\SimpleTalk.exe');
  if FileExists(Exe) then
  begin
    Exec(Exe, '--quit', '', SW_HIDE, ewWaitUntilTerminated, Code);
    Sleep(3000);
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  QuitApp();
  Result := '';
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
  begin
    QuitApp();
    RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'Simple Talk');
  end;
end;
