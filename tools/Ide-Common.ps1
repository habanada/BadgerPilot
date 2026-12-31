# SPDX-FileCopyrightText: 2026 Selahattin Erkoc
# SPDX-License-Identifier: MIT
$script:PilotHome = Split-Path $PSScriptRoot -Parent

# Value of config.local.json or config.json, or the default if neither file holds one.
function Get-BpSetting {
  param([string]$Name, [string]$Default = '')
  foreach ($leaf in 'config.local.json', 'config.json') {
    $file = Join-Path $script:PilotHome $leaf
    if (Test-Path -LiteralPath $file) {
      $value = (Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json).$Name
      if ($value) { return $value }
    }
  }
  return $Default
}

# Installed Delphi versions from the registry, newest first.
function Get-BpDelphi {
  $key = 'HKCU:\Software\Embarcadero\BDS'
  if (-not (Test-Path $key)) { return @() }
  return @(Get-ChildItem $key | ForEach-Object {
    $root = (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).RootDir
    if ($root -and (Test-Path -LiteralPath (Join-Path $root 'bin\bds.exe'))) {
      [pscustomobject]@{ Version = $_.PSChildName; Bds = (Join-Path $root 'bin\bds.exe') }
    }
  } | Sort-Object { [version]$_.Version } -Descending)
}

function Get-BpBdsVersion {
  $newest = @(Get-BpDelphi) | Select-Object -First 1
  return (Get-BpSetting 'bdsVersion' $(if ($newest) { $newest.Version } else { '' }))
}

function Get-BpDefaultBds {
  $version = Get-BpBdsVersion
  $found = @(Get-BpDelphi) | Where-Object { $_.Version -eq $version } | Select-Object -First 1
  return (Get-BpSetting 'bdsPath' $(if ($found) { $found.Bds } else { '' }))
}

$script:DefaultBds = Get-BpDefaultBds

function Get-BpBase {
  if ($env:BADGERPILOT_DIR) { $env:BADGERPILOT_DIR }
  else { Get-BpSetting 'exchangeDir' (Join-Path $env:LOCALAPPDATA 'BadgerPilot\bridge') }
}

