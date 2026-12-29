{
  SPDX-FileCopyrightText: 2026 Selahattin Erkoc
  SPDX-License-Identifier: MIT
}
unit BadgerPilot.Dialogs;

interface

uses
  System.SysUtils, System.Classes, System.JSON, System.SyncObjs, System.Generics.Collections,
  Winapi.Windows;

type
  TDialogButton = record
    Handle: HWND;
    Caption: string;
    ModalResult: Integer;
    Enabled: Boolean;
  end;

  TDialogInfo = class
  public
    Id: string;
    Handle: HWND;
    ClassName: string;
    Title: string;
    Text: string;
    Kind: string;
    Subject: string;
    Job: string;
    FirstSeen: string;
    FirstTick: UInt64;
    Buttons: TList<TDialogButton>;
    Decision: string;
    Reason: string;
    Clicked: string;
    ClickedBy: string;
    ClosedAt: string;
    constructor Create;
    destructor Destroy; override;
    function ToJson: TJSONObject;
  end;

  TDialogManager = class
  private
    FLock: TCriticalSection;
    FOpen: TObjectList<TDialogInfo>;
    FHistory: TObjectList<TDialogInfo>;
    FRules: TDictionary<string, TJSONObject>;
    FCounter: Integer;
    FActiveProject: string;
    procedure ScanNow(AFound: TObjectList<TDialogInfo>);
    function FindById(const AId: string): TDialogInfo;
    function Decide(AInfo: TDialogInfo; out AReason: string): string;
    function PolicyFor(const AScope, AProject: string): TJSONObject;
    function PolicyKey(const AScope, AProject: string): string;
    function PolicyFile: string;
    procedure LoadPolicy;
    procedure SavePolicy;
    function ClickAnswer(AInfo: TDialogInfo; const AAnswer, ABy: string): Boolean;
    procedure LogAnswer(AInfo: TDialogInfo);
    procedure SetActiveProject(const AValue: string);
  public
    property ActiveProject: string write SetActiveProject;
    constructor Create;
    destructor Destroy; override;
    procedure Update;
    function OpenCount: Integer;
    function List: TJSONArray;
    function History(AMax: Integer): TJSONArray;
    function Get(const AId: string): TJSONObject;
    function Respond(const AId, AAnswer, AButton: string): TJSONObject;
    function PolicyJson: TJSONObject;
    procedure SetPolicy(const AParams: TJSONObject);
  end;

var
  DialogManager: TDialogManager;

implementation

uses
  System.IOUtils, System.StrUtils, Winapi.Messages,
  Vcl.Controls, Vcl.Forms, Vcl.StdCtrls,
  BadgerPilot.Common, BadgerPilot.Config, BadgerPilot.Editor, BadgerPilot.Debugger;

const
  GraceMs = 400;
  MaxHistory = 200;
  ButtonTypeMask = $0F;
  CommandLinkStyle = $0E;
  DefaultCommandLinkStyle = $0F;

type
  TControlAccess = class(TControl);

constructor TDialogInfo.Create;
begin
  inherited Create;
  Buttons := TList<TDialogButton>.Create;
end;

destructor TDialogInfo.Destroy;
begin
  Buttons.Free;
  inherited;
end;

function TDialogInfo.ToJson: TJSONObject;
var
  Arr: TJSONArray;
  Item: TJSONObject;
  Button: TDialogButton;
