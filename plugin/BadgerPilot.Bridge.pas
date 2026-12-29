{
  SPDX-FileCopyrightText: 2026 Selahattin Erkoc
  SPDX-License-Identifier: MIT
}
unit BadgerPilot.Bridge;

interface

procedure Register;

implementation

uses
  System.SysUtils, System.Classes, System.IOUtils, System.JSON,
  System.Diagnostics, System.DateUtils, System.Generics.Collections, System.Rtti, System.TypInfo,
  Winapi.Windows, Vcl.Controls, Vcl.Forms, Vcl.ExtCtrls, Vcl.StdCtrls, Vcl.Menus, Vcl.ActnList, Vcl.Clipbrd, ToolsAPI,
  BadgerPilot.Common, BadgerPilot.Config, BadgerPilot.Dialogs, BadgerPilot.Editor, BadgerPilot.Debugger, BadgerPilot.Server, BadgerPilot.Messages, BadgerPilot.Project, BadgerPilot.Clipboard;

type
  TBridge = class
  private
    FTimer: TTimer;
    FBase: string;
    FDir: string;
    FBusy: Boolean;
    FStarted: TDateTime;
    FTick: Integer;
    FJobs: TJobStore;
    FServer: TPipeServer;
    FPipeName: string;
    FPendingJob: string;
    FPendingRequest: string;
    function InfoJson: TJSONObject;
    procedure WriteInfo;
    procedure Poll;
    function FilePath(const AName: string): string;
    procedure Tick(Sender: TObject);
    procedure Process(const ARequestFile: string);
    function Execute(const AText: string): TJSONObject;
    procedure RunPendingJob;
    function HandleCommand(const ACommand: string; const AParams: TJSONObject): TJSONValue;
    procedure ClearOutputs;
    procedure Finish(const AResult: TJSONObject);
    function FindProject(const AFile: string): IOTAProject;
    function CollectProjects(const AFile: string; AAll: Boolean;
      AProjects: TList<IOTAProject>; out AError: string): Boolean;
    procedure Select(const AProject: IOTAProject; const AConfig, APlatform: string);
    function BuildOne(const AProject: IOTAProject; AMode: TOTACompileMode;
      const AConfig, APlatform: string; const AItems: TJSONArray): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
  end;

var
  Bridge: TBridge;

function MakePtr(AType: PTypeInfo; APtr: Pointer): TValue;
begin
  TValue.Make(@APtr, AType, Result);
end;

function PtrOf(const AValue: TValue): Pointer;
begin
  if AValue.IsEmpty then
    Result := nil
  else
    Result := PPointer(AValue.GetReferenceToRawData)^;
end;

procedure CollectTrees(const AParent: TWinControl; AList: TList<TWinControl>);
var
  I: Integer;
  C: TControl;
begin
  for I := 0 to AParent.ControlCount - 1 do
  begin
    C := AParent.Controls[I];
    if C is TWinControl then
    begin
      if (Pos('VirtualStringTree', C.ClassName) > 0) or (Pos('VirtualDrawTree', C.ClassName) > 0) then
        AList.Add(TWinControl(C));
      CollectTrees(TWinControl(C), AList);
    end;
  end;
end;

procedure ReadTree(const ATree: TWinControl; ATexts, ADiag: TStrings);
var
  Ctx: TRttiContext;
  T: TRttiType;
  GetFirst, GetNext: TRttiMethod;
  TextProp: TRttiIndexedProperty;
  Pars: TArray<TRttiParameter>;
  Node: Pointer;
  V: TValue;
  Guard: Integer;
  C: TClass;
