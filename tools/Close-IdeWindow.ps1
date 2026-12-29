# SPDX-FileCopyrightText: 2026 Selahattin Erkoc
# SPDX-License-Identifier: MIT
param(
  [switch]$Watch,
  [switch]$DryRun,
  [int]$IntervalMs = 500,
  [string[]]$WindowClass = @('TProgressForm'),
  [string]$ButtonClass = 'TButton',
  [string]$ButtonText = 'OK',
  [ValidateSet('Auto', 'No', 'Yes', 'Cancel', 'Leave')][string]$PromptAnswer = 'Auto',
  [double]$PromptGraceSec = 1.6,
  [string]$BaseDir = ''
)

. (Join-Path $PSScriptRoot 'Ide-Common.ps1')
if (-not $BaseDir) { $BaseDir = Get-BpBase }
$languages = @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot '..\lang') -Filter *.json |
  ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json })

# The entries of every language file, joined.
function Get-Words([string]$Section, [string]$Key) {
  return @($languages | ForEach-Object { $_.$Section.$Key } | Where-Object { $_ })
}

function Test-Words([string]$Text, [string]$Kind) {
  return @(Get-Words 'dialogs' $Kind | Where-Object { $Text -match [regex]::Escape($_) }).Count -gt 0
}

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Text;
using System.Runtime.InteropServices;

public static class BdsWin
{
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr h, EnumProc p, IntPtr l);
    [DllImport("user32.dll")] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr h);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, StringBuilder l, uint f, uint t, out IntPtr r);
    [DllImport("user32.dll")]
    static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, IntPtr l, uint f, uint t, out IntPtr r);

    const uint WM_GETTEXT = 0x0D;
    const uint BM_CLICK = 0xF5;
    const uint SMTO_ABORTIFHUNG = 2;

    public static string ClassOf(IntPtr h)
    {
        var sb = new StringBuilder(256);
        GetClassName(h, sb, 256);
        return sb.ToString();
    }

    public static string TextOf(IntPtr h)
    {
        var sb = new StringBuilder(1024);
        IntPtr r;
        SendMessageTimeout(h, WM_GETTEXT, (IntPtr)1024, sb, SMTO_ABORTIFHUNG, 500, out r);
        return sb.ToString();
    }

    public static uint PidOf(IntPtr h)
    {
        uint pid;
        GetWindowThreadProcessId(h, out pid);
        return pid;
    }

    public static List<IntPtr> TopWindows(string cls)
    {
        var list = new List<IntPtr>();
        EnumWindows((h, l) =>
        {
            if (IsWindowVisible(h) && ClassOf(h) == cls) list.Add(h);
            return true;
        }, IntPtr.Zero);
        return list;
    }

    public static List<string> ButtonList(IntPtr top, string cls)
    {
        var list = new List<string>();
        EnumChildWindows(top, (h, l) =>
        {
            if (ClassOf(h) == cls && IsWindowVisible(h) && IsWindowEnabled(h))
                list.Add(((long)h).ToString() + "|" + TextOf(h).Replace("&", ""));
            return true;
        }, IntPtr.Zero);
        return list;
    }

    public static IntPtr FindButton(IntPtr top, string cls, string text)
    {
        foreach (var entry in ButtonList(top, cls))
        {
            int bar = entry.IndexOf('|');
            if (string.Equals(entry.Substring(bar + 1), text, StringComparison.OrdinalIgnoreCase))
                return (IntPtr)long.Parse(entry.Substring(0, bar));
        }
        return IntPtr.Zero;
    }

    public static bool Click(IntPtr button)
    {
        IntPtr r;
        return SendMessageTimeout(button, BM_CLICK, IntPtr.Zero, IntPtr.Zero, SMTO_ABORTIFHUNG, 2000, out r) != IntPtr.Zero;
    }
}
'@

$script:PromptSeen = @{}
$script:PromptDone = @{}

function Invoke-Pass {
  $handled = 0
  $tops = @()
  foreach ($wc in $WindowClass) { $tops += @([BdsWin]::TopWindows($wc) | ForEach-Object { [pscustomobject]@{ Handle = $_; Class = $wc } }) }
  foreach ($entry in $tops) {
    $top = $entry.Handle
    $btn = [BdsWin]::FindButton($top, $ButtonClass, $ButtonText)
    $line = 'window 0x{0:X} pid {1} class {2}; button {3}' -f [int64]$top, [BdsWin]::PidOf($top), $entry.Class,
      $(if ($btn -eq [IntPtr]::Zero) { 'not found' } else { '0x{0:X}' -f [int64]$btn })
    Write-Host $line
    if ($btn -ne [IntPtr]::Zero) {
      if ($DryRun) {
        Write-Host '  dry run: no click sent'
      } else {
        $ok = [BdsWin]::Click($btn)
        Write-Host ('  click sent: {0}' -f $ok)
        if ($ok) { $handled++ }
      }
    }
  }
  return $handled
}

