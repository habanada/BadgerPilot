{
  SPDX-FileCopyrightText: 2026 Selahattin Erkoc
  SPDX-License-Identifier: MIT
}
unit BadgerPilot.Mcp;

// Model Context Protocol server on standard input and output. Every tool forwards one command to the pipe
// of a running IDE.

interface

procedure RunMcpServer;

implementation

uses
  System.SysUtils, System.Classes, System.JSON, System.IOUtils, System.Generics.Collections, Winapi.Windows, BadgerPilot.Config;

type
  TTool = record
    Name: string;
    Command: string;
    // name:type pairs, type s, i, b or o; a trailing ! marks a required parameter.
    Params: string;
    Description: string;
  end;

  TIde = record
    Pid: Integer;
    Pipe: string;
    Info: string;
  end;

const
  Tools: array[0..56] of TTool = (
    (Name: 'config_reload'; Command: 'config.reload'; Params: '';
      Description: 'Read config.json and the language files again'),
    (Name: 'ide_list'; Command: ''; Params: ''; Description: 'Running Delphi IDEs with their project groups'),
    (Name: 'ide_status'; Command: 'status'; Params: ''; Description: 'IDE info, open dialogs, debugger state'),
    (Name: 'project_open'; Command: 'open'; Params: 'project:s!,add:b';
      Description: 'Open a .dproj or .groupproj; add keeps the open group'),
    (Name: 'build'; Command: 'build'; Params: 'project:s,config:s,platform:s,mode:s';
      Description: 'Compile in the IDE and wait; mode build or make; returns structured diagnostics'),
    (Name: 'job_wait'; Command: 'job.wait'; Params: 'job:s!'; Description: 'Wait for a build that is still running'),
    (Name: 'app_run'; Command: 'app.run'; Params: 'project:s,args:s,workDir:s,runTimeoutMs:i';
      Description: 'Run the built program without debugger: exit code, output, debug output, leaks, message boxes'),
    (Name: 'test_run'; Command: 'test.run'; Params: 'project:s,args:s,workDir:s,runTimeoutMs:i';
      Description: 'Run a built DUnitX console project and return counts and failed tests'),
    (Name: 'project_info'; Command: 'project.info'; Params: 'project:s';
      Description: 'Files, platforms, configurations, target and main options'),
    (Name: 'project_add_file'; Command: 'project.add_file'; Params: 'project:s,file:s!';
      Description: 'Add an existing unit to the project'),
    (Name: 'project_remove_file'; Command: 'project.remove_file'; Params: 'project:s,file:s!';
      Description: 'Remove a file from the project'),
    (Name: 'project_option_get'; Command: 'project.option.get'; Params: 'project:s,name:s!,config:s';
      Description: 'Read a build option such as DCC_Define or DCC_UnitSearchPath'),
    (Name: 'project_option_set'; Command: 'project.option.set'; Params: 'project:s,name:s!,value:s!,config:s';
      Description: 'Set a build option; config base or a configuration name; save with project_save'),
    (Name: 'project_save'; Command: 'project.save'; Params: 'project:s'; Description: 'Save the project files'),
    (Name: 'editor_list'; Command: 'editor.list'; Params: ''; Description: 'Open files and their state'),
    (Name: 'editor_active'; Command: 'editor.active'; Params: ''; Description: 'Active file and cursor'),
    (Name: 'editor_selection'; Command: 'editor.selection'; Params: ''; Description: 'Selected text'),
    (Name: 'editor_read'; Command: 'editor.read'; Params: 'file:s!,from:i,to:i';
      Description: 'Editor content and bufferHash'),
    (Name: 'editor_write'; Command: 'editor.write'; Params: 'file:s!,text:s!,expectedHash:s!';
      Description: 'Replace the editor buffer; undoable, not saved'),
    (Name: 'editor_open'; Command: 'editor.open'; Params: 'file:s!'; Description: 'Open a file'),
    (Name: 'editor_goto'; Command: 'editor.goto'; Params: 'file:s!,line:i!,column:i'; Description: 'Move the cursor'),
    (Name: 'editor_select'; Command: 'editor.select'; Params: 'file:s!,line:i!,column:i,toLine:i,toColumn:i';
      Description: 'Select a text range'),
    (Name: 'editor_save'; Command: 'editor.save'; Params: 'file:s!,overwrite:b';
      Description: 'Save one file; refuses to overwrite a newer file'),
    (Name: 'editor_save_all'; Command: 'editor.save_all'; Params: ''; Description: 'Save all modified files'),
    (Name: 'editor_reload'; Command: 'editor.reload'; Params: 'file:s!,discard:b';
      Description: 'Reload from disk; refuses to drop unsaved changes'),
    (Name: 'editor_reload_all'; Command: 'editor.reload_all'; Params: ''; Description: 'Reload all changed files'),
    (Name: 'editor_close'; Command: 'editor.close'; Params: 'file:s!,discard:b'; Description: 'Close a file'),
    (Name: 'editor_modified'; Command: 'editor.modified'; Params: ''; Description: 'Files with unsaved changes'),
    (Name: 'editor_conflicts'; Command: 'editor.conflicts'; Params: ''; Description: 'Files changed on both sides'),
    (Name: 'editor_sync'; Command: 'editor.sync'; Params: ''; Description: 'Reload unmodified changed files'),
    (Name: 'prompt_list'; Command: 'prompt.list'; Params: ''; Description: 'Open IDE dialogs'),
    (Name: 'prompt_respond'; Command: 'prompt.respond'; Params: 'dialog:s!,answer:s,button:s';
      Description: 'Answer an IDE dialog with an existing button'),
    (Name: 'prompt_history'; Command: 'prompt.history'; Params: 'max:i'; Description: 'Closed dialogs and answers'),
    (Name: 'prompt_policy_get'; Command: 'prompt.policy.get'; Params: 'scope:s,project:s';
      Description: 'Dialog answer policy'),
    (Name: 'prompt_policy_set'; Command: 'prompt.policy.set'; Params: 'scope:s!,project:s,policy:o!';
      Description: 'Set the dialog answer policy of scope session, ide or project'),
    (Name: 'debug_start'; Command: 'debug.start'; Params: 'project:s,args:s';
      Description: 'Compile and run under the debugger'),
    (Name: 'debug_state'; Command: 'debug.state'; Params: '';
      Description: 'State, position, exception and exit code'),
    (Name: 'debug_wait'; Command: 'debug.wait'; Params: 'since:i'; Description: 'Wait for the next state change'),
    (Name: 'debug_continue'; Command: 'debug.continue'; Params: ''; Description: 'Continue'),
    (Name: 'debug_pause'; Command: 'debug.pause'; Params: ''; Description: 'Pause'),
    (Name: 'debug_stop'; Command: 'debug.stop'; Params: ''; Description: 'Terminate the debugged program'),
    (Name: 'debug_step_over'; Command: 'debug.step_over'; Params: ''; Description: 'Step over'),
    (Name: 'debug_step_into'; Command: 'debug.step_into'; Params: ''; Description: 'Step into'),
    (Name: 'debug_step_out'; Command: 'debug.step_out'; Params: ''; Description: 'Step out'),
    (Name: 'debug_stack'; Command: 'debug.stack'; Params: 'max:i,thread:i';
      Description: 'Call stack of the current thread, or of the thread id given'),
    (Name: 'debug_locals'; Command: 'debug.locals'; Params: '';
      Description: 'Parameters and local variables of the routine at the stop position, with values'),
    (Name: 'debug_report'; Command: 'debug.report'; Params: 'max:i,context:i';
      Description: 'Report of a stopped program: exception, stacks with source, variables, watches; text is Markdown'),
    (Name: 'debug_watch_add'; Command: 'debug.watch.add'; Params: 'expression:s!';
      Description: 'Watch an expression; values are returned while stopped'),
    (Name: 'debug_watch_remove'; Command: 'debug.watch.remove'; Params: 'expression:s,all:b';
      Description: 'Remove one watch or all'),
    (Name: 'debug_watch_list'; Command: 'debug.watch.list'; Params: ''; Description: 'Watches and their values'),
    (Name: 'debug_record_start'; Command: 'debug.record.start'; Params: 'locals:b';
      Description: 'Record every stop: position, watches, optionally locals, and what changed'),
    (Name: 'debug_record_stop'; Command: 'debug.record.stop'; Params: '';
      Description: 'End the recording and return it'),
    (Name: 'debug_record_get'; Command: 'debug.record.get'; Params: ''; Description: 'The recorded stops'),
    (Name: 'debug_evaluate'; Command: 'debug.evaluate'; Params: 'expression:s!,sideEffects:b';
      Description: 'Evaluate an expression while stopped'),
    (Name: 'debug_break_add'; Command: 'debug.break.add'; Params: 'file:s!,line:i!,condition:s,passCount:i';
      Description: 'Add a source breakpoint'),
    (Name: 'debug_break_remove'; Command: 'debug.break.remove'; Params: 'file:s,line:i,all:b';
      Description: 'Remove breakpoints'),
    (Name: 'debug_break_list'; Command: 'debug.break.list'; Params: ''; Description: 'List breakpoints'));

