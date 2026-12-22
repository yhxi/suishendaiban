function Get-BuiltInTaskTemplates {
    [pscustomobject]@{
        name = '出差准备'
        entries = @(
            @{ title = '确认出差行程、会面时间和地点' }
            @{ title = '预订交通和住宿' }
            @{ title = '准备证件、会议资料和充电设备' }
            @{ title = '确认报销要求并保存票据' }
        )
    }
    [pscustomobject]@{
        name = '每周复盘'
        entries = @(
            @{ title = '回顾本周目标和已完成事项' }
            @{ title = '记录做得好的事和遇到的阻碍' }
            @{ title = '整理未完成事项，决定改期或取消' }
            @{ title = '确定下周最重要的三件事' }
        )
    }
}

function Get-TaskTemplatePath {
    Join-Path ([IO.Path]::GetDirectoryName($script:dataFile)) 'task-templates.json'
}

function Read-TaskTemplates {
    $path = Get-TaskTemplatePath
    if (-not [IO.File]::Exists($path)) { return }
    $document = [IO.File]::ReadAllText($path) | ConvertFrom-Json
    if ($document.schemaVersion -ne 1 -or $null -eq $document.templates) {
        throw '无法读取自定义模板。'
    }
    $document.templates
}

function Save-TaskTemplate([string]$name, [object[]]$tasks) {
    $name = $name.Trim()
    if (-not $name -or $name.Length -gt 80) { throw '模板名称须为 1–80 个字符。' }
    if (-not $tasks.Count -or $tasks.Count -gt 100) { throw '请选择 1–100 条待办。' }
    $saved = @(Read-TaskTemplates)
    if ((@(Get-BuiltInTaskTemplates) + $saved).name -contains $name) { throw '已有同名模板，请换一个名称。' }
    $template = [pscustomobject]@{
        name = $name
        entries = @(
            foreach ($task in $tasks) {
                @{ title = [string]$task.title; notes = [string]$task.notes; priority = [int]$task.priority }
            }
        )
    }
    Write-Json (Get-TaskTemplatePath) @{ schemaVersion = 1; templates = @($saved + $template) }
    $template
}

function Update-TemplateSaveButton($window) {
    $window.FindName('SaveTemplate').IsEnabled =
        $window.FindName('TemplateName').Text.Trim().Length -gt 0 -and $window.FindName('SourceTasks').SelectedItems.Count -gt 0
}

function Open-TaskTemplates($owner) {
    $window = Open-Window 'TaskTemplates.xaml'
    $window.Owner = $owner
    $templates = $window.FindName('TemplateList')
    $sources = $window.FindName('SourceTasks')
    $sources.ItemsSource = @(
        foreach ($task in $script:tasks | Sort-Object @{ Expression = { [bool]$_.completedAt } }, @{ Expression = 'updatedAt'; Descending = $true }) {
            $status = if ($task.completedAt) { '已完成' } else { '待完成' }
            [pscustomobject]@{
                title = $task.title
                detail = if ($task.dueDate) { "$status · $($task.dueDate)" } else { $status }
                notes = $task.notes
                priority = $task.priority
            }
        }
    )
    if (-not $sources.Items.Count) { $window.FindName('SaveFeedback').Text = '添加待办后，即可在这里选择并保存为模板。' }
    $templates.Add_SelectionChanged({
        param($sender, $eventArgs)
        $dialog = [Windows.Window]::GetWindow($sender)
        $entries = $sender.SelectedItem.entries
        $preview = $dialog.FindName('TemplatePreview')
        $preview.Items.Clear()
        foreach ($entry in $entries) {
            $title = [Windows.Controls.TextBlock]::new()
            $title.Text = [string]$entry.title
            $title.TextWrapping = 'Wrap'
            $row = [Windows.Controls.ListBoxItem]::new()
            $row.Padding = [Windows.Thickness]::new(7,4,7,4)
            $row.Content = $title
            if ($entry.notes) { $row.ToolTip = [string]$entry.notes }
            [void]$preview.Items.Add($row)
        }
        $apply = $dialog.FindName('ApplyTemplate')
        $apply.IsEnabled = $entries.Count -gt 0
        $apply.Content = if ($apply.IsEnabled) { "添加 $($entries.Count) 条待办" } else { '添加待办' }
    })
    $templates.ItemsSource = @(Get-BuiltInTaskTemplates)
    try { $templates.ItemsSource = @($templates.ItemsSource) + @(Read-TaskTemplates) }
    catch { $window.FindName('SaveFeedback').Text = $_.Exception.Message }
    $templates.SelectedIndex = 0
    $window.FindName('TemplateName').Add_TextChanged({
        param($sender, $eventArgs)
        Update-TemplateSaveButton ([Windows.Window]::GetWindow($sender))
    })
    $sources.Add_SelectionChanged({
        param($sender, $eventArgs)
        Update-TemplateSaveButton ([Windows.Window]::GetWindow($sender))
    })
    $window.FindName('SaveTemplate').Add_Click({
        param($sender, $eventArgs)
        $dialog = [Windows.Window]::GetWindow($sender)
        $name = $dialog.FindName('TemplateName')
        $source = $dialog.FindName('SourceTasks')
        try {
            $template = Save-TaskTemplate $name.Text @($source.Items | Where-Object { $source.SelectedItems.Contains($_) })
            $list = $dialog.FindName('TemplateList')
            $list.ItemsSource = @($list.ItemsSource) + @($template)
            $list.SelectedItem = $template
            $dialog.FindName('SaveFeedback').Text = ''
            $dialog.FindName('UseFeedback').Text = "已保存「$($template.name)」。"
            $name.Clear()
            $source.UnselectAll()
            $dialog.FindName('TemplateTabs').SelectedIndex = 0
        } catch { $dialog.FindName('SaveFeedback').Text = $_.Exception.Message }
    })
    $window.FindName('ApplyTemplate').Add_Click({
        param($sender, $eventArgs)
        $dialog = [Windows.Window]::GetWindow($sender)
        $template = $dialog.FindName('TemplateList').SelectedItem
        $date = $dialog.FindName('TemplateDueDate')
        try {
            if ($date.Text.Trim() -and -not $date.SelectedDate) { throw '请选择有效的到期日。' }
            $due = if ($date.SelectedDate) { $date.SelectedDate.ToString('yyyy-MM-dd') }
            Add-TaskBatch $template.entries $due $null
        } catch { $dialog.FindName('UseFeedback').Text = $_.Exception.Message; return }
        $dialog.DialogResult = $true
    })
    if ($window.ShowDialog()) {
        Refresh-Views
        Set-Status '已从模板添加待办。'
    }
}
