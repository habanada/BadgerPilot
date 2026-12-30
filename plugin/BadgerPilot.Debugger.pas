{
  SPDX-FileCopyrightText: 2026 Selahattin Erkoc
  SPDX-License-Identifier: MIT
}
unit BadgerPilot.Debugger;

interface

uses
  System.SysUtils, System.Classes, System.JSON, System.SyncObjs, System.Generics.Collections,
  System.Actions, Winapi.Windows, ToolsAPI;

type
  TDebugController = class
  private
    FLock: TCriticalSection;
    FState: string;
    FSequence: Integer;
    FFile: string;
    FLine: Integer;
    FExe: string;
    FHandle: THandle;
    FExitCode: Integer;
    FHasExitCode: Boolean;
    FExceptionClass: string;
    FExceptionMessage: string;
    FWatches: TStringList;
    FTrace: TJSONArray;
    FPrevious: TDictionary<string, string>;
    FRecording: Boolean;
    FRecordLocals: Boolean;
    FTruncated: Boolean;
    FStopSeen: Boolean;
    FCapturing: Boolean;
    function ThreadsJson(const AProcess: IOTAProcess): TJSONArray;
    function FindThread(const AProcess: IOTAProcess; AId: Integer): IOTAThread;
    function LocalsJson(const AThread: IOTAThread): TJSONObject;
    function WatchesJson(const AThread: IOTAThread): TJSONArray;
    procedure ChangeWatches(const ACommand: string; const AParams: TJSONObject);
    procedure StartRecording(const AParams: TJSONObject);
    function RecordJson: TJSONObject;
    procedure Capture(const AThread: IOTAThread);
    function Report(const AThread: IOTAThread; const AParams: TJSONObject): TJSONValue;
    procedure Watch(const AProcess: IOTAProcess);
    procedure Collect;
    procedure ClearRun;
    function Services: IOTADebuggerServices;
    function Process: IOTAProcess;
    function RequireStopped: IOTAThread;
    function FindProject(const AProject: string): IOTAProject;
    function RunAction: TContainedAction;
    function Start(const AParams: TJSONObject): TJSONValue;
    function StackJson(const AThread: IOTAThread; AMax: Integer): TJSONArray;
    function Evaluate(const AThread: IOTAThread; const AExpression: string; ASideEffects: Boolean): TJSONObject;
    function BreakpointJson(const ABreakpoint: IOTASourceBreakpoint): TJSONObject;
    function AddBreakpoint(const AParams: TJSONObject): TJSONValue;
    function RemoveBreakpoints(const AParams: TJSONObject): TJSONValue;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Refresh;
    function Snapshot: TJSONObject;
    function Sequence: Integer;
    procedure NoteException(const AText: string);
    function IsStopped: Boolean;
    function Handle(const ACommand: string; const AParams: TJSONObject): TJSONValue;
  end;

var
  Debugger: TDebugController;

implementation

uses
  System.Variants, System.RegularExpressions, System.IOUtils, Vcl.ActnList, BadgerPilot.Common, BadgerPilot.Config,
  BadgerPilot.Editor, BadgerPilot.Locals, BadgerPilot.Report;

const
  // PROCESS_QUERY_LIMITED_INFORMATION is not declared by Winapi.Windows.
  QueryLimitedInformation = $1000;
  MaxTraceEntries = 1000;
  MaxReportThreads = 20;

type
  TEvalNotifier = class(TNotifierObject, IOTAThreadNotifier, IOTAThreadNotifier160)
  private
    procedure Complete(const AResult: string; ACode: Integer);
  public
    Done: Boolean;
    Text: string;
    Code: Integer;
    procedure ThreadNotify(Reason: TOTANotifyReason);
    procedure EvaluateComplete(const ExprStr, ResultStr: string; CanModify: Boolean;
      ResultAddress, ResultSize: LongWord; ReturnCode: Integer); overload;
    procedure EvaluateComplete(const ExprStr, ResultStr: string; CanModify: Boolean;
      ResultAddress: TOTAAddress; ResultSize: LongWord; ReturnCode: Integer); overload;
    procedure ModifyComplete(const ExprStr, ResultStr: string; ReturnCode: Integer);
  end;

