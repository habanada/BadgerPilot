{
  SPDX-FileCopyrightText: 2026 Selahattin Erkoc
  SPDX-License-Identifier: MIT
}
unit BadgerPilot.Editor;

interface

uses
  System.SysUtils, System.Classes, System.JSON, System.SyncObjs, System.Generics.Collections,
  ToolsAPI;

type
  TEditorEntry = record
    Module: IOTAModule;
    Editor: IOTASourceEditor;
    FileName: string;
  end;

  TEditorSync = class
  private
    FLock: TCriticalSection;
    FBase: TDictionary<string, string>;
    FNames: TStringList;
    function Sources: TArray<TEditorEntry>;
    function Find(const AFile: string; out AEntry: TEditorEntry): Boolean;
    function Required(const AFile: string): TEditorEntry;
    function BufferText(const AEditor: IOTASourceEditor): string;
    procedure SetBufferText(const AEditor: IOTASourceEditor; const AText: string);
    function StateOf(const AEntry: TEditorEntry): string;
    function Describe(const AEntry: TEditorEntry): TJSONObject;
    function Backup(const AEntry: TEditorEntry): TJSONObject;
    procedure Remember(const AFile, AText: string);
    function ReloadEntry(const AEntry: TEditorEntry; ADiscard: Boolean): TJSONObject;
    function SaveEntry(const AEntry: TEditorEntry; AOverwrite: Boolean): TJSONObject;
    procedure CheckClose(const AFile: string; ADiscard: Boolean);
    function CloseEditor(const AFile: string; ADiscard: Boolean): TJSONObject;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Observe;
    function FileInText(const AText: string): string;
    procedure Inspect(const AFile, AText: string; out AModified, AConflict: Boolean);
    procedure BackupModified(const AFile: string);
    function Sync(out AConflicts: TJSONArray; out AReloaded: TJSONArray): Boolean;
    function Handle(const ACommand: string; const AParams: TJSONObject): TJSONValue;
  end;

var
  Editors: TEditorSync;

implementation

uses
  System.IOUtils, System.Math, System.StrUtils, System.DateUtils, BadgerPilot.Common;

constructor TEditorSync.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FBase := TDictionary<string, string>.Create;
  FNames := TStringList.Create;
end;

destructor TEditorSync.Destroy;
begin
  FNames.Free;
  FBase.Free;
  FLock.Free;
  inherited;
end;

function TEditorSync.Sources: TArray<TEditorEntry>;
var
  Modules: IOTAModuleServices;
  Module: IOTAModule;
  Source: IOTASourceEditor;
  I, K: Integer;
  List: TList<TEditorEntry>;
  Entry: TEditorEntry;
begin
  Modules := BorlandIDEServices as IOTAModuleServices;
  List := TList<TEditorEntry>.Create;
  try
    for I := 0 to Modules.ModuleCount - 1 do
    begin
      Module := Modules.Modules[I];
      for K := 0 to Module.ModuleFileCount - 1 do
        if Supports(Module.ModuleFileEditors[K], IOTASourceEditor, Source) then
        begin
          Entry.Module := Module;
          Entry.Editor := Source;
          Entry.FileName := Source.FileName;
          List.Add(Entry);
        end;
    end;
    Result := List.ToArray;
  finally
    List.Free;
  end;
end;

function TEditorSync.Find(const AFile: string; out AEntry: TEditorEntry): Boolean;
var
  Entry: TEditorEntry;
begin
  for Entry in Sources do
    if SameFile(Entry.FileName, AFile) then
    begin
      AEntry := Entry;
      Exit(True);
    end;
  Result := False;
end;

function TEditorSync.Required(const AFile: string): TEditorEntry;
begin
  if not Find(AFile, Result) then
    raise EBridgeError.Create('not_open', 'the file is not open in the editor: ' + AFile);
end;

function TEditorSync.BufferText(const AEditor: IOTASourceEditor): string;
const
  ChunkSize = 32768;
var
  Reader: IOTAEditReader;
  Chunk: TBytes;
  Data: TMemoryStream;
  Position, Got: Integer;
  Bytes: TBytes;
