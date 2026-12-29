{
  SPDX-FileCopyrightText: 2026 Selahattin Erkoc
  SPDX-License-Identifier: MIT
}
unit BadgerPilot.Server;

interface

uses
  System.SysUtils, System.Classes, System.JSON, System.SyncObjs, System.Generics.Collections,
  Winapi.Windows, Winapi.Messages;

type
  TMainHandler = reference to function(const ACommand: string; const AParams: TJSONObject): TJSONValue;

  TJobStore = class
  private
    FLock: TCriticalSection;
    FResults: TDictionary<string, string>;
    FOrder: TStringList;
    FCounter: Integer;
  public
    constructor Create;
    destructor Destroy; override;
    function NewJob: string;
    procedure Complete(const AJob, AResult: string);
    function Status(const AJob: string): TJSONObject;
  end;

  TPipeServer = class
  private
    FName: string;
    FStop: THandle;
    FWindow: HWND;
    FListener: TThread;
    FClients: TObjectList<TThread>;
    FHandler: TMainHandler;
    FJobs: TJobStore;
    procedure WindowProc(var AMessage: TMessage);
    procedure Listen;
    procedure Serve(APipe: THandle);
    function Transfer(APipe: THandle; var ABuffer; ACount: DWORD; AWrite: Boolean; out ADone: DWORD): Boolean;
    function Answer(const ALine: string): string;
    function Execute(const ACommand: string; const AParams: TJSONObject): TJSONValue;
    function OnMainThread(const ACommand: string; const AParams: TJSONObject; ATimeoutMs: Integer): TJSONValue;
    function Run(const ACommand: string; const AParams: TJSONObject): TJSONValue;
    function Pause(AMs: Integer): Boolean;
  public
    constructor Create(const APipeName: string; const AHandler: TMainHandler; AJobs: TJobStore);
    destructor Destroy; override;
  end;

implementation

uses
  BadgerPilot.Common, BadgerPilot.Config, BadgerPilot.Dialogs, BadgerPilot.Debugger, BadgerPilot.Run;

const
  WM_PILOT_WORK = WM_USER + 1;
  RejectRemoteClients = $00000008;
  BufferSize = 65536;
  MaxRequest = 16 * 1024 * 1024;
  MaxJobs = 50;

type
  IWork = interface
    procedure Run(const AHandler: TMainHandler);
    function Done: THandle;
    function Take(out ACode, AError: string): TJSONValue;
  end;

  TWork = class(TInterfacedObject, IWork)
  private
    FCommand: string;
    FParams: TJSONObject;
    FDone: THandle;
    FValue: TJSONValue;
    FCode: string;
    FError: string;
  public
    constructor Create(const ACommand: string; const AParams: TJSONObject);
    destructor Destroy; override;
    procedure Run(const AHandler: TMainHandler);
    function Done: THandle;
    function Take(out ACode, AError: string): TJSONValue;
  end;

constructor TWork.Create(const ACommand: string; const AParams: TJSONObject);
begin
  inherited Create;
  FCommand := ACommand;
  FParams := TJSONObject(AParams.Clone);
  FDone := CreateEvent(nil, True, False, nil);
end;

destructor TWork.Destroy;
begin
  CloseHandle(FDone);
  FValue.Free;
  FParams.Free;
  inherited;
end;

procedure TWork.Run(const AHandler: TMainHandler);
begin
  try
    try
      FValue := AHandler(FCommand, FParams);
    except
      on E: EBridgeError do
      begin
        FCode := E.Code;
        FError := E.Message;
      end;
      on E: Exception do
      begin
        FCode := 'exception';
        FError := E.ClassName + ': ' + E.Message;
      end;
    end;
  finally
    SetEvent(FDone);
  end;
end;

function TWork.Done: THandle;
begin
  Result := FDone;
end;

function TWork.Take(out ACode, AError: string): TJSONValue;
begin
  ACode := FCode;
  AError := FError;
  Result := FValue;
  FValue := nil;
end;

constructor TJobStore.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FResults := TDictionary<string, string>.Create;
  FOrder := TStringList.Create;
end;

destructor TJobStore.Destroy;
begin
  FOrder.Free;
  FResults.Free;
  FLock.Free;
  inherited;
end;

function TJobStore.NewJob: string;
begin
  FLock.Enter;
  try
    Inc(FCounter);
    Result := 'j' + IntToStr(FCounter);
    FResults.Add(Result, '');
    FOrder.Add(Result);
    while FOrder.Count > MaxJobs do
    begin
      FResults.Remove(FOrder[0]);
      FOrder.Delete(0);
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TJobStore.Complete(const AJob, AResult: string);
begin
  FLock.Enter;
  try
    FResults.AddOrSetValue(AJob, AResult);
  finally
    FLock.Leave;
  end;
