# SPDX-FileCopyrightText: 2026 Selahattin Erkoc
# SPDX-License-Identifier: MIT
param(
  [Parameter(Mandatory)][ValidateSet('status', 'open')][string]$Command,
  [string]$Project = '',
  [switch]$Add,
  [int]$IdePid = 0,
  [int]$TimeoutSec = 120,
  [switch]$NoDialogWatch
)

. (Join-Path $PSScriptRoot 'Ide-Common.ps1')

$ides = @(Get-BpIde)
if ($IdePid -gt 0) { $ides = @($ides | Where-Object { $_.Pid -eq $IdePid }) }
if ($ides.Count -eq 0) { Write-Error 'no matching Delphi IDE with the BadgerPilot package is running'; exit 3 }
if ($ides.Count -gt 1) {
  Write-Error 'several IDEs are running, choose one with -IdePid:'
  foreach ($i in $ides) { Write-Host ('  {0}  group={1}  title={2}' -f $i.Pid, $i.Group, $i.Title) }
  exit 4
}

$startedAt = Get-Date
$closer = $null
if (-not $NoDialogWatch) { $closer = Start-BpDialogCloser }
try {
  $request = @{ command = $Command; project = $Project; add = [bool]$Add }
  $result = Send-BpRequest -Ide $ides[0] -Request $request -TimeoutSec $TimeoutSec
} finally {
  Stop-BpDialogCloser $closer
}
if (-not $result) { Write-BpPrompts -Since $startedAt -Ide $ides[0]; Write-Error 'no answer from the IDE plugin'; exit 2 }
Write-BpPrompts -Since $startedAt -Ide $null
$result | ConvertTo-Json -Depth 6
if ($result.ok) { exit 0 } else { exit 1 }