function Get-PromptDecision {
  param([string]$Text)
  if ($PromptAnswer -ne 'Auto') { return $PromptAnswer }
  if (-not $Text) { return 'Leave' }
  if (Test-Words $Text 'save') { return 'No' }
  if ((Test-Words $Text 'reload') -or (Test-Words $Text 'outside_change')) { return 'Yes' }
  return 'Leave'
}

# A BadgerPilot package with a command pipe applies its own dialog policy.
function Test-PluginAnswers {
  param([uint32]$IdePid)
  $file = Join-Path (Join-Path (Join-Path $BaseDir 'ides') $IdePid) 'info.json'
  try { return [bool](Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json).pipe } catch { return $false }
}

function Invoke-PromptPass {
  foreach ($top in [BdsWin]::TopWindows('TMessageForm')) {
    $key = [int64]$top
    if ($script:PromptDone.ContainsKey($key)) { continue }
    if (-not $script:PromptSeen.ContainsKey($key)) { $script:PromptSeen[$key] = Get-Date; continue }
    if (((Get-Date) - $script:PromptSeen[$key]).TotalSeconds -lt $PromptGraceSec) { continue }

    $idePid = [BdsWin]::PidOf($top)
    if ($PromptAnswer -eq 'Auto' -and (Test-PluginAnswers $idePid)) { $script:PromptDone[$key] = $true; continue }
    $promptFile = Join-Path (Join-Path (Join-Path $BaseDir 'ides') $idePid) 'prompt.json'
    $text = ''
    $buttonNames = @()
    if (Test-Path -LiteralPath $promptFile) {
      try {
        $p = Get-Content -LiteralPath $promptFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $text = [string]$p.text
        $buttonNames = @($p.buttons)
      } catch { }
    }
    $map = @{}
    foreach ($b in [BdsWin]::ButtonList($top, $ButtonClass)) {
      $i = $b.IndexOf('|')
      $map[$b.Substring($i + 1)] = [IntPtr][int64]$b.Substring(0, $i)
    }
    if ($buttonNames.Count -eq 0) { $buttonNames = @($map.Keys) }

    $decision = Get-PromptDecision -Text $text
    $names = switch ($decision) {
      'No'     { Get-Words 'buttons' 'no' }
      'Yes'    { Get-Words 'buttons' 'yes' }
      'Cancel' { Get-Words 'buttons' 'cancel' }
      default  { @() }
    }
    $clicked = ''
    if (-not $DryRun) {
      foreach ($n in $names) {
        if ($map.ContainsKey($n)) { [void][BdsWin]::Click($map[$n]); $clicked = $n; break }
      }
    }
    $record = [ordered]@{
      time = (Get-Date).ToString('o'); pid = $idePid; title = [BdsWin]::TextOf($top)
      text = $text; buttons = $buttonNames; decision = $decision; clicked = $clicked
    }
    try {
      New-Item -ItemType Directory -Force -Path $BaseDir | Out-Null
      ($record | ConvertTo-Json -Compress) | Add-Content -LiteralPath (Join-Path $BaseDir 'prompts.log') -Encoding UTF8
    } catch { }
    $script:PromptDone[$key] = $true
    Write-Host ('question in IDE {0}: [{1}] buttons {2}; decision {3}; clicked [{4}]' -f $idePid, $text, ($buttonNames -join '/'), $decision, $clicked)
  }
}

if ($Watch) {
  Write-Output ('watching for {0}, interval {1} ms; Ctrl+C to stop' -f ($WindowClass -join ', '), $IntervalMs)
  while ($true) {
    [void](Invoke-Pass)
    Invoke-PromptPass
    Start-Sleep -Milliseconds $IntervalMs
  }
} else {
  $n = Invoke-Pass
  if ([BdsWin]::TopWindows('TMessageForm').Count -gt 0) {
    Invoke-PromptPass
    Start-Sleep -Milliseconds ([int]($PromptGraceSec * 1000) + 300)
    Invoke-PromptPass
  }
  if (-not $DryRun -and $n -eq 0) { exit 1 }
}