end;

function TJobStore.Status(const AJob: string): TJSONObject;
var
  Text: string;
begin
  FLock.Enter;
  try
    if not FResults.TryGetValue(AJob, Text) then
      raise EBridgeError.Create('not_found', 'no job ' + AJob);
  finally
    FLock.Leave;
  end;
  Result := TJSONObject.Create;
  Result.AddPair('job', AJob);
  Result.AddPair('done', TJSONBool.Create(Text <> ''));
  if Text <> '' then
    Result.AddPair('result', TJSONObject.ParseJSONValue(Text));
end;

constructor TPipeServer.Create(const APipeName: string; const AHandler: TMainHandler; AJobs: TJobStore);
begin
  inherited Create;
  FName := APipeName;
  FHandler := AHandler;
  FJobs := AJobs;
  FStop := CreateEvent(nil, True, False, nil);
  FWindow := AllocateHWnd(WindowProc);
  FClients := TObjectList<TThread>.Create(False);
  FListener := TThread.CreateAnonymousThread(Listen);
  FListener.FreeOnTerminate := False;
  FListener.Start;
end;

destructor TPipeServer.Destroy;
var
  Client: TThread;
  Message: TMsg;
  Work: IWork;
begin
  SetEvent(FStop);
  FListener.WaitFor;
  FListener.Free;
  for Client in FClients do
  begin
    Client.WaitFor;
    Client.Free;
  end;
  FClients.Free;
  while PeekMessage(Message, FWindow, WM_PILOT_WORK, WM_PILOT_WORK, PM_REMOVE) do
  begin
    Work := IWork(Pointer(Message.LParam));
    Work._Release;
    Work := nil;
  end;
  DeallocateHWnd(FWindow);
  CloseHandle(FStop);
  inherited;
end;

procedure TPipeServer.WindowProc(var AMessage: TMessage);
var
  Work: IWork;
begin
  if AMessage.Msg <> WM_PILOT_WORK then
  begin
    AMessage.Result := DefWindowProc(FWindow, AMessage.Msg, AMessage.WParam, AMessage.LParam);
    Exit;
  end;
  Work := IWork(Pointer(AMessage.LParam));
  Work._Release;
  Work.Run(FHandler);
end;

procedure TPipeServer.Listen;
var
  Pipe, Event: THandle;
  Overlapped: TOverlapped;
  Handles: array[0..1] of THandle;
  Connected: Boolean;
  Client: TThread;
  I: Integer;
  Dummy: DWORD;

  function Start(APipe: THandle): TThread;
  begin
    Result := TThread.CreateAnonymousThread(
      procedure
      begin
        Serve(APipe);
      end);
    Result.FreeOnTerminate := False;
    Result.Start;
  end;

begin
  Event := CreateEvent(nil, True, False, nil);
  try
    while WaitForSingleObject(FStop, 0) <> WAIT_OBJECT_0 do
    begin
      Pipe := CreateNamedPipe(PChar(FName), PIPE_ACCESS_DUPLEX or FILE_FLAG_OVERLAPPED,
        PIPE_TYPE_BYTE or PIPE_READMODE_BYTE or PIPE_WAIT or RejectRemoteClients,
        PIPE_UNLIMITED_INSTANCES, BufferSize, BufferSize, 0, nil);
      if Pipe = INVALID_HANDLE_VALUE then
      begin
        Pause(1000);
        Continue;
      end;
      ResetEvent(Event);
      FillChar(Overlapped, SizeOf(Overlapped), 0);
      Overlapped.hEvent := Event;
      Connected := ConnectNamedPipe(Pipe, @Overlapped);
      if not Connected then
        case GetLastError of
          ERROR_PIPE_CONNECTED:
            Connected := True;
          ERROR_IO_PENDING:
            begin
              Handles[0] := FStop;
              Handles[1] := Event;
              Connected := WaitForMultipleObjects(2, @Handles, False, INFINITE) = WAIT_OBJECT_0 + 1;
              if not Connected then
              begin
                CancelIo(Pipe);
                GetOverlappedResult(Pipe, Overlapped, Dummy, True);
              end;
            end;
        end;
      if not Connected then
      begin
        CloseHandle(Pipe);
        Continue;
      end;
      for I := FClients.Count - 1 downto 0 do
      begin
        Client := FClients[I];
        if Client.Finished then
        begin
          FClients.Delete(I);
          Client.Free;
        end;
      end;
      FClients.Add(Start(Pipe));
    end;
  finally
    CloseHandle(Event);
  end;
end;

