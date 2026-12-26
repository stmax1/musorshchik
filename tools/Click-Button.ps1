param([int]$ProcessId, [string]$TextLike)
# Test: press a button of the app window by its text (BM_CLICK), close a message box if one pops up.
Add-Type @'
using System; using System.Runtime.InteropServices; using System.Text;
public static class BtnClick {
  public delegate bool EnumProc(IntPtr h, IntPtr p);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
  [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr p);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
}
'@
$script:btn = [IntPtr]::Zero
$child = [BtnClick+EnumProc]{ param($h, $p)
  $sb = New-Object Text.StringBuilder 256; [void][BtnClick]::GetWindowText($h, $sb, 256)
  $cl = New-Object Text.StringBuilder 64; [void][BtnClick]::GetClassName($h, $cl, 64)
  if ($cl.ToString() -eq 'Button' -and $sb.ToString() -like $TextLike) { $script:btn = $h; return $false }
  return $true }
$top = [BtnClick+EnumProc]{ param($h, $p)
  $w = 0; [void][BtnClick]::GetWindowThreadProcessId($h, [ref]$w)
  if ($w -eq $ProcessId) { [void][BtnClick]::EnumChildWindows($h, $child, [IntPtr]::Zero) }
  return $true }
[void][BtnClick]::EnumWindows($top, [IntPtr]::Zero)
if ($btn -eq [IntPtr]::Zero) { throw "button not found: $TextLike" }
[void][BtnClick]::PostMessage($btn, 0x00F5, [IntPtr]0, [IntPtr]0)
"clicked $TextLike"
