# Building Delphi projects through the IDE bridge

For agents and scripts. Projects are compiled, run and debugged by the running Delphi IDE; this file describes
the scripts, the command pipe and the dialog rules.

## Preconditions

- The Delphi IDE (`bds.exe`) is running with the package `BadgerPilot` installed.
- The projects to build are in the open project group, or the `.dproj` path exists (the plugin opens it).
- The IDE is idle: no modal dialog, no debugging session, no other build.

`<BadgerPilot>` is the install folder (registry value `HKCU\Software\BadgerPilot`, `Home`).

## Build

```
powershell -NoProfile -ExecutionPolicy Bypass -File <BadgerPilot>\tools\Invoke-IdeBuild.ps1 [options]
```

| Option | Meaning | Default |
|---|---|---|
| `-Project <file.dproj>` | build this project only | `all` |
| `-Project all` | build every project of the open group | |
| `-Mode make` | compile changed units only | `build` |
| `-Mode build` | rebuild everything | |
| `-Config <name>` | build configuration, for example `Debug`, `Release` | active one |
| `-Platform <name>` | `Win32`, `Win64` | active one |
| `-TimeoutSec <n>` | wait for the answer | 600 |
| `-IdePid <pid>` | use this IDE instance (required when several IDEs run and the project is `all`) | auto |
| `-Launch` | if the project is open in no IDE, start `bds.exe` with it and wait until it registers | off |
| `-BdsPath <file>` | IDE executable for `-Launch` | Studio 37.0 |
| `-ShowHints` | also print hint messages (default: errors and warnings only) | off |
| `-AllMessages` | print every line of the message view, including the compiler command line | off |
| `-NoDialogWatch` | do not run the dialog closer during the build | off |
| `-DialogSec <n>` | give up when an unanswered IDE dialog has been open this long | 15 |

A `.dproj` or `.groupproj` that is empty or not valid XML is refused before it reaches the IDE. A dialog that stays
open ends the request with exit code `2` and the text of the dialog.

Unmodified editor files that changed on disk are reloaded before the build; see Command pipe for conflicts.

Exit code: `0` all projects built, `1` at least one project failed, `2` no answer (IDE closed, busy or
blocked by a dialog), `3` no IDE found or project not open anywhere (use `-Launch`), `4` several IDEs and no
choice (use `-IdePid`).

Output: one line per project, `ok|failed|exception: ...`, configuration, project file, seconds.

Run long builds in the background; a full group can take several minutes. Do not start a second request
while one is running.

## Screenshot of a program

```
powershell -NoProfile -ExecutionPolicy Bypass -File <BadgerPilot>\tools\Get-AppScreenshot.ps1 -Exe <program> -Out <file.png> [-Arguments <text>] [-WaitMs 1500] [-TimeoutSec 30]
```

Starts the built program, saves every visible window of it as PNG (`file.png`, `file-2.png`, ...) with its title
and size, and ends the process again. It does not need the IDE. Exit code `1` if the program showed no window.
Files below a `PE-Corpus` folder are refused.

## Several IDEs