function TPipeServer.Transfer(APipe: THandle; var ABuffer; ACount: DWORD; AWrite: Boolean;
  out ADone: DWORD): Boolean;
var
  Overlapped: TOverlapped;
  Handles: array[0..1] of THandle;
  Event: THandle;
begin
  ADone := 0;
  Event := CreateEvent(nil, True, False, nil);
  try
    FillChar(Overlapped, SizeOf(Overlapped), 0);
    Overlapped.hEvent := Event;
    if AWrite then
      Result := WriteFile(APipe, ABuffer, ACount, ADone, @Overlapped)
    else
      Result := ReadFile(APipe, ABuffer, ACount, ADone, @Overlapped);
    if not Result and (GetLastError = ERROR_IO_PENDING) then
    begin
      Handles[0] := FStop;
      Handles[1] := Event;
      if WaitForMultipleObjects(2, @Handles, False, INFINITE) <> WAIT_OBJECT_0 + 1 then
      begin
        CancelIo(APipe);
        GetOverlappedResult(APipe, Overlapped, ADone, True);
        Exit(False);
      end;
    end
    else if not Result then
      Exit;
    Result := GetOverlappedResult(APipe, Overlapped, ADone, True);
  finally
    CloseHandle(Event);
  end;
end;

procedure TPipeServer.Serve(APipe: THandle);
var
  Chunk, Response: TBytes;
  Data: TBytesStream;
  Got, Sent: DWORD;
  I, Offset, From: Integer;
  Line: string;
