param([int]$ProcessId, [string]$Out, [string]$TitleLike = 'Scanner*')
# Снимок окна программы через PrintWindow (без захвата всего экрана).
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System; using System.Runtime.InteropServices; using System.Text;
public static class WinShot {
  public delegate bool EnumProc(IntPtr h, IntPtr p);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint flags);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
}
'@
$found = [IntPtr]::Zero
$cb = [WinShot+EnumProc]{ param($h, $p)
  $wpid = 0; [void][WinShot]::GetWindowThreadProcessId($h, [ref]$wpid)
  if ($wpid -eq $ProcessId -and [WinShot]::IsWindowVisible($h)) {
    $sb = New-Object Text.StringBuilder 256; [void][WinShot]::GetWindowText($h, $sb, 256)
    if ($sb.ToString() -like $TitleLike) { $script:found = $h; return $false }
  }
  return $true }
[void][WinShot]::EnumWindows($cb, [IntPtr]::Zero)
if ($found -eq [IntPtr]::Zero) { throw "window not found" }
$r = New-Object WinShot+RECT; [void][WinShot]::GetWindowRect($found, [ref]$r)
$bmp = New-Object Drawing.Bitmap ($r.R - $r.L), ($r.B - $r.T)
$g = [Drawing.Graphics]::FromImage($bmp); $hdc = $g.GetHdc()
[void][WinShot]::PrintWindow($found, $hdc, 2); $g.ReleaseHdc($hdc); $g.Dispose()
$bmp.Save($Out, [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
$Out