procedure WriteMessage(const AMessage: TJSONObject);
var
  Bytes: TBytes;
  Written: DWORD;
begin
  Bytes := TEncoding.UTF8.GetBytes(AMessage.ToJSON + #10);
  WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), Bytes[0], Length(Bytes), Written, nil);
end;

function ReadLineFrom(AHandle: THandle; APending: TMemoryStream; out ALine: string): Boolean;
var
  Chunk: array[0..4095] of Byte;
  Got: DWORD;
  Data: PByte;
  Bytes: TBytes;
  I, Rest: NativeInt;
begin
  ALine := '';
  repeat
    Data := APending.Memory;
    for I := 0 to APending.Size - 1 do
      if Data[I] = 10 then
      begin
        SetLength(Bytes, I);
        if I > 0 then
          Move(Data^, Bytes[0], I);
        Rest := APending.Size - I - 1;
        if Rest > 0 then
          Move(Data[I + 1], Data^, Rest);
        APending.Size := Rest;
        APending.Position := Rest;
        ALine := TEncoding.UTF8.GetString(Bytes).TrimRight;
        Exit(True);
      end;
    Got := 0;
    if not ReadFile(AHandle, Chunk, SizeOf(Chunk), Got, nil) or (Got = 0) then
      Exit(False);
    APending.WriteBuffer(Chunk, Got);
  until False;
