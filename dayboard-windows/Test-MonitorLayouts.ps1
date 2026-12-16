$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
. "$PSScriptRoot\MonitorLayouts.ps1"
function Assert-That($ok,[string]$label) { if(-not $ok){throw $label} }
$primary=[pscustomobject]@{name='DISPLAY1';primary=$true;x=0;y=0;width=1440;height=960;left=0;top=0;right=1440;bottom=920}
$left=[pscustomobject]@{name='DISPLAY2';primary=$false;x=-1280;y=-200;width=1280;height=1024;left=-1280;top=-200;right=0;bottom=784}
$single=New-CardMonitorTopology @($primary)
$dual=New-CardMonitorTopology @($left,$primary)
$reordered=New-CardMonitorTopology @($primary,$left)
Assert-That ($dual.key -eq $reordered.key -and $dual.key -ne $single.key) 'Display order incorrectly affects the configuration key'
$topology=Resolve-CardMonitorPosition $dual -1000 -120 310 220
Assert-That ($topology.left -eq -1000 -and $topology.top -eq -120) 'Negative-origin coordinates not preserved'
$above=[pscustomobject]@{name='DISPLAY3';primary=$false;x=10;y=-850;width=1400;height=850;left=10;top=-850;right=1410;bottom=0}
$offset=New-CardMonitorTopology @($primary,$above)
$p=Resolve-CardMonitorPosition $offset -1000 -120 310 220
Assert-That ($p.left -ge 0 -and $p.top -ge 0) 'A gap in the virtual screen was treated as an actual monitor'
$script:layout=[pscustomobject]@{ pinned=$true; onDesktop=$false }
$script:cardMonitorTopology=$dual
$card=[Windows.Window]::new()
$card.ShowActivated=$false
$card.Topmost=$true
$card.Tag='calendar'
$card.Width=310; $card.Height=220; $card.Left=-1000; $card.Top=-120
$script:cards=@{calendar=$card}
try {
    Save-CardMonitorPosition $dual 'calendar' $card.Left $card.Top
    Assert-That (Update-CardMonitorTopology $single) 'Monitor loss not recognized'
    Assert-That ($card.Left -ge $primary.left -and $card.Top -ge $primary.top -and
        $card.Left+$card.Width -le $primary.right -and $card.Top+$card.Height -le $primary.bottom) 'Card not moved to visible work area'
    $card.Left=790; $card.Top=115
    Save-CardMonitorPosition $single 'calendar' $card.Left $card.Top
    Assert-That (Update-CardMonitorTopology $dual) 'Monitor rejoin not recognized'
    Assert-That ($card.Left -eq -1000 -and $card.Top -eq -120) 'Rejoin did not restore dual-monitor location'
    Assert-That (Update-CardMonitorTopology $single) 'Second disconnect not recognized'
    Assert-That ($card.Left -eq 790 -and $card.Top -eq 115) 'Single-monitor layout was not remembered independently'
    $script:layout = $script:layout | ConvertTo-Json -Depth 5 | ConvertFrom-Json
    $saved=Find-CardMonitorPosition $dual 'calendar'
    Assert-That ($saved.left -eq -1000 -and $saved.top -eq -120) 'Position did not survive the real layout JSON depth'
    Assert-That ($card.Width -eq 310 -and $card.Height -eq 220 -and $card.Topmost -and -not $card.ShowActivated -and -not $card.IsVisible) 'Display change altered size, layer, or focus'
    Assert-That (-not (Update-CardMonitorTopology $single)) 'Unchanged topology performed unnecessary restoration'
    $small=[pscustomobject]@{name='DISPLAY1';primary=$true;x=0;y=0;width=1440;height=960;left=0;top=0;right=1440;bottom=170}
    $workOnly=New-CardMonitorTopology @($small)
    Assert-That ($workOnly.key -eq $single.key) 'Work-area-only change created a new display profile'
    Assert-That (-not (Update-CardMonitorTopology $workOnly)) 'Work-area-only change was treated as a new configuration'
    Assert-That ($card.Top -eq 0 -and $card.Height -eq 220) 'Oversized card header should remain accessible without resizing'
    Assert-That ((Find-CardMonitorPosition $single 'calendar').top -eq 115) 'Work-area clamp overwrote the stored preferred position'
} finally { $card.Close() }
'PASS: negative origins, virtual-screen gap, disconnect/reconnect, independent positions, persisted JSON, size/layer and no show or activation.'