begin
  Reader := AEditor.CreateReader;
  Data := TMemoryStream.Create;
  try
    SetLength(Chunk, ChunkSize);
    Position := 0;
    repeat
      Got := Reader.GetText(Position, PAnsiChar(@Chunk[0]), ChunkSize);
      if Got > 0 then
      begin
        Data.WriteBuffer(Chunk[0], Got);
        Inc(Position, Got);
      end;
    until Got < ChunkSize;
    SetLength(Bytes, Data.Size);
    if Data.Size > 0 then
      Move(Data.Memory^, Bytes[0], Data.Size);
    Result := TEncoding.UTF8.GetString(Bytes);
  finally
    Data.Free;
  end;
end;

procedure TEditorSync.SetBufferText(const AEditor: IOTASourceEditor; const AText: string);
var
  Writer: IOTAEditWriter;
  Encoded: UTF8String;
begin
  Writer := AEditor.CreateUndoableWriter;
  Writer.DeleteTo(MaxInt);
  Encoded := UTF8Encode(AText);
  Writer.Insert(PAnsiChar(Encoded));
end;

procedure TEditorSync.Remember(const AFile, AText: string);
begin
  FBase.AddOrSetValue(LowerCase(AFile), TextHash(AText));
end;

function TEditorSync.StateOf(const AEntry: TEditorEntry): string;
var
  Disk, Buffer, DiskHash, Base: string;
  Modified: Boolean;
begin
  Modified := AEntry.Editor.Modified;
  if not TFile.Exists(AEntry.FileName) then
  begin
    if Modified then
      Exit('editor_modified');
    Exit('not_on_disk');
  end;
  Disk := ReadTextFile(AEntry.FileName);
  Buffer := BufferText(AEntry.Editor);
  DiskHash := TextHash(Disk);
  if DiskHash = TextHash(Buffer) then
  begin
    Remember(AEntry.FileName, Disk);
    Exit('in_sync');
  end;
  if not Modified then
    Exit('disk_changed');
  if FBase.TryGetValue(LowerCase(AEntry.FileName), Base) and (Base = DiskHash) then
    Exit('editor_modified');
  Result := 'conflict';
end;

procedure TEditorSync.Observe;
var
  Entry: TEditorEntry;
begin
  FLock.Enter;
  try
    FNames.Clear;
    for Entry in Sources do
    begin
      FNames.Add(Entry.FileName);
      if not Entry.Editor.Modified then
        Remember(Entry.FileName, BufferText(Entry.Editor));
    end;
  finally
    FLock.Leave;
  end;
end;

function TEditorSync.FileInText(const AText: string): string;
var
  Name: string;
begin
  Result := '';
  for Name in FNames do
    if ContainsText(AText, Name) then
      Exit(Name);
  for Name in FNames do
    if ContainsText(AText, ExtractFileName(Name)) then
      Exit(Name);
end;

procedure TEditorSync.Inspect(const AFile, AText: string; out AModified, AConflict: Boolean);
var
  Entry: TEditorEntry;
  Named: Boolean;
begin
  AModified := False;
  AConflict := False;
  Named := (AFile <> '') and Find(AFile, Entry);
  if Named then
  begin
    AModified := Entry.Editor.Modified;
    AConflict := StateOf(Entry) = 'conflict';
    Exit;
  end;
  for Entry in Sources do
    if Entry.Editor.Modified then
    begin
      AModified := True;
      if StateOf(Entry) = 'conflict' then
        AConflict := True;
    end;
end;

function TEditorSync.Backup(const AEntry: TEditorEntry): TJSONObject;
var
  Folder, Stamp, Base, BufferFile, DiskFile: string;
begin
  Folder := TPath.Combine(TBridgeContext.BaseDir, 'conflicts');
  TDirectory.CreateDirectory(Folder);
  Stamp := FormatDateTime('yyyymmdd-hhnnss-zzz', Now);
  Base := Stamp + '_' + ExtractFileName(AEntry.FileName);
  BufferFile := TPath.Combine(Folder, Base + '.editor');
  DiskFile := TPath.Combine(Folder, Base + '.disk');
  TFile.WriteAllText(BufferFile, BufferText(AEntry.Editor), TEncoding.UTF8);
  Result := TJSONObject.Create;
  Result.AddPair('file', AEntry.FileName);
  Result.AddPair('editorCopy', BufferFile);
  if TFile.Exists(AEntry.FileName) then
  begin
    TFile.Copy(AEntry.FileName, DiskFile, True);
    Result.AddPair('diskCopy', DiskFile);
  end;