begin
  C := ATree.ClassType;
  while C <> nil do
  begin
    ADiag.Add('  class ' + C.ClassName + ' in ' + C.UnitName);
    C := C.ClassParent;
  end;
  Ctx := TRttiContext.Create;
  T := Ctx.GetType(ATree.ClassType);
  GetFirst := T.GetMethod('GetFirst');
  GetNext := T.GetMethod('GetNext');
  TextProp := T.GetIndexedProperty('Text');
  ADiag.Add(Format('  rtti: GetFirst=%s GetNext=%s Text=%s',
    [BoolToStr(GetFirst <> nil, True), BoolToStr(GetNext <> nil, True), BoolToStr(TextProp <> nil, True)]));
  if (GetFirst = nil) or (GetNext = nil) or (TextProp = nil) then
    Exit;
  Pars := GetFirst.GetParameters;
  if Length(Pars) = 0 then
    V := GetFirst.Invoke(ATree, [])
  else
    V := GetFirst.Invoke(ATree, [TValue.From<Boolean>(False)]);
  Node := PtrOf(V);
  Guard := 0;
  while (Node <> nil) and (Guard < 20000) do
  begin
    Inc(Guard);
    try
      V := TextProp.GetValue(ATree, [
        MakePtr(TextProp.ReadMethod.GetParameters[0].ParamType.Handle, Node),
        TValue.From<Integer>(0)]);
      ATexts.Add(V.ToString);
    except
      on E: Exception do
      begin
        ADiag.Add('  text failed: ' + E.ClassName + ': ' + E.Message);
        Break;
      end;
    end;
    Pars := GetNext.GetParameters;
    if Length(Pars) > 1 then
      V := GetNext.Invoke(ATree, [MakePtr(Pars[0].ParamType.Handle, Node), TValue.From<Boolean>(False)])
    else
      V := GetNext.Invoke(ATree, [MakePtr(Pars[0].ParamType.Handle, Node)]);
    Node := PtrOf(V);
  end;
  ADiag.Add(Format('  nodes read: %d', [ATexts.Count]));
end;

procedure DumpMenu(const AItem: TMenuItem; const AIndent: string; ADiag: TStrings);
var
  I: Integer;
begin
  for I := 0 to AItem.Count - 1 do
  begin
    ADiag.Add(AIndent + 'item [' + AItem[I].Caption + '] name=' + AItem[I].Name +
      ' enabled=' + BoolToStr(AItem[I].Enabled, True) + ' hasAction=' + BoolToStr(AItem[I].Action <> nil, True));
    DumpMenu(AItem[I], AIndent + '  ', ADiag);
  end;
end;

function InheritsFromName(AClass: TClass; const AName: string): Boolean;
begin
  Result := False;
  while AClass <> nil do
  begin
    if AClass.ClassName = AName then
      Exit(True);
    AClass := AClass.ClassParent;
  end;
end;

procedure DumpControls(const AParent: TWinControl; const AIndent: string; ADiag: TStrings);
var
  I: Integer;
  C: TControl;
begin
  for I := 0 to AParent.ControlCount - 1 do
  begin
    C := AParent.Controls[I];
    ADiag.Add(AIndent + C.ClassName + ' name=' + C.Name + ' visible=' + BoolToStr(C.Visible, True) +
      ' baseTree=' + BoolToStr(InheritsFromName(C.ClassType, 'TBaseVirtualTree'), True));
    if C is TWinControl then
      DumpControls(TWinControl(C), AIndent + '  ', ADiag);
  end;
end;

procedure DumpForm(const AForm: TForm; ADiag: TStrings);
var
  I, K: Integer;
  Comp: TComponent;
  Act: TCustomActionList;
begin
  ADiag.Add('controls:');
  DumpControls(AForm, '  ', ADiag);
  ADiag.Add('components:');
  for I := 0 to AForm.ComponentCount - 1 do
  begin
    Comp := AForm.Components[I];
    ADiag.Add('  ' + Comp.ClassName + ' name=' + Comp.Name);
    if Comp is TPopupMenu then
      DumpMenu(TPopupMenu(Comp).Items, '    ', ADiag);
    if Comp is TCustomActionList then
    begin
      Act := TCustomActionList(Comp);
      for K := 0 to Act.ActionCount - 1 do
        if Act.Actions[K] is TCustomAction then
          ADiag.Add('    action ' + Act.Actions[K].Name + ' [' + TCustomAction(Act.Actions[K]).Caption + ']')
        else
          ADiag.Add('    action ' + Act.Actions[K].Name);
    end;
  end;
end;

procedure ReadByCopy(const AForm: TForm; ATexts, ADiag: TStrings);
const
  Sentinel = '<<badgerpilot-no-copy>>';
  Attempts = 3;
var
  SelectAll, CopyItem: TComponent;
  Got: string;
