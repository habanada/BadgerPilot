# SPDX-FileCopyrightText: 2026 Selahattin Erkoc
# SPDX-License-Identifier: MIT
. (Join-Path $PSScriptRoot 'Ide-Common.ps1')

$ides = @(Get-BpIde)
if ($ides.Count -eq 0) {
  Write-Host 'no Delphi IDE with the BadgerPilot package is running'
  exit 3
}
foreach ($i in $ides) {
  '{0}  busy={1}  group={2}  projects={3}  title={4}' -f $i.Pid, $i.Busy, $i.Group, $i.Projects.Count, $i.Title
}