end;

function IsRunning(APid: Integer): Boolean;
var
  Process: THandle;
begin
  Process := OpenProcess(SYNCHRONIZE, False, APid);
  Result := (Process <> 0) and (WaitForSingleObject(Process, 0) = WAIT_TIMEOUT);
  if Process <> 0 then
    CloseHandle(Process);
end;

function RunningIdes: TArray<TIde>;
var
  Folder, InfoFile: string;
  Ide: TIde;
  Value: TJSONValue;
begin
  Result := nil;
  if not TDirectory.Exists(TPath.Combine(ExchangeDir, 'ides')) then
    Exit;
  for Folder in TDirectory.GetDirectories(TPath.Combine(ExchangeDir, 'ides')) do
  begin
    Ide.Pid := StrToIntDef(ExtractFileName(Folder), 0);
    InfoFile := TPath.Combine(Folder, 'info.json');
    if (Ide.Pid = 0) or not IsRunning(Ide.Pid) or not TFile.Exists(InfoFile) then
      Continue;
    try
      Ide.Info := TFile.ReadAllText(InfoFile, TEncoding.UTF8).Trim([#$FEFF, ' ', #13, #10]);
    except
      on EInOutError do
        Continue;
    end;
    Value := TJSONObject.ParseJSONValue(Ide.Info);
    try
      if (Value = nil) or not Value.TryGetValue<string>('pipe', Ide.Pipe) then
        Continue;
    finally
      Value.Free;
    end;
    Result := Result + [Ide];
  end;
end;

function HasProject(const AIde: TIde; const AProject: string): Boolean;
var
  Value, Item: TJSONValue;
  List: TJSONArray;
  Group: string;
begin
  Result := False;
  Value := TJSONObject.ParseJSONValue(AIde.Info);
  try
    if Value = nil then
      Exit;
    if Value.TryGetValue<string>('group', Group) and SameText(Group, AProject) then
      Exit(True);
    if Value.TryGetValue<TJSONArray>('projects', List) then
      for Item in List do
        if SameText(Item.Value, AProject) then
          Exit(True);
  finally
    Value.Free;
  end;
end;

function SelectIde(const AArguments: TJSONObject): TIde;
var
  Ides: TArray<TIde>;
  Ide: TIde;
  Wanted: Integer;
  Project, Listed: string;
begin
  Ides := RunningIdes;
  if Length(Ides) = 0 then
    raise Exception.Create('no Delphi IDE with the BadgerPilot package is running');
  if AArguments.TryGetValue<Integer>('idePid', Wanted) then
  begin
    for Ide in Ides do
      if Ide.Pid = Wanted then
        Exit(Ide);
    raise Exception.CreateFmt('no IDE with process id %d', [Wanted]);
  end;
  if AArguments.TryGetValue<string>('project', Project) then
    for Ide in Ides do
      if HasProject(Ide, Project) then
        Exit(Ide);
  if Length(Ides) = 1 then
    Exit(Ides[0]);
  Listed := '';
  for Ide in Ides do
    Listed := Listed + ' ' + IntToStr(Ide.Pid);
  raise Exception.Create('several IDEs are running, pass idePid:' + Listed);
end;

// Returns the answer line of the IDE; the caller owns the object.
function CallIde(const AIde: TIde; const ACommand: string; const AParams: TJSONObject): TJSONObject;
var
  Pipe: THandle;
  Request: TJSONObject;
  Bytes: TBytes;
  Written: DWORD;
  Pending: TMemoryStream;
  Line: string;
  Value: TJSONValue;
  Tries: Integer;
begin
  Tries := 0;
  repeat
    Pipe := CreateFile(PChar(AIde.Pipe), GENERIC_READ or GENERIC_WRITE, 0, nil, OPEN_EXISTING, 0, 0);
    if Pipe <> INVALID_HANDLE_VALUE then
      Break;
    Inc(Tries);
    if Tries > 50 then
      raise Exception.Create('the pipe of the IDE cannot be opened: ' + SysErrorMessage(GetLastError));
    Sleep(100);
  until False;
  Pending := TMemoryStream.Create;
  Request := TJSONObject.Create;
  try
    Request.AddPair('id', TJSONNumber.Create(1));
    Request.AddPair('command', ACommand);
    Request.AddPair('params', AParams.Clone as TJSONObject);
    Bytes := TEncoding.UTF8.GetBytes(Request.ToJSON + #10);
    if not WriteFile(Pipe, Bytes[0], Length(Bytes), Written, nil) or not ReadLineFrom(Pipe, Pending, Line) then
      raise Exception.Create('no answer from the IDE');
    Value := TJSONObject.ParseJSONValue(Line);
    if not (Value is TJSONObject) then
    begin
      Value.Free;
      raise Exception.Create('the answer of the IDE is not JSON');
    end;
    Result := TJSONObject(Value);
  finally
    Request.Free;
    Pending.Free;
    CloseHandle(Pipe);
  end;
end;

function StartScript(const AName: string): THandle;
var
  Script, CommandLine: string;
  Startup: TStartupInfo;
  Info: TProcessInformation;
begin
  Result := 0;
  Script := TPath.GetFullPath(TPath.Combine(ExtractFilePath(ParamStr(0)), AName));
  if not TFile.Exists(Script) then
    Exit;
  CommandLine := 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "' + Script + '" -Watch';
  UniqueString(CommandLine);
  FillChar(Startup, SizeOf(Startup), 0);
  Startup.cb := SizeOf(Startup);
  if CreateProcess(nil, PChar(CommandLine), nil, nil, False, CREATE_NO_WINDOW, nil, nil, Startup, Info) then
  begin
    CloseHandle(Info.hThread);
    Result := Info.hProcess;
  end;
end;

procedure StopScript(AProcess: THandle);
begin
  if AProcess = 0 then
    Exit;
  TerminateProcess(AProcess, 0);
  CloseHandle(AProcess);
end;

// The result window of a failed build opens with the end of the job; the closer needs a moment for it.
procedure AwaitDialogCloser(const AIde: TIde);
var
  None, Answer: TJSONObject;
  List: TJSONArray;
  Item: TJSONValue;
  Kind: string;
  Pending: Boolean;
  Attempt: Integer;
begin
  None := TJSONObject.Create;
  try
    for Attempt := 1 to 40 do
    begin
      Pending := False;
      Answer := CallIde(AIde, 'prompt.list', None);
      try
        if Answer.TryGetValue<TJSONArray>('result', List) then
          for Item in List do
            if Item.TryGetValue<string>('class', Kind) and (Kind = 'TProgressForm') then
              Pending := True;
      finally
        Answer.Free;
      end;
      if not Pending then
        Exit;
      Sleep(250);
    end;
  finally
    None.Free;
  end;
end;

// Starts a build or open job and waits for it. A dialog that stays open is handed to the caller.
function RunJob(const AIde: TIde; const ACommand: string; const AParams: TJSONObject): TJSONObject;
var
  Closer, Helper: THandle;
  Wait, Answer: TJSONObject;
  Job: string;
  Done: Boolean;
  Dialogs: TJSONArray;
  Blocked: Integer;
begin
  // The compile result window is closed by tools\, an optional local script runs beside it.
  Closer := StartScript('..\..\tools\Close-IdeWindow.ps1');
  Helper := StartScript('..\..\_dev\job-helper.ps1');
  Wait := TJSONObject.Create;
  try
    if ACommand = 'job.wait' then
      Job := AParams.GetValue<string>('job')
    else
    begin
      Answer := CallIde(AIde, ACommand, AParams);
      if not Answer.TryGetValue<string>('result.job', Job) then
        Exit(Answer);
      Answer.Free;
    end;
    Wait.AddPair('job', Job);
    Wait.AddPair('timeoutMs', TJSONNumber.Create(5000));
    Blocked := 0;
    repeat
      Result := CallIde(AIde, 'job.wait', Wait);
      if not Result.TryGetValue<Boolean>('result.done', Done) or Done then
      begin
        if Closer <> 0 then
          AwaitDialogCloser(AIde);
        Exit;
      end;
      if Result.TryGetValue<TJSONArray>('result.dialogs', Dialogs) and (Dialogs.Count > 0) then
        Inc(Blocked)
      else
        Blocked := 0;
      if Blocked >= 8 then
        Exit;
      Result.Free;
      Sleep(500);
    until False;
  finally
    Wait.Free;
    StopScript(Closer);
    StopScript(Helper);
  end;
end;

function TextContent(const AText: string; AIsError: Boolean): TJSONObject;
var
  Content: TJSONArray;
  Item: TJSONObject;
begin
  Result := TJSONObject.Create;
  Content := TJSONArray.Create;
  Result.AddPair('content', Content);
  Item := TJSONObject.Create;
  Content.AddElement(Item);
  Item.AddPair('type', 'text');
  Item.AddPair('text', AText);
  Result.AddPair('isError', TJSONBool.Create(AIsError));
end;

function CallTool(const AName: string; const AArguments: TJSONObject): TJSONObject;
var
  Tool: TTool;
  Ide: TIde;
  Ides: TJSONArray;
  Params, Answer: TJSONObject;
  Ok: Boolean;
  Part: TJSONValue;
  Spec, Name: string;
begin
  for Tool in Tools do
  begin
    if Tool.Name <> AName then
      Continue;
    try
      if Tool.Command = '' then
      begin
        Ides := TJSONArray.Create;
        try
          for Ide in RunningIdes do
            Ides.AddElement(TJSONObject.ParseJSONValue(Ide.Info));
          Exit(TextContent(Ides.ToJSON, False));
        finally
          Ides.Free;
        end;
      end;
      for Spec in Tool.Params.Split([',']) do
        if Spec.EndsWith('!') then
        begin
          Name := Spec.Substring(0, Spec.IndexOf(':'));
          if AArguments.GetValue(Name) = nil then
            raise Exception.Create('parameter "' + Name + '" is required');
        end;
      Ide := SelectIde(AArguments);
      Params := AArguments.Clone as TJSONObject;
      try
        Params.RemovePair('idePid').Free;
        if (Tool.Command = 'build') or (Tool.Command = 'open') or (Tool.Command = 'job.wait') then
          Answer := RunJob(Ide, Tool.Command, Params)
        else
          Answer := CallIde(Ide, Tool.Command, Params);
      finally
        Params.Free;
      end;
      try
        if not Answer.TryGetValue<Boolean>('ok', Ok) then
          Ok := False;
        Part := Answer.GetValue('result');
        if not Ok then
          Part := Answer.GetValue('error');
        if Part = nil then
          Part := Answer;
        Exit(TextContent(Part.ToJSON, not Ok));
      finally
        Answer.Free;
      end;
    except
      on E: Exception do
        Exit(TextContent(E.Message, True));
    end;
  end;
  Result := TextContent('unknown tool: ' + AName, True);
end;

function ToolList: TJSONObject;
var
  Tool: TTool;
  List, Required: TJSONArray;
  Item, Schema, Properties, Property_: TJSONObject;
  Spec, Name, Kind: string;
begin
  Result := TJSONObject.Create;
  List := TJSONArray.Create;
  Result.AddPair('tools', List);
  for Tool in Tools do
  begin
    Item := TJSONObject.Create;
    List.AddElement(Item);
    Item.AddPair('name', Tool.Name);
    Item.AddPair('description', Tool.Description);
    Schema := TJSONObject.Create;
    Item.AddPair('inputSchema', Schema);
    Schema.AddPair('type', 'object');
    Properties := TJSONObject.Create;
    Schema.AddPair('properties', Properties);
    Required := TJSONArray.Create;
    Schema.AddPair('required', Required);
    for Spec in Tool.Params.Split([',']) do
    begin
      if Spec = '' then
        Continue;
      Name := Spec.Substring(0, Spec.IndexOf(':'));
      Kind := Spec.Substring(Spec.IndexOf(':') + 1);
      if Kind.EndsWith('!') then
        Required.Add(Name);
      Property_ := TJSONObject.Create;
      Properties.AddPair(Name, Property_);
      case Kind[1] of
        'i': Property_.AddPair('type', 'integer');
        'b': Property_.AddPair('type', 'boolean');
        'o': Property_.AddPair('type', 'object');
      else
        Property_.AddPair('type', 'string');
      end;
    end;
    if Tool.Command <> '' then
    begin
      Property_ := TJSONObject.Create;
      Properties.AddPair('idePid', Property_);
      Property_.AddPair('type', 'integer');
      Property_.AddPair('description', 'IDE process id, needed only when several IDEs run');
    end;
  end;
end;

procedure Handle(const ARequest: TJSONObject);
var
  Method, Name, Version: string;
  Id: TJSONValue;
  Reply, Body, Capabilities, Server, Error: TJSONObject;
  Params, Arguments, Empty: TJSONObject;
begin
  Id := ARequest.GetValue('id');
  // Notifications have no id and get no answer.
  if (Id = nil) or not ARequest.TryGetValue<string>('method', Method) then
    Exit;
  if not ARequest.TryGetValue<TJSONObject>('params', Params) then
    Params := nil;
  Body := nil;
  Error := nil;
  Empty := TJSONObject.Create;
  Reply := TJSONObject.Create;
  try
    if Method = 'initialize' then
    begin
      if (Params = nil) or not Params.TryGetValue<string>('protocolVersion', Version) then
        Version := '2025-06-18';
      Body := TJSONObject.Create;
      Body.AddPair('protocolVersion', Version);
      Capabilities := TJSONObject.Create;
      Body.AddPair('capabilities', Capabilities);
      Capabilities.AddPair('tools', TJSONObject.Create);
      Server := TJSONObject.Create;
      Body.AddPair('serverInfo', Server);
      Server.AddPair('name', 'badgerpilot');
      Server.AddPair('version', '1.0');
    end
    else if Method = 'ping' then
      Body := TJSONObject.Create
    else if Method = 'tools/list' then
      Body := ToolList
    else if (Method = 'tools/call') and (Params <> nil) and Params.TryGetValue<string>('name', Name) then
    begin
      if not Params.TryGetValue<TJSONObject>('arguments', Arguments) then
        Arguments := Empty;
      Body := CallTool(Name, Arguments);
    end
    else
    begin
      Error := TJSONObject.Create;
      Error.AddPair('code', TJSONNumber.Create(-32601));
      Error.AddPair('message', 'unsupported method: ' + Method);
    end;
    Reply.AddPair('jsonrpc', '2.0');
    Reply.AddPair('id', Id.Clone as TJSONValue);
    if Error <> nil then
      Reply.AddPair('error', Error)
    else
      Reply.AddPair('result', Body);
    WriteMessage(Reply);
  finally
    Reply.Free;
    Empty.Free;
  end;
end;

procedure RunMcpServer;
var
  Pending: TMemoryStream;
  Line: string;
  Value: TJSONValue;
begin
  Pending := TMemoryStream.Create;
  try
    while ReadLineFrom(GetStdHandle(STD_INPUT_HANDLE), Pending, Line) do
    begin
      if Line = '' then
        Continue;
      Value := TJSONObject.ParseJSONValue(Line);
      try
        if Value is TJSONObject then
          Handle(TJSONObject(Value));
      finally
        Value.Free;
      end;
    end;
  finally
    Pending.Free;
  end;
end;

end.