procedure TEvalNotifier.Complete(const AResult: string; ACode: Integer);
begin
  Text := AResult;
  Code := ACode;
  Done := True;
end;

procedure TEvalNotifier.ThreadNotify(Reason: TOTANotifyReason);
begin
end;

procedure TEvalNotifier.EvaluateComplete(const ExprStr, ResultStr: string; CanModify: Boolean;
  ResultAddress, ResultSize: LongWord; ReturnCode: Integer);
begin
  Complete(ResultStr, ReturnCode);
end;

procedure TEvalNotifier.EvaluateComplete(const ExprStr, ResultStr: string; CanModify: Boolean;
  ResultAddress: TOTAAddress; ResultSize: LongWord; ReturnCode: Integer);
begin
  Complete(ResultStr, ReturnCode);
end;

procedure TEvalNotifier.ModifyComplete(const ExprStr, ResultStr: string; ReturnCode: Integer);
begin
end;

function ProcessStateName(AState: TOTAProcessState): string;
begin
  case AState of
    psNothing: Result := 'starting';
    psRunning: Result := 'running';
    psStopping: Result := 'stopping';
    psStopped: Result := 'stopped';
    psFault: Result := 'fault';
    psResFault: Result := 'fault';
    psTerminated: Result := 'terminated';
    psException: Result := 'exception';
  else
    Result := 'none';
  end;
end;

constructor TDebugController.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FState := 'none';
  FWatches := TStringList.Create;
  FTrace := TJSONArray.Create;
  FPrevious := TDictionary<string, string>.Create;
end;

destructor TDebugController.Destroy;
begin
  if FHandle <> 0 then
    CloseHandle(FHandle);
  FPrevious.Free;
  FTrace.Free;
  FWatches.Free;
  FLock.Free;
  inherited;
end;

// A handle of the debugged program keeps its exit code readable after the debugger dropped the process.
procedure TDebugController.Watch(const AProcess: IOTAProcess);
var
  Id: DWORD;
begin
  if (FHandle <> 0) or (AProcess = nil) then
    Exit;
  try
    Id := AProcess.OSProcessId;
  except
    // Raised while the debugger is still setting the process up; the next poll asks again.
    on Exception do
      Exit;
  end;
  if Id <> 0 then
    FHandle := OpenProcess(QueryLimitedInformation, False, Id);
end;

procedure TDebugController.Collect;
var
  Code: DWORD;
begin
  if (FHandle = 0) or not GetExitCodeProcess(FHandle, Code) or (Code = STILL_ACTIVE) then
    Exit;
  FLock.Enter;
  try
    FExitCode := Integer(Code);
    FHasExitCode := True;
    Inc(FSequence);
  finally
    FLock.Leave;
  end;
  CloseHandle(FHandle);
  FHandle := 0;
end;

procedure TDebugController.ClearRun;
begin
  if FHandle <> 0 then
    CloseHandle(FHandle);
  FHandle := 0;
  FStopSeen := False;
  FLock.Enter;
  try
    FHasExitCode := False;
    FExceptionClass := '';
    FExceptionMessage := '';
  finally
    FLock.Leave;
  end;
end;

// Reads class and message from the text of the exception notification of the IDE.
procedure TDebugController.NoteException(const AText: string);
var
  Found: TMatch;
  Pattern: string;
begin
  Found := Default(TMatch);
  for Pattern in Words('patterns', 'debugger_exception') do
  begin
    Found := TRegEx.Match(AText, Pattern, [roSingleLine, roIgnoreCase]);
    if Found.Success then
      Break;
  end;
  FLock.Enter;
  try
    if Found.Success then
    begin
      FExceptionClass := Found.Groups[1].Value;
      FExceptionMessage := Found.Groups[2].Value;
    end
    else
    begin
      FExceptionClass := '';
      FExceptionMessage := AText;
    end;
    Inc(FSequence);
  finally
    FLock.Leave;
  end;
end;

function TDebugController.Services: IOTADebuggerServices;
begin
  if not Supports(BorlandIDEServices, IOTADebuggerServices, Result) then
    raise EBridgeError.Create('unsupported', 'the IDE offers no debugger services');
end;

function TDebugController.Process: IOTAProcess;
var
  Debug: IOTADebuggerServices;
