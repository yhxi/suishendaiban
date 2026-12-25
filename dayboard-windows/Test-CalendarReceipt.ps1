$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'CalendarEvents.ps1')
$script:called=@()
$script:reject=$false
$script:payload=[pscustomobject]@{
    snapshotId='ca89b94f4e5c49aab9314ad88ecbc000'
    windowsReceivedAt=$null
    events=@([pscustomobject]@{id='opaque';title='Test';startMs=1797292800000L;endMs=1797292860000L;allDay=$false})
}
function Invoke-CloudTasks($token,$method,$path,$body) {
    $script:called += "$method $path"
    if ($method -eq 'GET') { return $script:payload }
    if ($body.snapshotId -cne $script:payload.snapshotId) { throw 'Incorrect receipt identifier' }
    if ($script:reject) { throw 'Simulate network failure' }
}
function Assert-Receipt($condition,[string]$message) { if (-not $condition) { throw $message } }
$result = Receive-PhoneCalendarSnapshot 'synthetic'
Assert-Receipt ($result.events.Count -eq 1) 'Valid event not read'
Assert-Receipt (($script:called -join ',') -eq 'GET /v1/calendar-events,POST /v1/calendar-events/ack') 'Missing or wrong receipt'
$script:called=@()
$script:reject=$true
Assert-Receipt ((Receive-PhoneCalendarSnapshot 'synthetic').events.Count -eq 1) 'Receipt failure blocked successful read'
$script:called=@()
$script:payload.windowsReceivedAt='2026-12-16T03:20:00Z'
$null=Receive-PhoneCalendarSnapshot 'synthetic'
Assert-Receipt ($script:called.Count -eq 1) 'Already acknowledged snapshot generated extra traffic'
$script:called=@()
$script:payload.windowsReceivedAt=$null
$original=$script:payload.events
$script:payload.events=@([pscustomobject]@{id='broken'})
$null=Receive-PhoneCalendarSnapshot 'synthetic'
Assert-Receipt ($script:called.Count -eq 1) 'Invalid content acknowledged'
$script:called=@()
$script:payload.events=@()
$null=Receive-PhoneCalendarSnapshot 'synthetic'
Assert-Receipt ($script:called.Count -eq 2) 'Valid empty snapshot did not acknowledge clearing'
$script:called=@()
$script:payload.events=$original
$script:payload.PSObject.Properties.Remove('snapshotId')
$null=Receive-PhoneCalendarSnapshot 'synthetic'
Assert-Receipt ($script:called.Count -eq 1) 'Old backend must remain compatible'

function Get-CloudSession { $script:polls++ }
$script:polls=0
$script:account='synthetic'
$script:filter='CalendarFilter'
$main=[pscustomobject]@{IsVisible=$true;WindowState='Normal'}
$script:cards=@{calendar=[pscustomobject]@{IsVisible=$true}}
$script:phoneCalendarLastCheck=[datetime]::UtcNow.AddSeconds(-11)
Update-PhoneCalendarSync
Assert-Receipt ($script:polls -eq 1) 'Foreground calendar did not pull after ten seconds'
Update-PhoneCalendarSync
Assert-Receipt ($script:polls -eq 1) 'Foreground calendar pulled again before ten seconds'
$main.WindowState='Minimized'
$script:phoneCalendarLastCheck=[datetime]::UtcNow.AddSeconds(-11)
Update-PhoneCalendarSync
Assert-Receipt ($script:polls -eq 1) 'Desktop card should retain the slower pull interval'
$script:phoneCalendarLastCheck=[datetime]::UtcNow.AddSeconds(-61)
Update-PhoneCalendarSync
Assert-Receipt ($script:polls -eq 2) 'Visible desktop card stopped polling'
$script:cards.calendar.IsVisible=$false
$script:phoneCalendarLastCheck=[datetime]::UtcNow.AddSeconds(-61)
Update-PhoneCalendarSync
Assert-Receipt ($script:polls -eq 2) 'Calendar pulled with no calendar surface visible'
'PASS: receipt success, retry, dedup, invalid data, empty snapshot, old backend and polling cadence.'