begin
  SelectAll := AForm.FindComponent('EditSelectAll');
  CopyItem := AForm.FindComponent('EditCopyItem');
  if not (SelectAll is TMenuItem) or not (CopyItem is TMenuItem) then
  begin
    ADiag.Add('copy: menu items not found');
    Exit;
  end;
  Got := '';
  if not BorrowClipboard(
    procedure
    var
      I: Integer;
    begin
      // Programs outside the lock can still open the clipboard at any moment.
      for I := 1 to Attempts do
      try
        Clipboard.AsText := Sentinel;
        TMenuItem(SelectAll).Click;
        TMenuItem(CopyItem).Click;
        Got := Clipboard.AsText;
        if (Got <> '') and (Got <> Sentinel) then
          Break;
        Sleep(100);
      except
        on E: Exception do
        begin
          ADiag.Add('copy: ' + E.Message);
          Sleep(100);
        end;
      end;
    end) then
    ADiag.Add('copy: clipboard not available');
  if (Got = '') or (Got = Sentinel) then
    ADiag.Add('copy: nothing copied')
  else
  begin
    ATexts.Text := Got;
    ADiag.Add(Format('copy: %d lines', [ATexts.Count]));
  end;
end;

procedure ReadMessages(ATexts, ADiag: TStrings);
var
  I, K: Integer;
  Trees: TList<TWinControl>;
  Own: TStringList;
begin
  try
    for I := 0 to Screen.FormCount - 1 do
      if Screen.Forms[I].ClassName = 'TMessageViewForm' then
      begin
        ADiag.Add('form ' + Screen.Forms[I].ClassName + ' visible=' + BoolToStr(Screen.Forms[I].Visible, True));
        ReadByCopy(Screen.Forms[I], ATexts, ADiag);
        if GetEnvironmentVariable('BADGERPILOT_DIAG') <> '1' then
          Continue;
        DumpForm(Screen.Forms[I], ADiag);
        Trees := TList<TWinControl>.Create;
        try
          CollectTrees(Screen.Forms[I], Trees);
          ADiag.Add('trees: ' + IntToStr(Trees.Count));
          for K := 0 to Trees.Count - 1 do
          begin
            ADiag.Add(Format('tree %d: %s visible=%s', [K, Trees[K].ClassName, BoolToStr(Trees[K].Visible, True)]));
            Own := TStringList.Create;
            try
              ReadTree(Trees[K], Own, ADiag);
              ATexts.AddStrings(Own);
            finally
              Own.Free;
            end;
          end;
        finally
          Trees.Free;
        end;
      end;
  except
    on E: Exception do
      ADiag.Add('read failed: ' + E.ClassName + ': ' + E.Message);
  end;
end;

function CountSeverity(ADiagnostics: TJSONArray; const ASeverities: array of string): Integer;
var
  Item: TJSONValue;
  Severity, Wanted: string;
begin
  Result := 0;
  for Item in ADiagnostics do
    if Item.TryGetValue<string>('severity', Severity) then
      for Wanted in ASeverities do
        if Severity = Wanted then
          Inc(Result);
end;

constructor TBridge.Create;
begin
  inherited Create;
  FBase := ExchangeDir;
  FDir := TPath.Combine(TPath.Combine(FBase, 'ides'), IntToStr(GetCurrentProcessId));
  if TDirectory.Exists(FDir) then
    TDirectory.Delete(FDir, True);
  TDirectory.CreateDirectory(FDir);
  FStarted := Now;
  TBridgeContext.BaseDir := FBase;
  TBridgeContext.IdeDir := FDir;
  Editors := TEditorSync.Create;
  Debugger := TDebugController.Create;
  DialogManager := TDialogManager.Create;
  FJobs := TJobStore.Create;
  FPipeName := '\\.\pipe\BadgerPilot.' + IntToStr(GetCurrentProcessId);
  FServer := TPipeServer.Create(FPipeName, HandleCommand, FJobs);
  WriteInfo;
  FTimer := TTimer.Create(nil);
  FTimer.Interval := 250;
  FTimer.OnTimer := Tick;
  FTimer.Enabled := True;
end;

