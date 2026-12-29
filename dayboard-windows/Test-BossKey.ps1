$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
Add-Type -Path (Join-Path $PSScriptRoot 'QuickEntryHotkey.cs')
function Assert-True($value,[string]$message){if(-not $value){throw $message}}
$tokens=$null;$errors=$null
$tree=[Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'Dayboard.ps1'),[ref]$tokens,[ref]$errors)
Assert-True ($errors.Count -eq 0) ('Parser errors: '+($errors -join '; '))
foreach($name in @('Get-DefaultLayout','Toggle-MainWindowBossKey','Set-GlobalBossHotkey')){
    $fn=$tree.Find({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name},$true)
    . ([scriptblock]::Create($fn.Extent.Text))
}
Assert-True ((Get-DefaultLayout).bossHotkey -ceq 'Ctrl+Alt+H') 'Default boss key mismatch'
Assert-True (-not (Get-DefaultLayout).PSObject.Properties['paletteHotkey']) 'Obsolete palette config retained'
Assert-True ([BossKeyHotkey]::Normalize('ctrl + alt + h') -ceq 'Ctrl+Alt+H') 'Normalization failed'
Assert-True ([BossKeyHotkey]::Normalize('') -ceq '') 'Disable failed'
foreach($bad in @('Ctrl+Alt+N','Ctrl+Shift+N','Alt+Shift+N','Ctrl+Alt+F12','Ctrl+Shift+C','Ctrl+K','Alt+F4','Ctrl+Alt+Delete')){
    $rejected=$false
    try {[void][BossKeyHotkey]::Normalize($bad)} catch {$rejected=$true}
    Assert-True $rejected "Invalid or conflicting shortcut accepted: $bad"
}
function New-TestSource([string]$name){
    $p=[Windows.Interop.HwndSourceParameters]::new($name)
    $p.WindowStyle=0
    $p.Width=1;$p.Height=1;$p.PositionX=-20000;$p.PositionY=-20000
    [Windows.Interop.HwndSource]::new($p)
}
function Get-Data([string]$shortcut){
    $parts=$shortcut.Split('+')
    $mod=if($parts[1] -eq 'Alt'){3}else{6}
    $key=0x6f+[int]$parts[2].Substring(1)
    [IntPtr](($key -shl 16) -bor $mod)
}
$sources=@(); $registrations=@()
try{
    foreach($n in 1..3){
        $source=New-TestSource "SuishenBossKeyTest$n"
        $sources+=@($source)
        $registrations+=@([BossKeyHotkey]::new($source.Handle))
    }
    $a,$b,$c=$registrations
    # Unusual function-key combinations, registered only momentarily on hidden test windows.
    $available=@('Ctrl+Shift+F11','Ctrl+Shift+F10','Ctrl+Shift+F9','Ctrl+Shift+F8','Ctrl+Alt+F11','Ctrl+Alt+F10','Ctrl+Alt+F9')
    foreach($key in $available){if($a.TryChange($key)){break}}
    Assert-True ($a.CurrentShortcut) 'No temporary test shortcut available'
    foreach($key in $available){if($key -ne $a.CurrentShortcut -and $b.TryChange($key)){break}}
    Assert-True ($b.CurrentShortcut) 'No second temporary test shortcut available'
    $original=$a.CurrentShortcut;$new=$b.CurrentShortcut;$oldId=$a.CurrentId
    Assert-True ($a.Matches($oldId,(Get-Data $original))) 'Registered WM_HOTKEY was not recognized'
    Assert-True (-not $a.Matches([QuickEntryHotkey]::Id,(Get-Data $original))) 'Quick-entry ID accepted as boss key'
    Assert-True (-not $a.TryChange($new)) 'OS conflict did not reject replacement'
    Assert-True ($a.CurrentShortcut -eq $original -and $a.CurrentId -eq $oldId -and -not $c.TryChange($original)) 'Old key was released on conflict'
    Assert-True ($b.TryChange('')) 'Disable did not unregister'
    Assert-True ($a.TryChange($new)) 'Replacement after release failed'
    Assert-True ($a.CurrentId -ne $oldId -and $a.Matches($a.CurrentId,(Get-Data $new))) 'Replacement ID or message matching failed'
    Assert-True (-not $a.Matches($oldId,(Get-Data $original))) 'Stale message accepted'
    Assert-True ($c.TryChange($original)) 'Old shortcut not freed after replacement'
    $script:bossKeyRegistration=$a
    Assert-True (Set-GlobalBossHotkey '') 'App wrapper could not disable'
    Assert-True ($a.CurrentId -eq 0 -and $b.TryChange($new)) 'Disabled shortcut remained reserved'
}finally{
    foreach($reg in $registrations){$reg.Dispose()}
    foreach($source in $sources){$source.Dispose()}
}
# Exercise app toggle against an actual WPF Window, without grabbing foreground or
# exposing an installed application's tray/data. Mock only the existing tray UI functions.
$main=[Windows.Window]::new()
$main.ShowActivated=$false;$main.ShowInTaskbar=$false;$main.Opacity=0;$main.Width=1;$main.Height=1;$main.Left=-20000;$main.Top=-20000
$script:quickHotkeyHandle=[IntPtr]::Zero
$script:closingMain=$false;$script:exitRequested=$false
$script:restores=0;$script:hides=0;$script:status=''
function Restore-MainWindow{$main.Show();$main.WindowState='Normal';$script:restores++}
function Hide-MainWindowInTray{$main.Hide();$script:hides++}
function Set-Status($message){$script:status=$message}
try{
    Toggle-MainWindowBossKey
    Assert-True ($main.IsVisible -and $script:restores -eq 1) 'Hidden window not shown'
    Toggle-MainWindowBossKey
    Assert-True (-not $main.IsVisible -and $script:hides -eq 1) 'Visible window not hidden'
    Toggle-MainWindowBossKey
    $main.WindowState='Minimized'
    Toggle-MainWindowBossKey
    Assert-True ($main.IsVisible -and $main.WindowState -eq 'Normal' -and $script:restores -eq 3) 'Minimized window not restored'
    $script:closingMain=$true
    Toggle-MainWindowBossKey
    Assert-True ($script:hides -eq 1 -and -not $script:status) 'Shutdown triggered a toggle or error'
}finally{$main.Close()}
$mainXaml=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Main.xaml')))
$settings=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Settings.xaml')))
Assert-True (-not $mainXaml.FindName('CommandPalette') -and -not $settings.FindName('PaletteHotkey')) 'Obsolete command palette remains in UI'
Assert-True ($settings.FindName('BossHotkey') -and $settings.FindName('GlobalQuickHotkey')) 'Boss or quick-entry setting missing'
$mainXaml.Close();$settings.Close()
Write-Output 'PASS: global boss key registration, atomic conflict handling, disabling, stale messages, window toggle and UI migration.'