begin
  Result := TJSONObject.Create;
  Result.AddPair('id', Id);
  Result.AddPair('hwnd', TJSONNumber.Create(Int64(Handle)));
  Result.AddPair('class', ClassName);
  Result.AddPair('title', Title);
  Result.AddPair('text', Text);
  Result.AddPair('type', Kind);
  Result.AddPair('subject', Subject);
  Result.AddPair('job', Job);
  Result.AddPair('seen', FirstSeen);
  Arr := TJSONArray.Create;
  Result.AddPair('buttons', Arr);
  for Button in Buttons do
  begin
    Item := TJSONObject.Create;
    Item.AddPair('id', TJSONNumber.Create(Int64(Button.Handle)));
    Item.AddPair('caption', Button.Caption);
    Item.AddPair('modalResult', TJSONNumber.Create(Button.ModalResult));
    Item.AddPair('enabled', TJSONBool.Create(Button.Enabled));
    Arr.AddElement(Item);
  end;
  Result.AddPair('decision', Decision);
  Result.AddPair('reason', Reason);
  if Clicked <> '' then
  begin
    Result.AddPair('clicked', Clicked);
    Result.AddPair('clickedBy', ClickedBy);
  end;
  if ClosedAt <> '' then
    Result.AddPair('closed', ClosedAt);
end;

function PlainCaption(const ACaption: string): string;
begin
  Result := Trim(StringReplace(ACaption, '&', '', [rfReplaceAll]));
end;

function WindowText(AWnd: HWND): string;
var
  Buffer: array[0..4095] of Char;
  Length: DWORD_PTR;
begin
  Length := 0;
  Buffer[0] := #0;
  SendMessageTimeout(AWnd, WM_GETTEXT, System.Length(Buffer), LPARAM(@Buffer[0]), SMTO_ABORTIFHUNG, 200, @Length);
  Result := Buffer;
end;

function WindowClassName(AWnd: HWND): string;
var
  Buffer: array[0..255] of Char;
begin
  Buffer[0] := #0;
  GetClassName(AWnd, Buffer, System.Length(Buffer));
  Result := Buffer;
end;

procedure AppendText(AInfo: TDialogInfo; const AText: string);
begin
  if Trim(AText) = '' then
    Exit;
  if AInfo.Text <> '' then
    AInfo.Text := AInfo.Text + sLineBreak;
  AInfo.Text := AInfo.Text + Trim(AText);
end;

procedure CollectVcl(AParent: TWinControl; AInfo: TDialogInfo);
var
  I: Integer;
  Control: TControl;
  Button: TDialogButton;
begin
  for I := 0 to AParent.ControlCount - 1 do
  begin
    Control := AParent.Controls[I];
    if not Control.Visible then
      Continue;
    if Control is TCustomButton then
    begin
      if not TWinControl(Control).HandleAllocated then
        Continue;
      Button.Handle := TWinControl(Control).Handle;
      Button.Caption := PlainCaption(TControlAccess(Control).Caption);
      Button.ModalResult := 0;
      if Control is TButton then
        Button.ModalResult := TButton(Control).ModalResult;
      Button.Enabled := Control.Enabled;
      AInfo.Buttons.Add(Button);
    end
    else if (Control is TCustomLabel) or (Control is TCustomStaticText) then
      AppendText(AInfo, TControlAccess(Control).Caption)
    else if Control is TCustomMemo then
      AppendText(AInfo, Copy(TCustomMemo(Control).Lines.Text, 1, 4000))
    else if Control is TWinControl then
      CollectVcl(TWinControl(Control), AInfo);
  end;
end;

function NativeChildProc(AWnd: HWND; AParam: LPARAM): BOOL; stdcall;
var
  Info: TDialogInfo;
  Cls, Value: string;
  Button: TDialogButton;
  Style: NativeInt;
begin
  Result := True;
  if not IsWindowVisible(AWnd) then
    Exit;
  Info := TDialogInfo(AParam);
  Cls := WindowClassName(AWnd);
  Value := WindowText(AWnd);
  if SameText(Cls, 'Button') then
  begin
    Style := GetWindowLongPtr(AWnd, GWL_STYLE) and ButtonTypeMask;
    if (Style = BS_PUSHBUTTON) or (Style = BS_DEFPUSHBUTTON) or (Style = CommandLinkStyle) or (Style = DefaultCommandLinkStyle) then
    begin
      Button.Handle := AWnd;
      Button.Caption := PlainCaption(Value);
      Button.ModalResult := GetDlgCtrlID(AWnd);
      Button.Enabled := IsWindowEnabled(AWnd);
      Info.Buttons.Add(Button);
    end;
  end
  else if SameText(Cls, 'Static') or SameText(Cls, 'Edit') then
    AppendText(Info, Value);
