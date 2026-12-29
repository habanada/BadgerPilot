# SPDX-FileCopyrightText: 2026 Selahattin Erkoc
# SPDX-License-Identifier: MIT
# Shared setup of the end-to-end tests. Dot-sourced with $RunDir and $IdePid defined: copies the fixtures
# into the run folder, selects the IDE and provides Send, Check, Build, Set-Source and Wait-Stop.

. (Join-Path $PSScriptRoot '..\tools\Ide-Common.ps1')

$work = Join-Path $RunDir 'input\target'
New-Item -ItemType Directory -Force -Path $work | Out-Null
Copy-Item -Path (Join-Path $PSScriptRoot 'fixtures\*') -Destination $work -Force
$project = Join-Path $work 'BridgeTarget.dproj'
# Every copy gets its own project GUID; the IDE rejects a second project with the same one.
foreach ($copy in Get-ChildItem -LiteralPath $work -Filter *.dproj) {
  $guid = [guid]::NewGuid().ToString('B').ToUpperInvariant()
  (Get-Content -LiteralPath $copy.FullName -Raw) -replace '<ProjectGuid>[^<]*</ProjectGuid>', "<ProjectGuid>$guid</ProjectGuid>" |
    Set-Content -LiteralPath $copy.FullName -NoNewline -Encoding UTF8
}
$unit = Join-Path $work 'BridgeWork.pas'
$breakLine = (Select-String -LiteralPath $unit -Pattern '// breakpoint').LineNumber
$utf8 = New-Object Text.UTF8Encoding($false)

$ides = @(Get-BpIde)
if ($IdePid -gt 0) { $ides = @($ides | Where-Object { $_.Pid -eq $IdePid }) }
if ($ides.Count -ne 1) { Write-Error "exactly one IDE is needed, found $($ides.Count)"; exit 3 }
$ide = $ides[0]

$script:failed = 0
$log = Join-Path $RunDir 'logs\pipe.jsonl'
New-Item -ItemType Directory -Force -Path (Split-Path $log) | Out-Null

function Send {
  param([string]$Command, [hashtable]$Params = @{}, [int]$TimeoutSec = 120)
  $answer = Invoke-BpPipe -Ide $ide -Command $Command -Params $Params -TimeoutSec $TimeoutSec
  ('> {0} {1}' -f $Command, ($Params | ConvertTo-Json -Compress)) | Add-Content -LiteralPath $log -Encoding UTF8
  $answer.Raw | Add-Content -LiteralPath $log -Encoding UTF8
  return $answer.Data
}

function Check {
  param([string]$Name, [bool]$Condition, $Detail = '')
  if ($Condition) { Write-Host "PASS  $Name" }
  else { $script:failed++; Write-Host "FAIL  $Name  $($Detail | ConvertTo-Json -Compress -Depth 4)" }
}

function Build {
  $start = Send 'build' @{ project = $project; mode = 'build'; config = 'Debug'; platform = 'Win32' }
  if (-not $start.ok) { return $start }
  do { $job = Send 'job.wait' @{ job = $start.result.job; timeoutMs = 60000 } } while ($job.ok -and -not $job.result.done -and @($job.result.dialogs).Count -eq 0)
  return $job.result.result
}

function Set-Source {
  param([string]$Old, [string]$New)
  $text = [IO.File]::ReadAllText($unit)
  [IO.File]::WriteAllText($unit, $text.Replace($Old, $New), $utf8)
}

function Wait-Stop {
  param([int]$Since)
  return (Send 'debug.wait' @{ since = $Since; timeoutMs = 30000 }).result
}