begin
  Debug := Services;
  Result := Debug.CurrentProcess;
  if (Result = nil) and (Debug.ProcessCount > 0) then
    Result := Debug.Processes[0];
end;

procedure TDebugController.Refresh;
var
  Current: IOTAProcess;
  Thread: IOTAThread;
  State, FileName: string;
  Line: Integer;
begin
  // An evaluation processes debug events, which can lead back here.
  if FCapturing then
    Exit;
  State := 'none';
  FileName := '';
  Line := 0;
  Thread := nil;
  Current := Process;
  Watch(Current);
  Collect;
  if Current <> nil then
  begin
    State := ProcessStateName(Current.ProcessState);
    if (State = 'stopped') or (State = 'fault') or (State = 'exception') then
    begin
      Thread := Current.CurrentThread;
      if (Thread <> nil) and (Thread.State = tsStopped) then
      begin
        FileName := Thread.CurrentFile;
        Line := Thread.CurrentLine;
      end;
    end;
  end;
  // A stop is recorded before it is published, so a client that sees it finds the entry.
  if ((State = 'stopped') or (State = 'fault') or (State = 'exception')) and (Thread <> nil) and
    (Thread.State = tsStopped) then
  begin
    if not FStopSeen then
    begin
      FStopSeen := True;
      if FRecording then
        Capture(Thread);
    end;
  end
  else
    FStopSeen := False;
  FLock.Enter;
  try
    if (State <> FState) or (FileName <> FFile) or (Line <> FLine) then
    begin
      FState := State;
      FFile := FileName;
      FLine := Line;
      Inc(FSequence);
    end;
  finally
    FLock.Leave;
  end;
end;

function TDebugController.Snapshot: TJSONObject;
begin
  Result := TJSONObject.Create;
  FLock.Enter;
  try
    Result.AddPair('state', FState);
    Result.AddPair('sequence', TJSONNumber.Create(FSequence));
    if FFile <> '' then
    begin
      Result.AddPair('file', FFile);
      Result.AddPair('line', TJSONNumber.Create(FLine));
    end;
    if FExe <> '' then
      Result.AddPair('exe', FExe);
    if FHasExitCode then
      Result.AddPair('exitCode', TJSONNumber.Create(FExitCode));
    if FExceptionMessage <> '' then
    begin
      var Raised := TJSONObject.Create;
      Raised.AddPair('class', FExceptionClass);
      Raised.AddPair('message', FExceptionMessage);
      Result.AddPair('exception', Raised);
    end;
  finally
    FLock.Leave;
  end;
end;

function TDebugController.Sequence: Integer;
begin
  FLock.Enter;
  try
    Result := FSequence;
  finally
    FLock.Leave;
  end;
end;

function TDebugController.IsStopped: Boolean;
begin
  FLock.Enter;
  try
    Result := (FState = 'stopped') or (FState = 'fault') or (FState = 'exception') or
      (FState = 'none') or (FState = 'terminated');
  finally
    FLock.Leave;
  end;
end;

function TDebugController.RequireStopped: IOTAThread;
var
  Current: IOTAProcess;
begin
  Current := Process;
  if Current = nil then
    raise EBridgeError.Create('no_process', 'no process is being debugged');
  Result := Current.CurrentThread;
  if (Result = nil) or (Result.State <> tsStopped) then
    raise EBridgeError.Create('not_stopped', 'the process is not stopped');
end;

function TDebugController.FindProject(const AProject: string): IOTAProject;
var
  Modules: IOTAModuleServices;
  Group: IOTAProjectGroup;
  I: Integer;
begin
  Modules := BorlandIDEServices as IOTAModuleServices;
  Result := nil;
  if AProject = '' then
    Result := Modules.GetActiveProject
  else
  begin
    Group := Modules.MainProjectGroup;
    if Group <> nil then
      for I := 0 to Group.ProjectCount - 1 do
        if SameFile(Group.Projects[I].FileName, AProject) then
        begin
          Result := Group.Projects[I];
          Group.ActiveProject := Result;
        end;
  end;
  if (Result = nil) or (Result.ProjectOptions = nil) then
    raise EBridgeError.Create('not_found', 'project not open: ' + AProject);
end;

function TDebugController.RunAction: TContainedAction;
var
  Actions: TCustomActionList;
  I: Integer;