end;

procedure TEditorSync.BackupModified(const AFile: string);
var
  Entry: TEditorEntry;
begin
  for Entry in Sources do
    if Entry.Editor.Modified and ((AFile = '') or SameFile(Entry.FileName, AFile)) then
      Backup(Entry).Free;
end;

function TEditorSync.Describe(const AEntry: TEditorEntry): TJSONObject;
var
  State: string;
  When: TDateTime;
begin
  State := StateOf(AEntry);
  Result := TJSONObject.Create;
  Result.AddPair('file', AEntry.FileName);
  Result.AddPair('modified', TJSONBool.Create(AEntry.Editor.Modified));
  Result.AddPair('state', State);
  Result.AddPair('lines', TJSONNumber.Create(AEntry.Editor.GetLinesInBuffer));
  Result.AddPair('bufferHash', TextHash(BufferText(AEntry.Editor)));
  if TFile.Exists(AEntry.FileName) then
  begin
    Result.AddPair('diskHash', TextHash(ReadTextFile(AEntry.FileName)));
    When := TFile.GetLastWriteTime(AEntry.FileName);
    Result.AddPair('diskTime', DateToISO8601(When, False));
  end;
end;

function TEditorSync.ReloadEntry(const AEntry: TEditorEntry; ADiscard: Boolean): TJSONObject;
var
  State: string;
  Saved: TJSONObject;
begin
  State := StateOf(AEntry);
  Saved := nil;
  if AEntry.Editor.Modified then
  begin
    if not ADiscard then
    begin
      Result := Backup(AEntry);
      Result.AddPair('reloaded', TJSONBool.Create(False));
      Result.AddPair('state', State);
      Result.AddPair('reason', 'the editor has unsaved changes (pass "discard": true to drop them)');
      Exit;
    end;
    Saved := Backup(AEntry);
  end;
  if not TFile.Exists(AEntry.FileName) then
    raise EBridgeError.Create('not_found', 'the file does not exist on disk: ' + AEntry.FileName);
  AEntry.Module.Refresh(True);
  // The IDE compares file times with a resolution of two seconds and skips a change made sooner than that.
  // Moving the time forward, without touching the content, makes it read the file again.
  if StateOf(AEntry) <> 'in_sync' then
  begin
    TFile.SetLastWriteTime(AEntry.FileName, IncSecond(Now, 3));
    AEntry.Module.Refresh(True);
  end;
  if Saved <> nil then
    Result := Saved
  else
  begin
    Result := TJSONObject.Create;
    Result.AddPair('file', AEntry.FileName);
  end;
  State := StateOf(AEntry);
  Result.AddPair('reloaded', TJSONBool.Create(State = 'in_sync'));
  Result.AddPair('state', State);
end;

function TEditorSync.SaveEntry(const AEntry: TEditorEntry; AOverwrite: Boolean): TJSONObject;
var
  State: string;
  Saved: Boolean;
begin
  State := StateOf(AEntry);
  if not AEntry.Editor.Modified then
  begin
    Result := TJSONObject.Create;
    Result.AddPair('file', AEntry.FileName);
    Result.AddPair('saved', TJSONBool.Create(False));
    Result.AddPair('state', State);
    Result.AddPair('reason', 'the editor has no unsaved changes');
    Exit;
  end;
  if (State = 'conflict') and not AOverwrite then
  begin
    Result := Backup(AEntry);
    Result.AddPair('saved', TJSONBool.Create(False));
    Result.AddPair('state', State);
    Result.AddPair('reason', 'the file changed on disk; saving would overwrite it (pass "overwrite": true to force)');
    Exit;
  end;
  if State = 'conflict' then
    Result := Backup(AEntry)
  else
  begin
    Result := TJSONObject.Create;
    Result.AddPair('file', AEntry.FileName);
  end;
  Saved := AEntry.Module.Save(False, True);
  Result.AddPair('saved', TJSONBool.Create(Saved));
  Result.AddPair('state', StateOf(AEntry));
end;

procedure TEditorSync.CheckClose(const AFile: string; ADiscard: Boolean);
var
  Entry: TEditorEntry;
