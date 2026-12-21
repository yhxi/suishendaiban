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
DisableFinishedPage=no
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

[Messages]
chinesesimp.StatusExtractFiles=正在复制程序文件…
chinesesimp.StatusCreateIcons=正在创建开始菜单快捷方式…
chinesesimp.StatusSavingUninstall=正在保存卸载信息…
chinesesimp.FinishedHeadingLabel=安装完成

[Files]
Source: "{#AppExe}"; DestDir: "{app}"; DestName: "SuishenTodo.exe"; Flags: ignoreversion

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"

[Icons]
Name: "{userprograms}\随身待办"; Filename: "{app}\SuishenTodo.exe"; WorkingDir: "{app}"
Name: "{userdesktop}\随身待办"; Filename: "{app}\SuishenTodo.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[Run]
Filename: "{app}\SuishenTodo.exe"; Description: "启动随身待办"; Flags: nowait postinstall skipifsilent