destructor TBridge.Destroy;
begin
  FTimer.Enabled := False;
  FTimer.Free;
  FServer.Free;
  FJobs.Free;
  FreeAndNil(DialogManager);
  FreeAndNil(Debugger);
  FreeAndNil(Editors);
  try
    if TDirectory.Exists(FDir) then
      TDirectory.Delete(FDir, True);
  except
    on Exception do
      ;
  end;
  inherited Destroy;
end;

function TBridge.InfoJson: TJSONObject;
var
  Modules: IOTAModuleServices;
  Group: IOTAProjectGroup;
  Arr: TJSONArray;
  I: Integer;
begin
  Result := TJSONObject.Create;
  var Loaded := TJSONArray.Create;
  Result.AddPair('languages', Loaded);
  for var Language in Languages do
    Loaded.Add(Language);
  Result.AddPair('pid', TJSONNumber.Create(Int64(GetCurrentProcessId)));
  Result.AddPair('exe', ParamStr(0));
  Result.AddPair('version', TJSONNumber.Create(2));
  Result.AddPair('pipe', FPipeName);
  Result.AddPair('busy', TJSONBool.Create(FBusy));
  Result.AddPair('started', DateToISO8601(FStarted, False));
  Result.AddPair('updated', DateToISO8601(Now, False));
  if Application.MainForm <> nil then
  begin
    Result.AddPair('hwnd', TJSONNumber.Create(Int64(Application.MainForm.Handle)));
    Result.AddPair('title', Application.MainForm.Caption);
  end;
  Arr := TJSONArray.Create;
  Result.AddPair('projects', Arr);
  Modules := BorlandIDEServices as IOTAModuleServices;
  Group := Modules.MainProjectGroup;
  if Group <> nil then
  begin
    Result.AddPair('group', Group.FileName);
    if Group.ActiveProject <> nil then
      Result.AddPair('active', Group.ActiveProject.FileName);
    for I := 0 to Group.ProjectCount - 1 do
      Arr.Add(Group.Projects[I].FileName);
  end;
end;

procedure TBridge.WriteInfo;
var
  Json: TJSONObject;
begin
  try
    Json := InfoJson;
    try
      TFile.WriteAllText(FilePath('info.json'), Json.ToJSON, TEncoding.UTF8);
    finally
      Json.Free;
    end;
  except
    on Exception do
      ;
  end;
end;

procedure TBridge.Poll;
var
  Modules: IOTAModuleServices;
  Project: IOTAProject;
begin
  try
    DialogManager.Update;
  except
    on E: Exception do
      AppendLine(FilePath('bridge.log'), IsoNow + ' dialogs: ' + E.ClassName + ': ' + E.Message);
  end;
  if FBusy then
    Exit;
  try
    Debugger.Refresh;
    if FTick mod 4 = 0 then
    begin
      Editors.Observe;
      ObserveProjects;
      Modules := BorlandIDEServices as IOTAModuleServices;
      Project := Modules.GetActiveProject;
      if Project <> nil then
        DialogManager.ActiveProject := Project.FileName;
    end;
  except
    on E: Exception do
      AppendLine(FilePath('bridge.log'), IsoNow + ' poll: ' + E.ClassName + ': ' + E.Message);
  end;
end;

function TBridge.FilePath(const AName: string): string;
begin
  Result := TPath.Combine(FDir, AName);
end;

procedure TBridge.Tick(Sender: TObject);
var
  RequestFile: string;
begin
  Inc(FTick);
  Poll;
  if FBusy then
    Exit;
  if FPendingJob <> '' then
  begin
    RunPendingJob;
    Exit;
  end;
  RequestFile := FilePath('build.request');
  if not TFile.Exists(RequestFile) then
  begin
    if FTick mod 8 = 0 then
      WriteInfo;
    Exit;
  end;
  FBusy := True;
  try
    WriteInfo;
    Process(RequestFile);
  finally
    FBusy := False;
    WriteInfo;
  end;
end;

procedure TBridge.ClearOutputs;
var
  Name: string;
begin
  for Name in TArray<string>.Create('build.done', 'build.result', 'build.log', 'build.diag') do
    if TFile.Exists(FilePath(Name)) then
      TFile.Delete(FilePath(Name));
end;