begin
  Data := TBytesStream.Create;
  try
    try
      SetLength(Chunk, BufferSize);
      while Transfer(APipe, Chunk[0], BufferSize, False, Got) and (Got > 0) do
      begin
        From := 0;
        for I := 0 to Integer(Got) - 1 do
          if Chunk[I] = 10 then
          begin
            Data.WriteBuffer(Chunk[From], I - From);
            From := I + 1;
            Line := Trim(TEncoding.UTF8.GetString(Data.Bytes, 0, Data.Size));
            Data.Clear;
            if Line = '' then
              Continue;
            Response := TEncoding.UTF8.GetBytes(Answer(Line) + #10);
            Offset := 0;
            while Offset < Length(Response) do
            begin
              if not Transfer(APipe, Response[Offset], Length(Response) - Offset, True, Sent) then
                Exit;
              Inc(Offset, Sent);
            end;
          end;
        if From < Integer(Got) then
          Data.WriteBuffer(Chunk[From], Integer(Got) - From);
        if Data.Size > MaxRequest then
          Break;
      end;
    except
      on Exception do
        ;
    end;
  finally
    Data.Free;
    FlushFileBuffers(APipe);
    DisconnectNamedPipe(APipe);
    CloseHandle(APipe);
  end;
end;

function TPipeServer.Answer(const ALine: string): string;
var
  Value: TJSONValue;
  Request, Params, Response, Error: TJSONObject;
  Id: TJSONValue;
  Command: string;

  procedure Fail(const ACode, AMessage: string);
  begin
    Response.AddPair('ok', TJSONBool.Create(False));
    Error := TJSONObject.Create;
    Error.AddPair('code', ACode);
    Error.AddPair('message', AMessage);
    Response.AddPair('error', Error);
  end;

begin
  Response := TJSONObject.Create;
  Value := nil;
  try
    try
      Value := TJSONObject.ParseJSONValue(ALine);
      if not (Value is TJSONObject) then
        raise EBridgeError.Create('bad_request', 'the request is not a JSON object');
      Request := TJSONObject(Value);
      Id := Request.GetValue('id');
      if Id <> nil then
        Response.AddPair('id', TJSONValue(Id.Clone));
      Command := ParamStrOf(Request, 'command');
      if Request.GetValue('params') is TJSONObject then
        Params := TJSONObject(Request.GetValue('params'))
      else
        Params := Request;
      var Outcome := Execute(Command, Params);
      Response.AddPair('ok', TJSONBool.Create(True));
      Response.AddPair('result', Outcome);
    except
      on E: EBridgeError do
        Fail(E.Code, E.Message);
      on E: Exception do
        Fail('exception', E.ClassName + ': ' + E.Message);
    end;
    Result := Response.ToJSON;
  finally
    Value.Free;
    Response.Free;
  end;
end;

function TPipeServer.Pause(AMs: Integer): Boolean;
begin
  Result := WaitForSingleObject(FStop, AMs) <> WAIT_OBJECT_0;
end;

function TPipeServer.OnMainThread(const ACommand: string; const AParams: TJSONObject;
  ATimeoutMs: Integer): TJSONValue;
var
  Work: IWork;
  Handles: array[0..1] of THandle;
  Code, Error: string;
begin
  Work := TWork.Create(ACommand, AParams);
  Work._AddRef;
  if not PostMessage(FWindow, WM_PILOT_WORK, 0, LPARAM(Pointer(Work))) then
  begin
    Work._Release;
    raise EBridgeError.Create('failed', 'the IDE message queue did not accept the request');
  end;
  Handles[0] := FStop;
  Handles[1] := Work.Done;
  case WaitForMultipleObjects(2, @Handles, False, ATimeoutMs) of
    WAIT_OBJECT_0:
      raise EBridgeError.Create('shutdown', 'the bridge is unloading');
    WAIT_OBJECT_0 + 1:
      ;
  else
    raise EBridgeError.Create('timeout', 'the IDE did not answer in time (see prompt.list for open dialogs)');
  end;
  Result := Work.Take(Code, Error);
  if Code <> '' then
  begin
    Result.Free;
    raise EBridgeError.Create(Code, Error);
  end;
end;

// Only the program built by a project that is open in the IDE can be started; the path cannot be given.
function TPipeServer.Run(const ACommand: string; const AParams: TJSONObject): TJSONValue;
var
  Target: TJSONValue;
  Exe: string;
  Timeout: Cardinal;
begin
  Target := OnMainThread('project.target', AParams, 30000);
  try
    Exe := Target.GetValue<string>('exe');
  finally
    Target.Free;
  end;
  Timeout := ParamIntOf(AParams, 'runTimeoutMs', 60000);
  if ACommand = 'test.run' then
    Result := RunTests(Exe, ParamStrOf(AParams, 'args'), ParamStrOf(AParams, 'workDir'), Timeout, FStop)
  else
    Result := RunProgram(Exe, ParamStrOf(AParams, 'args'), ParamStrOf(AParams, 'workDir'), Timeout, FStop);
end;

function TPipeServer.Execute(const ACommand: string; const AParams: TJSONObject): TJSONValue;
var
  Deadline: UInt64;
  Status: TJSONObject;
  Since, Sequence: Integer;

  function Expired: Boolean;
  begin
    Result := (GetTickCount64 >= Deadline) or not Pause(100);
  end;

begin
  Deadline := GetTickCount64 + UInt64(ParamIntOf(AParams, 'timeoutMs', 30000));
  if ACommand = 'prompt.list' then
    Exit(DialogManager.List);
  if ACommand = 'prompt.get' then
    Exit(DialogManager.Get(RequireStr(AParams, 'dialog')));
  if ACommand = 'prompt.respond' then
    Exit(DialogManager.Respond(RequireStr(AParams, 'dialog'), ParamStrOf(AParams, 'answer'),
      ParamStrOf(AParams, 'button')));
  if ACommand = 'prompt.history' then
    Exit(DialogManager.History(ParamIntOf(AParams, 'max', 50)));
  if ACommand = 'prompt.policy.get' then
    Exit(DialogManager.PolicyJson);
  if ACommand = 'prompt.policy.set' then
  begin
    DialogManager.SetPolicy(AParams);
    Exit(DialogManager.PolicyJson);
  end;
  if ACommand = 'prompt.wait' then
  begin
    while (DialogManager.OpenCount = 0) and not Expired do
      ;
    Exit(DialogManager.List);
  end;
  if ACommand = 'config.reload' then
  begin
    ReloadConfiguration;
    var Loaded := TJSONArray.Create;
    for var Language in Languages do
      Loaded.Add(Language);
    Exit(Loaded);
  end;
  if (ACommand = 'app.run') or (ACommand = 'test.run') then
    Exit(Run(ACommand, AParams));
  if ACommand = 'job.status' then
    Exit(FJobs.Status(RequireStr(AParams, 'job')));
  if ACommand = 'job.wait' then
  begin
    repeat
      Status := FJobs.Status(RequireStr(AParams, 'job'));
      if Status.GetValue<Boolean>('done') or (DialogManager.OpenCount > 0) then
        Break;
      if Expired then
        Break;
      Status.Free;
    until False;
    Status.AddPair('dialogs', DialogManager.List);
    Exit(Status);
  end;
  if ACommand = 'debug.wait' then
  begin
    Since := ParamIntOf(AParams, 'since', -1);
    repeat
      Sequence := Debugger.Sequence;
      if (Debugger.IsStopped and (Sequence > Since)) or (DialogManager.OpenCount > 0) then
        Break;
    until Expired;
    Status := Debugger.Snapshot;
    Status.AddPair('dialogs', DialogManager.List);
    Exit(Status);
  end;
  Result := OnMainThread(ACommand, AParams, ParamIntOf(AParams, 'timeoutMs', 60000));
end;

end.
