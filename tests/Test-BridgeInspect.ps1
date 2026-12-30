# SPDX-FileCopyrightText: 2026 Selahattin Erkoc
# SPDX-License-Identifier: MIT
# End-to-end test of locals, watches, recording, the debugger report and the stack of another thread.
# Needs exactly one running IDE.
param([Parameter(Mandatory)][string]$RunDir, [int]$IdePid = 0)

. (Join-Path $PSScriptRoot 'BridgeTest.ps1')

$project = Join-Path $work 'InspectTarget.dproj'
$unit = Join-Path $work 'InspectWork.pas'
$loopLine = (Select-String -LiteralPath $unit -Pattern '// loop').LineNumber

function Value($List, [string]$Name) { (@($List) | Where-Object { $_.name -eq $Name }).value }

function Start-Target([string]$Arguments = '') {
  $s = (Send 'debug.start' @{ project = $project; args = $Arguments }).result
  if ($s.state -ne 'stopped') { $s = Wait-Stop $s.sequence }
  return $s
}

$closer = Start-BpDialogCloser
try {
  $start = Send 'open' @{ project = $project }
  $job = (Send 'job.wait' @{ job = $start.result.job; timeoutMs = 90000 }).result
  Check 'open project' ($job.done -and $job.result.ok) $job
  $b = Build
  Check 'clean build succeeds' ([bool]$b.ok) $b
  [void](Send 'debug.break.remove' @{ all = $true })
  [void](Send 'debug.watch.remove' @{ all = $true })

  $r = Send 'debug.locals'
  Check 'locals need a process' (-not $r.ok -and $r.error.code -eq 'no_process') $r

  $r = Send 'debug.watch.add' @{ expression = 'FTotal' }
  Check 'watch is added without a process' ($r.ok -and @($r.result).Count -eq 1 -and $r.result[0].expression -eq 'FTotal') $r
  $r = Send 'debug.record.start' @{ locals = $true }
  Check 'recording starts empty' ($r.ok -and $r.result.recording -and @($r.result.entries).Count -eq 0) $r

  [void](Send 'debug.break.add' @{ file = $unit; line = $loopLine })
  $s = Start-Target
  Check 'stops in the loop' ($s.state -eq 'stopped' -and $s.line -eq $loopLine) $s

  $r = Send 'debug.locals'
  $names = @($r.result.variables | ForEach-Object name) -join ','
  Check 'locals name the routine and its variables' ($r.result.routine -eq 'TCounter.Add' -and $names -eq 'ALimit,I,Name,Self,Result') $r
  Check 'locals carry values' ((Value $r.result.variables 'ALimit') -eq '4' -and (Value $r.result.variables 'I') -eq '1' -and (Value $r.result.variables 'Name') -eq "'counter'") $r

  foreach ($n in 1..2) {
    $s = (Send 'debug.continue').result
    $s = Wait-Stop $s.sequence
  }
  $r = Send 'debug.watch.list'
  Check 'watch has the value of the stop' ($r.result[0].ok -and $r.result[0].value -eq '3') $r
  $r = Send 'debug.record.get'
  $entries = @($r.result.entries)
  Check 'every stop is one entry' ($entries.Count -eq 3) $r
  if ($entries.Count -eq 3) {
    Check 'entries hold position and values' ($entries[0].line -eq $loopLine -and $entries[0].values.FTotal -eq '0' -and $entries[2].values.FTotal -eq '3') $entries
    Check 'changed names are listed' (@($entries[0].changed).Count -eq 0 -and $entries[1].changed -contains 'I' -and $entries[1].changed -contains 'FTotal' -and $entries[1].changed -notcontains 'ALimit') $entries[1]
  }

  $threads = @((Send 'debug.threads').result)
  $other = @($threads | Where-Object { -not $_.current })
  Check 'a second thread is listed' ($other.Count -ge 1) $threads
  $stacks = foreach ($t in $other) { @((Send 'debug.stack' @{ thread = $t.id }).result) | ForEach-Object call }
  Check 'stack of another thread' (($stacks -join ' ') -match 'InspectWork\.StartWorker') $stacks
  $r = Send 'debug.stack' @{ thread = 1 }
  Check 'unknown thread is reported' (-not $r.ok -and $r.error.code -eq 'not_found') $r

  $r = Send 'debug.report'
  $report = $r.result
  Check 'report has stack, source and variables' ($r.ok -and @($report.stack[0].source) -match '^>.*// loop' -and $report.locals.routine -eq 'TCounter.Add') $r
  Check 'report text is complete' ($report.text -match '## Call stack' -and $report.text -match '## Variables of TCounter\.Add' -and $report.text -match '## Watches' -and $report.text -match 'InspectWork\.StartWorker') $report.text
  $report.text | Set-Content -LiteralPath (Join-Path $RunDir 'results\report-breakpoint.md') -Encoding UTF8

  $r = Send 'debug.record.stop'
  Check 'recording ends and keeps the entries' (-not $r.result.recording -and @($r.result.entries).Count -eq 3) $r
  [void](Send 'debug.stop')
  Start-Sleep -Seconds 2
  [void](Send 'debug.break.remove' @{ all = $true })
  [void](Send 'debug.watch.remove' @{ expression = 'FTotal' })
  Check 'watch is removed' (@((Send 'debug.watch.list').result | Where-Object { $_ }).Count -eq 0)

  [void](Send 'prompt.policy.set' @{ scope = 'session'; policy = @{ debugger_exception = 'break' } })
  $s = (Send 'debug.start' @{ project = $project; args = 'raise' }).result
  foreach ($n in 1..60) {
    Start-Sleep -Milliseconds 500
    $s = (Send 'debug.state').result
    if ($s.exception -and $s.state -ne 'running' -and $s.state -ne 'starting') { break }
  }
  Start-Sleep -Seconds 1
  $r = Send 'debug.report'
  Check 'report of an exception names it' ($r.ok -and $r.result.exception.class -match 'EInvalidOp' -and $r.result.exception.message -match 'requested failure') $r
  Check 'report of an exception shows the raising routine' ([bool](@($r.result.stack) | Where-Object { $_.call -match 'Fail' -and $_.source })) $r
  $r.result.text | Set-Content -LiteralPath (Join-Path $RunDir 'results\report-exception.md') -Encoding UTF8
  [void](Send 'debug.stop')
  Start-Sleep -Seconds 2
  [void](Send 'prompt.policy.set' @{ scope = 'session'; policy = @{} })
} catch {
  $script:failed++
  Write-Host "FAIL  script stopped: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)"
} finally {
  Stop-BpDialogCloser $closer
}
Write-Host "failed: $($script:failed)"
exit ([int]($script:failed -gt 0))
