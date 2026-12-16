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
    [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr hwnd);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern uint GetWindowLong(IntPtr hwnd, int field);
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    public static Rect Rectangle(IntPtr hwnd) { Rect rect; if (!GetWindowRect(hwnd, out rect)) throw new InvalidOperationException(); return rect; }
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

# Independent hidden native host, no Explorer mutations or visible windows.
$hostParams=[Windows.Interop.HwndSourceParameters]::new('Dayboard hidden test host')
$hostParams.WindowStyle=[int]::MinValue
$hostParams.Width=680
$hostParams.Height=524
$hostParams.PositionX=70
$hostParams.PositionY=50
$holder=[Windows.Interop.HwndSource]::new($hostParams)
$mini=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText("$p\Mini.xaml"))
$mini.Left=145
$mini.Top=115
$mini.Width=340
$mini.Height=280
$miniHwnd=[Windows.Interop.WindowInteropHelper]::new($mini).EnsureHandle()
$bf=[Reflection.BindingFlags]::NonPublic -bor [Reflection.BindingFlags]::Static
$attach=[CardStacking].GetMethod('TryAttachTo',$bf)
$move=[CardStacking].GetMethod('MoveHostedTo',$bf)
Assert-That ([CardLayerTestNative]::SetWindowPos($miniHwnd,[IntPtr]::Zero,145,115,340,280,0x14)) 'Cannot establish hidden WPF test bounds'
$old=[CardLayerTestNative]::Rectangle($miniHwnd)
$style=[CardLayerTestNative]::GetWindowLong($miniHwnd,-16)
Assert-That $mini.AllowsTransparency 'Synthetic card is not the real transparent WPF window'
Assert-That ($attach.Invoke($null,@($miniHwnd,$holder.Handle))) 'Unable to host actual transparent card offscreen'
Assert-That ([CardLayerTestNative]::GetParent($miniHwnd) -eq $holder.Handle) 'Wrong host'
Assert-That (([CardLayerTestNative]::GetWindowLong($miniHwnd,-16) -band 0x40000000) -ne 0) 'Missing WS_CHILD'
$r=[CardLayerTestNative]::Rectangle($miniHwnd)
Assert-That ($r.Left -eq $old.Left -and $r.Top -eq $old.Top -and $r.Right -eq $old.Right -and $r.Bottom -eq $old.Bottom) 'Attachment shifted the screen rectangle'
Assert-That ($move.Invoke($null,@($miniHwnd,155,135))) 'Hosted move failed'
$moved=[CardLayerTestNative]::Rectangle($miniHwnd)
Assert-That ($moved.Left -eq 155 -and $moved.Top -eq 135) 'Hosted move lost screen coordinates'
Assert-That ($move.Invoke($null,@($miniHwnd,-1000,-1000))) 'Host-bound move failed'
$clamped=[CardLayerTestNative]::Rectangle($miniHwnd)
Assert-That ($clamped.Left -eq 70 -and $clamped.Top -eq 50) 'Host-bound move not clamped'
Assert-That ([CardStacking]::TryUnhost($miniHwnd)) 'Detach failed'
Assert-That ([CardLayerTestNative]::GetParent($miniHwnd) -eq [IntPtr]::Zero) 'Detach retained parent'
Assert-That ([CardLayerTestNative]::GetWindowLong($miniHwnd,-16) -eq $style) 'Detach did not restore styles'
$after=[CardLayerTestNative]::Rectangle($miniHwnd)
Assert-That ($after.Left -eq $clamped.Left -and $after.Top -eq $clamped.Top -and $after.Right -eq $clamped.Right -and $after.Bottom -eq $clamped.Bottom) 'Detach shifted coordinates'
Assert-That (![CardLayerTestNative]::IsWindowVisible($miniHwnd) -and ![CardLayerTestNative]::IsWindowVisible($holder.Handle)) 'One of our test windows was shown'
$mini.Close(); $holder.Dispose()
'PASS: actual WPF transparency, desktop host round-trip, styles, move/clamp and screen geometry.'
