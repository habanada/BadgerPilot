---
name: badgerpilot
description: Use to compile, run, test or debug a Delphi project through the running Delphi IDE: build with structured diagnostics, run with exit code and output, DUnitX tests, debugger, editor sync, IDE dialogs, project settings. Load it before the first build of a session.
---

# BadgerPilot

The running Delphi IDE does the compiling and debugging. A build is proven only by the result of this tool.

The install folder is recorded in the registry. `<BadgerPilot>` below stands for it:

```
(Get-ItemProperty HKCU:\Software\BadgerPilot).Home
```

Full reference: `<BadgerPilot>\AGENTS.md`; read it for command parameters, dialog rules and error codes.

## Two ways to call it

- **MCP server** `badgerpilot`, if its tools are available: `build`, `app_run`, `test_run`, `debug_start`,
  `editor_write`, `prompt_respond`, ... (the command names with `_` instead of `.`).
- **Scripts**, always available:

```
powershell -NoProfile -ExecutionPolicy Bypass -File <BadgerPilot>\tools\Invoke-IdeBuild.ps1 -Project <file.dproj> [-Mode make|build] [-Config <name>] [-Platform Win32|Win64] [-Launch]
powershell -NoProfile -ExecutionPolicy Bypass -File <BadgerPilot>\tools\Invoke-IdeCommand.ps1 <command> [name=value ...]
```

To see what a built program draws, take a picture of its windows and read the PNG:

```
powershell -NoProfile -ExecutionPolicy Bypass -File <BadgerPilot>\tools\Get-AppScreenshot.ps1 -Exe <program> -Out <file.png>
```

`-Launch` starts an IDE with the project if none has it open. Build exit codes: 0 ok, 1 failed, 2 no answer,
3 no IDE, 4 several IDEs (choose with `-IdePid`). Paths may use `/` in the pipe commands.

## Work cycle

1. Change the files on disk.
2. Build (`-Mode build` to force a rebuild). Unmodified editor files are reloaded first. A `conflict` means the
   editor holds unsaved manual changes: stop and report it, do not overwrite.
3. Fix the first compiler error only, then build again.
4. Verify: `app.run project=<dproj> args=...` (exit code, stdout, debug output, memory leaks, message boxes) or
   `test.run project=<dproj>` for a DUnitX console project.
5. For a failure at run time: `debug.break.add`, `debug.start`, `debug.wait`, `debug.stack`, `debug.evaluate`,
   `debug.stop`. `debug.report` gives exception, stacks with source and variables in one call; `debug.record.start`
   with `debug.watch.add` shows how values change from stop to stop.

`test.run` needs `TDUnitX.CheckCommandLine` and `TDUnitXXMLNUnitFileLogger` (unit `DUnitX.Loggers.Xml.NUnit`) in the
test project.

## Rules

- A dialog left open is listed by `prompt.list`; answer it with `prompt.respond` only when the consequence is
  clear, otherwise report it. License and security dialogs are never answered.
- Do not build the package `BadgerPilot` in an IDE that has it loaded; `tools\Update-Plugin.ps1` updates it with
  all IDEs closed.
- If no IDE runs or a request times out, say so. Do not replace it with a guess about the result.
- A successful build of a program is reported only after checking that the output file is new.
