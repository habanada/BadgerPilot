<p align="center">
  <img src="img/logo.png" alt="BadgerPilot logo: a honey badger with helmet and goggles" width="360">
</p>

<h1 align="center">BadgerPilot</h1>
<p align="center"><b>Your AI agent's co-pilot inside the Delphi IDE</b></p>

IDE automation for AI agents and scripts. A design-time package inside the running Delphi IDE builds projects, keeps the editor in step with the files on disk, handles IDE
dialogs, drives the debugger, runs the built program and DUnitX tests and changes project settings. An MCP
server offers the same commands as tools. All compiling and debugging is done by the IDE itself.

Tested with Delphi 13 (BDS 37.0) with the German and the English IDE.

## Contents

| Path | Purpose |
|---|---|
| `plugin\` | IDE package `BadgerPilot` |
| `tools\Invoke-IdeBuild.ps1` | Build a project or the open group |
| `tools\Invoke-IdeCommand.ps1` | Send one command to the pipe and print the JSON answer |
| `tools\Invoke-Ide.ps1`, `tools\Get-Ide.ps1` | Open projects, list running IDEs |
| `tools\Close-IdeWindow.ps1` | Close the compile result window during a job |
| `tools\Install.ps1` | First installation |
| `tools\Update-Plugin.ps1` | Compile the package and replace the installed BPL |
| `mcp\` | MCP server `BadgerPilotMcp` |
| `skill\badgerpilot\` | Skill for Claude Code and Codex |
| `config.json` | Folders and IDE path |
| `lang\` | Words of the IDE per language |
| `tests\` | End-to-end tests against a running IDE |
| `AGENTS.md` | Usage reference for agents: build, commands, dialog rules |

## Install

Close all IDEs and run:

```
powershell -ExecutionPolicy Bypass -File tools\Install.ps1
```

The script finds the installed Delphi versions (the newest one is used, `-BdsVersion` selects another), records
the folder under `HKCU\Software\BadgerPilot`, builds the MCP server, registers it with the agents found on the
machine and links the skill. `-WhatIf` only shows what would be done.

One step is manual on the first installation: the script opens `plugin\BadgerPilot.dproj` in the IDE, where the
package is built and installed from the project context menu (platform Win32, `bds.exe` is a 32-bit program).
The script waits for it and continues.

Later changes to the package: close all IDEs and run `tools\Update-Plugin.ps1`.

## Configuration

`config.json`, overridden value by value by `config.local.json` (not part of the repository):

| Value | Meaning | Empty |
|---|---|---|
| `exchangeDir` | exchange folder of IDE and clients | `%LOCALAPPDATA%\BadgerPilot\bridge` |
| `workDir` | build folder of `Update-Plugin.ps1` | `%LOCALAPPDATA%\BadgerPilot` |
| `bdsVersion` | Delphi version, for example `37.0` | the newest installed one |
| `bdsPath` | `bds.exe` for `-Launch` | taken from the registry |

The environment variable `BADGERPILOT_HOME` names another BadgerPilot folder, `BADGERPILOT_DIR` another
exchange folder.

## IDE languages

German (`lang\german.json`) and English (`lang\english.json`) are supported. The files hold the words by which
dialogs are recognised, the button captions per answer, the severity names of compiler messages, the text of the
debugger exception notification and the title of the memory leak report. The entries of all files are joined, so
no language has to be selected; another IDE language needs only a further file. `config.reload` reads the files
again. Without them no dialog is recognised and none is answered automatically; `status` lists the languages
that were read.

## Unit tests

`test.run` reads the result from the NUnit XML file of DUnitX. The test project has to call
`TDUnitX.CheckCommandLine` and to add the logger, as the console template of the IDE does:

```pascal
uses
  DUnitX.TestFramework,
  DUnitX.Loggers.Xml.NUnit;

TDUnitX.CheckCommandLine;
Runner := TDUnitX.CreateRunner;
Runner.AddLogger(TDUnitXXMLNUnitFileLogger.Create(TDUnitX.Options.XMLOutputFile));
```

Without the logger `test.run` reports `reportFound: false` and only exit code and output.

## Use

```
powershell -File tools\Invoke-IdeBuild.ps1 -Project E:\path\App.dproj -Config Release -Platform Win32
powershell -File tools\Invoke-IdeCommand.ps1 app.run project=E:\path\App.dproj
powershell -File tools\Invoke-IdeCommand.ps1 editor.list
powershell -File tools\Invoke-IdeCommand.ps1 debug.start project=E:\path\App.dproj
powershell -File tools\Invoke-IdeCommand.ps1 debug.report
```

## MCP server

1. Build `mcp\BadgerPilotMcp.dproj` (Win32) in the IDE.
2. Register the program as a stdio MCP server. Use forward slashes; a Unix-like shell removes backslashes.

Claude Code (`--scope user` makes the server available in every project): <!-- hook-ignore -->

```
claude mcp add --scope user badgerpilot -- C:/path/to/BadgerPilot/mcp/bin/BadgerPilotMcp.exe
claude mcp get badgerpilot
```

Codex: <!-- hook-ignore -->

```
codex mcp add badgerpilot -- C:/path/to/BadgerPilot/mcp/bin/BadgerPilotMcp.exe
```

Restart the agent and start the IDE with the `BadgerPilot` package installed.

The tools carry the command names with `_` instead of `.`, for example `build`, `app_run`, `editor_write`,
`debug_start`. The program has to stay in `mcp\bin`, it starts `tools\Close-IdeWindow.ps1` during builds.

## Agent skill

`skill\badgerpilot\` tells Claude Code and Codex when and how to use the tools. Link it into their skill folders:

```
New-Item -ItemType Junction -Path $env:USERPROFILE\.claude\skills\badgerpilot -Target <folder>\skill\badgerpilot
New-Item -ItemType Junction -Path $env:USERPROFILE\.codex\skills\badgerpilot -Target <folder>\skill\badgerpilot
```
## Interfaces

- **Named pipe** `\\.\pipe\BadgerPilot.<pid>`, one JSON object per line. Local clients only; the
  default pipe security lets only the owning user and administrators write.
  A named pipe needs no port and is served by its own thread, so dialog commands work while the IDE is
  compiling or showing a modal window.
- **Files** in the exchange folder (`exchangeDir` in `config.json`):
  `build.request`, `build.result`, `build.done`.

## Test

With exactly one IDE running:

```
powershell -File tests\Test-Bridge.ps1 -RunDir <run folder>
powershell -File tests\Test-BridgeDialogs.ps1 -RunDir <run folder>
powershell -File tests\Test-BridgeRun.ps1 -RunDir <run folder>
powershell -File tests\Test-Mcp.ps1 -RunDir <run folder>
```

`Test-BridgeDialogs.ps1` brings the IDE window to the front to raise the reload question; the session has to
be unlocked. `Test-Mcp.ps1` needs the built MCP server. The scripts pass with the German and the English IDE,
Win32; debugging is also tested with Win64.

## Not supported

- Attaching to a running process, address and data breakpoints, remote debugging.
- `OutputDebugString` output of a program under the debugger (`app.run` captures it without debugger).
- GUI testing of the started program.
- Editing forms in the designer. Unsaved form changes are only visible through the module of the unit.

## Licence

MIT, see `LICENSE`. The licence terms of the installed Delphi edition apply to the IDE being controlled.