begin
  Entry := Required(AFile);
  if not Entry.Editor.Modified then
    Exit;
  if not ADiscard then
    raise EBridgeError.Create('conflict', 'the editor has unsaved changes (pass "discard": true to drop them)');
  Backup(Entry).Free;
end;

// No editor interface may be referenced while the module closes.
function TEditorSync.CloseEditor(const AFile: string; ADiscard: Boolean): TJSONObject;
var
  Module: IOTAModule;
begin
  CheckClose(AFile, ADiscard);
  Module := (BorlandIDEServices as IOTAModuleServices).FindModule(AFile);
  if Module = nil then
    raise EBridgeError.Create('not_open', 'the file is not open in the editor: ' + AFile);
  Result := TJSONObject.Create;
  Result.AddPair('file', AFile);
  Result.AddPair('closed', TJSONBool.Create(Module.CloseModule(True)));
end;

function TEditorSync.Sync(out AConflicts, AReloaded: TJSONArray): Boolean;
var
  Entry: TEditorEntry;
  State: string;
  Item: TJSONObject;
begin
  AConflicts := TJSONArray.Create;
  AReloaded := TJSONArray.Create;
  FLock.Enter;
  try
    for Entry in Sources do
    begin
      State := StateOf(Entry);
      if State = 'disk_changed' then
      begin
        Item := ReloadEntry(Entry, False);
        AReloaded.AddElement(Item);
        // A buffer that stays behind the file must not be compiled or saved.
        if StateOf(Entry) <> 'in_sync' then
          AConflicts.AddElement(Backup(Entry));
      end
      else if State = 'conflict' then
        AConflicts.AddElement(Backup(Entry));
    end;
  finally
    FLock.Leave;
  end;
  Result := AConflicts.Count = 0;
end;

function TEditorSync.Handle(const ACommand: string; const AParams: TJSONObject): TJSONValue;
var
  Entry: TEditorEntry;
  List: TJSONArray;
  Item: TJSONObject;
  Conflicts, Reloaded: TJSONArray;
  Services: IOTAEditorServices;
  View: IOTAEditView;
  Block: IOTAEditBlock;
  Position: TOTAEditPos;
  FileName, State, Text, Expected: string;
  Lines: TStringList;
  First, Last, I: Integer;