procedure TBridge.Finish(const AResult: TJSONObject);
begin
  TFile.WriteAllText(FilePath('build.result'), AResult.ToJSON, TEncoding.UTF8);
  if TFile.Exists(FilePath('build.running')) then
    TFile.Delete(FilePath('build.running'));
  TFile.WriteAllText(FilePath('build.done'), '', TEncoding.UTF8);
end;

function TBridge.FindProject(const AFile: string): IOTAProject;
var
  Modules: IOTAModuleServices;
  Group: IOTAProjectGroup;
  I: Integer;
  Wanted: string;
begin
  Result := nil;
  Modules := BorlandIDEServices as IOTAModuleServices;
  Group := Modules.MainProjectGroup;
  if Group = nil then
    Exit;
  Wanted := TPath.GetFullPath(AFile);
  for I := 0 to Group.ProjectCount - 1 do
    if SameText(TPath.GetFullPath(Group.Projects[I].FileName), Wanted) then
      Exit(Group.Projects[I]);
end;

function TBridge.CollectProjects(const AFile: string; AAll: Boolean;
  AProjects: TList<IOTAProject>; out AError: string): Boolean;
var
  Modules: IOTAModuleServices;
  Group: IOTAProjectGroup;
  Project: IOTAProject;
  I: Integer;
begin
  Result := False;
  AError := '';
  Modules := BorlandIDEServices as IOTAModuleServices;
  if AAll then
  begin
    Group := Modules.MainProjectGroup;
    if Group = nil then
    begin
      AError := 'no project group is open';
      Exit;
    end;
    for I := 0 to Group.ProjectCount - 1 do
      AProjects.Add(Group.Projects[I]);
    Result := AProjects.Count > 0;
    if not Result then
      AError := 'the project group is empty';
    Exit;
  end;
  if AFile = '' then
  begin
    Project := Modules.GetActiveProject;
    if Project = nil then
    begin
      AError := 'no active project';
      Exit;
    end;
  end
  else
  begin
    Project := FindProject(AFile);
    if (Project = nil) and TFile.Exists(AFile) then
    begin
      (BorlandIDEServices as IOTAActionServices).OpenProject(AFile, True);
      Project := FindProject(AFile);
    end;
    if Project = nil then
    begin
      AError := 'project not found: ' + AFile;
      Exit;
    end;
  end;
  AProjects.Add(Project);
  Result := True;
end;

procedure TBridge.Select(const AProject: IOTAProject; const AConfig, APlatform: string);
var
  Configs: IOTAProjectOptionsConfigurations;
  I: Integer;
begin
  if (AConfig <> '') and Supports(AProject.ProjectOptions, IOTAProjectOptionsConfigurations, Configs) then
    for I := 0 to Configs.ConfigurationCount - 1 do
      if SameText(Configs.Configurations[I].Name, AConfig) then
      begin
        Configs.ActiveConfiguration := Configs.Configurations[I];
        Break;
      end;
  if (APlatform <> '') and not SameText(AProject.CurrentPlatform, APlatform) then
    AProject.CurrentPlatform := APlatform;
end;

function TBridge.BuildOne(const AProject: IOTAProject; AMode: TOTACompileMode;
  const AConfig, APlatform: string; const AItems: TJSONArray): Boolean;
var
  Item: TJSONObject;
  Watch: TStopwatch;
  Outcome, Line: string;
  Texts, Diag: TStringList;
  Msgs: TJSONArray;
