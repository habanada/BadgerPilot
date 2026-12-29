# SPDX-FileCopyrightText: 2026 Selahattin Erkoc
# SPDX-License-Identifier: MIT
# End-to-end test of app.run, test.run, the diagnostics, the project commands and the exception and exit
# code fields of the debugger. Needs exactly one running IDE with the package installed.
param([Parameter(Mandatory = $true)][string]$RunDir, [int]$IdePid = 0)

. (Join-Path $PSScriptRoot 'BridgeTest.ps1')

function Build-Target([string]$File) {
  $project = $File
  return Build
}

function Run-App([string]$Mode, [int]$TimeoutMs = 30000) {
  return (Send 'app.run' @{ project = $runProject; args = $Mode; runTimeoutMs = $TimeoutMs }).result
}

$closer = Start-BpDialogCloser
$runProject = Join-Path $work 'RunTarget.dproj'
$testProject = Join-Path $work 'UnitTests.dproj'

$built = Build-Target $runProject
Check 'run target builds' $built.ok $built
Check 'a successful build has no error diagnostics' (@($built.projects[0].diagnostics | Where-Object severity -in 'error', 'fatal').Count -eq 0) $built

$r = Run-App 'output'
Check 'exit code is returned' ($r.exitCode -eq 7) $r
Check 'standard output is returned' ($r.stdout -match 'mode=output') $r
Check 'standard error is returned' ($r.stderr -match 'to stderr') $r
Check 'debug output is returned' ((@($r.debugOutput) -join '|') -eq 'debug line one|debug line two') $r
$r = Run-App 'leak'
Check 'leak report is returned and closed' (@($r.memoryLeaks).Count -eq 1 -and -not $r.timedOut -and "$($r.memoryLeaks)" -match 'TObject') $r
$r = Run-App 'box' 4000
Check 'a message box is reported and the program ends at the timeout' ($r.timedOut -and "$($r.messageBoxes)" -match 'a blocking question') $r
$r = Run-App 'sleep' 2000
Check 'timeout ends the program' ($r.timedOut -and $r.milliseconds -lt 10000) $r
Check 'no run target is left' (-not (Get-Process RunTarget -ErrorAction SilentlyContinue))
$r = Run-App 'raise'
Check 'an unhandled exception gives text and a non-zero exit code' ($r.exitCode -ne 0 -and ($r.stdout + $r.stderr) -match 'unhandled in RunTarget') $r

# Diagnostics of a compile error.
$dpr = Join-Path $work 'RunTarget.dpr'
$source = [IO.File]::ReadAllText($dpr)
[IO.File]::WriteAllText($dpr, $source.Replace("Mode := ParamStr(1);", "Mode := Unknown;"), $utf8)
$broken = Build-Target $runProject
$errors = @($broken.projects[0].diagnostics | Where-Object severity -eq 'error')
Check 'a compile error is structured' (-not $broken.ok -and $errors.Count -ge 1 -and $errors[0].code -eq 'E2003' -and $errors[0].line -gt 0 -and (Test-Path -LiteralPath $errors[0].file)) $broken
[IO.File]::WriteAllText($dpr, $source, $utf8)
# No pause: the restore falls into the time resolution of the IDE on purpose.
$built = Build-Target $runProject
Check 'a change made right after a build is compiled' $built.ok $built