begin
  Observe;
  if ACommand = 'editor.close' then
    Exit(CloseEditor(RequireStr(AParams, 'file'), ParamBoolOf(AParams, 'discard')));
  if (ACommand = 'editor.list') or (ACommand = 'editor.modified') or (ACommand = 'editor.conflicts') then
  begin
    List := TJSONArray.Create;
    for Entry in Sources do
    begin
      State := StateOf(Entry);
      if (ACommand = 'editor.modified') and not Entry.Editor.Modified then
        Continue;
      if (ACommand = 'editor.conflicts') and (State <> 'conflict') then
        Continue;
      List.AddElement(Describe(Entry));
    end;
    Exit(List);
  end;
  if ACommand = 'editor.sync' then
  begin
    Sync(Conflicts, Reloaded);
    Item := TJSONObject.Create;
    Item.AddPair('clean', TJSONBool.Create(Conflicts.Count = 0));
    Item.AddPair('reloaded', Reloaded);
    Item.AddPair('conflicts', Conflicts);
    Exit(Item);
  end;
  if ACommand = 'editor.reload_all' then
  begin
    List := TJSONArray.Create;
    for Entry in Sources do
      if StateOf(Entry) <> 'in_sync' then
        if TFile.Exists(Entry.FileName) then
          List.AddElement(ReloadEntry(Entry, False));
    Exit(List);
  end;
  if ACommand = 'editor.save_all' then
  begin
    List := TJSONArray.Create;
    for Entry in Sources do
      if Entry.Editor.Modified then
        List.AddElement(SaveEntry(Entry, False));
    Exit(List);
  end;
  Services := BorlandIDEServices as IOTAEditorServices;
  if (ACommand = 'editor.active') or (ACommand = 'editor.selection') then
  begin
    View := Services.TopView;
    if View = nil then
      raise EBridgeError.Create('not_found', 'no active editor view');
    Item := TJSONObject.Create;
    Item.AddPair('file', View.Buffer.FileName);
    Position := View.CursorPos;
    Item.AddPair('line', TJSONNumber.Create(Position.Line));
    Item.AddPair('column', TJSONNumber.Create(Position.Col));
    Block := View.Block;
    if (ACommand = 'editor.selection') and (Block <> nil) and (Block.Size <> 0) then
    begin
      Item.AddPair('text', Block.Text);
      Item.AddPair('fromLine', TJSONNumber.Create(Block.StartingRow));
      Item.AddPair('fromColumn', TJSONNumber.Create(Block.StartingColumn));
      Item.AddPair('toLine', TJSONNumber.Create(Block.EndingRow));
    end;
    Exit(Item);
  end;
  FileName := RequireStr(AParams, 'file');
  if (ACommand = 'editor.open') or (ACommand = 'editor.goto') then
  begin
    if not TFile.Exists(FileName) then
      raise EBridgeError.Create('not_found', 'the file does not exist: ' + FileName);
    if not (BorlandIDEServices as IOTAActionServices).OpenFile(FileName) then
      raise EBridgeError.Create('failed', 'the IDE could not open ' + FileName);
    Entry := Required(FileName);
    Entry.Editor.Show;
    if ACommand = 'editor.goto' then
    begin
      if Entry.Editor.EditViewCount = 0 then
        raise EBridgeError.Create('failed', 'the editor has no view');
      View := Entry.Editor.EditViews[0];
      Position.Line := ParamIntOf(AParams, 'line', 1);
      Position.Col := ParamIntOf(AParams, 'column', 1);
      View.CursorPos := Position;
      View.MoveViewToCursor;
      View.Paint;
    end;
    Observe;
    Exit(Describe(Entry));
  end;
  Entry := Required(FileName);
  if ACommand = 'editor.select' then
  begin
    Entry.Editor.Show;
    if Entry.Editor.EditViewCount = 0 then
      raise EBridgeError.Create('failed', 'the editor has no view');
    View := Entry.Editor.EditViews[0];
    First := ParamIntOf(AParams, 'line', 1);
    View.Position.Move(First, ParamIntOf(AParams, 'column', 1));
    Block := View.Block;
    Block.Reset;
    Block.Style := btNonInclusive;
    Block.BeginBlock;
    View.Position.Move(ParamIntOf(AParams, 'toLine', First), ParamIntOf(AParams, 'toColumn', 1));
    Block.EndBlock;
    View.Paint;
    Exit(Describe(Entry));
  end;
  if ACommand = 'editor.reload' then
    Exit(ReloadEntry(Entry, ParamBoolOf(AParams, 'discard')));
  if ACommand = 'editor.save' then
    Exit(SaveEntry(Entry, ParamBoolOf(AParams, 'overwrite')));
  if ACommand = 'editor.read' then
  begin
    Lines := TStringList.Create;
    try
      Lines.Text := BufferText(Entry.Editor);
      First := Max(1, ParamIntOf(AParams, 'from', 1));
      Last := Min(Lines.Count, ParamIntOf(AParams, 'to', Lines.Count));
      Text := '';
      if (First = 1) and (Last = Lines.Count) then
        Text := BufferText(Entry.Editor)
      else
        for I := First to Last do
          Text := Text + Lines[I - 1] + sLineBreak;
      Item := Describe(Entry);
      Item.AddPair('from', TJSONNumber.Create(First));
      Item.AddPair('to', TJSONNumber.Create(Last));
      Item.AddPair('text', Text);
      Exit(Item);
    finally
      Lines.Free;
    end;
  end;
  if ACommand = 'editor.write' then
  begin
    if AParams.GetValue('text') = nil then
      raise EBridgeError.Create('bad_request', 'parameter "text" is required');
    Expected := ParamStrOf(AParams, 'expectedHash');
    if (Expected <> '') and (Expected <> TextHash(BufferText(Entry.Editor))) then
      raise EBridgeError.Create('conflict', 'the editor content changed since it was read');
    if Expected = '' then
      raise EBridgeError.Create('bad_request', 'parameter "expectedHash" (bufferHash of editor.read) is required');
    SetBufferText(Entry.Editor, ParamStrOf(AParams, 'text'));
    Exit(Describe(Entry));
  end;
  raise EBridgeError.Create('unsupported', 'unknown command: ' + ACommand);
end;

end.
