# SPDX-FileCopyrightText: 2026 Selahattin Erkoc
# SPDX-License-Identifier: MIT
<#
.SYNOPSIS
  End-to-end test of the bridge against a running IDE. The fixtures are copied into -RunDir and only
  the copies are opened, changed, built and debugged.
#>
param(
  [Parameter(Mandatory)][string]$RunDir,
  [int]$IdePid = 0
)


. (Join-Path $PSScriptRoot 'BridgeTest.ps1')

$closer = Start-BpDialogCloser
try {
  $r = Send 'ping'
  Check 'ping reports protocol version 2' ($r.ok -and $r.result.version -eq 2) $r

  $r = Send 'no.such.command'
  Check 'unknown command is reported as unsupported' (-not $r.ok -and $r.error.code -eq 'unsupported') $r

  $start = Send 'open' @{ project = $project }
  $job = (Send 'job.wait' @{ job = $start.result.job; timeoutMs = 90000 }).result
  Check 'open project' ($job.done -and $job.result.ok) $job

  $b = Build
  Check 'clean build succeeds' ([bool]$b.ok) $b
  Check 'program file exists' (Test-Path (Join-Path $work 'bin\BridgeTarget.exe'))

  # File changed on disk while the unit is open: the build has to see the new content.
  $r = Send 'editor.open' @{ file = $unit }
  Check 'editor.open' ($r.ok -and $r.result.state -eq 'in_sync') $r
  Start-Sleep -Seconds 2
  Set-Source 'Result := Total; // breakpoint' 'Result := Totl; // breakpoint'
  $r = Send 'editor.list'
  $row = @($r.result | Where-Object { $_.file -eq $unit })
  Check 'external change is detected' ($row.Count -eq 1 -and $row[0].state -eq 'disk_changed') $r
  $b = Build
  $messages = @($b.projects[0].messages) -join "`n"
  Check 'build after external change reports the error' (-not $b.ok -and $messages -match "BridgeWork\.pas\($breakLine\)" -and $messages -match 'Totl') $b
  Set-Source 'Result := Totl; // breakpoint' 'Result := Total; // breakpoint'
  $b = Build
  Check 'build after fix succeeds' ([bool]$b.ok) $b

  # Unsaved editor change plus a newer file on disk.
  $read = (Send 'editor.read' @{ file = $unit }).result
  $r = Send 'editor.write' @{ file = $unit; text = $read.text + "// editor edit`r`n"; expectedHash = $read.bufferHash }
  Check 'editor.write leaves unsaved changes' ($r.ok -and $r.result.modified -and $r.result.state -eq 'editor_modified') $r
  $r = Send 'editor.write' @{ file = $unit; text = 'x'; expectedHash = $read.bufferHash }
  Check 'editor.write rejects a stale hash' (-not $r.ok -and $r.error.code -eq 'conflict') $r
  Set-Source 'interface' "interface`r`n// disk edit"
  $r = Send 'editor.conflicts'
  Check 'conflict is detected' (@($r.result).Count -eq 1) $r
  $b = Build
  Check 'build stops on a conflict and keeps both versions' (-not $b.ok -and @($b.conflicts).Count -eq 1 -and (Test-Path $b.conflicts[0].editorCopy) -and (Test-Path $b.conflicts[0].diskCopy)) $b
  $r = Send 'editor.save' @{ file = $unit }
  Check 'save does not overwrite the newer file' ($r.ok -and -not $r.result.saved -and ([IO.File]::ReadAllText($unit)).Contains('// disk edit')) $r
  $r = Send 'editor.reload' @{ file = $unit }
  Check 'reload keeps unsaved changes' ($r.ok -and -not $r.result.reloaded) $r
  $r = Send 'editor.reload' @{ file = $unit; discard = $true }
  Check 'reload with discard takes the disk version' ($r.ok -and $r.result.reloaded) $r
  $r = Send 'editor.goto' @{ file = $unit; line = 5 }
  $a = (Send 'editor.active').result
  Check 'editor.goto moves the cursor' ($r.ok -and $a.line -eq 5) $a
  $b = Build
  Check 'build after conflict resolution' ([bool]$b.ok) $b
  $breakLine = (Select-String -LiteralPath $unit -Pattern '// breakpoint').LineNumber

  # Debugger: breakpoint, stack, evaluate, step, run to the end.
  $r = Send 'debug.break.add' @{ file = $unit; line = $breakLine }
  Check 'breakpoint added' ([bool]$r.ok) $r
  $s = (Send 'debug.start' @{ project = $project }).result
  if ($s.state -ne 'stopped') { $s = Wait-Stop $s.sequence }
  Check 'stops at the breakpoint' ($s.state -eq 'stopped' -and $s.line -eq $breakLine) $s
  $r = Send 'debug.stack'
  Check 'call stack contains SumTo' ([bool](@($r.result) | Where-Object { $_.call -match 'SumTo' })) $r
  $r = Send 'debug.evaluate' @{ expression = 'Total' }
  Check 'evaluate local variable' ($r.ok -and $r.result.ok -and $r.result.value -eq '55') $r
  $r = Send 'debug.threads'
  Check 'thread list' (@($r.result).Count -ge 1) $r
  $b = Build
  Check 'build is refused while debugging' (-not $b.ok -and $b.error -match 'debugged') $b
  $s = (Send 'debug.step_over').result
  $s = Wait-Stop $s.sequence
  Check 'step over' ($s.state -eq 'stopped' -and $s.line -gt $breakLine) $s
  $s = (Send 'debug.continue').result
  $s = Wait-Stop $s.sequence
  Check 'program runs to the end' ($s.state -eq 'none' -or $s.state -eq 'terminated') $s
  $r = Send 'debug.break.remove' @{ all = $true }
  Check 'breakpoints removed' ($r.ok -and @((Send 'debug.break.list').result).Count -eq 0) $r

  # Debugger exception: the IDE dialog is reported, not answered by the policy.
  $s = (Send 'debug.start' @{ project = $project; args = 'raise' }).result
  $dialogs = @((Send 'prompt.wait' @{ timeoutMs = 30000 }).result)
  Start-Sleep -Seconds 1
  $dialogs = @((Send 'prompt.list').result)
  Check 'exception dialog is listed' ($dialogs.Count -ge 1 -and $dialogs[0].text -match 'requested failure') $dialogs
  if ($dialogs.Count -ge 1) {
    Check 'exception dialog is classified and left open' ($dialogs[0].type -eq 'debugger_exception' -and $dialogs[0].decision -eq 'report') $dialogs[0]
    $r = Send 'prompt.respond' @{ dialog = $dialogs[0].id; answer = 'break' }
    Check 'exception dialog answered with break' ([bool]$r.ok) $r
    Start-Sleep -Seconds 2
    $st = (Send 'debug.state').result
    Check 'process is stopped at the exception' ($st.state -ne 'running' -and $st.state -ne 'none') $st
    $r = Send 'debug.stack'
    Check 'stack at the exception contains RaiseError' ([bool](@($r.result) | Where-Object { $_.call -match 'RaiseError' })) $r
  }
  $r = Send 'debug.stop'
  Start-Sleep -Seconds 2
  $st = (Send 'debug.state').result
  Check 'debugging stopped' ($st.state -eq 'none' -or $st.state -eq 'terminated') $st

  # Step into and out of a function, a conditional breakpoint, and pausing a running program.
  $main = Join-Path $work 'BridgeTarget.dpr'
  $callLine = (Select-String -LiteralPath $main -Pattern 'Writeln\(SumTo').LineNumber
  [void](Send 'debug.break.add' @{ file = $main; line = $callLine })
  $s = (Send 'debug.start' @{ project = $project }).result
  if ($s.state -ne 'stopped') { $s = Wait-Stop $s.sequence }
  $s = (Send 'debug.step_into').result
  $s = Wait-Stop $s.sequence
  Check 'step into enters the called unit' ($s.state -eq 'stopped' -and $s.file -eq $unit) $s
  $s = (Send 'debug.step_out').result
  $s = Wait-Stop $s.sequence
  Check 'step out returns to the caller' ($s.state -eq 'stopped' -and $s.file -eq $main) $s
  [void](Send 'debug.stop')
  Start-Sleep -Seconds 2
  [void](Send 'debug.break.remove' @{ all = $true })

  $sumLine = (Select-String -LiteralPath $unit -Pattern 'Total := Total \+ I').LineNumber
  [void](Send 'debug.break.add' @{ file = $unit; line = $sumLine; condition = 'I = 7' })
  $s = (Send 'debug.start' @{ project = $project }).result
  if ($s.state -ne 'stopped') { $s = Wait-Stop $s.sequence }
  $r = Send 'debug.evaluate' @{ expression = 'I' }
  Check 'conditional breakpoint' ($s.state -eq 'stopped' -and $r.result.value -eq '7') $r
  [void](Send 'debug.stop')
  Start-Sleep -Seconds 2
  [void](Send 'debug.break.remove' @{ all = $true })

  $s = (Send 'debug.start' @{ project = $project; args = 'loop' }).result
  Start-Sleep -Seconds 2
  $r = Send 'debug.pause'
  Start-Sleep -Seconds 2
  $st = (Send 'debug.state').result
  Check 'pause stops a running program' ($st.state -eq 'stopped') $st
  [void](Send 'debug.stop')
  Start-Sleep -Seconds 2

  # A policy rule answers the debugger exception dialog without the client.
  [void](Send 'prompt.policy.set' @{ scope = 'session'; policy = @{ debugger_exception = 'break' } })
  $s = (Send 'debug.start' @{ project = $project; args = 'raise' }).result
  $answered = $null
  foreach ($n in 1..60) {
    Start-Sleep -Milliseconds 500
    $answered = @((Send 'prompt.history').result) | Where-Object { $_.clickedBy -eq 'policy' -and $_.type -eq 'debugger_exception' }
    if ($answered) { break }
  }
  Check 'policy rule answers the exception dialog' ([bool]$answered) ((Send 'prompt.list').result)
  [void](Send 'debug.stop')
  Start-Sleep -Seconds 2
  [void](Send 'prompt.policy.set' @{ scope = 'session'; policy = @{} })

  # Read a line range, save an edit.
  $r = Send 'editor.read' @{ file = $unit; from = 1; to = 2 }
  Check 'editor.read returns a line range' ($r.result.text -match 'SPDX-FileCopyrightText' -and $r.result.text -notmatch 'unit BridgeWork') $r
  $read = (Send 'editor.read' @{ file = $unit }).result
  [void](Send 'editor.write' @{ file = $unit; text = $read.text + "// saved edit`r`n"; expectedHash = $read.bufferHash })
  $r = Send 'editor.save' @{ file = $unit }
  Check 'editor.save writes to disk' ($r.result.saved -and ([IO.File]::ReadAllText($unit)).Contains('// saved edit')) $r

  $r = Send 'prompt.history'
  Check 'dialog history is recorded' (@($r.result).Count -ge 1) $r
  $r = Send 'prompt.policy.get'
  Check 'policy is readable' ($r.ok -and $r.result.defaults.save -eq 'report') $r
  $r = Send 'editor.close' @{ file = $unit }
  Check 'editor.close' ($r.ok -and $r.result.closed) $r
} catch {
  $script:failed++
  Write-Host "FAIL  script stopped: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)"
} finally {
  Stop-BpDialogCloser $closer
}
Write-Host "failed: $($script:failed)"
exit ([int]($script:failed -gt 0))