# Project commands.
$info = (Send 'project.info' @{ project = $runProject }).result
Check 'project.info lists platforms, configurations and target' ($info.platforms -contains 'Win64' -and $info.configs -contains 'Debug' -and $info.target -like '*RunTarget.exe') $info
$extra = Join-Path $work 'ExtraUnit.pas'
$a = (Send 'project.add_file' @{ project = $runProject; file = $extra }).result
Check 'project.add_file adds the unit' $a.inProject $a
$s = (Send 'project.option.set' @{ project = $runProject; name = 'DCC_Define'; value = 'BRIDGEFLAG' }).result
Check 'project.option.set changes the define' ($s.value -match 'BRIDGEFLAG') $s
$g = (Send 'project.option.get' @{ project = $runProject; name = 'DCC_Define'; config = 'Debug' }).result
Check 'the configuration inherits the define' ($g.inherited -match 'BRIDGEFLAG') $g
$saved = (Send 'project.save' @{ project = $runProject }).result
Check 'project.save writes the project file' ($saved.saved -and [IO.File]::ReadAllText($runProject) -match 'BRIDGEFLAG' -and [IO.File]::ReadAllText($runProject) -match 'ExtraUnit') $saved
$built = Build-Target $runProject
Check 'the project builds with the new unit and define' $built.ok $built
$r = Run-App 'plain'
Check 'the define is effective' ($r.stdout -match 'flag set') $r
$a = (Send 'project.remove_file' @{ project = $runProject; file = $extra }).result
Check 'project.remove_file removes the unit' (-not $a.inProject) $a
$n = Send 'project.option.get' @{ project = $runProject; name = 'DCC_Define'; config = 'Nope' }
Check 'an unknown configuration is an error' (-not $n.ok -and $n.error.code -eq 'not_found') $n
[void](Send 'project.save' @{ project = $runProject })

# Changes made outside the IDE are not overwritten by the project commands.
$extra2 = Join-Path $work 'ExtraUnit.pas'
[IO.File]::WriteAllText($dpr, "// outside edit`r`n" + [IO.File]::ReadAllText($dpr), $utf8)
[void](Send 'project.add_file' @{ project = $runProject; file = $extra2 })
[void](Send 'project.save' @{ project = $runProject })
$after = [IO.File]::ReadAllText($dpr)
Check 'an outside change of the source survives add_file and save' ($after -match 'outside edit' -and $after -match 'ExtraUnit') $after
[IO.File]::WriteAllText($runProject, [IO.File]::ReadAllText($runProject).Replace('BRIDGEFLAG', 'OUTSIDEFLAG'), $utf8)
$o = Send 'project.option.set' @{ project = $runProject; name = 'DCC_Define'; value = 'OTHER' }
$p = Send 'project.save' @{ project = $runProject }
Check 'an outside change of the project file blocks option.set and save' ($o.error.code -eq 'conflict' -and $p.error.code -eq 'conflict' -and [IO.File]::ReadAllText($runProject) -match 'OUTSIDEFLAG') @($o, $p)

# DUnitX.
$built = Build-Target $testProject
Check 'test project builds' $built.ok $built
$t = (Send 'test.run' @{ project = $testProject; runTimeoutMs = 30000 }).result
Check 'test.run counts the results' ($t.reportFound -and $t.total -eq 3 -and $t.passed -eq 1 -and $t.failed -eq 1 -and $t.skipped -eq 1) $t
$bad = @($t.problems | Where-Object outcome -eq 'failed')
Check 'test.run names the failed test and its message' ($bad.Count -eq 1 -and $bad[0].test -match 'Fails' -and $bad[0].message -match 'sum is wrong') $t

# Debugger: exit code and exception.
$built = Build-Target $project
Check 'debug target builds' $built.ok $built
$start = Send 'debug.start' @{ project = $project; args = 'exit' }
$state = $start.result
for ($i = 0; $i -lt 10 -and $null -eq $state.exitCode; $i++) { $state = Wait-Stop $state.sequence }
Check 'the exit code of the debugged program is returned' ($state.exitCode -eq 7) $state
$start = Send 'debug.start' @{ project = $project; args = 'raise' }
$state = $start.result
for ($i = 0; $i -lt 10 -and $null -eq $state.exception; $i++) { Start-Sleep -Seconds 1; $state = (Send 'debug.state').result }
Check 'the exception class and message are fields' ($state.exception.class -eq 'EInvalidOpException' -and $state.exception.message -eq 'requested failure') $state
$list = (Send 'prompt.list').result
if (@($list).Count -gt 0) { [void](Send 'prompt.respond' @{ dialog = @($list)[0].id; answer = 'break' }) }
[void](Send 'debug.stop')

Stop-BpDialogCloser $closer
Write-Host "failed: $($script:failed)"
exit [int]($script:failed -gt 0)
