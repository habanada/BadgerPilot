# SPDX-FileCopyrightText: 2026 Selahattin Erkoc
# SPDX-License-Identifier: MIT
<#
.SYNOPSIS
  Sets BadgerPilot up for one user: package, MCP server, agent registration and skill.
.DESCRIPTION
  Every step is skipped if it is already done. The package itself is built and installed in the IDE; the
  script opens the project and waits until the IDE has registered it.
.EXAMPLE
  Install.ps1
  Install.ps1 -BdsVersion 37.0 -SkipSkill
  Install.ps1 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
  [string]$BdsVersion = '',
  [int]$TimeoutMin = 15,
  [switch]$SkipMcp,
  [switch]$SkipSkill
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'Ide-Common.ps1')

$versions = @(Get-BpDelphi)
if ($versions.Count -eq 0) { throw 'no Delphi installation found under HKCU:\Software\Embarcadero\BDS' }
if (-not $BdsVersion) { $BdsVersion = Get-BpBdsVersion }
$delphi = $versions | Where-Object { $_.Version -eq $BdsVersion } | Select-Object -First 1
if (-not $delphi) { throw "Delphi $BdsVersion is not installed; found: $($versions.Version -join ', ')" }
Write-Host "Delphi $($delphi.Version): $($delphi.Bds)"
if ([version]$delphi.Version -ne [version]'37.0') { Write-Warning 'BadgerPilot is tested with Delphi 13 (37.0) only' }

if ($PSCmdlet.ShouldProcess('HKCU:\Software\BadgerPilot', "record the folder $repo")) {
  New-Item -Path 'HKCU:\Software\BadgerPilot' -Force | Out-Null
  Set-ItemProperty -Path 'HKCU:\Software\BadgerPilot' -Name 'Home' -Value $repo
}

# A version chosen by parameter is remembered for the other scripts.
if ($PSBoundParameters.ContainsKey('BdsVersion') -and
    $PSCmdlet.ShouldProcess('config.local.json', "set bdsVersion to $BdsVersion")) {
  $file = Join-Path $repo 'config.local.json'
  $local = if (Test-Path -LiteralPath $file) { Get-Content -LiteralPath $file -Raw | ConvertFrom-Json } else { [pscustomobject]@{} }
  $local | Add-Member -NotePropertyName bdsVersion -NotePropertyValue $BdsVersion -Force
  $local | ConvertTo-Json | Set-Content -LiteralPath $file -Encoding UTF8
}

function Test-PackageRegistered {
  $key = "HKCU:\Software\Embarcadero\BDS\$($delphi.Version)\Known Packages"
  if (-not (Test-Path -LiteralPath $key)) { return $false }
  return [bool]((Get-Item -LiteralPath $key).GetValueNames() | Where-Object { $_ -like '*\BadgerPilot.bpl' })
}

$package = Join-Path $repo 'plugin\BadgerPilot.dproj'
if (Test-PackageRegistered) {
  Write-Host 'package: already installed (tools\Update-Plugin.ps1 rebuilds it)'
} elseif ($PSCmdlet.ShouldProcess($package, 'open in the IDE and wait for the installation')) {
  Start-Process -FilePath $delphi.Bds -ArgumentList ('"{0}"' -f $package)
  Write-Host ''
  Write-Host 'In the IDE, right-click BadgerPilot.bpl in the project manager:'
  Write-Host '  1. Build    (platform Win32)'
  Write-Host '  2. Install'
  Write-Host "Waiting up to $TimeoutMin minutes ..."
  $deadline = (Get-Date).AddMinutes($TimeoutMin)
  while (-not (Test-PackageRegistered)) {
    if ((Get-Date) -gt $deadline) { throw 'the package was not installed in time; run the script again' }
    Start-Sleep -Seconds 2
  }
  Write-Host 'package: installed'
}

if (-not $SkipMcp) {
  $exe = Join-Path $repo 'mcp\bin\BadgerPilotMcp.exe'
  $project = Join-Path $repo 'mcp\BadgerPilotMcp.dproj'
  if (Test-Path -LiteralPath $exe) {
    Write-Host 'MCP server: already built'
  } elseif ($PSCmdlet.ShouldProcess($project, 'build in the IDE')) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Invoke-IdeBuild.ps1') `
      -Launch -BdsPath $delphi.Bds -Project $project
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $exe)) { throw 'the MCP server was not built' }
  }

  # Forward slashes survive every shell.
  $server = $exe.Replace('\', '/')
  foreach ($agent in 'claude', 'codex') {
    if (-not (Get-Command $agent -ErrorAction SilentlyContinue)) { continue }
    $ErrorActionPreference = 'Continue'
    & $agent mcp get badgerpilot *> $null
    $known = $LASTEXITCODE -eq 0
    $ErrorActionPreference = 'Stop'
    if ($known) {
      Write-Host "MCP server: already registered with $agent"
    } elseif ($PSCmdlet.ShouldProcess($agent, "register the MCP server $server")) {
      $scope = if ($agent -eq 'claude') { @('--scope', 'user') } else { @() }
      & $agent mcp add @scope badgerpilot -- $server
      if ($LASTEXITCODE -ne 0) { Write-Warning "registration with $agent failed" }
    }
  }
}

if (-not $SkipSkill) {
  $source = Join-Path $repo 'skill\badgerpilot'
  foreach ($home_ in '.claude', '.codex') {
    $base = Join-Path $env:USERPROFILE $home_
    if (-not (Test-Path -LiteralPath $base)) { continue }
    $target = Join-Path $base 'skills\badgerpilot'
    if (Test-Path -LiteralPath $target) {
      Write-Host "skill: already present in $home_"
    } elseif ($PSCmdlet.ShouldProcess($target, 'link the skill')) {
      New-Item -ItemType Directory -Force -Path (Split-Path $target) | Out-Null
      New-Item -ItemType Junction -Path $target -Target $source | Out-Null
      Write-Host "skill: linked in $home_"
    }
  }
}

Write-Host 'done'
