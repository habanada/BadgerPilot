# SPDX-FileCopyrightText: 2026 Selahattin Erkoc
# SPDX-License-Identifier: MIT
<#
.SYNOPSIS
  Tests of the dialog rules, the remaining editor commands and Win64 debugging against a running IDE.
  The reload question only appears when the IDE becomes the foreground window, so the test brings it
  to the front.
#>
param(
  [Parameter(Mandatory)][string]$RunDir,
  [int]$IdePid = 0
)

. (Join-Path $PSScriptRoot 'BridgeTest.ps1')

Add-Type -Name Window -Namespace BridgeTest -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern void keybd_event(byte v, byte s, uint f, UIntPtr e);
'@

# Returns $false when Windows refuses to bring the IDE to the front (the session is in use or locked).
function Show-Ide {
  $hwnd = (Get-Process -Id $ide.Pid).MainWindowHandle
  foreach ($attempt in 1..3) {
    [void][BridgeTest.Window]::ShowWindow($hwnd, 6)
    Start-Sleep -Seconds 1
    # A key event allows this process to move the foreground window.
    [BridgeTest.Window]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
    [BridgeTest.Window]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
    [void][BridgeTest.Window]::ShowWindow($hwnd, 9)
    [void][BridgeTest.Window]::SetForegroundWindow($hwnd)
    Start-Sleep -Milliseconds 500
    if ([BridgeTest.Window]::GetForegroundWindow() -eq $hwnd) { return $true }
  }
  return $false
}

# The first open dialog that has a decision and no click, or $null after the timeout.
function Wait-Question {
  param([int]$Seconds = 10)
  foreach ($n in 1..($Seconds * 4)) {
    Start-Sleep -Milliseconds 250
    $open = @((Send 'prompt.list').result) | Where-Object { $_.decision -and -not $_.clicked -and $_.type -ne 'progress' }
    if ($open) { return @($open)[0] }
  }
  return $null
}

function Get-Row { param([string]$File) return @((Send 'editor.list').result) | Where-Object { $_.file -eq $File } }

function Edit-Buffer {
  param([string]$Marker)
  $read = (Send 'editor.read' @{ file = $unit }).result
  return (Send 'editor.write' @{ file = $unit; text = $read.text + "// $Marker`r`n"; expectedHash = $read.bufferHash })
}

function Open-Project {
  param([string]$File)
  $start = Send 'open' @{ project = $File }
  return $start.result.job
}

function Wait-Job {
  param([string]$Job)
  do { $r = (Send 'job.wait' @{ job = $Job; timeoutMs = 60000 }).result } while (-not $r.done -and @($r.dialogs).Count -eq 0)
  return $r
}

function New-ProjectCopy {
  param([string]$Name)
  $dir = Join-Path $RunDir "input\$Name"
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  Copy-Item -Path (Join-Path $PSScriptRoot 'fixtures\*') -Destination $dir -Force
  $file = Join-Path $dir 'BridgeTarget.dproj'
  (Get-Content -LiteralPath $file -Raw) -replace '<ProjectGuid>[^<]*</ProjectGuid>', ('<ProjectGuid>' + [guid]::NewGuid().ToString('B') + '</ProjectGuid>') |
    Set-Content -LiteralPath $file -NoNewline -Encoding UTF8
  return $file
}