begin
  Actions := (BorlandIDEServices as INTAServices).ActionList;
  for I := 0 to Actions.ActionCount - 1 do
    if SameText(Actions.Actions[I].Name, 'RunRunCommand') then
      Exit(Actions.Actions[I]);
  raise EBridgeError.Create('unsupported', 'the IDE has no action RunRunCommand');
end;

function TDebugController.Start(const AParams: TJSONObject): TJSONValue;
const
  RunParams = 'Debugger_RunParams';
var
  Project: IOTAProject;
  Args, Previous: string;
  Conflicts, Reloaded: TJSONArray;
  Clean: Boolean;
  Tries: Integer;
begin
  if Services.ProcessCount > 0 then
    raise EBridgeError.Create('busy', 'a process is already being debugged');
  Project := FindProject(ParamStrOf(AParams, 'project'));
  Clean := Editors.Sync(Conflicts, Reloaded);
  Conflicts.Free;
  Reloaded.Free;
  if not Clean then
    raise EBridgeError.Create('conflict', 'editor conflicts (see editor.conflicts)');
  if not Project.ProjectBuilder.BuildProject(cmOTAMake, True, True) then
    raise EBridgeError.Create('build_failed', 'the project does not compile');
  Args := ParamStrOf(AParams, 'args');
  Previous := VarToStr(Project.ProjectOptions.Values[RunParams]);
  FLock.Enter;
  try
    FExe := Project.ProjectOptions.TargetName;
  finally
    FLock.Leave;
  end;
  ClearRun;
  Project.ProjectOptions.Values[RunParams] := Args;
  try
    RunAction.Execute;
    Tries := 0;
    while (Services.ProcessCount = 0) and (Tries < 200) do
    begin
      Services.ProcessDebugEvents;
      Sleep(10);
      Inc(Tries);
    end;
    Watch(Process);
  finally
    Project.ProjectOptions.Values[RunParams] := Previous;
  end;
  if Services.ProcessCount = 0 then
    raise EBridgeError.Create('failed', 'the debugger did not create a process (see prompt.list)');
  Refresh;
  Result := Snapshot;
end;

function TDebugController.StackJson(const AThread: IOTAThread; AMax: Integer): TJSONArray;
var
  I, Count, Tries, Line: Integer;
  State: TOTACallStackState;
  Item: TJSONObject;
  FileName: string;
begin
  Result := TJSONArray.Create;
  Tries := 0;
  State := AThread.StartCallStackAccess;
  while (State = csWait) and (Tries < 100) do
  begin
    Services.ProcessDebugEvents;
    Sleep(20);
    Inc(Tries);
    State := AThread.StartCallStackAccess;
  end;
  if State <> csAccessible then
    Exit;
  try
    Count := AThread.CallCount;
    if Count > AMax then
      Count := AMax;
    // IOTAThread.CallHeaders and GetCallPos are one-based.
    for I := 1 to Count do
    begin
      Item := TJSONObject.Create;
      Item.AddPair('frame', TJSONNumber.Create(I));
      Item.AddPair('call', AThread.CallHeaders[I]);
      FileName := '';
      Line := 0;
      AThread.GetCallPos(I, FileName, Line);
      if FileName <> '' then
      begin
        Item.AddPair('file', FileName);
        Item.AddPair('line', TJSONNumber.Create(Line));
      end;
      Result.AddElement(Item);
    end;
  finally
    AThread.EndCallStackAccess;
  end;
end;

function TDebugController.Evaluate(const AThread: IOTAThread; const AExpression: string;
  ASideEffects: Boolean): TJSONObject;
var
  Buffer: array[0..4095] of Char;
  CanModify: Boolean;
  Address: TOTAAddress;
  Size, Value: LongWord;
  Outcome: TOTAEvaluateResult;
  Effects: TOTAEvalSideEffects;
  Notifier: TEvalNotifier;
  Keep: IOTAThreadNotifier;
  Index, Tries: Integer;
  Text: string;
  Ok: Boolean;
