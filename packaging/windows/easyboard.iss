; Inno Setup script for EasyBoard (https://jrsoftware.org/isinfo.php).
; Normally run through build-installer.ps1, which stages the files in ..\..\dist\EasyBoard first.

#ifndef AppVersion
  #define AppVersion "0.4.0-rc"
#endif

[Setup]
AppId={{7C1B2E6A-5A0F-4C52-9B7B-EA5CB0A4D001}
AppName=EasyBoard
AppVersion={#AppVersion}
AppPublisher=MrRedstonia
AppPublisherURL=https://github.com/MrRedstonia/EasyBoard
AppSupportURL=https://github.com/MrRedstonia/EasyBoard/issues
; Per-user by default (no admin prompt); the first page also offers "for all users" (one admin prompt). Settings stay per
; user either way. An all-users install makes its own folder writable for everyone, so that EasyBoard can update itself
; without a prompt (the files are replaced by a small script, see src/update.rs).
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
DefaultDirName={autopf}\EasyBoard
DefaultGroupName=EasyBoard
DisableProgramGroupPage=yes
OutputDir=..\..\dist
OutputBaseFilename=EasyBoard-{#AppVersion}-setup
SetupIconFile=..\..\assets\app_icon.ico
UninstallDisplayIcon={app}\easyboard.exe
LicenseFile=..\..\LICENSE
Compression=lzma2
SolidCompression=yes
; follows Windows' light or dark mode (needs Inno Setup 6.6 or newer)
WizardStyle=modern dynamic
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=yes
; the PATH change (see [Registry]) reaches new terminals right away
ChangesEnvironment=yes
; .ebtheme files (theme files) open with EasyBoard (see [Registry])
ChangesAssociations=yes

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked
Name: "addtopath"; Description: "Add EasyBoard to PATH (to use ""easyboard"" in a terminal)"

[Dirs]
Name: "{app}"; Permissions: users-modify; Check: IsAdminInstallMode

[Registry]
; the user's own PATH (no admin needed); taken out again on uninstall (see [Code])
Root: HKCU; Subkey: "Environment"; ValueType: expandsz; ValueName: "Path"; ValueData: "{olddata};{app}"; Tasks: addtopath; Check: NeedsAddPath(ExpandConstant('{app}'))

; .ebtheme (theme files): double click -> EasyBoard offers to install the theme (per user, or for everyone with an all-users install)
Root: HKA; Subkey: "Software\Classes\.ebtheme"; ValueType: string; ValueName: ""; ValueData: "EasyBoard.Theme"; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.ebtheme"; ValueType: string; ValueName: "Content Type"; ValueData: "application/x-ebtheme"
Root: HKA; Subkey: "Software\Classes\EasyBoard.Theme"; ValueType: string; ValueName: ""; ValueData: "EasyBoard theme"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\EasyBoard.Theme\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\easyboard.exe,0"
Root: HKA; Subkey: "Software\Classes\EasyBoard.Theme\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\easyboard.exe"" ""%1"""

[Files]
Source: "..\..\dist\EasyBoard\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\EasyBoard"; Filename: "{app}\easyboard.exe"
Name: "{autodesktop}\EasyBoard"; Filename: "{app}\easyboard.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\easyboard.exe"; Description: "Start EasyBoard"; Flags: nowait postinstall skipifsilent
; an update from inside EasyBoard (it runs the installer silently with /UPDATE=1) starts it again
Filename: "{app}\easyboard.exe"; Flags: nowait; Check: IsUpdate

; The user's sounds/settings live in %LOCALAPPDATA%\EasyBoard and are intentionally kept on uninstall.

[Code]
function IsUpdate: Boolean;
begin
  Result := ExpandConstant('{param:UPDATE|0}') = '1';
end;

{ True when Dir isn't in the user's PATH yet (with or without a trailing backslash). }
function NeedsAddPath(Dir: string): Boolean;
var
  Paths: string;
begin
  if not RegQueryStringValue(HKEY_CURRENT_USER, 'Environment', 'Path', Paths) then
  begin
    Result := True;
    exit;
  end;
  Paths := ';' + Uppercase(Paths) + ';';
  Result := (Pos(';' + Uppercase(Dir) + ';', Paths) = 0) and (Pos(';' + Uppercase(Dir) + '\;', Paths) = 0);
end;

{ Takes Dir out of the user's PATH again, leaving everything else as it was. }
procedure RemoveFromPath(Dir: string);
var
  Paths: string;
  P: Integer;
begin
  if not RegQueryStringValue(HKEY_CURRENT_USER, 'Environment', 'Path', Paths) then
    exit;
  Paths := ';' + Paths + ';';
  P := Pos(';' + Uppercase(Dir) + ';', Uppercase(Paths));
  if P = 0 then
    exit;
  Delete(Paths, P, Length(Dir) + 1);
  Paths := Copy(Paths, 2, Length(Paths) - 2);
  RegWriteExpandStringValue(HKEY_CURRENT_USER, 'Environment', 'Path', Paths);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usPostUninstall then
    RemoveFromPath(ExpandConstant('{app}'));
end;

{ An all-users install updates its files itself later (no installer, no admin prompt), so Windows' app list could
  only show a stale version number: leave it out. A per-user install keeps it (its updates run this installer). }
procedure CurStepChanged(CurStep: TSetupStep);
begin
  if (CurStep = ssPostInstall) and IsAdminInstallMode then
    RegDeleteValue(HKLM, 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{7C1B2E6A-5A0F-4C52-9B7B-EA5CB0A4D001}_is1', 'DisplayVersion');
end;
