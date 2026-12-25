$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
$p=$PSScriptRoot
. ([scriptblock]::Create([IO.File]::ReadAllText("$p\CloudTasks.ps1")))
. "$p\TaskBackup.ps1"
function Assert($ok,[string]$label){if(-not $ok){throw $label}}
$tree=[Management.Automation.Language.Parser]::ParseFile("$p\Dayboard.ps1",[ref]$null,[ref]$null)
$names=@('New-Task','Add-Task','Update-Task','Find-Task','Read-TaskDueDate','New-Brush','Can-UseLists','Can-UseTags',
    'Assert-UniqueListName','Save-CustomList','Remove-CustomList','Set-ListControls','Set-Editor','Submit-Task','Open-CustomListManager','Get-TaskRowPage','New-RowPager','Add-TaskRows')
foreach ($n in $names) {
  $node=$tree.Find({param($a) $a -is [Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq $n},$true)
  if(-not $node){throw "Missing $n"}
  $src=$node.Extent.Text
  if($n -eq 'Open-CustomListManager'){$src=$src.Replace('[void]$dialog.ShowDialog()','$dialog')}
  . ([scriptblock]::Create($src))
}
function Save-Tasks($items,$ops,$lists=$script:lists) {
    $script:tasks=@($items);$script:lists=@($lists);$script:ops+=@($ops)
}
function Request-MainSync {}
function Set-Status($message){$script:status=$message}
function Refresh-Views {}
function Set-TaskUndo {}
function Read-Markup($name){[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText("$p\$name"))}
function Test-Throws($action,[string]$message){try{& $action; throw 'DID NOT THROW'}catch{if($_.Exception.Message -notlike "*$message*"){throw}}}
$script:syncState=$null;$script:tasks=@();$script:lists=@();$script:ops=@();$script:filter='AllFilter'
$script:smokeMode=$true;$SmokeDirectory='fixture'
Assert ((@(Get-TaskTags @(' Foo ','foo','学习')) -join '|') -ceq 'Foo|学习') 'Tag normalization'
Test-Throws {Get-TaskTags @('123456789012345678901')} '20'
Test-Throws {Get-TaskTags @('1','2','3','4','5','6','7','8','9')} '8'
$id=Save-CustomList '' ' 工作 '
Assert ($script:lists.Count -eq 1 -and $script:lists[0].name -eq '工作') 'List save'
Test-Throws {Save-CustomList '' ' 工作 '} '同名'
$id2=Save-CustomList '' 'Work'
Test-Throws {Save-CustomList '' ' work '} '同名'
Test-Throws {Save-CustomList $id 'wOrK'} '同名'
[void](Save-CustomList $id2 'WORK')
Assert ($script:lists[1].name -ceq 'WORK') 'Rename self'
$main=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText("$p\Main.xaml"))
[void]$main.Resources.MergedDictionaries.Add((Read-Markup 'Theme.xaml'))
$inputBox=$main.FindName('TitleInput');$notesInput=$main.FindName('TaskNotes')
$priorityInput=$main.FindName('TaskPriority');$dateInput=$main.FindName('DueDate');$submit=$main.FindName('Submit');$cancel=$main.FindName('CancelEdit');$searchBox=$main.FindName('TaskSearch')
Set-ListControls; Set-Editor $null
$inputBox.Text='标记任务';$main.FindName('TaskList').SelectedValue=$id;$main.FindName('TaskTags').Text='甲、乙，甲'
Submit-Task
$task=$script:tasks[0]
Assert (($task.tags -join '|') -ceq '甲|乙' -and $task.listId -eq $id) 'Actual editor did not preserve tags/list'
Assert (($script:ops[-1].body.tags -join '|') -ceq '甲|乙') 'Cloud create payload'
Assert ((Test-TaskTagMatch $task '#甲') -and -not (Test-TaskTagMatch $task '#丙') -and (Test-TaskTagMatch $task '乙')) 'Tag search'
Set-Editor $task
$inputBox.Text='新标题';Submit-Task
$task=Find-Task $task.id
Assert (($task.tags -join '|') -ceq '甲|乙' -and -not $script:ops[-1].body.ContainsKey('tags')) 'Unrelated edit lost or overwrote tags'
Set-Editor $task; $main.FindName('TaskTags').Text=''; Submit-Task
$task=Find-Task $task.id
Assert ($task.tags.Count -eq 0 -and $script:ops[-1].body.ContainsKey('tags') -and $script:ops[-1].body.tags.Count -eq 0) 'Clear tags did not transmit empty array'
Update-Task $task $task.title $null '2030-02-05' -repeat 'weekly' -tags @('轮换')
$task=Find-Task $task.id;Update-Task $task $task.title '2030-02-05T01:00:00Z'
Assert (($script:tasks[0].tags -join '|') -ceq '轮换' -and $script:tasks[0].repeatSource -eq $task.id) 'Recurring lost tags'
$backup=Get-TaskBackup
Assert ($backup.tasks[0].tags[0] -eq '轮换') 'Backup lost tags'
$panel=$main.FindName('TaskRows'); Add-TaskRows $panel @($script:tasks[0]) $false
$old=$panel.Children[0]; Add-TaskRows $panel @($script:tasks[0]) $false
Assert ([object]::ReferenceEquals($old,$panel.Children[0])) 'Unchanged row rebuilt'
$title=$old.Child.Children | Where-Object Name -eq 'TaskRowTitle'
Assert ((@($title.Content.Children[0].Inlines | ForEach-Object { $_.Text }) -join '') -match '工作') 'Main list name absent beside task title'
[void](Save-CustomList $id '家庭')
Add-TaskRows $panel @($script:tasks[0]) $false
Assert (-not [object]::ReferenceEquals($old,$panel.Children[0])) 'List rename did not repaint'
$old=$panel.Children[0]
$menu=$old.Child.Children | Where-Object Name -eq 'TaskRowMenu'
Assert ($menu.ContextMenu.Items[2].Header -eq '移到清单') 'Quick list assignment menu absent'
$move=$menu.ContextMenu.Items[2]
$move.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::SubmenuOpenedEvent))
$choice=$move.Items | Where-Object Header -eq 'WORK'
Assert ($null -ne $choice) 'Missing live list choice'
$choice.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
Assert ($script:tasks[0].listId -eq $id2 -and $script:tasks[0].tags[0] -eq '轮换') 'Quick assignment failed or lost tags'
# Verify explicit templates, selected-state indicator, and action routing without showing a window.
Assert ($menu.ContextMenu.Style -eq $main.FindResource('TaskContextMenu')) 'Task menu not styled'
[void]$menu.ContextMenu.ApplyTemplate()
Assert ($null -ne $menu.ContextMenu.Template) 'Menu template absent'
Assert ($move.Style -eq $main.FindResource('TaskMenuItem') -and $choice.Style -eq $main.FindResource('TaskMenuItem')) 'Submenu styling absent'
[void]$move.ApplyTemplate(); [void]$choice.ApplyTemplate()
Assert ($move.Template.FindName('PART_Popup',$move) -is [Windows.Controls.Primitives.Popup]) 'Submenu popup template missing'
$move.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::SubmenuOpenedEvent))
$checked=@($move.Items | Where-Object IsChecked)
Assert ($checked.Count -eq 1 -and $checked[0].Tag.listId -eq $id2) 'Current category indicator absent'
$script:tasks[0].tags=@('新标签');Add-TaskRows $panel @($script:tasks[0]) $false
Assert (-not [object]::ReferenceEquals($old,$panel.Children[0])) 'Tag row did not refresh'
[void]([Windows.Interop.WindowInteropHelper]::new($main).EnsureHandle())
$d=Open-CustomListManager $main
Assert ($d.FindName('Create') -and $d.FindName('Rename') -and $d.FindName('Remove') -and -not $d.IsVisible) 'List manager markup'
$listsUi=$d.FindName('Lists')
Assert ($listsUi.Items.Count -eq 2 -and $d.FindName('Count').Text -eq '2 个清单') 'List count missing'
Assert ($listsUi.ItemContainerStyle -eq $d.FindResource('DialogListChoice')) 'Default listbox item style leaked'
Assert ($d.FindName('SelectedActions').Visibility -eq 'Collapsed') 'Unselected actions not hidden'
$listsUi.SelectedItem=$listsUi.Items | Where-Object id -eq $id2
Assert ($d.FindName('RenameInput').Text -eq 'WORK' -and $d.FindName('SelectedActions').Visibility -eq 'Visible') 'Selected list edit state'
$d.FindName('NameInput').Text=' work '
$d.FindName('Create').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
Assert ($script:lists.Count -eq 2 -and $d.FindName('Hint').Text -match '同名') 'Duplicate manager input not rejected'
$d.FindName('NameInput').Text='临时'
$d.FindName('Create').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
Assert ($script:lists.Count -eq 3 -and $d.FindName('Count').Text -eq '3 个清单') 'Create manager action failed'
$tempId=$listsUi.SelectedItem.id
$d.FindName('RenameInput').Text='临时改名'
$d.FindName('Rename').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
Assert (($script:lists | Where-Object id -eq $tempId).name -eq '临时改名') 'Rename manager action failed'
$visual=$d.Content
$visual.Measure([Windows.Size]::new(480,900)); $visual.Arrange([Windows.Rect]::new(0,0,480,$visual.DesiredSize.Height));$visual.UpdateLayout()
Assert ($visual.ActualHeight -gt 300 -and $d.FindName('NameInput').ActualWidth -gt 150) 'Manager layout not measured'
if($env:SUISHEN_UI_PREVIEW){
    $bmp=[Windows.Media.Imaging.RenderTargetBitmap]::new(480,[int][Math]::Ceiling($visual.ActualHeight),96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($visual);$enc=[Windows.Media.Imaging.PngBitmapEncoder]::new();$enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    $out=[IO.File]::Create($env:SUISHEN_UI_PREVIEW);try{$enc.Save($out)}finally{$out.Dispose()}
}
Remove-CustomList $tempId
$d.Close()
Remove-CustomList $id
Assert ($script:lists.Count -eq 1 -and @($script:tasks | Where-Object listId -eq $id).Count -eq 0 -and $script:tasks.Count -eq 2) 'Deleting list deleted tasks'
$main.Close()
'PASS: tag normalization, actual editor/add/edit/clear, searchable exact tags, recurring/backup preservation, scoped row reuse, local list management and duplicates.'
