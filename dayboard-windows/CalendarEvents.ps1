
function Convert-PhoneCalendarEvent($raw) {
    try {
        if (-not $raw.id -or -not $raw.title -or $raw.startMs -isnot [ValueType] -or $raw.endMs -isnot [ValueType]) { return }
        if ($raw.allDay -eq $true -and $raw.allDayStart -and $raw.allDayEnd) {
            $format = 'yyyy-MM-dd'
            $culture = [Globalization.CultureInfo]::InvariantCulture
            $start = [DateTime]::ParseExact($raw.allDayStart, $format, $culture)
            $end = [DateTime]::ParseExact($raw.allDayEnd, $format, $culture)
        } elseif ($raw.allDay -eq $true) {
            $start = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$raw.startMs).UtcDateTime.Date
            $end = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$raw.endMs).UtcDateTime
        } else {
            $start = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$raw.startMs).LocalDateTime
            $end = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$raw.endMs).LocalDateTime
        }
        if ($end -lt $start) { return }
        [pscustomobject]@{ title=[string]$raw.title; start=$start; end=$end; allDay=($raw.allDay -eq $true) }
    } catch {}
}

function Get-PhoneCalendarDay([object[]]$events, [datetime]$day) {
    $day = $day.Date
    $tomorrow = $day.AddDays(1)
    foreach ($event in $events) {
        if ($event.start -ge $tomorrow -or $event.end -lt $day -or ($event.end -eq $day -and ($event.start -lt $day -or $event.allDay))) { continue }
        $time = if ($event.allDay) { '全天' } else {
            $a = if ($event.start -lt $day) { '00:00' } else { $event.start.ToString('HH:mm') }
            $b = if ($event.end -ge $tomorrow) { '24:00' } else { $event.end.ToString('HH:mm') }
            if ($a -eq $b) { $a } else { "$a–$b" }
        }
        "$time  $($event.title)"
    }
}

function Reset-PhoneCalendar {
    $script:phoneCalendarGeneration++
    $script:phoneCalendarEvents=@()
    $script:phoneCalendarContentKey=''
    $script:phoneCalendarRevision++
    $script:phoneCalendarStatus=''
    $script:phoneCalendarLastCheck=[datetime]::MinValue
}

function Update-PhoneCalendarView {
    if ($script:filter -ne 'CalendarFilter' -or $main.FindName('MainCalendarPanel').Visibility -ne 'Visible') { return }
    $rows=$main.FindName('PhoneCalendarRows')
    $panel=$main.FindName('PhoneCalendarPanel')
    if (-not $rows -or -not $panel) { return }
    $entries=@(Get-PhoneCalendarDay $script:phoneCalendarEvents $script:calendarDate)
    $panel.Visibility = if ($entries.Count) { 'Visible' } else { 'Collapsed' }
    $value = $entries -join [Environment]::NewLine
    if ($entries.Count -and $script:phoneCalendarStatus) { $value += [Environment]::NewLine + $script:phoneCalendarStatus }
    if ($rows.Text -cne $value) { $rows.Text=$value }
}

function Receive-PhoneCalendarSnapshot([string]$token) {
    $payload=Invoke-CloudTasks $token 'GET' '/v1/calendar-events'
    if ($null -eq $payload.PSObject.Properties['events'] -or $payload.events -isnot [array]) { throw 'Invalid calendar snapshot' }
    $events=@($payload.events | ForEach-Object { Convert-PhoneCalendarEvent $_ } | Sort-Object start)
    $snapshotId=[string]$payload.snapshotId
    if ($snapshotId -cmatch '\A[a-f0-9]{32}\z' -and -not $payload.windowsReceivedAt -and
        $events.Count -eq @($payload.events).Count) {
        try { [void](Invoke-CloudTasks $token 'POST' '/v1/calendar-events/ack' @{snapshotId=$snapshotId}) }
        catch { } # Keep the read-only calendar usable; retry acknowledgement on the next pull.
    }
    [pscustomobject]@{ events=$events }
}