$main = Join-Path $work 'BridgeTarget.dpr'
$policyFile = Join-Path (Get-BpBase) 'policy.json'
$policyBackup = if (Test-Path $policyFile) { Get-Content $policyFile -Raw } else { $null }
$closer = Start-BpDialogCloser
try {
  [void](Wait-Job (Open-Project $project))
  [void](Send 'editor.open' @{ file = $main })
  [void](Send 'editor.open' @{ file = $unit })

  # Selection.
  $r = Send 'editor.select' @{ file = $unit; line = 5; column = 1; toLine = 5; toColumn = 10 }
  $sel = (Send 'editor.selection').result
  Check 'editor.select and editor.selection' ($r.ok -and $sel.text -eq 'interface' -and $sel.fromLine -eq 5) $sel

  # Reload question with unsaved editor changes.
  [void](Edit-Buffer 'manual edit')
  Start-Sleep -Seconds 2
  Set-Source 'interface' "interface`r`n// disk edit"
  # The IDE does not check the files on every activation, so the activation is repeated.
  $d = $null
  $shown = $false
  foreach ($attempt in 1..5) {
    if (Show-Ide) { $shown = $true; $d = Wait-Question 5 }
    if ($d) { Write-Host "      reload question after $attempt activation(s)"; break }
  }
  if ($shown) {
    Check 'reload question is recognised' ($d -and $d.type -eq 'reload') $d
    Check 'reload question with unsaved changes stays open' ($d.decision -eq 'report' -and $d.subject -eq $unit) $d
    $r = Send 'prompt.get' @{ dialog = $d.id }
    Check 'prompt.get returns the dialog' ($r.ok -and $r.result.id -eq $d.id) $r
    $r = Send 'editor.reload' @{ file = $unit; discard = $true }
    Check 'editor commands are refused while a dialog is open' (-not $r.ok -and $r.error.code -eq 'dialog_open') $r
    [void](Send 'prompt.respond' @{ dialog = $d.id; answer = 'no' })
    Start-Sleep -Seconds 1
    $backups = @(Get-ChildItem (Join-Path (Get-BpBase) 'conflicts') -Filter '*BridgeWork.pas.editor' | Sort-Object Name | Select-Object -Last 1)
    Check 'the editor version was backed up' ($backups.Count -eq 1 -and [IO.File]::ReadAllText($backups[0].FullName).Contains('manual edit')) "$backups"
  } else {
    Write-Host 'SKIP  reload question: the IDE window could not be brought to the front'
  }
  $r = Send 'editor.modified'
  Check 'editor.modified lists the unit' (@($r.result).Count -eq 1 -and @($r.result)[0].file -eq $unit) $r

  $r = Send 'editor.save_all'
  Check 'editor.save_all does not overwrite a newer file' (@($r.result)[0].saved -eq $false -and ([IO.File]::ReadAllText($unit)).Contains('// disk edit')) $r
  $r = Send 'editor.reload_all'
  Check 'editor.reload_all keeps unsaved changes' ((Get-Row $unit).modified) $r
  [void](Send 'editor.reload' @{ file = $unit; discard = $true })

  Add-Content -LiteralPath $main -Value '// disk edit' -Encoding UTF8
  Set-Source '// disk edit' '// disk edit 2'
  $r = Send 'editor.reload_all'
  Check 'editor.reload_all takes changed files' ((Get-Row $unit).state -eq 'in_sync' -and (Get-Row $main).state -eq 'in_sync') $r
  Set-Source '// disk edit 2' '// disk edit 3'
  $r = Send 'editor.sync'
  Check 'editor.sync reloads and reports no conflict' ($r.result.clean -and @($r.result.reloaded).Count -eq 1) $r

  [void](Edit-Buffer 'saved by save_all')
  $r = Send 'editor.save_all'
  Check 'editor.save_all writes unsaved changes' (([IO.File]::ReadAllText($unit)).Contains('saved by save_all')) $r

  # Reload question without unsaved changes: answered by the policy, or reloaded by the IDE itself.
  # The IDE compares file times with a resolution of two seconds.
  Start-Sleep -Seconds 3
  Set-Source '// disk edit 3' '// disk edit 4'
  if (Show-Ide) {
    Start-Sleep -Seconds 4
    $row = Get-Row $unit
    Check 'unmodified file is reloaded without a client answer' ($row.state -eq 'in_sync') $row
  } else {
    Write-Host 'SKIP  silent reload: the IDE window could not be brought to the front'
    [void](Send 'editor.sync')
  }

  # Save question for a project with an unsaved unit: the group is replaced by another project.
  [void](Edit-Buffer 'unsaved work')
  $other = New-ProjectCopy 'other'
  $job = Open-Project $other
  $d = Wait-Question 15
  Check 'save question is recognised' ($d -and $d.type -eq 'save') $d
  Check 'save question with unsaved sources stays open' ($d.decision -eq 'report') $d
  [void](Send 'prompt.respond' @{ dialog = $d.id; answer = 'cancel' })
  $j = Wait-Job $job
  $row = Get-Row $unit
  Check 'cancel keeps the unsaved changes' ($row -and $row.modified) $j

  # Policy scopes: project wins over session, session over ide.
  [void](Send 'prompt.policy.set' @{ scope = 'ide'; policy = @{ saveProject = 'report'; save = 'report' } })
  [void](Send 'prompt.policy.set' @{ scope = 'session'; policy = @{ mode = 'auto'; save = 'report' } })
  [void](Send 'prompt.policy.set' @{ scope = 'project'; project = $project; policy = @{ save = 'no'; saveProject = 'no' } })
  $stored = Get-Content $policyFile -Raw | ConvertFrom-Json
  $names = @($stored.PSObject.Properties.Name)
  Check 'ide and project rules are stored, session rules are not' (($names -contains 'ide') -and ($names -notcontains 'session') -and [bool]($names -like 'project:*')) $names
  $r = Send 'prompt.policy.get'
  Check 'prompt.policy.get lists all scopes' ([bool]$r.result.rules.ide -and [bool]$r.result.rules.session) $r
  Start-Sleep -Seconds 2
  $job = Open-Project $other
  $j = Wait-Job $job
  Start-Sleep -Seconds 2
  $answered = @((Send 'prompt.history').result) | Where-Object { $_.type -eq 'save' -and $_.clickedBy -eq 'policy' -and $_.reason -match 'project' }
  Check 'project rule answers the save question' ([bool]$answered -and -not (Get-Row $unit)) @{ job = $j; open = (Send 'prompt.list').result }
  Check 'rejected changes did not reach the disk' (-not ([IO.File]::ReadAllText($unit)).Contains('unsaved work'))
  [void](Send 'prompt.policy.set' @{ scope = 'project'; project = $project; policy = @{} })
  [void](Send 'prompt.policy.set' @{ scope = 'session'; policy = @{} })
  [void](Send 'prompt.policy.set' @{ scope = 'ide'; policy = @{} })

  # Win64 build and debugging.
  $project = $other
  $unit = Join-Path (Split-Path $other) 'BridgeWork.pas'
  $breakLine = (Select-String -LiteralPath $unit -Pattern '// breakpoint').LineNumber
  $start = Send 'build' @{ project = $project; platform = 'Win64'; config = 'Debug' }
  $b = (Wait-Job $start.result.job).result
  Check 'Win64 build' ($b.ok -and $b.projects[0].platform -eq 'Win64') $b
  [void](Send 'debug.break.add' @{ file = $unit; line = $breakLine })
  $s = (Send 'debug.start' @{ project = $project }).result
  if ($s.state -ne 'stopped') { $s = Wait-Stop $s.sequence }
  Check 'Win64 stops at the breakpoint' ($s.state -eq 'stopped' -and $s.line -eq $breakLine) $s
  $r = Send 'debug.stack'
  Check 'Win64 call stack contains SumTo' ([bool](@($r.result) | Where-Object { $_.call -match 'SumTo' })) $r
  $r = Send 'debug.evaluate' @{ expression = 'Total' }
  Check 'Win64 evaluate' ($r.ok -and $r.result.ok -and $r.result.value -eq '55') $r
  [void](Send 'debug.stop')
  Start-Sleep -Seconds 2
  [void](Send 'debug.break.remove' @{ all = $true })
} catch {
  $script:failed++
  Write-Host "FAIL  script stopped: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)"
} finally {
  Stop-BpDialogCloser $closer
  if ($null -ne $policyBackup) { Set-Content $policyFile $policyBackup -NoNewline -Encoding UTF8 } else { Remove-Item $policyFile -ErrorAction SilentlyContinue }
}
Write-Host "failed: $($script:failed)"
exit ([int]($script:failed -gt 0))
