$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
function Assert-True($value,[string]$message){if(-not $value){throw $message}}
$tokens=$null;$errors=$null
$tree=[Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'Dayboard.ps1'),[ref]$tokens,[ref]$errors)
Assert-True ($errors.Count -eq 0) ('Parser errors: '+($errors -join '; '))
foreach($name in @('ConvertTo-PaletteShortcut','Get-PaletteRows','New-CommandPaletteWindow','Update-PaletteResults','Invoke-PaletteTaskAction','Open-CommandPalette','Get-NextMonday','Find-Task')){
    $fn=$tree.Find({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name},$true)
    . ([scriptblock]::Create($fn.Extent.Text))
}
function Read-Markup($file){[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $PSScriptRoot $file)))}
Assert-True ((ConvertTo-PaletteShortcut 'ctrl + shift + p') -ceq 'Ctrl+Shift+P') 'Shortcut normalization failed'
Assert-True ((ConvertTo-PaletteShortcut 'Ctrl+K') -ceq 'Ctrl+K') 'Default shortcut failed'
$gesture=[Windows.Input.KeyGestureConverter]::new().ConvertFromInvariantString((ConvertTo-PaletteShortcut 'Ctrl+Shift+P'))
Assert-True ($gesture.Key -eq 'P' -and [string]$gesture.Modifiers -eq 'Control, Shift') 'KeyGesture cannot be constructed'
Assert-True ((ConvertTo-PaletteShortcut '') -eq '') 'Disable failed'
foreach($bad in @('Ctrl+N','Ctrl+Alt+N','Ctrl+Shift+N','Ctrl+C','Ctrl+V','K','Alt+F4','Ctrl+Q','Ctrl+Shift')){
    $rejected=$false
    try{[void](ConvertTo-PaletteShortcut $bad)}catch{$rejected=$true}
    Assert-True $rejected "Invalid or conflicting shortcut accepted: $bad"
}
$script:lists=@([pscustomobject]@{id='list1';name='项目'})
$script:tasks=@(
    [pscustomobject]@{id='a';title='任务甲';notes='会议记录';tags=@('标签');listId='list1';dueDate='2000-01-01';completedAt=$null;archivedAt=$null},
    [pscustomobject]@{id='b';title='任务乙';notes='';tags=@();listId='';dueDate=$null;completedAt='2026-12-29';archivedAt=$null},
    [pscustomobject]@{id='c';title='旧项目';notes='';tags=@();listId='list1';dueDate=$null;completedAt='2026-12-29';archivedAt='2026-12-29'}
)
Assert-True (@(Get-PaletteRows '会议记录').Id -eq 'a') 'Notes search broken'
Assert-True (@(Get-PaletteRows '标签').Id -eq 'a') 'Tag search broken'
Assert-True (@(Get-PaletteRows '' 'list1').Count -eq 1) 'List filtering or archive exclusion broken'
Assert-True (@(Get-PaletteRows '今天到期').Id -eq 'TodayFilter') 'Navigation command missing'
$main=Read-Markup 'Main.xaml'
$settings=Read-Markup 'Settings.xaml'
Assert-True ($main.FindName('CommandPalette') -and $settings.FindName('PaletteHotkey')) 'Main/settings XAML not wired'
$main.Close();$settings.Close()
$w=New-CommandPaletteWindow $null '测试' '提示'
$w.Tag=@{listId='list1';actions=@()}
Update-PaletteResults $w
Assert-True ($w.FindName('Results').Items.Count -eq 1 -and $w.FindName('Choose').IsEnabled) 'WPF list binding failed'
$w.FindName('Query').Text='不存在'
Update-PaletteResults $w
Assert-True ($w.FindName('Results').Items.Count -eq 0 -and -not $w.FindName('Choose').IsEnabled) 'No matches state failed'
$w.Close()
$script:editingId=$null
$script:syncState=$null
$script:mutation=$null
$script:undo=$null
function Update-Task($task,$title,$completed,$due=$task.dueDate){$script:mutation=@($task.id,$title,$completed,$due)}
function Set-TaskUndo($task,$kind,$value){$script:undo=@($task.id,$kind,$value)}
function Refresh-Views{}
function Set-Status($message){}
function Set-Editor($task){$script:editor=$task.id}
Invoke-PaletteTaskAction 'a' 'tomorrow'
Assert-True ($script:mutation[0] -eq 'a' -and $script:mutation[3] -eq [datetime]::Today.AddDays(1).ToString('yyyy-MM-dd') -and $script:undo[1] -eq 'date') 'Reschedule did not use save/undo'
Invoke-PaletteTaskAction 'a' 'complete'
Assert-True ($script:mutation[2] -and $script:undo[1] -eq 'completion') 'Complete did not use save/undo'
Invoke-PaletteTaskAction 'a' 'edit'
Assert-True ($script:editor -eq 'a') 'Edit action failed'
$script:mutation=$null
Invoke-PaletteTaskAction 'b' 'today'
Invoke-PaletteTaskAction 'c' 'today'
Invoke-PaletteTaskAction 'missing' 'complete'
Assert-True ($null -eq $script:mutation) 'Completed/archived/missing item mutated'

# Verify actual command handler reaches existing toolbar/filter click and task mutation.
$navigation=Read-Markup 'Main.xaml'
$script:navigated=$false
$navigation.FindName('TodayFilter').Add_Click({$script:navigated=$true})
$script:selection=@([pscustomobject]@{Kind='command';Id='TodayFilter'})
function Select-PaletteRow($owner,$title,$listId,[object[]]$actions){
    if($script:selection.Count){
        $choice=$script:selection[0]
        $script:selection=@($script:selection | Select-Object -Skip 1)
        return $choice
    }
}
Open-CommandPalette $navigation
Assert-True $script:navigated 'Navigation command failed to reach app click handler'
$script:selection=@([pscustomobject]@{Kind='task';Id='a';Label='任务甲';Done=$false},[pscustomobject]@{Id='today'})
Open-CommandPalette $navigation
Assert-True ($script:mutation[0] -eq 'a' -and $script:undo[1] -eq 'date') 'Task command did not dispatch selected action'
$navigation.Close()
Write-Output 'Command palette tests passed.'

