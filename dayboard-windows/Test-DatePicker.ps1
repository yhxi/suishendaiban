$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
$theme = [Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Theme.xaml')))
foreach ($windowFile in @('Main.xaml','TaskTemplates.xaml')) {
    $window = [Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $PSScriptRoot $windowFile)))
    [void]$window.Resources.MergedDictionaries.Add($theme)
    $name = if ($windowFile -eq 'Main.xaml') {'DueDate'} else {'TemplateDueDate'}
    $picker = $window.FindName($name)
    [void]$picker.ApplyTemplate()
    if ($picker.CalendarStyle -ne $theme['PickerCalendar']) { throw "$name theme missing" }
}
$calendar = [Windows.Controls.Calendar]::new()
$calendar.Style = $theme['PickerCalendar']
$calendar.Language = [Windows.Markup.XmlLanguage]::GetLanguage('zh-CN')
$calendar.DisplayDate = [datetime]'2026-12-22'
$calendar.SelectedDate = [datetime]'2026-12-22'
$calendar.Measure([Windows.Size]::new(500,500))
$calendar.Arrange([Windows.Rect]::new([Windows.Point]::new(0,0),$calendar.DesiredSize))
$calendar.UpdateLayout()
$item = $calendar.Template.FindName('PART_CalendarItem',$calendar)
$month = $item.Template.FindName('PART_MonthView',$item)
$year = $item.Template.FindName('PART_YearView',$item)
$header = $item.Template.FindName('PART_HeaderButton',$item)
$prev = $item.Template.FindName('PART_PreviousButton',$item)
$next = $item.Template.FindName('PART_NextButton',$item)
if ($month.Children.Count -ne 49 -or $year.Children.Count -ne 12) { throw 'Calendar grid missing cells' }
$selected = @($month.Children | Where-Object {$_ -is [Windows.Controls.Primitives.CalendarDayButton] -and $_.IsSelected})[0]
if (-not $selected -or $selected.Style -ne $theme['PickerDay']) { throw 'Selected date style missing' }
$next.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
if ($calendar.DisplayDate.Month -ne 1 -or $calendar.DisplayDate.Year -ne 2027) { throw 'Next month failed' }
$prev.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
if ($calendar.DisplayDate.Month -ne 12 -or $calendar.DisplayDate.Year -ne 2026) { throw 'Previous month failed' }
$header.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
if ($calendar.DisplayMode -ne 'Year') { throw 'Year view failed' }
$calendar.DisplayMode = 'Month'
$calendar.SelectedDate = [datetime]'2026-12-31'
if ($calendar.SelectedDate -ne [datetime]'2026-12-31') { throw 'Date selection failed' }
'PASS: shared date picker theme, grid, selected day, navigation and year mode'