{
  SPDX-FileCopyrightText: 2026 Selahattin Erkoc
  SPDX-License-Identifier: MIT
}
unit BadgerPilot.Run;

interface

uses
  System.SysUtils, System.Classes, System.JSON, Winapi.Windows;

// Runs a program without the debugger and returns exit code, output, debug output, leak report and
// message boxes. The process and its children end with the call. Safe to call from a worker thread.
function RunProgram(const AExe, AArgs, AWorkDir: string; ATimeoutMs: Cardinal; AStop: THandle): TJSONObject;

// Runs a DUnitX console runner and returns the run result together with the parsed NUnit XML.
function RunTests(const AExe, AArgs, AWorkDir: string; ATimeoutMs: Cardinal; AStop: THandle): TJSONObject;

implementation

uses
  System.IOUtils, System.Generics.Collections, Winapi.Messages, Winapi.ActiveX, Xml.XMLDoc, Xml.XMLIntf,
  BadgerPilot.Common, BadgerPilot.Config;

const
  MaxOutput = 1024 * 1024;
  MaxDebugLines = 2000;

type
  TDebugCapture = class
  private
    FReady: THandle;
    FData: THandle;
    FMapping: THandle;
    FView: PByte;
  public
    Available: Boolean;
    Lines: TStringList;
    constructor Create;
    destructor Destroy; override;
    procedure Read(APid: DWORD);
    property DataReady: THandle read FData;
  end;

  TWindowScan = record
    Pid: DWORD;
    Windows: TList<HWND>;
  end;
  PWindowScan = ^TWindowScan;

constructor TDebugCapture.Create;
var
  Existing: Boolean;
begin
  inherited Create;
  Lines := TStringList.Create;
  FReady := CreateEvent(nil, False, False, 'DBWIN_BUFFER_READY');
  Existing := GetLastError = ERROR_ALREADY_EXISTS;
  FData := CreateEvent(nil, False, False, 'DBWIN_DATA_READY');
  FMapping := CreateFileMapping(INVALID_HANDLE_VALUE, nil, PAGE_READWRITE, 0, 4096, 'DBWIN_BUFFER');
  if FMapping <> 0 then
    FView := MapViewOfFile(FMapping, FILE_MAP_READ, 0, 0, 0);
  // Another viewer owns the buffer: its consumer would lose lines, so nothing is captured.
  Available := not Existing and (FView <> nil) and (FData <> 0);
  if Available then
    SetEvent(FReady);
end;

destructor TDebugCapture.Destroy;
begin
  if FView <> nil then
    UnmapViewOfFile(FView);
  if FMapping <> 0 then
    CloseHandle(FMapping);
  if FData <> 0 then
    CloseHandle(FData);
  if FReady <> 0 then
    CloseHandle(FReady);
  Lines.Free;
  inherited;
end;

procedure TDebugCapture.Read(APid: DWORD);
var
  Text: AnsiString;
begin
  if (PDWORD(FView)^ = APid) and (Lines.Count < MaxDebugLines) then
  begin
    Text := AnsiString(PAnsiChar(FView + SizeOf(DWORD)));
    Lines.Add(TrimRight(string(Text)));
  end;
  SetEvent(FReady);
end;

function WindowTextOf(AWnd: HWND): string;
var
  Buffer: array[0..2047] of Char;
  Count: DWORD_PTR;
begin
  Buffer[0] := #0;
  Count := 0;
  SendMessageTimeout(AWnd, WM_GETTEXT, Length(Buffer), LPARAM(@Buffer[0]), SMTO_ABORTIFHUNG, 200, @Count);
  Result := Buffer;
end;

function ScanProc(AWnd: HWND; AParam: LPARAM): BOOL; stdcall;
var
  Scan: PWindowScan;
  Pid: DWORD;
  Name: array[0..63] of Char;
begin
  Result := True;
  Scan := PWindowScan(AParam);
  Pid := 0;
  GetWindowThreadProcessId(AWnd, @Pid);
  if (Pid <> Scan.Pid) or not IsWindowVisible(AWnd) then
    Exit;
  GetClassName(AWnd, Name, Length(Name));
  if string(Name) = '#32770' then
    Scan.Windows.Add(AWnd);
end;

function ChildProc(AWnd: HWND; AParam: LPARAM): BOOL; stdcall;
var
  Name: array[0..63] of Char;
  Value: string;
begin
  Result := True;
  GetClassName(AWnd, Name, Length(Name));
  if SameText(Name, 'Static') or SameText(Name, 'Edit') then
  begin
    Value := Trim(WindowTextOf(AWnd));
    if Value <> '' then
      TStringList(AParam).Add(Value);
  end;
end;

function IsLeakReport(const AText: string; out APosition: Integer): Boolean;
var
  Phrase: string;
