# SPDX-FileCopyrightText: 2026 Selahattin Erkoc
# SPDX-License-Identifier: MIT
<#
.SYNOPSIS
  Compiles the BadgerPilot package from plugin\ and replaces the installed BPL.
.DESCRIPTION
  A package is never built in an IDE that has it loaded:
    1. a copy named BadgerPilotNext is compiled in an IDE running the installed package;
    2. the IDE registration is switched to that copy and BadgerPilot is compiled with it;
    3. the registration is restored and the new BPL replaces the installed one (the old one is kept
       in <WorkDir>\archive).
  The package must be installed once by hand before the first run. No IDE may be open.
#>
param(
  [string]$WorkDir = '',
  [string]$BdsVersion = ''
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'Ide-Common.ps1')
if (-not $BdsVersion) { $BdsVersion = Get-BpBdsVersion }
if (-not $WorkDir) { $WorkDir = Get-BpSetting 'workDir' (Join-Path $env:LOCALAPPDATA 'BadgerPilot') }
# The installed package finds config.json and lang\ through this entry.
New-Item -Path 'HKCU:\Software\BadgerPilot' -Force | Out-Null
Set-ItemProperty -Path 'HKCU:\Software\BadgerPilot' -Name 'Home' -Value $repo
$key = "HKCU:\Software\Embarcadero\BDS\$BdsVersion\Known Packages"
$bds = Join-Path (Get-ItemProperty "HKCU:\Software\Embarcadero\BDS\$BdsVersion").RootDir 'bin\bds.exe'
$installed = (Get-Item -LiteralPath $key).GetValueNames() |
  Where-Object { $_ -like '*\BadgerPilot.bpl' } | Select-Object -First 1
if (-not $installed) { throw 'BadgerPilot is not installed; open plugin\BadgerPilot.dproj and install it once' }
if (Get-Process bds -ErrorAction SilentlyContinue) { throw 'close all IDE instances first' }
$description = (Get-ItemProperty -LiteralPath $key).$installed
$bpl = [Environment]::ExpandEnvironmentVariables($installed)

function New-PackageProject([string]$Name) {
  $dir = Join-Path $WorkDir "builds\$Name"
  New-Item -ItemType Directory -Force (Join-Path $dir 'bpl') | Out-Null
  Remove-Item "$dir\bpl\*", "$dir\dcu" -Recurse -Force -ErrorAction SilentlyContinue
  $source = Join-Path $repo 'plugin'
  $dpk = (Get-Content "$source\BadgerPilot.dpk" -Raw) -replace '(?m)^package BadgerPilot;', "package $Name;" `
    -replace "in '(BadgerPilot\.\w+\.pas)'", ("in '" + $source + '\$1''')
  Set-Content "$dir\$Name.dpk" $dpk -NoNewline -Encoding UTF8
  $output = '<GenPackage>true</GenPackage><DCC_BplOutput>.\bpl</DCC_BplOutput><DCC_DcpOutput>.\bpl</DCC_DcpOutput><DCC_DcuOutput>.\dcu</DCC_DcuOutput>'
  $proj = (Get-Content "$source\BadgerPilot.dproj" -Raw) `
    -replace 'Include="(BadgerPilot\.\w+\.pas)"', ('Include="' + $source + '\$1"') `
    -replace '<GenPackage>true</GenPackage>', $output `
    -replace 'BadgerPilot\.dpk', "$Name.dpk" `
    -replace '>BadgerPilot<', ">$Name<"
  if ($Name -ne 'BadgerPilot') {
    $proj = $proj -replace '<ProjectGuid>[^<]*</ProjectGuid>', '<ProjectGuid>{4C1D2E90-6B7A-4F0E-9B52-7D2A1E5C8F31}</ProjectGuid>'
  }
  Set-Content "$dir\$Name.dproj" $proj -NoNewline -Encoding UTF8
  # The resource file is not part of the repository; the IDE creates a missing one.
  if (Test-Path "$source\BadgerPilot.res") { Copy-Item "$source\BadgerPilot.res" "$dir\$Name.res" -Force }
  return $dir
}

function Build-Package([string]$Name) {
  $dir = New-PackageProject $Name
  $before = @(Get-Process bds -ErrorAction SilentlyContinue).Id
  & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Invoke-IdeBuild.ps1') `
    -Launch -BdsPath $bds -Project "$dir\$Name.dproj" -Config Debug -Platform Win32 -ShowHints -TimeoutSec 180 | Out-Host
  Get-Process bds -ErrorAction SilentlyContinue | Where-Object { $before -notcontains $_.Id } | Stop-Process -Force
  Start-Sleep -Seconds 2
  $file = "$dir\bpl\$Name.bpl"
  if (-not (Test-Path $file)) { throw "$Name was not built" }
  return $file
}

$next = Build-Package 'BadgerPilotNext'
$archive = Join-Path $WorkDir 'archive'
New-Item -ItemType Directory -Force $archive | Out-Null
Copy-Item $bpl (Join-Path $archive 'BadgerPilot.previous.bpl') -Force
try {
  Remove-ItemProperty -LiteralPath $key -Name $installed
  New-ItemProperty -LiteralPath $key -Name $next -Value 'BadgerPilot Next' -PropertyType String -Force | Out-Null
  $new = Build-Package 'BadgerPilot'
  Copy-Item $new $bpl -Force
} finally {
  Remove-ItemProperty -LiteralPath $key -Name $next -ErrorAction SilentlyContinue
  New-ItemProperty -LiteralPath $key -Name $installed -Value $description -PropertyType String -Force | Out-Null
}
Get-Item $bpl | Select-Object FullName, Length, LastWriteTime | Format-List