end;

type
  TNativeScan = record
    Found: TList<HWND>;
  end;
  PNativeScan = ^TNativeScan;

function NativeTopProc(AWnd: HWND; AParam: LPARAM): BOOL; stdcall;
var
  Pid: DWORD;
begin
  Result := True;
  Pid := 0;
  GetWindowThreadProcessId(AWnd, @Pid);
  if (Pid = GetCurrentProcessId) and IsWindowVisible(AWnd) and (WindowClassName(AWnd) = '#32770') then
    PNativeScan(AParam).Found.Add(AWnd);
end;

// The words come from lang\*.json; the order of the tests decides between dialogs that match several.
function Classify(const AClass, AText: string): string;
var
  Low: string;

  function Has(const AKind: string): Boolean;
  var
    Word: string;
  begin
    for Word in Words('dialogs', AKind) do
      if Pos(LowerCase(Word), Low) > 0 then
        Exit(True);
    Result := False;
  end;

begin
  Low := LowerCase(AText + ' ' + AClass);
  if (Pos('tcenotification', Low) > 0) or Has('license_or_security') then
    Exit('license_or_security');
  if Has('debugger_exception') then
    Exit('debugger_exception');
  // The English reload question also contains "overwrite", so reload is tested first. Only an explicit
  // reload wording counts, because a reload question is answered automatically.
  if Has('reload') then
    Exit('reload');
  if Has('overwrite') then
    Exit('overwrite');
  if Has('save') then
    Exit('save');
  if Has('discard') then
    Exit('discard');
  if Has('missing_file') then
    Exit('missing_file');
  if AClass = 'TProgressForm' then
    Exit('progress');
  Result := 'unknown';
end;

constructor TDialogManager.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FOpen := TObjectList<TDialogInfo>.Create;
  FHistory := TObjectList<TDialogInfo>.Create;
  FRules := TDictionary<string, TJSONObject>.Create;
  LoadPolicy;
end;

destructor TDialogManager.Destroy;
var
  Item: TJSONObject;
begin
  for Item in FRules.Values do
    Item.Free;
  FRules.Free;
  FHistory.Free;
  FOpen.Free;
  FLock.Free;
  inherited;
end;

procedure TDialogManager.ScanNow(AFound: TObjectList<TDialogInfo>);
var
  I: Integer;
  Form: TCustomForm;
  Info: TDialogInfo;
  Scan: TNativeScan;
  Wnd: HWND;
begin
  for I := 0 to Screen.CustomFormCount - 1 do
  begin
    Form := Screen.CustomForms[I];
    if not (Form.Visible and Form.HandleAllocated) then
      Continue;
    if not ((fsModal in Form.FormState) or (Form.ClassName = 'TMessageForm')) then
      Continue;
    Info := TDialogInfo.Create;
    AFound.Add(Info);
    Info.Handle := Form.Handle;
    Info.ClassName := Form.ClassName;
    Info.Title := TControlAccess(Form).Caption;
    CollectVcl(Form, Info);
  end;
  Scan.Found := TList<HWND>.Create;
  try
    EnumWindows(@NativeTopProc, LPARAM(@Scan));
    for Wnd in Scan.Found do
    begin
      Info := TDialogInfo.Create;
      AFound.Add(Info);
      Info.Handle := Wnd;
      Info.ClassName := '#32770';
      Info.Title := WindowText(Wnd);
      EnumChildWindows(Wnd, @NativeChildProc, LPARAM(Info));
    end;
  finally
    Scan.Found.Free;
  end;
  for Info in AFound do
    Info.Kind := Classify(Info.ClassName, Info.Title + ' ' + Info.Text);