begin
  for Phrase in Words('program', 'memory_leak') do
  begin
    APosition := Pos(Phrase, AText);
    if APosition > 0 then
      Exit(True);
  end;
  Result := False;
end;

procedure InspectWindows(APid: DWORD; ALeaks, ABoxes: TStringList; ASeen: TList<HWND>);
var
  Scan: TWindowScan;
  Wnd, Button: HWND;
  Title: string;
  Texts: TStringList;
begin
  Scan.Pid := APid;
  Scan.Windows := TList<HWND>.Create;
  Texts := TStringList.Create;
  try
    EnumWindows(@ScanProc, LPARAM(@Scan));
    for Wnd in Scan.Windows do
    begin
      if ASeen.Contains(Wnd) then
        Continue;
      Title := WindowTextOf(Wnd);
      Texts.Clear;
      EnumChildWindows(Wnd, @ChildProc, LPARAM(Texts));
      if Texts.Count = 0 then
        Continue;
      ASeen.Add(Wnd);
      var At: Integer;
      if IsLeakReport(Title, At) then
      begin
        ALeaks.Add(Texts.Text.Trim);
        // The leak report only has an OK button and holds the process open.
        Button := GetDlgItem(Wnd, IDOK);
        if Button = 0 then
          Button := GetDlgItem(Wnd, IDCANCEL);
        if Button <> 0 then
          PostMessage(Button, BM_CLICK, 0, 0)
        else
          PostMessage(Wnd, WM_CLOSE, 0, 0);
      end
      else
        ABoxes.Add(Title + ': ' + Texts.Text.Trim);
    end;
  finally
    Texts.Free;
    Scan.Windows.Free;
  end;
end;

procedure Drain(APipe: THandle; AData: TMemoryStream; var ATruncated: Boolean);
var
  Available, Got: DWORD;
  Chunk: array[0..8191] of Byte;
begin
  repeat
    Available := 0;
    if not PeekNamedPipe(APipe, nil, 0, nil, @Available, nil) or (Available = 0) then
      Exit;
    if Available > SizeOf(Chunk) then
      Available := SizeOf(Chunk);
    if not ReadFile(APipe, Chunk, Available, Got, nil) or (Got = 0) then
      Exit;
    if AData.Size < MaxOutput then
      AData.WriteBuffer(Chunk, Got)
    else
      ATruncated := True;
  until False;
end;

function Decode(AData: TMemoryStream): string;
var
  Bytes: TBytes;
  Oem: TEncoding;
begin
  SetLength(Bytes, AData.Size);
  if AData.Size = 0 then
    Exit('');
  Move(AData.Memory^, Bytes[0], AData.Size);
  try
    Result := TEncoding.UTF8.GetString(Bytes);
    if Result <> '' then
      Exit;
  except
    on EEncodingError do
      ;
  end;
  Oem := TEncoding.GetEncoding(GetOEMCP);
  try
    Result := Oem.GetString(Bytes);
  finally
    Oem.Free;
  end;
end;

function ToArray(AList: TStrings): TJSONArray;
var
  Line: string;
begin
  Result := TJSONArray.Create;
  for Line in AList do
    Result.Add(Line);
end;

function RunProgram(const AExe, AArgs, AWorkDir: string; ATimeoutMs: Cardinal; AStop: THandle): TJSONObject;
var
  Security: TSecurityAttributes;
  OutRead, OutWrite, ErrRead, ErrWrite, NulInput, Job: THandle;
  Startup: TStartupInfo;
  Info: TProcessInformation;
  Limits: TJobObjectExtendedLimitInformation;
  CommandLine, Folder: string;
  Capture: TDebugCapture;
  OutData, ErrData: TMemoryStream;
  Leaks, Boxes: TStringList;
  Seen: TList<HWND>;
  Handles: array[0..2] of THandle;
  Count, Code: DWORD;
  Started, LastScan, Now64: UInt64;
  TimedOut, Truncated, Finished: Boolean;