begin
  Effects := eseNone;
  if ASideEffects then
    Effects := eseAll;
  Notifier := TEvalNotifier.Create;
  Keep := Notifier;
  Index := AThread.AddNotifier(Keep);
  try
    Buffer[0] := #0;
    Outcome := AThread.Evaluate(AExpression, Buffer, Length(Buffer), CanModify, Effects, nil,
      Address, Size, Value, '', 0);
    Tries := 0;
    while (Outcome = erBusy) and (Tries < 50) do
    begin
      Services.ProcessDebugEvents;
      Sleep(20);
      Inc(Tries);
      Outcome := AThread.Evaluate(AExpression, Buffer, Length(Buffer), CanModify, Effects, nil,
        Address, Size, Value, '', 0);
    end;
    Text := Buffer;
    Ok := Outcome = erOK;
    if Outcome = erDeferred then
    begin
      Tries := 0;
      while (not Notifier.Done) and (Tries < 500) do
      begin
        Services.ProcessDebugEvents;
        Sleep(10);
        Inc(Tries);
      end;
      Text := Notifier.Text;
      Ok := Notifier.Done and (Notifier.Code = 0);
      if not Notifier.Done then
        Text := 'no result from the debugger';
    end;
  finally
    AThread.RemoveNotifier(Index);
  end;
  Result := TJSONObject.Create;
  Result.AddPair('expression', AExpression);
  Result.AddPair('ok', TJSONBool.Create(Ok));
  Result.AddPair('value', Text);
end;

function TDebugController.BreakpointJson(const ABreakpoint: IOTASourceBreakpoint): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.AddPair('file', ABreakpoint.FileName);
  Result.AddPair('line', TJSONNumber.Create(ABreakpoint.LineNumber));
  Result.AddPair('enabled', TJSONBool.Create(ABreakpoint.Enabled));
  if ABreakpoint.Expression <> '' then
    Result.AddPair('condition', ABreakpoint.Expression);
  if ABreakpoint.PassCount > 0 then
    Result.AddPair('passCount', TJSONNumber.Create(ABreakpoint.PassCount));
end;

function TDebugController.AddBreakpoint(const AParams: TJSONObject): TJSONValue;
var
  FileName: string;
  Line, I: Integer;
  Added: IOTABreakpoint;
  Debug: IOTADebuggerServices;
begin
  FileName := RequireStr(AParams, 'file');
  Line := ParamIntOf(AParams, 'line');
  if Line < 1 then
    raise EBridgeError.Create('bad_request', 'parameter "line" is required');
  Debug := Services;
  Added := nil;
  for I := 0 to Debug.SourceBkptCount - 1 do
    if (Debug.SourceBkpts[I].LineNumber = Line) and SameFile(Debug.SourceBkpts[I].FileName, FileName) then
      Added := Debug.SourceBkpts[I];
  if Added = nil then
    Added := Debug.NewSourceBreakpoint(FileName, Line, nil);
  if Added = nil then
    raise EBridgeError.Create('failed', 'the breakpoint was not created');
  Added.Expression := ParamStrOf(AParams, 'condition');
  Added.PassCount := ParamIntOf(AParams, 'passCount');
  Added.Enabled := True;
  Result := BreakpointJson(Added as IOTASourceBreakpoint);
end;

function TDebugController.RemoveBreakpoints(const AParams: TJSONObject): TJSONValue;
var
  FileName: string;
  Line, I, Removed: Integer;
  Debug: IOTADebuggerServices;
  All: Boolean;
  Item: TJSONObject;
begin
  All := ParamBoolOf(AParams, 'all');
  FileName := ParamStrOf(AParams, 'file');
  Line := ParamIntOf(AParams, 'line');
  if not All and (FileName = '') then
    raise EBridgeError.Create('bad_request', 'pass "file" (and "line") or "all": true');
  Debug := Services;
  Removed := 0;
  for I := Debug.SourceBkptCount - 1 downto 0 do
    if All or (SameFile(Debug.SourceBkpts[I].FileName, FileName) and
      ((Line = 0) or (Debug.SourceBkpts[I].LineNumber = Line))) then
    begin
      Debug.RemoveBreakpoint(Debug.SourceBkpts[I]);
      Inc(Removed);
    end;
  Item := TJSONObject.Create;
  Item.AddPair('removed', TJSONNumber.Create(Removed));
  Result := Item;
end;

function TDebugController.ThreadsJson(const AProcess: IOTAProcess): TJSONArray;
var
  I: Integer;
  Thread: IOTAThread;
  Item: TJSONObject;
