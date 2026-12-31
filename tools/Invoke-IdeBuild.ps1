# SPDX-FileCopyrightText: 2026 Selahattin Erkoc
# SPDX-License-Identifier: MIT
param(
  [string]$Project = 'all',
  [string]$Config = '',
  [string]$Platform = '',
  [ValidateSet('build', 'make')][string]$Mode = 'build',
  [int]$TimeoutSec = 600,
  [int]$IdePid = 0,
  [int]$DialogSec = 15,
  [switch]$Launch,
  [string]$BdsPath = '',
  [switch]$ShowHints,
  [switch]$AllMessages,
  [switch]$NoDialogWatch
)

. (Join-Path $PSScriptRoot 'Ide-Common.ps1')
if (-not $BdsPath) { $BdsPath = Get-BpDefaultBds }

function Select-Ide {
  $ides = @(Get-BpIde)
  if ($IdePid -gt 0) {
    $hit = @($ides | Where-Object { $_.Pid -eq $IdePid })
    if ($hit.Count -eq 0) { Write-Error "no BadgerPilot IDE with pid $IdePid"; return 3 }
    return $hit[0]
  }
  $isFile = $Project -and $Project -ne 'all'
  if ($isFile) {
    $hits = @(Find-BpIdeForProject -Ides $ides -Project $Project)
    if ($hits.Count -gt 0) {
      $idle = @($hits | Where-Object { -not $_.Busy })
      if ($idle.Count -gt 0) { return $idle[0] }
      return $hits[0]
    }
    if ($Launch) {
      Write-Host "project not open in any IDE, starting one: $Project"
      $new = Start-BpIde -Project $Project -BdsPath $BdsPath
      if (-not $new) { Write-Error 'the started IDE did not register (package not installed, dialog blocking, or too slow)'; return 3 }
      return $new
    }
    Write-Error "project is not open in any running IDE (use -Launch to start one): $Project"
    return 3
  }
  if ($ides.Count -eq 1) { return $ides[0] }
  if ($ides.Count -eq 0) {
    Write-Error 'no Delphi IDE with the BadgerPilot package is running'
    return 3
  }
  Write-Error 'several IDEs are running, choose one with -IdePid:'
  foreach ($i in $ides) { Write-Host ('  {0}  group={1}  title={2}' -f $i.Pid, $i.Group, $i.Title) }
  return 4
}

# A project file the IDE cannot read ends in a modal dialog, so it is refused here.
if ($Project -and $Project -ne 'all') {
  if (-not (Test-Path -LiteralPath $Project -PathType Leaf)) {
    Write-Error "project file not found: $Project"
    exit 1
  }
  if ([IO.Path]::GetExtension($Project) -in '.dproj', '.groupproj') {
    try { [xml](Get-Content -LiteralPath $Project -Raw -ErrorAction Stop) | Out-Null; $broken = (Get-Item -LiteralPath $Project).Length -eq 0 }
    catch { $broken = $true }
    if ($broken) {
      Write-Error "project file is empty or not valid XML: $Project"
      exit 1
    }
  }
}

$startedAt = Get-Date
$closer = $null
if (-not $NoDialogWatch) { $closer = Start-BpDialogCloser }
$code = 0
try {
  $ide = Select-Ide
  if ($ide -is [int]) {
    $code = $ide
  } else {
    Write-Host ('IDE pid {0}: {1}' -f $ide.Pid, $ide.Title)
    $request = @{ command = 'build'; project = $Project; config = $Config; platform = $Platform; mode = $Mode }
    $result = Send-BpRequest -Ide $ide -Request $request -TimeoutSec $TimeoutSec -DialogSec $DialogSec
    if ($result.blocked) {
      Write-BpPrompts -Since $startedAt -Ide $ide
      Write-Error $result.error
      $code = 2
    } elseif (-not $result) {
      Write-Error 'no answer from the IDE plugin (IDE closed, busy, or blocked by a dialog)'
      $code = 2
      Write-BpPrompts -Since $startedAt -Ide $ide
    } else {
      Write-BpPrompts -Since $startedAt -Ide $null
      if ($result.error) { Write-Error $result.error }
      foreach ($p in $result.projects) {
        '{0}  {1}  {2}  {3:N1}s  errors={4} warnings={5} hints={6}' -f $p.result, $p.config, $p.file, $p.seconds, $p.errors, $p.warnings, $p.hints
        foreach ($m in @($p.messages)) {
          if (-not $m) { continue }
          $low = $m.ToLowerInvariant()
          $isError = $low -match '(fehler|error)\]'
          $isWarning = $low -match '(warnung|warning)\]'
          $isHint = $low -match '(hinweis|hint)\]'
          if ($AllMessages -or $isError -or $isWarning -or ($ShowHints -and $isHint)) { '    ' + $m.Trim() }
        }
      }
      if ($result.ok) { $code = 0 } else { $code = 1 }
    }
  }
} finally {
  Stop-BpDialogCloser $closer
}
exit $code