end;

function TDialogManager.FindById(const AId: string): TDialogInfo;
var
  Item: TDialogInfo;
begin
  for Item in FOpen do
    if Item.Id = AId then
      Exit(Item);
  Result := nil;
end;

function TDialogManager.PolicyKey(const AScope, AProject: string): string;
begin
  if SameText(AScope, 'project') then
    Result := 'project:' + LowerCase(AProject)
  else
    Result := LowerCase(AScope);
end;

function TDialogManager.PolicyFor(const AScope, AProject: string): TJSONObject;
begin
  if not FRules.TryGetValue(PolicyKey(AScope, AProject), Result) then
    Result := nil;
end;

function TDialogManager.PolicyFile: string;
begin
  Result := TPath.Combine(TBridgeContext.BaseDir, 'policy.json');
end;

procedure TDialogManager.LoadPolicy;
var
  Value: TJSONValue;
  Pair: TJSONPair;
begin
  if not TFile.Exists(PolicyFile) then
    Exit;
  try
    Value := TJSONObject.ParseJSONValue(TFile.ReadAllText(PolicyFile, TEncoding.UTF8));
    try
      if Value is TJSONObject then
        for Pair in TJSONObject(Value) do
          if Pair.JsonValue is TJSONObject then
            FRules.AddOrSetValue(Pair.JsonString.Value, TJSONObject(Pair.JsonValue.Clone));
    finally
      Value.Free;
    end;
  except
    on Exception do
      ;
  end;
end;

procedure TDialogManager.SavePolicy;
var
  Root: TJSONObject;
  Pair: TPair<string, TJSONObject>;
begin
  Root := TJSONObject.Create;
  try
    for Pair in FRules do
      if Pair.Key <> 'session' then
        Root.AddPair(Pair.Key, TJSONObject(Pair.Value.Clone));
    WriteTextAtomic(PolicyFile, Root.ToJSON);
  finally
    Root.Free;
  end;
end;

procedure TDialogManager.SetPolicy(const AParams: TJSONObject);
var
  Scope, Project, Key: string;
  Rules: TJSONValue;
  Entry, Old: TJSONObject;
begin
  Scope := LowerCase(ParamStrOf(AParams, 'scope', 'session'));
  if (Scope <> 'session') and (Scope <> 'ide') and (Scope <> 'project') then
    raise EBridgeError.Create('bad_request', 'scope must be session, ide or project');
  FLock.Enter;
  try
    Project := ParamStrOf(AParams, 'project', FActiveProject);
  finally
    FLock.Leave;
  end;
  if (Scope = 'project') and (Project = '') then
    raise EBridgeError.Create('bad_request', 'scope "project" needs a project');
  Key := PolicyKey(Scope, Project);
  Rules := AParams.GetValue('policy');
  if not (Rules is TJSONObject) then
    raise EBridgeError.Create('bad_request', 'parameter "policy" must be an object');
  Entry := TJSONObject(Rules.Clone);
  FLock.Enter;
  try
    if FRules.TryGetValue(Key, Old) then
      Old.Free;
    FRules.AddOrSetValue(Key, Entry);
    SavePolicy;
  finally
    FLock.Leave;
  end;
end;

function TDialogManager.PolicyJson: TJSONObject;
var
  Defaults, Rules: TJSONObject;
  Pair: TPair<string, TJSONObject>;
begin
  Result := TJSONObject.Create;
  Defaults := TJSONObject.Create;
  Result.AddPair('defaults', Defaults);
  Defaults.AddPair('mode', 'auto');
  Defaults.AddPair('reload', 'yes');
  Defaults.AddPair('save', 'report');
  Defaults.AddPair('saveProject', 'no');
  Defaults.AddPair('discard', 'report');
  Defaults.AddPair('overwrite', 'report');
  Defaults.AddPair('missing_file', 'report');
  Defaults.AddPair('debugger_exception', 'report');
  Defaults.AddPair('unknown', 'report');
  Defaults.AddPair('license_or_security', 'report (cannot be changed)');
  Rules := TJSONObject.Create;
  Result.AddPair('rules', Rules);
  FLock.Enter;
  try
    for Pair in FRules do
      Rules.AddPair(Pair.Key, TJSONObject(Pair.Value.Clone));
  finally
    FLock.Leave;
  end;
