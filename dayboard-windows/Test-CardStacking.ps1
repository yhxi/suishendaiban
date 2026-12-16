[Console]::OutputEncoding=[Text.Encoding]::UTF8
$ErrorActionPreference='Stop'
$p=$PSScriptRoot
Add-Type -AssemblyName PresentationFramework
Add-Type -Path "$p\CardStacking.cs"
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class CardLayerTestNative {
    [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr hwnd, uint command);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    public static bool Precedes(IntPtr earlier, IntPtr later) {
        for (var w = GetWindow(later, 3); w != IntPtr.Zero; w = GetWindow(w, 3)) if (w == earlier) return true;
        return false;
    }
}
'@
function Assert-That($ok,[string]$label) { if(-not $ok){throw $label} }
$pt=$null;$pe=$null
$ast=[Management.Automation.Language.Parser]::ParseFile("$p\Dayboard.ps1",[ref]$pt,[ref]$pe)
Assert-That ($pe.Count -eq 0) 'Script parser rejected candidate'
foreach($n in 'Get-DefaultLayout','Set-CardLayer','Save-CardLayer') {
    $def=$ast.Find({param($a) $a -is [Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq $n},$true)
    Assert-That ($null -ne $def) "Function missing: $n"
    . ([scriptblock]::Create($def.Extent.Text))
}
$card=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText("$p\Mini.xaml"));$peer=[Windows.Window]::new()
$script:cards=@{calendar=$card}
$script:layout=Get-DefaultLayout
$layoutFile='fake-layout'
$script:lastWritten=$null
function Write-Json($f,$draft) { Assert-That ($f -eq 'fake-layout') 'Writer attempted a real path'; $script:lastWritten=$draft }
function Set-Status($message) { throw $message }
$hook=$ast.Find({param($a) $a -is [Management.Automation.Language.InvokeMemberExpressionAst] -and $a.Member.Value -eq 'Add_SourceInitialized' -and $a.Extent.Text -match 'KeepBelowOrdinaryWindows'},$true)
Assert-That ($null -ne $hook) 'Native Z-order hook missing'
. ([scriptblock]::Create($hook.Extent.Text))
$hwnd=[Windows.Interop.WindowInteropHelper]::new($card).EnsureHandle()
$peerHandle=[Windows.Interop.WindowInteropHelper]::new($peer).EnsureHandle()
$script:normalPosition = [IntPtr]::new(-1)
[Windows.Interop.HwndSource]::FromHwnd($hwnd).AddHook([Windows.Interop.HwndSourceHook]{
    param($h,$m,$w,$l,[ref]$handled)
    if($m -eq 0x47 -and !$script:layout.onDesktop) {
        $script:normalPosition=[Runtime.InteropServices.Marshal]::ReadIntPtr($l,[IntPtr]::Size)
    }
    [IntPtr]::Zero
})
Assert-That (![CardLayerTestNative]::IsWindowVisible($hwnd) -and ![CardLayerTestNative]::IsWindowVisible($peerHandle)) 'Test windows became visible'
function Mode-IsChecked([string]$t) { [bool]($card.FindName('CardSurface').ContextMenu.Items|Where-Object Tag -eq $t|Select-Object -First 1).IsChecked }
Save-CardLayer pin
Assert-That ($card.Topmost -and $script:lastWritten.pinned -and !$script:lastWritten.onDesktop -and (Mode-IsChecked pin)) 'Topmost failed'
Save-CardLayer bottom
Assert-That (!$card.Topmost -and !$script:lastWritten.pinned -and $script:lastWritten.onDesktop -and (Mode-IsChecked bottom)) 'Desktop mode failed'
Assert-That ([CardLayerTestNative]::Precedes($peerHandle,$hwnd)) 'Card is not below other window'
Assert-That ([CardLayerTestNative]::SetWindowPos($hwnd,[IntPtr]::Zero,0,0,0,0,0x13)) 'Test reordering call failed'
Assert-That ([CardLayerTestNative]::Precedes($peerHandle,$hwnd)) 'Desktop mode let an ordinary reordering raise card'
Save-CardLayer normal
Assert-That (!$card.Topmost -and !$script:lastWritten.onDesktop -and (Mode-IsChecked normal)) 'Normal mode failed'
Assert-That ([CardLayerTestNative]::SetWindowPos($hwnd,[IntPtr]::Zero,0,0,0,0,0x13)) 'Normal raise call failed'
Assert-That ($script:normalPosition -ne [IntPtr]::new(1) -or [CardLayerTestNative]::Precedes($hwnd,$peerHandle)) 'Normal mode still forces HWND_BOTTOM'
$settings=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText("$p\Settings.xaml"))
Assert-That ($settings.FindName('CardLayer').Items.Count -eq 3) 'Settings missing modes'
$settings.Close(); $card.Close();$peer.Close()
'PASS: hidden native windows verified bottom placement, resistance to raise, opt out, topmost, and persisted mutually exclusive modes.'
