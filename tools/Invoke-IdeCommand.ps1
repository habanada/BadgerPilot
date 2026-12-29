# SPDX-FileCopyrightText: 2026 Selahattin Erkoc
# SPDX-License-Identifier: MIT
<#
.SYNOPSIS
  Sends one command to the BadgerPilot pipe of a running IDE and prints the JSON answer.
.EXAMPLE
  Invoke-IdeCommand.ps1 editor.list
  Invoke-IdeCommand.ps1 debug.break.add file=E:\app\Unit1.pas line=42
  Invoke-IdeCommand.ps1 editor.write -JsonFile params.json
.NOTES
  Exit code: 0 ok, 1 the IDE answered with an error, 2 no answer, 3 no IDE, 4 several IDEs.
#>
param(
  [Parameter(Mandatory, Position = 0)][string]$Command,
  [Parameter(Position = 1, ValueFromRemainingArguments)][string[]]$Set = @(),
  [string]$Json = '',
  [string]$JsonFile = '',
  [int]$IdePid = 0,
  [int]$TimeoutSec = 120
)

. (Join-Path $PSScriptRoot 'Ide-Common.ps1')
[Console]::OutputEncoding = [Text.Encoding]::UTF8

$params = @{}
if ($JsonFile) { $Json = Get-Content -LiteralPath $JsonFile -Raw -Encoding UTF8 }
if ($Json) {
  foreach ($p in (ConvertFrom-Json $Json).PSObject.Properties) { $params[$p.Name] = $p.Value }
}
foreach ($pair in $Set) {
  $i = $pair.IndexOf('=')
  if ($i -lt 1) { Write-Error "expected name=value: $pair"; exit 1 }
  $value = $pair.Substring($i + 1)
  $number = 0
  if ($value -eq 'true') { $value = $true }
  elseif ($value -eq 'false') { $value = $false }
  elseif ([int]::TryParse($value, [ref]$number)) { $value = $number }
  $params[$pair.Substring(0, $i)] = $value
}

$ides = @(Get-BpIde)
if ($IdePid -gt 0) { $ides = @($ides | Where-Object { $_.Pid -eq $IdePid }) }
if ($ides.Count -eq 0) { Write-Error 'no matching Delphi IDE with the BadgerPilot package is running'; exit 3 }
if ($ides.Count -gt 1) {
  Write-Error 'several IDEs are running, choose one with -IdePid:'
  foreach ($i in $ides) { Write-Host ('  {0}  group={1}  title={2}' -f $i.Pid, $i.Group, $i.Title) }
  exit 4
}

$closer = $null
if ($Command -in 'build', 'open', 'job.wait') { $closer = Start-BpDialogCloser }
try {
  $answer = Invoke-BpPipe -Ide $ides[0] -Command $Command -Params $params -TimeoutSec $TimeoutSec
  # The result window of a failed build opens with the end of the job; the closer needs a moment for it.
  if ($Command -eq 'job.wait' -and $answer.Data.result.done) {
    for ($i = 0; $i -lt 40; $i++) {
      $open = @((Invoke-BpPipe -Ide $ides[0] -Command 'prompt.list').Data.result |
        Where-Object { $_.class -eq 'TProgressForm' })
      if ($open.Count -eq 0) { break }
      Start-Sleep -Milliseconds 250
    }
  }
} catch {
  Write-Error "no answer from the IDE: $($_.Exception.Message)"
  exit 2
} finally {
  Stop-BpDialogCloser $closer
}
$answer.Raw
if ($answer.Data.ok) { exit 0 } else { exit 1 }