end;

function TDialogManager.Decide(AInfo: TDialogInfo; out AReason: string): string;
var
  Rule, Name: string;
  Scope: string;
  Entry: TJSONObject;
  IsProjectFile, Conflict, Modified: Boolean;
begin
  AReason := '';
  if AInfo.Kind = 'license_or_security' then
  begin
    AReason := 'license and security dialogs are never answered by the policy';
    Exit('report');
  end;
  if AInfo.Kind = 'progress' then
    Exit('report');
  IsProjectFile := ContainsText(AInfo.Text, '.dproj') or ContainsText(AInfo.Text, '.groupproj');
  for var Phrase in Words('dialogs', 'project_group') do
    IsProjectFile := IsProjectFile or ContainsText(AInfo.Text, Phrase);
  Name := AInfo.Kind;
  if (Name = 'save') and IsProjectFile then
    Name := 'saveProject';
  Rule := '';
  for Scope in TArray<string>.Create('project', 'session', 'ide') do
  begin
    Entry := PolicyFor(Scope, FActiveProject);
    if Entry = nil then
      Continue;
    if ParamStrOf(Entry, 'mode') = 'report' then
    begin
      AReason := 'policy mode "report" (' + Scope + ')';
      Exit('report');
    end;
    if (Rule = '') and (ParamStrOf(Entry, Name) <> '') then
    begin
      Rule := ParamStrOf(Entry, Name);
      AReason := 'rule of scope ' + Scope;
    end;
  end;
  if Rule = '' then
  begin
    AReason := 'default rule';
    if Name = 'reload' then
      Rule := 'yes'
    else if Name = 'saveProject' then
      Rule := 'no'
    else
      Rule := 'report';
  end;
  if Name = 'reload' then
  begin
    Editors.Inspect(AInfo.Subject, AInfo.Text, Modified, Conflict);
    if Modified then
    begin
      Editors.BackupModified(AInfo.Subject);
      if not SameText(Rule, 'report') then
      begin
        AReason := 'unsaved editor changes exist, reloading would discard them';
        Exit('report');
      end;
    end;
  end;
  // Answering "no" to a project question also discards the unsaved units of the project,
  // and the IDE does not ask for them separately.
  if (AInfo.Kind = 'save') and not SameText(Rule, 'report') then
  begin
    Editors.Inspect('', '', Modified, Conflict);
    if Modified then
    begin
      Editors.BackupModified('');
      if Conflict and not SameText(Rule, 'no') then
      begin
        AReason := 'saving would overwrite files that are newer on disk';
        Exit('report');
      end;
      if AReason = 'default rule' then
      begin
        AReason := 'unsaved source changes exist';
        Exit('report');
      end;
    end;
  end;
  Result := Rule;
end;

function CaptionsFor(const AAnswer: string): TArray<string>;
begin
  Result := Words('buttons', LowerCase(AAnswer));
end;

function TDialogManager.ClickAnswer(AInfo: TDialogInfo; const AAnswer, ABy: string): Boolean;
var
  Wanted: string;
  Button: TDialogButton;
begin
  for Wanted in CaptionsFor(AAnswer) do
    for Button in AInfo.Buttons do
      if Button.Enabled and SameText(Button.Caption, Wanted) then
      begin
        Result := PostMessage(Button.Handle, BM_CLICK, 0, 0);
        if Result then
        begin
          AInfo.Clicked := Button.Caption;
          AInfo.ClickedBy := ABy;
        end;
        Exit;
      end;
  Result := False;
