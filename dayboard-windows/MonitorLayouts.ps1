# Work-area dimensions are WPF units, including screens left/above the primary monitor.
function Get-CardMonitorTopology {
    try {
        if (-not ('Windows.Forms.Screen' -as [type])) { Add-Type -AssemblyName System.Windows.Forms }
        $desktop = [Windows.Forms.Screen]::PrimaryScreen
        if (-not $desktop) { return }
        $sx = [double][Windows.SystemParameters]::PrimaryScreenWidth / $desktop.Bounds.Width
        $sy = [double][Windows.SystemParameters]::PrimaryScreenHeight / $desktop.Bounds.Height
        if ($sx -le 0 -or $sy -le 0) { return }
        $screens = @([Windows.Forms.Screen]::AllScreens | Sort-Object DeviceName | ForEach-Object {
            $b=$_.Bounds; $w=$_.WorkingArea
            [pscustomobject]@{
                name=[string]$_.DeviceName; primary=$_.Primary
                x=$b.X*$sx; y=$b.Y*$sy; width=$b.Width*$sx; height=$b.Height*$sy
                left=$w.Left*$sx; top=$w.Top*$sy; right=$w.Right*$sx; bottom=$w.Bottom*$sy
            }
        })
        if ($screens.Count) { New-CardMonitorTopology $screens }
    } catch { }
}

function New-CardMonitorTopology([object[]]$screens) {
    $keyParts=foreach ($screen in $screens | Sort-Object name) {
        'name={0},primary={1},origin={2:F1}/{3:F1},size={4:F1}/{5:F1}' -f $screen.name,$screen.primary,$screen.x,$screen.y,$screen.width,$screen.height
    }
    $workParts=foreach ($screen in $screens | Sort-Object name) {
        '{0:F1}/{1:F1}/{2:F1}/{3:F1}' -f $screen.left,$screen.top,$screen.right,$screen.bottom
    }
    $keyText=$keyParts -join ';'
    $hash=[Security.Cryptography.SHA256]::Create()
    try { $key=[BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($keyText))).Replace('-','') }
    finally { $hash.Dispose() }
    [pscustomobject]@{ key=$key; workKey=($workParts -join ';'); screens=$screens }
}

function Resolve-CardMonitorPosition($topology, [double]$left, [double]$top, [double]$width, [double]$height) {
    if (-not $topology -or -not $topology.screens.Count -or [double]::IsNaN($left) -or [double]::IsNaN($top)) { return }
    $chosen=$null
    $largest=0.0
    foreach ($screen in $topology.screens) {
        if ($screen.right -le $screen.left -or $screen.bottom -le $screen.top) { continue }
        $intersectWidth=[Math]::Max(0,[Math]::Min($left+$width,$screen.right)-[Math]::Max($left,$screen.left))
        $intersectHeight=[Math]::Max(0,[Math]::Min($top+$height,$screen.bottom)-[Math]::Max($top,$screen.top))
        $area=$intersectWidth*$intersectHeight
        if ($area -gt $largest) { $largest=$area; $chosen=$screen }
    }
    if (-not $chosen) { $chosen=$topology.screens | Where-Object primary | Select-Object -First 1 }
    if (-not $chosen) { $chosen=$topology.screens[0] }
    $maxLeft=[Math]::Max($chosen.left,$chosen.right-$width)
    $maxTop=[Math]::Max($chosen.top,$chosen.bottom-$height)
    [pscustomobject]@{
        left=[Math]::Max($chosen.left,[Math]::Min($left,$maxLeft))
        top=[Math]::Max($chosen.top,[Math]::Min($top,$maxTop))
    }
}

function Get-CardMonitorProfiles {
    if (-not $script:layout.monitorProfiles -or $script:layout.monitorProfiles -isnot [pscustomobject]) {
        $script:layout | Add-Member -Force -NotePropertyName monitorProfiles -NotePropertyValue ([pscustomobject]@{})
    }
    $script:layout.monitorProfiles
}

function Find-CardMonitorPosition($topology,[string]$kind) {
    if (-not $topology) { return }
    $profile=(Get-CardMonitorProfiles).PSObject.Properties[$topology.key]
    if ($profile -and $profile.Value -is [pscustomobject]) {
        $card=$profile.Value.PSObject.Properties[$kind]
        if ($card -and $card.Value.left -is [ValueType] -and $card.Value.top -is [ValueType]) { $card.Value }
    }
}

function Save-CardMonitorPosition($topology,[string]$kind,[double]$left,[double]$top) {
    if (-not $topology -or [double]::IsNaN($left) -or [double]::IsNaN($top) -or
        [double]::IsInfinity($left) -or [double]::IsInfinity($top)) { return }
    $profiles=Get-CardMonitorProfiles
    $property=$profiles.PSObject.Properties[$topology.key]
    if (-not $property -or $property.Value -isnot [pscustomobject]) {
        if (@($profiles.PSObject.Properties | ForEach-Object { $_ }).Count -ge 24) {
            $first=$profiles.PSObject.Properties | Select-Object -First 1
            if ($first) { $profiles.PSObject.Properties.Remove($first.Name) }
        }
        $profiles | Add-Member -Force -NotePropertyName $topology.key -NotePropertyValue ([pscustomobject]@{})
        $property=$profiles.PSObject.Properties[$topology.key]
    }
    $property.Value | Add-Member -Force -NotePropertyName $kind -NotePropertyValue ([pscustomobject]@{left=$left;top=$top})
}

function Set-CardMonitorPosition($card,$topology,[bool]$restoreSaved) {
    $point = if ($restoreSaved) { Find-CardMonitorPosition $topology ([string]$card.Tag) }
    if (-not $point) { $point=[pscustomobject]@{left=$card.Left;top=$card.Top} }
    $width=if ($card.ActualWidth -gt 0) { $card.ActualWidth } else { $card.Width }
    $height=if ($card.ActualHeight -gt 0) { $card.ActualHeight } else { $card.Height }
    $visible=Resolve-CardMonitorPosition $topology $point.left $point.top $width $height
    if ($visible) {
        if ([Math]::Abs($card.Left-$visible.left) -gt 0.1) { $card.Left=$visible.left }
        if ([Math]::Abs($card.Top-$visible.top) -gt 0.1) { $card.Top=$visible.top }
    }
}

function Update-CardMonitorTopology($current) {
    if (-not $current) { return $false }
    $changedLayout = -not $script:cardMonitorTopology -or $script:cardMonitorTopology.key -ne $current.key
    if (-not $changedLayout -and $script:cardMonitorTopology.workKey -eq $current.workKey) { return $false }
    $script:cardMonitorTopology=$current
    foreach ($card in @($script:cards.Values)) {
        Set-CardMonitorPosition $card $current $true
        # Do not replace the saved position on a mere taskbar/work-area change.
        if ($changedLayout -and -not (Find-CardMonitorPosition $current ([string]$card.Tag))) {
            Save-CardMonitorPosition $current ([string]$card.Tag) $card.Left $card.Top
        }
    }
    return $changedLayout
}

function Save-OpenCardMonitorPosition($card) {
    # If Windows moved the card after a disconnect before our next poll, do not overwrite the
    # previous configuration with those emergency coordinates.
    $current=Get-CardMonitorTopology
    if ($current -and $script:cardMonitorTopology -and $current.key -eq $script:cardMonitorTopology.key) {
        Save-CardMonitorPosition $current ([string]$card.Tag) $card.Left $card.Top
    }
}