begin
  if not TFile.Exists(AExe) then
    raise EBridgeError.Create('not_found', 'the program does not exist, build it first: ' + AExe);
  Folder := AWorkDir;
  if Folder = '' then
    Folder := ExtractFileDir(AExe);
  Security.nLength := SizeOf(Security);
  Security.lpSecurityDescriptor := nil;
  Security.bInheritHandle := True;
  if not CreatePipe(OutRead, OutWrite, @Security, 65536) or not CreatePipe(ErrRead, ErrWrite, @Security, 65536) then
    raise EBridgeError.Create('failed', 'no pipe: ' + SysErrorMessage(GetLastError));
  SetHandleInformation(OutRead, HANDLE_FLAG_INHERIT, 0);
  SetHandleInformation(ErrRead, HANDLE_FLAG_INHERIT, 0);
  NulInput := CreateFile('NUL', GENERIC_READ, FILE_SHARE_READ or FILE_SHARE_WRITE, @Security, OPEN_EXISTING, 0, 0);
  Job := CreateJobObject(nil, nil);
  FillChar(Limits, SizeOf(Limits), 0);
  Limits.BasicLimitInformation.LimitFlags := JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
  SetInformationJobObject(Job, JobObjectExtendedLimitInformation, @Limits, SizeOf(Limits));
  Capture := TDebugCapture.Create;
  OutData := TMemoryStream.Create;
  ErrData := TMemoryStream.Create;
  Leaks := TStringList.Create;
  Boxes := TStringList.Create;
  Seen := TList<HWND>.Create;
  try
    FillChar(Startup, SizeOf(Startup), 0);
    Startup.cb := SizeOf(Startup);
    Startup.dwFlags := STARTF_USESTDHANDLES;
    Startup.hStdInput := NulInput;
    Startup.hStdOutput := OutWrite;
    Startup.hStdError := ErrWrite;
    CommandLine := '"' + AExe + '"';
    if AArgs <> '' then
      CommandLine := CommandLine + ' ' + AArgs;
    UniqueString(CommandLine);
    if not CreateProcess(PChar(AExe), PChar(CommandLine), nil, nil, True, CREATE_SUSPENDED or CREATE_NO_WINDOW,
      nil, PChar(Folder), Startup, Info) then
      raise EBridgeError.Create('failed', 'the program did not start: ' + SysErrorMessage(GetLastError));
    try
      AssignProcessToJobObject(Job, Info.hProcess);
      Started := GetTickCount64;
      LastScan := Started;
      ResumeThread(Info.hThread);
      CloseHandle(OutWrite);
      OutWrite := 0;
      CloseHandle(ErrWrite);
      ErrWrite := 0;
      TimedOut := False;
      Truncated := False;
      Finished := False;
      Handles[0] := Info.hProcess;
      Handles[1] := AStop;
      Handles[2] := Capture.DataReady;
      Count := 2;
      if Capture.Available then
        Count := 3;
      repeat
        case WaitForMultipleObjects(Count, @Handles, False, 20) of
          WAIT_OBJECT_0:
            Finished := True;
          WAIT_OBJECT_0 + 1:
            raise EBridgeError.Create('shutdown', 'the bridge is unloading');
          WAIT_OBJECT_0 + 2:
            Capture.Read(Info.dwProcessId);
        end;
        Drain(OutRead, OutData, Truncated);
        Drain(ErrRead, ErrData, Truncated);
        Now64 := GetTickCount64;
        if not Finished and (Now64 - LastScan >= 200) then
        begin
          LastScan := Now64;
          InspectWindows(Info.dwProcessId, Leaks, Boxes, Seen);
        end;
        if not Finished and (Now64 - Started > ATimeoutMs) then
        begin
          TimedOut := True;
          TerminateJobObject(Job, 1);
          WaitForSingleObject(Info.hProcess, 5000);
          Finished := True;
        end;
      until Finished;
      if Capture.Available then
        while WaitForSingleObject(Capture.DataReady, 20) = WAIT_OBJECT_0 do
          Capture.Read(Info.dwProcessId);
      Drain(OutRead, OutData, Truncated);
      Drain(ErrRead, ErrData, Truncated);
      // A console program writes its leak report to standard error instead of showing a window.
      var LeakAt: Integer;
      if IsLeakReport(Decode(ErrData), LeakAt) then
        Leaks.Add(Trim(Copy(Decode(ErrData), LeakAt, MaxInt)));
      Code := 0;
      GetExitCodeProcess(Info.hProcess, Code);
      Result := TJSONObject.Create;
      Result.AddPair('exe', AExe);
      Result.AddPair('args', AArgs);
      Result.AddPair('exitCode', TJSONNumber.Create(Integer(Code)));
      Result.AddPair('timedOut', TJSONBool.Create(TimedOut));
      Result.AddPair('milliseconds', TJSONNumber.Create(Int64(GetTickCount64 - Started)));
      Result.AddPair('stdout', Decode(OutData));
      Result.AddPair('stderr', Decode(ErrData));
      Result.AddPair('truncated', TJSONBool.Create(Truncated));
      Result.AddPair('debugOutputCaptured', TJSONBool.Create(Capture.Available));
      Result.AddPair('debugOutput', ToArray(Capture.Lines));
      Result.AddPair('memoryLeaks', ToArray(Leaks));
      Result.AddPair('messageBoxes', ToArray(Boxes));
    finally
      CloseHandle(Info.hThread);
      CloseHandle(Info.hProcess);
    end;
  finally
    Seen.Free;
    Boxes.Free;
    Leaks.Free;
    ErrData.Free;
    OutData.Free;
    Capture.Free;
    CloseHandle(Job);
    if OutWrite <> 0 then
      CloseHandle(OutWrite);
    if ErrWrite <> 0 then
      CloseHandle(ErrWrite);
    CloseHandle(OutRead);
    CloseHandle(ErrRead);
    CloseHandle(NulInput);
  end;