begin
  Result := TJSONArray.Create;
  for I := 0 to AProcess.ThreadCount - 1 do
  begin
    Thread := AProcess.Threads[I];
    Item := TJSONObject.Create;
    Item.AddPair('id', TJSONNumber.Create(Int64(Thread.GetOSThreadID)));
    Item.AddPair('name', Thread.ThreadName);
    Item.AddPair('current', TJSONBool.Create((AProcess.CurrentThread <> nil) and
      (AProcess.CurrentThread.GetOSThreadID = Thread.GetOSThreadID)));
    Result.AddElement(Item);
  end;
end;

function TDebugController.FindThread(const AProcess: IOTAProcess; AId: Integer): IOTAThread;
var
  I: Integer;
begin
  for I := 0 to AProcess.ThreadCount - 1 do
    if Int64(AProcess.Threads[I].GetOSThreadID) = AId then
    begin
      Result := AProcess.Threads[I];
      if Result.State <> tsStopped then
        raise EBridgeError.Create('not_stopped', 'the thread is not stopped');
      Exit;
    end;
  raise EBridgeError.Create('not_found', 'no thread ' + IntToStr(AId) + ' (see debug.threads)');
end;

// The names come from the source of the routine at the stop position; each is then evaluated.
function TDebugController.LocalsJson(const AThread: IOTAThread): TJSONObject;
var
  FileName, Name: string;
  Found: TRoutineLocals;
  List: TJSONArray;
  Item, Value: TJSONObject;
begin
  FileName := AThread.CurrentFile;
  if (FileName = '') or not TFile.Exists(FileName) then
    raise EBridgeError.Create('not_found', 'the process is not stopped at a line with source');
  if not FindRoutineLocals(ReadTextFile(FileName), AThread.CurrentLine, Found) then
    raise EBridgeError.Create('not_found', 'no routine at the stop position');
  Result := TJSONObject.Create;
  Result.AddPair('routine', Found.Routine);
  Result.AddPair('file', FileName);
  Result.AddPair('line', TJSONNumber.Create(Integer(AThread.CurrentLine)));
  List := TJSONArray.Create;
  Result.AddPair('variables', List);
  for Name in Found.Names do
  begin
    Value := Evaluate(AThread, Name, False);
    try
      Item := TJSONObject.Create;
      Item.AddPair('name', Name);
      Item.AddPair('ok', TJSONBool.Create(Value.GetValue<Boolean>('ok')));
      Item.AddPair('value', Value.GetValue<string>('value'));
      List.AddElement(Item);
    finally
      Value.Free;
    end;
  end;
end;

// Without a thread only the expressions are listed.
function TDebugController.WatchesJson(const AThread: IOTAThread): TJSONArray;
var
  Expression: string;
  Item: TJSONObject;
begin
  Result := TJSONArray.Create;
  for Expression in FWatches do
    if AThread <> nil then
      Result.AddElement(Evaluate(AThread, Expression, False))
    else
    begin
      Item := TJSONObject.Create;
      Item.AddPair('expression', Expression);
      Result.AddElement(Item);
    end;
end;

procedure TDebugController.ChangeWatches(const ACommand: string; const AParams: TJSONObject);
var
  Index: Integer;
begin
  if ACommand = 'debug.watch.add' then
  begin
    if FWatches.IndexOf(RequireStr(AParams, 'expression')) < 0 then
      FWatches.Add(RequireStr(AParams, 'expression'));
  end
  else if ParamBoolOf(AParams, 'all') then
    FWatches.Clear
  else
  begin
    Index := FWatches.IndexOf(RequireStr(AParams, 'expression'));
    if Index < 0 then
      raise EBridgeError.Create('not_found', 'no watch ' + ParamStrOf(AParams, 'expression'));
    FWatches.Delete(Index);
  end;
end;

procedure TDebugController.StartRecording(const AParams: TJSONObject);
begin
  FreeAndNil(FTrace);
  FTrace := TJSONArray.Create;
  FPrevious.Clear;
  FTruncated := False;
  FRecordLocals := ParamBoolOf(AParams, 'locals');
  FRecording := True;
  // A position the process already stands at is the first entry.
  FStopSeen := False;
  Refresh;
end;

