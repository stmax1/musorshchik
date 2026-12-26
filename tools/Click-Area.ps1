param([int]$ProcessId, [int]$X, [int]$Y, [ValidateSet('left','right')][string]$Button = 'left', [string]$ClassLike = '*area*', [int]$Index = 0)
# Test click on a VISIBLE window child (default: libui area) via PostMessage, without moving the real mouse.
Add-Type @'
using System; using System.Runtime.InteropServices; using System.Text;
public static class AreaClick {
  public delegate bool EnumProc(IntPtr h, IntPtr p);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
  [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr p);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
}
'@
$script:area = [IntPtr]::Zero
$script:skip = $Index
$top = [AreaClick+EnumProc]{ param($h, $p)
  $wpid = 0; [void][AreaClick]::GetWindowThreadProcessId($h, [ref]$wpid)
  if ($wpid -eq $ProcessId) {
    $child = [AreaClick+EnumProc]{ param($c, $q)
      $sb = New-Object Text.StringBuilder 128; [void][AreaClick]::GetClassName($c, $sb, 128)
      if ($sb.ToString() -like $ClassLike -and [AreaClick]::IsWindowVisible($c)) { if ($script:skip -le 0) { $script:area = $c; return $false }; $script:skip-- }; return $true }
    [void][AreaClick]::EnumChildWindows($h, $child, [IntPtr]::Zero)
  }
  return ($script:area -eq [IntPtr]::Zero) }
[void][AreaClick]::EnumWindows($top, [IntPtr]::Zero)
if ($script:area -eq [IntPtr]::Zero) { throw 'area not found' }
$l = [IntPtr](($Y -shl 16) -bor ($X -band 0xFFFF))
if ($Button -eq 'left') { $d = 0x201; $u = 0x202; $mk = 1 } else { $d = 0x204; $u = 0x205; $mk = 2 }
[void][AreaClick]::PostMessage($script:area, 0x200, [IntPtr]0, $l)
Start-Sleep -Milliseconds 100
[void][AreaClick]::PostMessage($script:area, $d, [IntPtr]$mk, $l)
Start-Sleep -Milliseconds 80
[void][AreaClick]::PostMessage($script:area, $u, [IntPtr]0, $l)
"clicked $Button at $X,$Y"

