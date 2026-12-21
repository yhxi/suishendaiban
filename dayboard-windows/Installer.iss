[Setup]
AppId=SuishenTodo.Dayboard
AppName=随身待办
AppVersion={#AppVersion}
AppPublisher=SuishenTodo
DefaultDirName={localappdata}\Programs\SuishenTodo
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
DisableProgramGroupPage=yes
SetupIconFile=Dayboard.ico
UninstallDisplayIcon={app}\SuishenTodo.exe
CloseApplications=yes
RestartApplications=no
OutputDir=dist
OutputBaseFilename=suishendaiban-windows-v{#AppVersion}-x64-setup
VersionInfoVersion={#AppVersion}.0
VersionInfoProductName=随身待办
VersionInfoCompany=SuishenTodo
VersionInfoDescription=随身待办 Windows 安装程序

[Languages]
Name: "chinesesimp"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"

[Files]
Source: "{#AppExe}"; DestDir: "{app}"; DestName: "SuishenTodo.exe"; Flags: ignoreversion

[Icons]
Name: "{userprograms}\随身待办"; Filename: "{app}\SuishenTodo.exe"; WorkingDir: "{app}"

[Run]
Filename: "{app}\SuishenTodo.exe"; Description: "启动随身待办"; Flags: nowait postinstall skipifsilent
