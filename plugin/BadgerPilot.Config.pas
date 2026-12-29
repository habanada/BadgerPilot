{
  SPDX-FileCopyrightText: 2026 Selahattin Erkoc
  SPDX-License-Identifier: MIT
}
unit BadgerPilot.Config;

// Reads config.json and lang\*.json from the BadgerPilot folder. The words of all language files are
// merged, so a further IDE language needs only a further file.

interface

// Folder that holds config.json and lang\; empty if unknown.
function HomeDir: string;
// Value of config.json, or the default if the file or the value is missing.
function Setting(const AName: string; const ADefault: string = ''): string;
function ExchangeDir: string;
// Entries of lang\*.json: Words('dialogs', 'reload') joins dialogs.reload of every language.
function Words(const ASection, AKey: string): TArray<string>;
// Names of the language files that were read.
function Languages: TArray<string>;
procedure ReloadConfiguration;

implementation

uses
  System.SysUtils, System.IOUtils, System.JSON, System.SyncObjs, System.Generics.Collections,
  System.Win.Registry, Winapi.Windows;

var
  Lock: TCriticalSection;
  Loaded: Boolean;
  Settings: TDictionary<string, string>;
  Lists: TDictionary<string, TArray<string>>;
  Names: TArray<string>;

// Order: BADGERPILOT_HOME, the folder above the program that holds config.json, the registry entry
// written by tools\Update-Plugin.ps1.
function HomeDir: string;
var
  Folder: string;
  Registry: TRegistry;
  Level: Integer;
begin
  Result := GetEnvironmentVariable('BADGERPILOT_HOME');
  if Result <> '' then
    Exit;
  Folder := ExtractFileDir(GetModuleName(HInstance));
  for Level := 0 to 2 do
  begin
    if TFile.Exists(TPath.Combine(Folder, 'config.json')) then
      Exit(Folder);
    Folder := ExtractFileDir(Folder);
  end;
  Registry := TRegistry.Create(KEY_READ);
  try
    Registry.RootKey := HKEY_CURRENT_USER;
    if Registry.OpenKeyReadOnly('Software\BadgerPilot') and Registry.ValueExists('Home') then
      Result := Registry.ReadString('Home');
  finally
    Registry.Free;
  end;
end;

function ReadObject(const AFile: string): TJSONObject;
var
  Value: TJSONValue;
begin
  Value := TJSONObject.ParseJSONValue(TFile.ReadAllText(AFile, TEncoding.UTF8).Trim([#$FEFF, ' ', #9, #13, #10]));
  if Value is TJSONObject then
    Exit(TJSONObject(Value));
  Value.Free;
  raise Exception.Create('not a JSON object: ' + AFile);
end;

procedure AddLanguage(const AFile: string);
var
  Root: TJSONObject;
  Section, Entry: TJSONPair;
  Item: TJSONValue;
  Key, Word: string;
  List: TArray<string>;
  Known: Boolean;
begin
  Root := ReadObject(AFile);
  try
    for Section in Root do
      if Section.JsonValue is TJSONObject then
        for Entry in TJSONObject(Section.JsonValue) do
          if Entry.JsonValue is TJSONArray then
          begin
            Key := Section.JsonString.Value + '.' + Entry.JsonString.Value;
            if not Lists.TryGetValue(Key, List) then
              List := nil;
            for Item in TJSONArray(Entry.JsonValue) do
            begin
              Known := False;
              for Word in List do
                if SameText(Word, Item.Value) then
                  Known := True;
              if not Known and (Item.Value <> '') then
                List := List + [Item.Value];
            end;
            Lists.AddOrSetValue(Key, List);
          end;
    Names := Names + [TPath.GetFileNameWithoutExtension(AFile)];
  finally
    Root.Free;
  end;
end;

procedure ReadSettings(const AFile: string);
var
  Root: TJSONObject;
  Pair: TJSONPair;
begin
  if not TFile.Exists(AFile) then
    Exit;
  try
    Root := ReadObject(AFile);
    try
      for Pair in Root do
        if Pair.JsonValue.Value <> '' then
          Settings.AddOrSetValue(LowerCase(Pair.JsonString.Value), Pair.JsonValue.Value);
    finally
      Root.Free;
    end;
  except
    on Exception do
      Exit;
  end;
end;

// A file that cannot be read is left out; status reports which languages are loaded.
procedure Load;
var
  Home, Folder, FileName: string;
begin
  if Loaded then
    Exit;
  Loaded := True;
  Settings.Clear;
  Lists.Clear;
  Names := nil;
  Home := HomeDir;
  if Home = '' then
    Exit;
  // config.local.json holds the values of one machine and wins over config.json.
  ReadSettings(TPath.Combine(Home, 'config.json'));
  ReadSettings(TPath.Combine(Home, 'config.local.json'));
  Folder := TPath.Combine(Home, 'lang');
  if TDirectory.Exists(Folder) then
    for FileName in TDirectory.GetFiles(Folder, '*.json') do
      try
        AddLanguage(FileName);
      except
        on Exception do
          Continue;
      end;
end;

function Setting(const AName, ADefault: string): string;
begin
  Lock.Enter;
  try
    Load;
    if not Settings.TryGetValue(LowerCase(AName), Result) or (Result = '') then
      Result := ADefault;
  finally
    Lock.Leave;
  end;
end;

function ExchangeDir: string;
begin
  Result := GetEnvironmentVariable('BADGERPILOT_DIR');
  if Result = '' then
    Result := Setting('exchangeDir', TPath.Combine(GetEnvironmentVariable('LOCALAPPDATA'), 'BadgerPilot\bridge'));
end;

function Words(const ASection, AKey: string): TArray<string>;
begin
  Lock.Enter;
  try
    Load;
    if not Lists.TryGetValue(ASection + '.' + AKey, Result) then
      Result := nil;
  finally
    Lock.Leave;
  end;
end;

function Languages: TArray<string>;
begin
  Lock.Enter;
  try
    Load;
    Result := Names;
  finally
    Lock.Leave;
  end;
end;

procedure ReloadConfiguration;
begin
  Lock.Enter;
  try
    Loaded := False;
    Load;
  finally
    Lock.Leave;
  end;
end;

initialization
  Lock := TCriticalSection.Create;
  Settings := TDictionary<string, string>.Create;
  Lists := TDictionary<string, TArray<string>>.Create;

finalization
  Lists.Free;
  Settings.Free;
  Lock.Free;

end.
