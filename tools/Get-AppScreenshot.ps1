# SPDX-FileCopyrightText: 2026 Selahattin Erkoc
# SPDX-License-Identifier: MIT
# Starts a program that was built, saves its visible windows as PNG files and ends it again.
param(
  [Parameter(Mandatory)][string]$Exe,
  [Parameter(Mandatory)][string]$Out,
  [string]$Arguments = '',
  [int]$WaitMs = 1500,
  [int]$TimeoutSec = 30
)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { Write-Error "program not found: $Exe" }
$Exe = (Resolve-Path -LiteralPath $Exe).Path
# Sample collections hold files that are only ever read.
if ($Exe -like '?:\PE-Corpus\*') { Write-Error "refused, a sample is never started: $Exe" }

Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class BpShot {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  delegate bool EnumProc(IntPtr h, IntPtr p);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr p);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr dc, uint flags);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  // 9 = the frame as it is seen, without the invisible resize borders.
  [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr h, int attribute, out RECT r, int size);
  public static List<IntPtr> Windows(uint pid) {
    var found = new List<IntPtr>();
    EnumWindows((h, p) => {
      uint owner; GetWindowThreadProcessId(h, out owner);
      RECT r;
      if (owner == pid && IsWindowVisible(h) && GetWindowRect(h, out r) && r.Right - r.Left > 1 && r.Bottom - r.Top > 1) found.Add(h);
      return true;
    }, IntPtr.Zero);
    return found;
  }
  public static string Title(IntPtr h) { var s = new StringBuilder(256); GetWindowText(h, s, 256); return s.ToString(); }
}
'@
[BpShot]::SetProcessDPIAware() | Out-Null

$start = @{ FilePath = $Exe; PassThru = $true; WorkingDirectory = (Split-Path $Exe -Parent) }
if ($Arguments) { $start.ArgumentList = $Arguments }
$process = Start-Process @start
$code = 0
try {
  $deadline = (Get-Date).AddSeconds($TimeoutSec)
  do {
    Start-Sleep -Milliseconds 100
    $windows = @([BpShot]::Windows($process.Id))
  } until ($windows.Count -gt 0 -or $process.HasExited -or (Get-Date) -gt $deadline)
  Start-Sleep -Milliseconds $WaitMs
  $windows = @([BpShot]::Windows($process.Id))
  if ($windows.Count -eq 0) {
    Write-Host ($(if ($process.HasExited) { "the program ended with code $($process.ExitCode) without a window" } else { 'the program showed no window' }))
    $code = 1
  }
  $folder = Split-Path ([IO.Path]::GetFullPath($Out)) -Parent
  New-Item -ItemType Directory -Force $folder | Out-Null
  $index = 0
  foreach ($window in $windows) {
    $rect = New-Object BpShot+RECT
    [BpShot]::GetWindowRect($window, [ref]$rect) | Out-Null
    $bitmap = New-Object Drawing.Bitmap(($rect.Right - $rect.Left), ($rect.Bottom - $rect.Top))
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    $dc = $graphics.GetHdc()
    # 2 = the content as composed, also of windows that are covered by others.
    [BpShot]::PrintWindow($window, $dc, 2) | Out-Null
    $graphics.ReleaseHdc($dc)
    $seen = New-Object BpShot+RECT
    if ([BpShot]::DwmGetWindowAttribute($window, 9, [ref]$seen, 16) -eq 0) {
      $area = New-Object Drawing.Rectangle(($seen.Left - $rect.Left), ($seen.Top - $rect.Top),
        ($seen.Right - $seen.Left), ($seen.Bottom - $seen.Top))
      $area.Intersect((New-Object Drawing.Rectangle(0, 0, $bitmap.Width, $bitmap.Height)))
      if ($area.Width -gt 0 -and $area.Height -gt 0) {
        $cut = $bitmap.Clone($area, $bitmap.PixelFormat)
        $bitmap.Dispose()
        $bitmap = $cut
      }
    }
    $index++
    $file = [IO.Path]::GetFullPath($Out)
    if ($index -gt 1) { $file = $file -replace '(\.png)?$', "-$index.png" }
    $bitmap.Save($file, [Drawing.Imaging.ImageFormat]::Png)
    '{0}  {1}x{2}  "{3}"' -f $file, $bitmap.Width, $bitmap.Height, [BpShot]::Title($window)
    $graphics.Dispose(); $bitmap.Dispose()
  }
} finally {
  # Only the process started here.
  if (-not $process.HasExited) {
    $process.CloseMainWindow() | Out-Null
    if (-not $process.WaitForExit(3000)) { $process.Kill() }
  }
}
exit $code