begin
  Item := TJSONObject.Create;
  AItems.AddElement(Item);
  Item.AddPair('file', AProject.FileName);
  Watch := TStopwatch.StartNew;
  Result := False;
  try
    Select(AProject, AConfig, APlatform);
    Item.AddPair('config', AConfig);
    Item.AddPair('platform', AProject.CurrentPlatform);
    Result := AProject.ProjectBuilder.BuildProject(AMode, True, True);
    Outcome := 'ok';
    if not Result then
      Outcome := 'failed';
  except
    on E: Exception do
      Outcome := 'exception: ' + E.ClassName + ': ' + E.Message;
  end;
  Item.AddPair('result', Outcome);
  Texts := TStringList.Create;
  Diag := TStringList.Create;
  try
    Diag.Add('project ' + AProject.FileName);
    ReadMessages(Texts, Diag);
    Msgs := TJSONArray.Create;
    Item.AddPair('messages', Msgs);
    for Line in Texts do
      Msgs.Add(Line);
    var Found := Diagnostics(Texts, AProject.FileName);
    Item.AddPair('diagnostics', Found);
    Item.AddPair('errors', TJSONNumber.Create(CountSeverity(Found, ['error', 'fatal'])));
    Item.AddPair('warnings', TJSONNumber.Create(CountSeverity(Found, ['warning'])));
    Item.AddPair('hints', TJSONNumber.Create(CountSeverity(Found, ['hint'])));
    TFile.AppendAllText(FilePath('build.diag'), Diag.Text, TEncoding.UTF8);
  finally
    Diag.Free;
    Texts.Free;
  end;
  Item.AddPair('seconds', TJSONNumber.Create(Watch.ElapsedMilliseconds / 1000));
end;

procedure TBridge.Process(const ARequestFile: string);
var
  Text: string;
  Res: TJSONObject;
begin
  try
    Text := TFile.ReadAllText(ARequestFile, TEncoding.UTF8);
  except
    Exit;
  end;
  TFile.Delete(ARequestFile);
  ClearOutputs;
  TFile.WriteAllText(FilePath('build.running'), '', TEncoding.UTF8);
  Res := Execute(Text);
  try
    Finish(Res);
  finally
    Res.Free;
  end;
end;

function TBridge.Execute(const AText: string): TJSONObject;
var
  ProjectFile, Config, APlatform, ModeName, Error: string;
  Value: TJSONValue;
  Request, Res: TJSONObject;
  Items: TJSONArray;
  Projects: TList<IOTAProject>;
  Project: IOTAProject;
  Mode: TOTACompileMode;
  All, AllOk, AddToGroup, Opened: Boolean;
  Command: string;
  Watch: TStopwatch;
  SyncFirst: Boolean;
  Conflicts, Reloaded: TJSONArray;
begin
  Watch := TStopwatch.StartNew;
  Res := TJSONObject.Create;
  Result := Res;
  try
    Items := TJSONArray.Create;
    Res.AddPair('projects', Items);
    Value := TJSONObject.ParseJSONValue(AText);
    try
      if not (Value is TJSONObject) then
      begin
        Res.AddPair('ok', TJSONBool.Create(False));
        Res.AddPair('error', 'the request is not a JSON object');
        Exit;
      end;
      Request := TJSONObject(Value);
      ProjectFile := ParamStrOf(Request, 'project');
      Config := ParamStrOf(Request, 'config');
      APlatform := ParamStrOf(Request, 'platform');
      ModeName := ParamStrOf(Request, 'mode', 'build');
      Command := ParamStrOf(Request, 'command', 'build');
      AddToGroup := ParamBoolOf(Request, 'add');
      SyncFirst := ParamBoolOf(Request, 'sync', True);
      All := SameText(ProjectFile, 'all');
      if All then
        ProjectFile := '';
      if SameText(ModeName, 'make') then
        Mode := cmOTAMake
      else
        Mode := cmOTABuild;
    finally
      Value.Free;
    end;
    if SameText(Command, 'status') then
    begin
      Res.AddPair('ok', TJSONBool.Create(True));
      Res.AddPair('ide', InfoJson);
      Exit;
    end;
    if SameText(Command, 'open') then
    begin
      ForgetProjects;
      Opened := (BorlandIDEServices as IOTAActionServices).OpenProject(ProjectFile, not AddToGroup);
      Res.AddPair('ok', TJSONBool.Create(Opened));
      if not Opened then
        Res.AddPair('error', 'could not open: ' + ProjectFile);
      Res.AddPair('ide', InfoJson);
      Exit;
    end;
    if (BorlandIDEServices as IOTADebuggerServices).ProcessCount > 0 then
    begin
      Res.AddPair('ok', TJSONBool.Create(False));
      Res.AddPair('error', 'a program is being debugged, stop it before building');
      Exit;
    end;
    if SyncFirst then
      if not Editors.Sync(Conflicts, Reloaded) then
      begin
        Res.AddPair('ok', TJSONBool.Create(False));
        Res.AddPair('error', 'editor conflicts: unsaved editor changes and newer files on disk');
        Res.AddPair('conflicts', Conflicts);
        Res.AddPair('reloaded', Reloaded);
        Exit;
      end
      else
      begin
        Conflicts.Free;
        Res.AddPair('reloaded', Reloaded);
      end;
    Projects := TList<IOTAProject>.Create;
    try
      if not CollectProjects(ProjectFile, All, Projects, Error) then
      begin
        Res.AddPair('ok', TJSONBool.Create(False));
        Res.AddPair('error', Error);
        Exit;
      end;
      AllOk := True;
      for Project in Projects do
        if not BuildOne(Project, Mode, Config, APlatform, Items) then
          AllOk := False;
    finally
      Projects.Free;
    end;
    Res.AddPair('ok', TJSONBool.Create(AllOk));
    Res.AddPair('seconds', TJSONNumber.Create(Watch.ElapsedMilliseconds / 1000));
  except
    Res.Free;
    raise;
  end;