function TDebugController.RecordJson: TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.AddPair('recording', TJSONBool.Create(FRecording));
  Result.AddPair('truncated', TJSONBool.Create(FTruncated));
  Result.AddPair('entries', TJSONValue(FTrace.Clone));
end;

// One entry per stop: position, watch values and, if wanted, the locals, with the names that changed.
procedure TDebugController.Capture(const AThread: IOTAThread);
var
  Entry, Values: TJSONObject;
  Changed: TJSONArray;

  procedure Put(const AKey, AName, AValue: string);
  var
    Before: string;
  begin
    if Values.GetValue(AName) <> nil then
      Exit;
    Values.AddPair(AName, AValue);
    if FPrevious.TryGetValue(AKey, Before) and (Before <> AValue) then
      Changed.Add(AName);
    FPrevious.AddOrSetValue(AKey, AValue);
  end;

var
  Expression, Routine: string;
  Value, Locals: TJSONObject;
  Item: TJSONValue;
begin
  if FTrace.Count >= MaxTraceEntries then
  begin
    FRecording := False;
    FTruncated := True;
    Exit;
  end;
  FCapturing := True;
  try
    Entry := TJSONObject.Create;
    FTrace.AddElement(Entry);
    Entry.AddPair('index', TJSONNumber.Create(FTrace.Count));
    Entry.AddPair('time', IsoNow);
    Entry.AddPair('thread', TJSONNumber.Create(Int64(AThread.GetOSThreadID)));
    if AThread.CurrentFile <> '' then
    begin
      Entry.AddPair('file', AThread.CurrentFile);
      Entry.AddPair('line', TJSONNumber.Create(Integer(AThread.CurrentLine)));
    end;
    Values := TJSONObject.Create;
    Changed := TJSONArray.Create;
    Entry.AddPair('values', Values);
    Entry.AddPair('changed', Changed);
    for Expression in FWatches do
    begin
      Value := Evaluate(AThread, Expression, False);
      try
        Put(Expression, Expression, Value.GetValue<string>('value'));
      finally
        Value.Free;
      end;
    end;
    if FRecordLocals then
      try
        Locals := LocalsJson(AThread);
        try
          Routine := Locals.GetValue<string>('routine');
          Entry.AddPair('routine', Routine);
          for Item in Locals.GetValue<TJSONArray>('variables') do
            Put(Routine + '|' + Item.GetValue<string>('name'), Item.GetValue<string>('name'),
              Item.GetValue<string>('value'));
        finally
          Locals.Free;
        end;
      except
        // A stop without source has a position but no variables.
        on EBridgeError do
          ;
      end;
  finally
    FCapturing := False;
  end;
end;

function TDebugController.Report(const AThread: IOTAThread; const AParams: TJSONObject): TJSONValue;
var
  Data: TJSONObject;
  Threads, Stack: TJSONArray;
  Current: IOTAProcess;
  Thread: IOTAThread;
  Item: TJSONValue;
  I, Frames, Context: Integer;

  procedure AddSource(const AStack: TJSONArray);
  var
    Frame: TJSONValue;
    Source: TJSONArray;
  begin
    for Frame in AStack do
    begin
      Source := SourceContext(Frame.GetValue<string>('file', ''), Frame.GetValue<Integer>('line', 0), Context);
      if Source <> nil then
        TJSONObject(Frame).AddPair('source', Source);
    end;
  end;

begin
  Frames := ParamIntOf(AParams, 'max', 20);
  Context := ParamIntOf(AParams, 'context', 3);
  Current := Process;
  Data := Snapshot;
  try
    Data.AddPair('time', IsoNow);
    Stack := StackJson(AThread, Frames);
    Data.AddPair('stack', Stack);
    AddSource(Stack);
    try
      Data.AddPair('locals', LocalsJson(AThread));
    except
      on E: EBridgeError do
        Data.AddPair('localsMissing', E.Message);
    end;
    Data.AddPair('watches', WatchesJson(AThread));
    Threads := ThreadsJson(Current);
    Data.AddPair('threads', Threads);
    for I := 0 to Threads.Count - 1 do
    begin
      Item := Threads.Items[I];
      if (I >= MaxReportThreads) or Item.GetValue<Boolean>('current') then
        Continue;
      Thread := Current.Threads[I];
      if Thread.State = tsStopped then
      begin
        Stack := StackJson(Thread, Frames);
        TJSONObject(Item).AddPair('stack', Stack);
        AddSource(Stack);
      end;
    end;
    Data.AddPair('text', ReportText(Data));
  except
    Data.Free;
    raise;
  end;
  Result := Data;