Every IDE instance registers itself in `<exchange folder>\ides\<pid>\` with `info.json`
(pid, window title, window handle, project group, active project, all projects, busy flag; refreshed every
2 seconds while idle). Selection for a build:

1. `-IdePid` given: that instance.
2. `-Project <file.dproj|.groupproj>`: the IDE that has this project or group open; an idle one is preferred.
3. `-Project all`: the only running IDE; with several, exit code 4.

Other scripts in `tools\`:

```
Get-Ide.ps1                                    list running IDEs (exit 3 if none)
Invoke-Ide.ps1 -Command status [-IdePid <pid>] state of one IDE as JSON
Invoke-Ide.ps1 -Command open -Project <file> [-Add] [-IdePid <pid>]   open a project or group in a running IDE
```

A dead process leaves no entry: folders of vanished IDEs are removed on the next listing.

## Exchange folder

`%LOCALAPPDATA%\BadgerPilot\bridge` (`exchangeDir` in `config.json` or `config.local.json`; environment variable `BADGERPILOT_DIR` overrides it).
The request files below live in the per-IDE folder `ides\<pid>\`.

| File | Meaning |
|---|---|
| `build.request` | JSON `{"command":"build|open|status","project","config","platform","mode","add"}`; write a `.tmp` file and rename |
| `build.running` | exists while the plugin builds |
| `build.result` | JSON `{"ok","projects":[{"file","config","platform","result","seconds"}],"seconds","error"}` |
| `build.done` | created last; wait for this file, then read `build.result` |

## Command pipe

Every IDE serves `\\.\pipe\BadgerPilot.<pid>` (also in `info.json`). Request and answer are one JSON
object per line:

```
{"id":1,"command":"editor.list","params":{}}
{"id":1,"ok":true,"result":[...]}
{"id":1,"ok":false,"error":{"code":"busy","message":"the IDE is building"}}
```

Client: `tools\Invoke-IdeCommand.ps1 <command> [name=value ...] [-JsonFile <file>] [-IdePid <pid>]`.
Exit code `0` ok, `1` error answer, `2` no answer, `3` no IDE, `4` several IDEs.
Every command accepts `timeoutMs`.

Error codes: `bad_request`, `unsupported`, `not_found`, `not_open`, `conflict`, `busy`, `dialog_open`,
`no_process`, `not_stopped`, `no_button`, `build_failed`, `failed`, `timeout`, `shutdown`, `exception`.

| Command | Parameters | Result |
|---|---|---|
| `ping`, `status` | | IDE info, loaded languages, open dialog count, debugger state |
| `config.reload` | | reads `config.json` and `lang\*.json` again; loaded languages |
| `open` | `project`, `add` (keep the open group and add the project) | `job` |
| `build` | `project`, `config`, `platform`, `mode`, `sync` (default true) | `job` |
| `job.status`, `job.wait` | `job` | `done`, `result` (same shape as `build.result`); `job.wait` also returns when a dialog opens |
| `editor.list`, `editor.modified`, `editor.conflicts` | | file, `modified`, `state`, `lines`, `bufferHash`, `diskHash` |
| `editor.active`, `editor.selection` | | file, cursor, selected text |
| `editor.open`, `editor.goto` | `file`, `line`, `column` | file description |
| `editor.select` | `file`, `line`, `column`, `toLine`, `toColumn` | selects the text range |
| `editor.read` | `file`, `from`, `to` | `text`, `bufferHash` |
| `editor.write` | `file`, `text`, `expectedHash` (the `bufferHash` read before) | replaces the buffer, undoable, unsaved |
| `editor.save`, `editor.save_all` | `file`, `overwrite` | refuses to overwrite a newer file |
| `editor.reload`, `editor.reload_all` | `file`, `discard` | refuses to drop unsaved changes |
| `editor.close` | `file`, `discard` | |
| `editor.sync` | | reloads unmodified changed files, reports conflicts |
| `prompt.list`, `prompt.get` | `dialog` | id, class, title, text, type, buttons, decision |
| `prompt.respond` | `dialog`, `answer` or `button` | only enabled buttons of that dialog |
| `prompt.wait` | | returns when a dialog is open |
| `prompt.history` | `max` | closed dialogs with answers |
| `prompt.policy.get`, `prompt.policy.set` | `scope` (`session`, `ide`, `project`), `project`, `policy` | |
| `debug.start` | `project`, `args` | syncs, compiles and runs under the debugger (F9) |
| `debug.state`, `debug.wait` | `since` (sequence of the last state) | `state`, `file`, `line`, `sequence`; `debug.wait` also returns when a dialog opens |
| `debug.continue`, `debug.step_over`, `debug.step_into`, `debug.step_out`, `debug.pause`, `debug.stop` | | |
| `debug.stack`, `debug.threads` | `max`, `thread` (id from `debug.threads`, stack only) | |
| `debug.locals` | | `routine`, `variables` (`name`, `ok`, `value`) of the stop position |
| `debug.report` | `max` (frames), `context` (source lines around a frame) | exception, stacks with source, variables, watches, threads; `text` is Markdown |
| `debug.watch.add`, `debug.watch.remove`, `debug.watch.list` | `expression` or `all` | watches, with values while stopped |
| `debug.record.start`, `debug.record.stop`, `debug.record.get` | `locals` (record the variables too) | `recording`, `truncated`, `entries` (`file`, `line`, `values`, `changed`) |
| `debug.evaluate` | `expression`, `sideEffects` | `ok`, `value` |
| `debug.break.add` | `file`, `line`, `condition`, `passCount` | |
| `debug.break.remove`, `debug.break.list` | `file`, `line` or `all` | |
| `app.run` | `project`, `args`, `workDir`, `runTimeoutMs` (60000) | `exitCode`, `timedOut`, `stdout`, `stderr`, `debugOutput`, `memoryLeaks`, `messageBoxes` |
| `test.run` | same as `app.run` | adds `total`, `passed`, `failed`, `skipped`, `problems` (fixture, test, message, stack) |
| `project.info` | `project` | files, platforms, configurations, target, main options |
| `project.add_file`, `project.remove_file` | `project`, `file` | `inProject` |
| `project.option.get`, `project.option.set` | `project`, `name`, `value`, `config` (`base` or a configuration name) | own and inherited value |
| `project.save` | `project` | `saved` |

Paths may use forward slashes. `project` defaults to the active project.

Editor states: `in_sync`, `disk_changed` (file newer, buffer unmodified), `editor_modified` (unsaved
changes, file unchanged), `conflict` (both), `not_on_disk`.

A build first reloads every unmodified file that changed on disk. With a conflict it does not start; the
editor buffer and the disk file are copied to `<bridge folder>\conflicts\`. A build is refused while a
program is being debugged. While a build runs, only `status`, `prompt.*` and `job.*` are served.

`app.run` and `test.run` start the program the open project builds (build first). The process and its
children end with the command, at the latest after `runTimeoutMs`; raise the client timeout for longer runs.
`memoryLeaks` needs `ReportMemoryLeaksOnShutdown`. `debugOutput` is not captured while another debug viewer
is running (`debugOutputCaptured` is false). `test.run` expects a DUnitX runner that calls
`TDUnitX.CheckCommandLine` and adds `TDUnitXXMLNUnitFileLogger` from `DUnitX.Loggers.Xml.NUnit` (the console
template of the IDE does both); without it `reportFound` is false. See `README.md`.

The project commands reload unmodified changed files first and refuse with `conflict` if a file differs on both
sides, or if the `.dproj` changed outside the IDE (`open` loads it again). Changes by `project.option.set` and
`project.add_file` reach the disk with `project.save`.

Every build result lists `diagnostics` per project:
`{"severity":"error","tool":"dcc32","file","line","column","code":"E2003","text"}`.

The debugger state holds `exitCode` after the program ended and `exception` (`class`, `message`) after the
debugger reported one.

Typical debug sequence: `debug.break.add`, `debug.start`, `debug.wait since=<sequence>`, `debug.stack`,
`debug.evaluate`, `debug.continue`.

`debug.locals` reads the names of parameters and variables from the source of the routine at the stop position and
evaluates each one; conditional compilation is not considered. A variable that is not assigned yet shows whatever
its memory holds. When the program stopped inside a system library, as with a raised exception, there are no
variables; the report states this and still lists the stack with source. A caller frame points to the line where
execution resumes, which can be the line after the call.

A recording holds one entry per stop (at most 1000) with the watch values and, with `locals`, the variables;
`changed` lists the names whose value differs from the previous entry. Watches and the recording are kept in the
IDE until it closes.

## MCP server

`mcp\bin\BadgerPilotMcp.exe` (built from `mcp\BadgerPilotMcp.dproj`) offers these commands as MCP tools over stdio; the names
use `_` instead of `.` (`build`, `app_run`, `test_run`, `editor_read`, `debug_start`, ...). `ide_list` shows the
running IDEs, `idePid` selects one. `build` and `project_open` wait for the job and return a dialog that stays
open together with the job id; answer it with `prompt_respond` and continue with `job_wait`.

## Dialogs

The package reads every modal IDE window and native message box about every 250 ms and applies the dialog
policy after 0.4 s. Every decision is appended to `<bridge folder>\prompts.log`; a dialog left open is also
written to `ides\<pid>\prompt.json`.

| Dialog type | Default |
|---|---|
| `reload` (file changed outside the IDE) | `yes`, left open if the editor has unsaved changes |
| `save` for a project or group file (`saveProject`) | `no`, left open if any source file has unsaved changes |
| `save` for a source file | left open (`report`) |
| `discard`, `overwrite`, `missing_file`, `unknown` | `report` |
| `debugger_exception` | `report` |
| `license_or_security` | `report`, not configurable |

Answering `no` to a project question also discards the unsaved units of that project; the IDE does not ask for
them separately. Modified buffers are copied to `<bridge folder>\conflicts\` before a save or reload question
is answered or reported.

`report` means no button is clicked; answer with `prompt.respond`. Answers: `yes`, `no`, `yes_all`,
`no_all`, `ok`, `cancel`, `retry`, `ignore`, `save`, `save_all`, `discard`, `reload`, `reload_all`, `break`,
`continue` (captions from `lang\*.json`, German and English). A policy is an object such as
`{"debugger_exception":"break","save":"report"}` or `{"mode":"report"}` to answer nothing. Scope `project`
wins over `session`, `session` over `ide`; `ide` and `project` are stored in `<bridge folder>\policy.json`.

The compile result window is closed by `tools\Close-IdeWindow.ps1`, which the build and command scripts run.
`Close-IdeWindow.ps1 -DryRun` only reports; `-PromptAnswer Yes|No|Cancel` answers an open question by hand.
A script `_dev\job-helper.ps1`, if present, runs with `-Watch` for the duration of such a job.

## Reading results

- `ok` for a project in `make` mode can mean nothing was out of date. Use `-Mode build` to force a rebuild.
- `failed` covers compiler errors and a cancelled build alike.   read the messages printed by `Invoke-IdeBuild.ps1` (errors and warnings with file and line).
- Fix the first compiler error only, then build again; later errors are usually follow-ups.
- Check that the output file's timestamp changed before reporting a successful build of a program.

## Limits

- Compiler messages are read by selecting all and copying in the IDE message view and reading the clipboard. IDE instances take turns through the mutex `Local\BadgerPilot.Clipboard`, and the previous content is put back in all formats (text, images, file lists). `build.result` holds `messages`, `errors`, `warnings`, `hints` per project; `build.diag` notes how many lines were read. Set `BADGERPILOT_DIAG=1` in the IDE environment for a full dump of the message window structure.
- `-Config` and `-Platform` change the active configuration of the project in the IDE and leave it set after the build.
- The plugin runs the build in the IDE main thread; the IDE is unresponsive while it builds.
- To update the package, close all IDEs and run `tools\Update-Plugin.ps1`.