end;

procedure TBridge.RunPendingJob;
var
  Job, Text: string;
  Res: TJSONObject;
begin
  Job := FPendingJob;
  Text := FPendingRequest;
  FBusy := True;
  TBridgeContext.JobId := Job;
  try
    ClearOutputs;
    WriteInfo;
    try
      Res := Execute(Text);
      try
        FJobs.Complete(Job, Res.ToJSON);
      finally
        Res.Free;
      end;
    except
      on E: Exception do
      begin
        Res := TJSONObject.Create;
        try
          Res.AddPair('ok', TJSONBool.Create(False));
          Res.AddPair('error', E.ClassName + ': ' + E.Message);
          FJobs.Complete(Job, Res.ToJSON);
        finally
          Res.Free;
        end;
      end;
    end;
  finally
    FPendingJob := '';
    TBridgeContext.JobId := '';
    FBusy := False;
    WriteInfo;
  end;
end;

function TBridge.HandleCommand(const ACommand: string; const AParams: TJSONObject): TJSONValue;
var
  Request, Item: TJSONObject;
  ReadOnly: Boolean;
begin
  if (ACommand = 'ping') or (ACommand = 'status') then
  begin
    Item := InfoJson;
    Item.AddPair('dialogs', TJSONNumber.Create(DialogManager.OpenCount));
    Item.AddPair('debugger', Debugger.Snapshot);
    Exit(Item);
  end;
  if FBusy or (FPendingJob <> '') then
    raise EBridgeError.Create('busy', 'the IDE is building');
  ReadOnly := (ACommand = 'editor.list') or (ACommand = 'editor.active') or (ACommand = 'editor.read') or
    (ACommand = 'editor.selection') or (ACommand = 'editor.modified') or (ACommand = 'editor.conflicts') or
    (ACommand = 'project.info') or (ACommand = 'project.target') or (ACommand = 'project.option.get') or
    ACommand.StartsWith('debug.');
  if not ReadOnly and (DialogManager.OpenCount > 0) then
    raise EBridgeError.Create('dialog_open', 'a dialog is open, answer it first (prompt.list)');
  if (ACommand = 'build') or (ACommand = 'open') then
  begin
    Request := TJSONObject(AParams.Clone);
    try
      Request.RemovePair('command').Free;
      Request.AddPair('command', ACommand);
      FPendingRequest := Request.ToJSON;
    finally
      Request.Free;
    end;
    FPendingJob := FJobs.NewJob;
    Item := TJSONObject.Create;
    Item.AddPair('job', FPendingJob);
    Exit(Item);
  end;
  if ACommand.StartsWith('editor.') then
    Exit(Editors.Handle(ACommand, AParams));
  if ACommand.StartsWith('debug.') then
    Exit(Debugger.Handle(ACommand, AParams));
  if ACommand.StartsWith('project.') then
    Exit(HandleProject(ACommand, AParams));
  raise EBridgeError.Create('unsupported', 'unknown command: ' + ACommand);
end;

procedure Register;
begin
  if Bridge = nil then
    Bridge := TBridge.Create;
end;

initialization

finalization
  Bridge.Free;
  Bridge := nil;

end.
