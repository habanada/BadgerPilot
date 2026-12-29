# SPDX-FileCopyrightText: 2026 Selahattin Erkoc
# SPDX-License-Identifier: MIT
# End-to-end test of the MCP server. Needs exactly one running IDE and the built mcp\bin\BadgerPilotMcp.exe.
param([Parameter(Mandatory = $true)][string]$RunDir, [int]$IdePid = 0)

. (Join-Path $PSScriptRoot 'BridgeTest.ps1')

$ErrorActionPreference = 'Stop'
$start = New-Object Diagnostics.ProcessStartInfo
$start.FileName = Join-Path $PSScriptRoot '..\mcp\bin\BadgerPilotMcp.exe'
$start.UseShellExecute = $false
$start.RedirectStandardInput = $true
$start.RedirectStandardOutput = $true
$start.StandardOutputEncoding = New-Object Text.UTF8Encoding($false)
$server = [Diagnostics.Process]::Start($start)
$script:next = 0

function Rpc([string]$Method, [hashtable]$Params = @{}) {
  $script:next++
  $line = @{ jsonrpc = '2.0'; id = $script:next; method = $Method; params = $Params } | ConvertTo-Json -Compress -Depth 8
  $server.StandardInput.Write($line + "`n")
  $server.StandardInput.Flush()
  $task = $server.StandardOutput.ReadLineAsync()
  if (-not $task.Wait(180000)) { throw "no answer to $Method" }
  $line | Add-Content -LiteralPath $log -Encoding UTF8
  $task.Result | Add-Content -LiteralPath $log -Encoding UTF8
  return $task.Result | ConvertFrom-Json
}

function Tool([string]$Name, [hashtable]$Arguments = @{}) {
  $answer = (Rpc 'tools/call' @{ name = $Name; arguments = $Arguments }).result
  $text = $answer.content[0].text
  $data = try { $text | ConvertFrom-Json } catch { $text }
  return [pscustomobject]@{ error = $answer.isError; data = $data }
}

try {
  $init = Rpc 'initialize' @{ protocolVersion = '2025-06-18'; capabilities = @{}; clientInfo = @{ name = 'test'; version = '1' } }
  Check 'initialize answers with the server name' ($init.result.serverInfo.name -eq 'badgerpilot') $init
  $tools = (Rpc 'tools/list').result.tools
  Check 'tools/list has the tools with schemas' ($tools.Count -eq 49 -and ($tools | Where-Object name -eq 'editor_read').inputSchema.required -contains 'file') $tools.Count
  $loaded = Tool 'config_reload'
  Check 'config_reload reads both language files' (@($loaded.data) -contains 'german' -and @($loaded.data) -contains 'english') $loaded
  $ides = Tool 'ide_list'
  Check 'ide_list names the IDE' ((@($ides.data))[0].pid -eq $ide.Pid) $ides

  $app = Join-Path $work 'RunTarget.dproj'
  $built = Tool 'build' @{ project = $app.Replace('\', '/'); mode = 'build'; config = 'Debug'; platform = 'Win32' }
  Check 'build waits for the result' (-not $built.error -and $built.data.done -and $built.data.result.ok) $built
  $run = Tool 'app_run' @{ project = $app; args = 'output' }
  Check 'app_run returns the run' ($run.data.exitCode -eq 7) $run

  $dpr = Join-Path $work 'RunTarget.dpr'
  [IO.File]::WriteAllText($dpr, [IO.File]::ReadAllText($dpr).Replace('Mode := ParamStr(1);', 'Mode := Unknown;'), $utf8)
  $broken = Tool 'build' @{ project = $app; mode = 'build' }
  Check 'a failed build returns diagnostics and does not block' ($broken.data.done -and -not $broken.data.result.ok -and @($broken.data.result.projects[0].diagnostics | Where-Object code -eq 'E2003').Count -eq 1) $broken
  Check 'no dialog is left after the failed build' (@((Tool 'prompt_list').data | Where-Object { $_ }).Count -eq 0)

  $bad = Tool 'editor_read'
  Check 'a missing parameter is an error result' ($bad.error -and "$($bad.data)" -match 'file') $bad
  $unknown = Rpc 'resources/list'
  Check 'an unsupported method is a protocol error' ($unknown.error.code -eq -32601) $unknown
}
catch {
  Check "script stopped: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)" $false
}
finally {
  $server.StandardInput.Close()
  if (-not $server.WaitForExit(10000)) { $server.Kill() }
}
Check 'the server ends with its input' $server.HasExited
Write-Host "failed: $($script:failed)"
exit [int]($script:failed -gt 0)
