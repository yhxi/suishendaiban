$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
$source = Join-Path $PSScriptRoot 'Dayboard.ps1'
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($source,[ref]$tokens,[ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
$wanted = @('New-PomodoroState','Get-PomodoroPhaseSeconds','Step-Pomodoro','Paint-PomodoroCard','Update-PomodoroCard','Initialize-PomodoroCard')
foreach ($fn in $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst]},$false)) {
    if ($fn.Name -in $wanted) { . ([scriptblock]::Create($fn.Extent.Text)) }
}
function Assert-True([bool]$condition,[string]$description) { if (-not $condition) { throw $description } }
$t = [DateTimeOffset]::Parse('2031-01-01T08:00:00Z')
$state = New-PomodoroState
Assert-True ($state.remaining -eq 1500 -and $null -eq $state.deadline) 'initial focus'
Assert-True (-not (Step-Pomodoro $state 'toggle' $t)) 'start not completion'
Assert-True ($state.deadline -eq $t.AddMinutes(25)) 'absolute deadline'
[void](Step-Pomodoro $state 'toggle' $t.AddSeconds(123.5))
Assert-True ($state.remaining -eq 1376.5 -and $null -eq $state.deadline) 'pause keeps exact fraction'
[void](Step-Pomodoro $state 'toggle' $t.AddHours(2))
Assert-True ($state.deadline -eq $t.AddHours(2).AddSeconds(1376.5)) 'restart from pause'
$done = Step-Pomodoro $state 'tick' $t.AddHours(4)
Assert-True ($done -and $state.phase -eq 'break' -and $state.remaining -eq 300 -and $null -eq $state.deadline) 'late tick completes once, break stays stopped'
Assert-True (-not (Step-Pomodoro $state 'tick' $t.AddHours(5))) 'cue not repeated'
[void](Step-Pomodoro $state 'toggle' $t.AddHours(5))
Assert-True (Step-Pomodoro $state 'tick' $t.AddHours(5).AddMinutes(5)) 'break completes'
Assert-True ($state.phase -eq 'focus' -and $state.remaining -eq 1500 -and $null -eq $state.deadline) 'focus ready'
[void](Step-Pomodoro $state 'toggle' $t)
[void](Step-Pomodoro $state 'reset' $t.AddSeconds(1))
Assert-True ($state.remaining -eq 1500 -and $null -eq $state.deadline) 'reset stops timer'
$script:smokeMode = $true
$script:cards = @{}
[xml]$xaml = Get-Content (Join-Path $PSScriptRoot 'Mini.xaml') -Raw -Encoding UTF8
$card = [Windows.Markup.XamlReader]::Load([Xml.XmlNodeReader]::new($xaml))
Initialize-PomodoroCard $card
$toggle = $card.FindName('PomodoroToggle')
$reset = $card.FindName('PomodoroReset')
Assert-True ($card.FindName('PomodoroTime').Text -eq '25:00') 'offscreen display'
$toggle.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
Assert-True ($script:pomodoroTimer.IsEnabled -and $null -ne $script:pomodoroState.deadline) 'offscreen start button'
$card2 = [Windows.Markup.XamlReader]::Load([Xml.XmlNodeReader]::new($xaml))
$deadline = $script:pomodoroState.deadline
Initialize-PomodoroCard $card2
Assert-True ($script:pomodoroState.deadline -eq $deadline) 'card recreation preserves timer'
$card2.FindName('PomodoroReset').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
Assert-True (-not $script:pomodoroTimer.IsEnabled -and $null -eq $script:pomodoroState.deadline) 'offscreen reset button'
Write-Output 'Pomodoro deterministic state and offscreen WPF tests passed'