end;

function AttributeOf(const ANode: IXMLNode; const AName: string): string;
begin
  if ANode.HasAttribute(AName) then
    Result := ANode.Attributes[AName]
  else
    Result := '';
end;

function ChildText(const ANode: IXMLNode; const AGroup, AName: string): string;
var
  Group, Child: IXMLNode;
begin
  Result := '';
  Group := ANode.ChildNodes.FindNode(AGroup);
  if Group = nil then
    Exit;
  Child := Group.ChildNodes.FindNode(AName);
  if Child <> nil then
    Result := Trim(Child.Text);
end;

procedure CollectCases(const ANode: IXMLNode; const ASuite: string; AProblems: TJSONArray;
  var ATotal, APassed, AFailed, ASkipped: Integer);
var
  I: Integer;
  Item: TJSONObject;
  Suite, Outcome: string;
begin
  Suite := ASuite;
  if SameText(ANode.NodeName, 'test-suite') and SameText(AttributeOf(ANode, 'type'), 'Fixture') then
    Suite := AttributeOf(ANode, 'name');
  if SameText(ANode.NodeName, 'test-case') then
  begin
    Inc(ATotal);
    Outcome := '';
    if SameText(AttributeOf(ANode, 'executed'), 'False') then
    begin
      Inc(ASkipped);
      Outcome := 'skipped';
    end
    else if SameText(AttributeOf(ANode, 'success'), 'True') then
      Inc(APassed)
    else
    begin
      Inc(AFailed);
      Outcome := 'failed';
    end;
    if Outcome <> '' then
    begin
      Item := TJSONObject.Create;
      AProblems.AddElement(Item);
      Item.AddPair('fixture', Suite);
      Item.AddPair('test', AttributeOf(ANode, 'name'));
      Item.AddPair('outcome', Outcome);
      if Outcome = 'failed' then
      begin
        Item.AddPair('message', ChildText(ANode, 'failure', 'message'));
        Item.AddPair('stack', ChildText(ANode, 'failure', 'stack-trace'));
      end
      else
        Item.AddPair('message', ChildText(ANode, 'reason', 'message'));
    end;
    Exit;
  end;
  for I := 0 to ANode.ChildNodes.Count - 1 do
    CollectCases(ANode.ChildNodes[I], Suite, AProblems, ATotal, APassed, AFailed, ASkipped);
end;

procedure ReadReport(const AFile: string; AResult: TJSONObject);
var
  Document: IXMLDocument;
  Problems: TJSONArray;
  Total, Passed, Failed, Skipped: Integer;
  Initialized: Boolean;
begin
  Initialized := Succeeded(CoInitialize(nil));
  try
    Document := LoadXMLDocument(AFile);
    Total := 0;
    Passed := 0;
    Failed := 0;
    Skipped := 0;
    Problems := TJSONArray.Create;
    AResult.AddPair('problems', Problems);
    CollectCases(Document.DocumentElement, '', Problems, Total, Passed, Failed, Skipped);
    AResult.AddPair('total', TJSONNumber.Create(Total));
    AResult.AddPair('passed', TJSONNumber.Create(Passed));
    AResult.AddPair('failed', TJSONNumber.Create(Failed));
    AResult.AddPair('skipped', TJSONNumber.Create(Skipped));
    Document := nil;
  finally
    if Initialized then
      CoUninitialize;
  end;
end;

function RunTests(const AExe, AArgs, AWorkDir: string; ATimeoutMs: Cardinal; AStop: THandle): TJSONObject;
var
  Report, Args: string;
begin
  Report := TPath.Combine(TBridgeContext.IdeDir, 'dunitx-' + IntToStr(GetCurrentThreadId) + '.xml');
  if TFile.Exists(Report) then
    TFile.Delete(Report);
  Args := Trim(AArgs + ' --xmlfile:"' + Report + '" --exitbehavior:Continue');
  Result := RunProgram(AExe, Args, AWorkDir, ATimeoutMs, AStop);
  try
    Result.AddPair('reportFound', TJSONBool.Create(TFile.Exists(Report)));
    if TFile.Exists(Report) then
    begin
      ReadReport(Report, Result);
      TFile.Delete(Report);
    end;
  except
    Result.Free;
    raise;
  end;
end;

end.