end;

procedure TDialogManager.LogAnswer(AInfo: TDialogInfo);
var
  Json: TJSONObject;
  Buttons: TJSONArray;
  Button: TDialogButton;
begin
  Json := TJSONObject.Create;
  try
    Json.AddPair('time', IsoNow);
    Json.AddPair('pid', TJSONNumber.Create(Int64(GetCurrentProcessId)));
    Json.AddPair('title', AInfo.Title);
    Json.AddPair('text', AInfo.Text);
    Buttons := TJSONArray.Create;
    Json.AddPair('buttons', Buttons);
    for Button in AInfo.Buttons do
      Buttons.Add(Button.Caption);
    Json.AddPair('decision', AInfo.Decision);
    Json.AddPair('reason', AInfo.Reason);
    Json.AddPair('clicked', AInfo.Clicked);
    Json.AddPair('by', AInfo.ClickedBy);
    Json.AddPair('job', AInfo.Job);
    AppendLine(TPath.Combine(TBridgeContext.BaseDir, 'prompts.log'), Json.ToJSON);
  finally
    Json.Free;
  end;
end;

procedure TDialogManager.SetActiveProject(const AValue: string);
begin
  FLock.Enter;
  try
    FActiveProject := AValue;
  finally
    FLock.Leave;
  end;
end;

procedure TDialogManager.Update;
var
  Found: TObjectList<TDialogInfo>;
  Fresh, Known, Item: TDialogInfo;
  I: Integer;
  Alive: Boolean;
  Reason, PromptFile: string;
  Waiting: TDialogInfo;
  Json: TJSONObject;
  Buttons: TJSONArray;
  Button: TDialogButton;
begin
  Found := TObjectList<TDialogInfo>.Create;
  try
    ScanNow(Found);
    FLock.Enter;
    try
      for I := FOpen.Count - 1 downto 0 do
      begin
        Known := FOpen[I];
        Alive := False;
        for Fresh in Found do
          if (Fresh.Handle = Known.Handle) and (Fresh.ClassName = Known.ClassName) then
            Alive := True;
        if Alive then
          Continue;
        Known.ClosedAt := IsoNow;
        FOpen.Extract(Known);
        FHistory.Add(Known);
        while FHistory.Count > MaxHistory do
          FHistory.Delete(0);
      end;
      while Found.Count > 0 do
      begin
        Fresh := Found[0];
        Found.Extract(Fresh);
        Known := nil;
        for Item in FOpen do
          if (Item.Handle = Fresh.Handle) and (Item.ClassName = Fresh.ClassName) then
            Known := Item;
        if Known <> nil then
        begin
          Known.Text := Fresh.Text;
          Known.Title := Fresh.Title;
          Known.Kind := Fresh.Kind;
          Known.Buttons.Clear;
          Known.Buttons.AddRange(Fresh.Buttons.ToArray);
          Fresh.Free;
        end
        else
        begin
          Inc(FCounter);
          Fresh.Id := 'd' + IntToStr(FCounter);
          Fresh.FirstSeen := IsoNow;
          Fresh.FirstTick := GetTickCount64;
          Fresh.Job := TBridgeContext.JobId;
          Fresh.Subject := Editors.FileInText(Fresh.Text + ' ' + Fresh.Title);
          FOpen.Add(Fresh);
        end;
      end;
      Waiting := nil;
      for Item in FOpen do
      begin
        if (Item.Decision = '') and (GetTickCount64 - Item.FirstTick >= GraceMs) and (Item.Kind <> 'progress') then
        begin
          Item.Decision := Decide(Item, Reason);
          Item.Reason := Reason;
          if not SameText(Item.Decision, 'report') then
          begin
            if not ClickAnswer(Item, Item.Decision, 'policy') then
              Item.Reason := Item.Reason + '; no matching button';
          end;
          if (Item.Kind = 'debugger_exception') and (Debugger <> nil) then
            Debugger.NoteException(Item.Text);
          LogAnswer(Item);
        end;
        if (Item.Kind <> 'progress') and (Item.Clicked = '') then
          Waiting := Item;
      end;
      PromptFile := TPath.Combine(TBridgeContext.IdeDir, 'prompt.json');
      if Waiting = nil then
      begin
        if TFile.Exists(PromptFile) then
          TFile.Delete(PromptFile);
      end
      else
      begin
        Json := TJSONObject.Create;
        try
          Buttons := TJSONArray.Create;
          Json.AddPair('buttons', Buttons);
          for Button in Waiting.Buttons do
            Buttons.Add(Button.Caption);
          Json.AddPair('id', Waiting.Id);
          Json.AddPair('time', Waiting.FirstSeen);
          Json.AddPair('title', Waiting.Title);
          Json.AddPair('text', Waiting.Text);
          Json.AddPair('type', Waiting.Kind);
          WriteTextAtomic(PromptFile, Json.ToJSON);
        finally
          Json.Free;
        end;
      end;
    finally
      FLock.Leave;
    end;
  finally
    Found.Free;
  end;