end;

function TDebugController.Handle(const ACommand: string; const AParams: TJSONObject): TJSONValue;
var
  Current: IOTAProcess;
  Thread: IOTAThread;
  List: TJSONArray;
  Mode: TOTARunMode;
  I: Integer;
  Debug: IOTADebuggerServices;
begin
  if ACommand = 'debug.start' then
    Exit(Start(AParams));
  if ACommand = 'debug.state' then
  begin
    Refresh;
    Exit(Snapshot);
  end;
  if ACommand = 'debug.break.add' then
    Exit(AddBreakpoint(AParams));
  if ACommand = 'debug.break.remove' then
    Exit(RemoveBreakpoints(AParams));
  if ACommand = 'debug.break.list' then
  begin
    Debug := Services;
    List := TJSONArray.Create;
    for I := 0 to Debug.SourceBkptCount - 1 do
      List.AddElement(BreakpointJson(Debug.SourceBkpts[I]));
    Exit(List);
  end;
  if (ACommand = 'debug.watch.add') or (ACommand = 'debug.watch.remove') or (ACommand = 'debug.watch.list') then
  begin
    if ACommand <> 'debug.watch.list' then
      ChangeWatches(ACommand, AParams);
    Current := Process;
    Thread := nil;
    if Current <> nil then
      Thread := Current.CurrentThread;
    if (Thread <> nil) and (Thread.State <> tsStopped) then
      Thread := nil;
    Exit(WatchesJson(Thread));
  end;
  if ACommand = 'debug.record.start' then
  begin
    StartRecording(AParams);
    Exit(RecordJson);
  end;
  if (ACommand = 'debug.record.stop') or (ACommand = 'debug.record.get') then
  begin
    if ACommand = 'debug.record.stop' then
      FRecording := False;
    Exit(RecordJson);
  end;
  Current := Process;
  if Current = nil then
    raise EBridgeError.Create('no_process', 'no process is being debugged');
  if ACommand = 'debug.stop' then
  begin
    Current.Terminate;
    Refresh;
    Exit(Snapshot);
  end;
  if ACommand = 'debug.pause' then
  begin
    Current.Pause;
    Refresh;
    Exit(Snapshot);
  end;
  if ACommand = 'debug.threads' then
    Exit(ThreadsJson(Current));
  // Another thread than the current one can be read, but not stepped or evaluated in.
  if (ACommand = 'debug.stack') and (ParamIntOf(AParams, 'thread') <> 0) then
    Exit(StackJson(FindThread(Current, ParamIntOf(AParams, 'thread')), ParamIntOf(AParams, 'max', 50)));
  Thread := RequireStopped;
  if ACommand = 'debug.stack' then
    Exit(StackJson(Thread, ParamIntOf(AParams, 'max', 50)));
  if ACommand = 'debug.evaluate' then
    Exit(Evaluate(Thread, RequireStr(AParams, 'expression'), ParamBoolOf(AParams, 'sideEffects')));
  if ACommand = 'debug.locals' then
    Exit(LocalsJson(Thread));
  if ACommand = 'debug.report' then
    Exit(Report(Thread, AParams));
  if ACommand = 'debug.continue' then
    Mode := ormRun
  else if ACommand = 'debug.step_over' then
    Mode := ormStmtStepOver
  else if ACommand = 'debug.step_into' then
    Mode := ormStmtStepInto
  else if ACommand = 'debug.step_out' then
    Mode := ormRunUntilReturn
  else
    raise EBridgeError.Create('unsupported', 'unknown command: ' + ACommand);
  FLock.Enter;
  try
    FState := 'running';
    FStopSeen := False;
    FFile := '';
    FLine := 0;
    Inc(FSequence);
  finally
    FLock.Leave;
  end;
  FLock.Enter;
  try
    FExceptionClass := '';
    FExceptionMessage := '';
  finally
    FLock.Leave;
  end;
  Result := Snapshot;
  Current.Run(Mode);
end;

end.