function Update-PhoneCalendarSync {
    if ($script:phoneCalendarWorker -and $script:phoneCalendarWorker.call.IsCompleted) {
        $worker=$script:phoneCalendarWorker
        $script:phoneCalendarWorker=$null
        try {
            $result=$worker.engine.EndInvoke($worker.call)
            if ($worker.generation -eq $script:phoneCalendarGeneration) {
                if ($result.Count -ne 1 -or $worker.engine.HadErrors) { throw 'Calendar GET failed' }
                $events=@($result[0].events)
                $contentKey=ConvertTo-Json -InputObject $events -Depth 3 -Compress
                $changed=$contentKey -cne $script:phoneCalendarContentKey
                $script:phoneCalendarEvents=$events
                $script:phoneCalendarContentKey=$contentKey
                $script:phoneCalendarStatus=''
                Update-PhoneCalendarView
                if ($changed) {
                    $script:phoneCalendarRevision++
                    if ($script:filter -eq 'BrowseFilter') { Refresh-Views }
                    elseif ($script:cards -and $script:cards.ContainsKey('calendar')) { Show-Calendar $script:cards['calendar'] }
                    if ($script:filter -eq 'CalendarFilter') { Show-Calendar $main $true }
                }
            }
        } catch {
            if ($worker.generation -eq $script:phoneCalendarGeneration) {
                $script:phoneCalendarStatus='暂未更新手机日程。'
                Update-PhoneCalendarView
            }
        } finally { $worker.engine.Dispose() }
    }
    $eventCardOpen = $script:cards -and $script:cards.ContainsKey('nextEvent') -and $script:cards['nextEvent'].IsVisible
    if ($eventCardOpen) { Update-NextEventCard $script:cards['nextEvent'] }
    $mainCalendarOpen = $script:filter -in @('CalendarFilter','BrowseFilter') -and $main.IsVisible -and $main.WindowState -ne 'Minimized'
    $calendarCardOpen = $script:cards -and $script:cards.ContainsKey('calendar') -and $script:cards['calendar'].IsVisible
    if ($script:smokeMode -or (-not $mainCalendarOpen -and -not $eventCardOpen -and -not $calendarCardOpen) -or
        -not $script:account -or $script:phoneCalendarWorker) { return }
    $intervalSeconds = if ($mainCalendarOpen) { 10 } else { 60 }
    $now = [datetime]::UtcNow
    if (($now - $script:phoneCalendarLastCheck).TotalSeconds -lt $intervalSeconds) { return }
    $script:phoneCalendarLastCheck=$now
    $engine=$null
    try {
        $session=Get-CloudSession
        if (-not $session.token) { return }
        $engine=[PowerShell]::Create()
        [void]$engine.AddScript({
            param($cloudCode,$calendarCode,$token)
            $ErrorActionPreference='Stop'
            . ([scriptblock]::Create($cloudCode))
            . ([scriptblock]::Create($calendarCode))
            Receive-PhoneCalendarSnapshot $token
        }.ToString()).AddArgument((Read-AppResource 'CloudTasks.ps1')).AddArgument((Read-AppResource 'CalendarEvents.ps1')).AddArgument($session.token)
        $script:phoneCalendarWorker=@{engine=$engine;call=$engine.BeginInvoke();generation=$script:phoneCalendarGeneration}
    } catch {
        if ($engine) { $engine.Dispose() }
        $script:phoneCalendarStatus='暂未更新手机日程。'
        Update-PhoneCalendarView
    }
}

function Initialize-PhoneCalendar($window) {
    $script:phoneCalendarGeneration=0
    Reset-PhoneCalendar
    $script:phoneCalendarTimer=[Windows.Threading.DispatcherTimer]::new()
    $script:phoneCalendarTimer.Interval=[TimeSpan]::FromSeconds(1)
    $script:phoneCalendarTimer.Add_Tick({ Update-PhoneCalendarSync })
    $window.Add_Closed({
        $script:phoneCalendarTimer.Stop()
        if ($script:phoneCalendarWorker) {
            # Process shutdown terminates the remaining read. Do not block on the network.
            $worker=$script:phoneCalendarWorker
            if ($worker.call.IsCompleted) { $worker.engine.Dispose() }
            else { try { [void]$worker.engine.BeginStop($null,$null) } catch {} }
            $script:phoneCalendarWorker=$null
        }
    })
    $script:phoneCalendarTimer.Start()
}

function Get-PhoneCalendarBrowseDays([object[]]$events, [datetime]$today, [string]$query,
    [datetime]$first = $today.Date.AddDays(-365), [datetime]$last = $today.Date.AddDays(365)) {
    $days=@{}
    $culture=[Globalization.CultureInfo]::InvariantCulture
    foreach ($event in $events) {
        if ($query -and $event.title.IndexOf($query, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
        $start=if ($event.start.Date -gt $first) { $event.start.Date } else { $first }
        $end=if ($event.end.Date -lt $last) { $event.end.Date } else { $last }
        for ($date=$start; $date -le $end; $date=$date.AddDays(1)) {
            $entry=Get-PhoneCalendarDay @($event) $date
            if (-not $entry) { continue }
            $key=$date.ToString('yyyy-MM-dd', $culture)
            if (-not $days.ContainsKey($key)) { $days[$key]=[Collections.Generic.List[string]]::new() }
            $days[$key].Add($entry)
        }
    }
    $days
}