end;

function TDialogManager.OpenCount: Integer;
var
  Item: TDialogInfo;
begin
  Result := 0;
  FLock.Enter;
  try
    for Item in FOpen do
      if (Item.Kind <> 'progress') and (Item.Clicked = '') then
        Inc(Result);
  finally
    FLock.Leave;
  end;
end;

function TDialogManager.List: TJSONArray;
var
  Item: TDialogInfo;
begin
  Result := TJSONArray.Create;
  FLock.Enter;
  try
    for Item in FOpen do
      Result.AddElement(Item.ToJson);
  finally
    FLock.Leave;
  end;
end;

function TDialogManager.History(AMax: Integer): TJSONArray;
var
  I, First: Integer;
begin
  Result := TJSONArray.Create;
  FLock.Enter;
  try
    First := FHistory.Count - AMax;
    if First < 0 then
      First := 0;
    for I := First to FHistory.Count - 1 do
      Result.AddElement(FHistory[I].ToJson);
  finally
    FLock.Leave;
  end;
end;

function TDialogManager.Get(const AId: string): TJSONObject;
var
  Item: TDialogInfo;
begin
  FLock.Enter;
  try
    Item := FindById(AId);
    if Item = nil then
      for Item in FHistory do
        if Item.Id = AId then
          Exit(Item.ToJson);
    if (Item = nil) or (Item.Id <> AId) then
      raise EBridgeError.Create('not_found', 'no dialog ' + AId);
    Result := Item.ToJson;
  finally
    FLock.Leave;
  end;
end;

function TDialogManager.Respond(const AId, AAnswer, AButton: string): TJSONObject;
var
  Item: TDialogInfo;
  Button: TDialogButton;
  Done: Boolean;
begin
  FLock.Enter;
  try
    Item := FindById(AId);
    if Item = nil then
      raise EBridgeError.Create('not_found', 'no open dialog ' + AId);
    Done := False;
    if AButton <> '' then
    begin
      for Button in Item.Buttons do
        if Button.Enabled and (SameText(Button.Caption, PlainCaption(AButton)) or (IntToStr(Button.Handle) = AButton)) then
        begin
          Done := PostMessage(Button.Handle, BM_CLICK, 0, 0);
          Item.Clicked := Button.Caption;
          Item.ClickedBy := 'client';
          Break;
        end;
    end
    else
      Done := ClickAnswer(Item, AAnswer, 'client');
    if not Done then
      raise EBridgeError.Create('no_button', 'the dialog has no enabled button for this answer');
    if AButton <> '' then
      Item.Decision := 'button'
    else
      Item.Decision := AAnswer;
    Item.Reason := 'answered by client';
    LogAnswer(Item);
    Result := Item.ToJson;
  finally
    FLock.Leave;
  end;
end;

end.