function Get-BpIde {
  param([string]$Base = (Get-BpBase))
  $root = Join-Path $Base 'ides'
  if (-not (Test-Path -LiteralPath $root)) { return @() }
  $found = @()
  foreach ($d in Get-ChildItem -LiteralPath $root -Directory) {
    $idePid = 0
    if (-not [int]::TryParse($d.Name, [ref]$idePid)) { continue }
    $proc = Get-Process -Id $idePid -ErrorAction SilentlyContinue
    if (-not $proc -or $proc.ProcessName -ne 'bds') {
      Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue
      continue
    }
    $info = $null
    try {
      $info = Get-Content -LiteralPath (Join-Path $d.FullName 'info.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch { }
    if (-not $info) { continue }
    $running = Test-Path -LiteralPath (Join-Path $d.FullName 'build.running')
    $found += [pscustomobject]@{
      Pid      = $idePid
      Dir      = $d.FullName
      Title    = $info.title
      Group    = $info.group
      Active   = $info.active
      Projects = @($info.projects)
      Busy     = ([bool]$info.busy -or $running)
      Updated  = $info.updated
      Pipe     = $info.pipe
    }
  }
  return $found
}

function Test-BpSamePath {
  param([string]$A, [string]$B)
  if (-not $A -or -not $B) { return $false }
  return [string]::Equals([IO.Path]::GetFullPath($A), [IO.Path]::GetFullPath($B), [StringComparison]::OrdinalIgnoreCase)
}

function Find-BpIdeForProject {
  param([object[]]$Ides, [string]$Project)
  $hits = @($Ides | Where-Object {
    $ide = $_
    (Test-BpSamePath $ide.Group $Project) -or (@($ide.Projects | Where-Object { Test-BpSamePath $_ $Project }).Count -gt 0)
  })
  return $hits
}

function Get-BpIdeStart {
  param([object]$Ide)
  try {
    return (Get-Content -LiteralPath (Join-Path $Ide.Dir 'info.json') -Raw -Encoding UTF8 | ConvertFrom-Json).started
  } catch { return $null }
}

function Send-BpRequest {
  param([object]$Ide, [hashtable]$Request, [int]$TimeoutSec = 600, [int]$DialogSec = 15)
  foreach ($n in 'build.done', 'build.result', 'build.log', 'build.diag') {
    Remove-Item -LiteralPath (Join-Path $Ide.Dir $n) -ErrorAction SilentlyContinue
  }
  $tmp = Join-Path $Ide.Dir 'build.request.tmp'
  $final = Join-Path $Ide.Dir 'build.request'
  ([pscustomobject]$Request | ConvertTo-Json) | Set-Content -LiteralPath $tmp -Encoding UTF8
  Move-Item -LiteralPath $tmp -Destination $final -Force
  $done = Join-Path $Ide.Dir 'build.done'
  $startedBefore = Get-BpIdeStart $Ide
  $deadline = (Get-Date).AddSeconds($TimeoutSec)
  $ticks = 0
  $prompt = Join-Path $Ide.Dir 'prompt.json'
  $blockedSince = $null
  while (-not (Test-Path -LiteralPath $done)) {
    if ((Get-Date) -gt $deadline) { return $null }
    if (-not (Get-Process -Id $Ide.Pid -ErrorAction SilentlyContinue)) { return $null }
    $ticks++
    # A dialog that nobody answers keeps the request from ever finishing.
    if (Test-Path -LiteralPath $prompt) {
      if (-not $blockedSince) { $blockedSince = Get-Date }
      elseif (((Get-Date) - $blockedSince).TotalSeconds -ge $DialogSec) {
        $text = ''
        try { $text = (Get-Content -LiteralPath $prompt -Raw -Encoding UTF8 | ConvertFrom-Json).text } catch { }
        Remove-Item -LiteralPath $final -ErrorAction SilentlyContinue
        return [pscustomobject]@{ ok = $false; projects = @(); blocked = $true; error = "the IDE is blocked by a dialog: $text" }
      }
    } else { $blockedSince = $null }
    if ($ticks % 8 -eq 0 -and $startedBefore) {
      $now = Get-BpIdeStart $Ide
      if ($now -and $now -ne $startedBefore) {
        return [pscustomobject]@{ ok = $false; projects = @(); error = 'the BadgerPilot package was reloaded during the request (building the BadgerPilot package inside the IDE that runs it)' }
      }
    }
    Start-Sleep -Milliseconds 250
  }
  return (Get-Content -LiteralPath (Join-Path $Ide.Dir 'build.result') -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Invoke-BpPipe {
  param([object]$Ide, [string]$Command, [hashtable]$Params = @{}, [int]$TimeoutSec = 120)
  if (-not $Ide.Pipe) { throw 'the BadgerPilot package in this IDE has no command pipe' }
  $name = $Ide.Pipe.Substring($Ide.Pipe.LastIndexOf('\') + 1)
  $client = New-Object IO.Pipes.NamedPipeClientStream('.', $name, [IO.Pipes.PipeDirection]::InOut, [IO.Pipes.PipeOptions]::Asynchronous)
  try {
    $client.Connect(5000)
    if (-not $Params.ContainsKey('timeoutMs')) { $Params['timeoutMs'] = [int]($TimeoutSec * 1000) }
    $line = (@{ id = 1; command = $Command; params = $Params } | ConvertTo-Json -Compress -Depth 8) + "`n"
    $utf8 = New-Object Text.UTF8Encoding($false)
    $bytes = $utf8.GetBytes($line)
    $client.Write($bytes, 0, $bytes.Length)
    $client.Flush()
    $reader = New-Object IO.StreamReader($client, $utf8)
    $task = $reader.ReadLineAsync()
    if (-not $task.Wait(($TimeoutSec + 10) * 1000)) { throw 'timeout' }
    $raw = $task.Result
    if (-not $raw) { throw 'the connection was closed' }
    return [pscustomobject]@{ Raw = $raw; Data = (ConvertFrom-Json $raw) }
  } finally {
    $client.Dispose()
  }
}

function Start-BpIde {
  param([string]$Project, [string]$BdsPath = $script:DefaultBds, [int]$TimeoutSec = 240)
  if (-not (Test-Path -LiteralPath $BdsPath)) { throw "bds.exe not found: $BdsPath" }
  $before = @(Get-BpIde | ForEach-Object { $_.Pid })
  if ($Project) { Start-Process -FilePath $BdsPath -ArgumentList ('"{0}"' -f $Project) } else { Start-Process -FilePath $BdsPath }
  $deadline = (Get-Date).AddSeconds($TimeoutSec)
  while ((Get-Date) -lt $deadline) {
    $new = @(Get-BpIde | Where-Object { $before -notcontains $_.Pid })
    if ($Project) { $new = @(Find-BpIdeForProject -Ides $new -Project $Project) }
    if ($new.Count -gt 0) { return $new[0] }
    Start-Sleep -Milliseconds 500
  }
  return $null
}

function Write-BpPrompts {
  param([datetime]$Since, [object]$Ide)
  $log = Join-Path (Get-BpBase) 'prompts.log'
  if (Test-Path -LiteralPath $log) {
    foreach ($line in Get-Content -LiteralPath $log -Encoding UTF8) {
      try { $r = $line | ConvertFrom-Json } catch { continue }
      if ([datetime]$r.time -lt $Since) { continue }
      Write-Host ('IDE question (pid {0}): "{1}" buttons {2}; decision {3}; clicked [{4}]' -f $r.pid, $r.text, (@($r.buttons) -join '/'), $r.decision, $r.clicked)
    }
  }
  if ($Ide) {
    $pending = Join-Path $Ide.Dir 'prompt.json'
    if (Test-Path -LiteralPath $pending) {
      try {
        $p = Get-Content -LiteralPath $pending -Raw -Encoding UTF8 | ConvertFrom-Json
        Write-Host ('IDE is waiting for an answer (pid {0}): "{1}" buttons {2}' -f $Ide.Pid, $p.text, (@($p.buttons) -join '/'))
        Write-Host '  answer with: Close-IdeWindow.ps1 -PromptAnswer Yes|No|Cancel, or Invoke-IdeCommand.ps1 prompt.respond'
      } catch { }
    }
  }
}

# Watches during a job: closes the compile result window and runs _dev\job-helper.ps1 if there is one.
function Start-BpDialogCloser {
  $scripts = @((Join-Path $PSScriptRoot 'Close-IdeWindow.ps1'), (Join-Path $PSScriptRoot '..\_dev\job-helper.ps1'))
  return @($scripts | Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object {
    Start-Job -ScriptBlock { param($s) & powershell -NoProfile -ExecutionPolicy Bypass -File $s -Watch } -ArgumentList $_
  })
}

function Stop-BpDialogCloser {
  param($Job)
  if ($Job) { Stop-Job $Job -ErrorAction SilentlyContinue; Remove-Job $Job -Force -ErrorAction SilentlyContinue }
}
