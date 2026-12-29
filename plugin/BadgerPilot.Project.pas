{
  SPDX-FileCopyrightText: 2026 Selahattin Erkoc
  SPDX-License-Identifier: MIT
}
unit BadgerPilot.Project;

interface

uses
  System.SysUtils, System.Classes, System.JSON, ToolsAPI;

function OpenProjectByName(const AProject: string): IOTAProject;
function HandleProject(const ACommand: string; const AParams: TJSONObject): TJSONValue;
// Records the content of the project files of the open group, to detect changes made outside the IDE.
procedure ObserveProjects;
// Drops the recorded contents, for use before projects are loaded again.
procedure ForgetProjects;

implementation

uses
  System.IOUtils, System.Generics.Collections, BadgerPilot.Common, BadgerPilot.Editor;

type
  TProjectState = record
    Hash: string;
    Modified: Boolean;
  end;

var
  States: TDictionary<string, TProjectState>;

procedure Remember(const AProject: IOTAProject);
var
  State: TProjectState;
begin
  if not TFile.Exists(AProject.FileName) then
    Exit;
  State.Hash := TextHash(ReadTextFile(AProject.FileName));
  State.Modified := (AProject as IOTAModule).CurrentEditor.Modified;
  States.AddOrSetValue(LowerCase(AProject.FileName), State);
end;

procedure ForgetProjects;
begin
  States.Clear;
end;

procedure ObserveProjects;
var
  Group: IOTAProjectGroup;
  Project: IOTAProject;
  State: TProjectState;
  Present: TList<string>;
  Key: string;
  I: Integer;
begin
  Group := (BorlandIDEServices as IOTAModuleServices).MainProjectGroup;
  Present := TList<string>.Create;
  try
    if Group <> nil then
      for I := 0 to Group.ProjectCount - 1 do
      begin
        Project := Group.Projects[I];
        if Project = nil then
          Continue;
        Key := LowerCase(Project.FileName);
        Present.Add(Key);
        if not States.TryGetValue(Key, State) then
          Remember(Project)
        // The IDE has just saved the project.
        else if State.Modified and not (Project as IOTAModule).CurrentEditor.Modified then
          Remember(Project)
        else if State.Modified <> (Project as IOTAModule).CurrentEditor.Modified then
        begin
          State.Modified := not State.Modified;
          States[Key] := State;
        end;
      end;
    for Key in States.Keys.ToArray do
      if not Present.Contains(Key) then
        States.Remove(Key);
  finally
    Present.Free;
  end;
end;

// Refuses a change while the IDE state is older than the files it would be written over.
procedure RequireCurrent(const AProject: IOTAProject);
var
  Conflicts, Reloaded: TJSONArray;
  State: TProjectState;
  Current: Boolean;
  Detail: string;
begin
  Current := Editors.Sync(Conflicts, Reloaded);
  Detail := Conflicts.ToJSON;
  Conflicts.Free;
  Reloaded.Free;
  if not Current then
    raise EBridgeError.Create('conflict', 'editor and disk differ, resolve this first: ' + Detail);
  if States.TryGetValue(LowerCase(AProject.FileName), State) and TFile.Exists(AProject.FileName) and
    (State.Hash <> TextHash(ReadTextFile(AProject.FileName))) then
    raise EBridgeError.Create('conflict', 'the project file changed outside the IDE; load it again with "open" ' +
      'before changing it: ' + AProject.FileName);
end;

const
  ShownOptions: array[0..5] of string = ('DCC_Define', 'DCC_UnitSearchPath', 'DCC_Namespace',
    'DCC_ExeOutput', 'DCC_DcuOutput', 'Debugger_RunParams');

function OpenProjectByName(const AProject: string): IOTAProject;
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
          Result := Group.Projects[I];
  end;
  if Result = nil then
    raise EBridgeError.Create('not_found', 'project not open: ' + AProject);
end;

function Configurations(const AProject: IOTAProject): IOTAProjectOptionsConfigurations;
begin
  if not Supports(AProject.ProjectOptions, IOTAProjectOptionsConfigurations, Result) then
    raise EBridgeError.Create('unsupported', 'the project has no build configurations');
end;

// "base" is the configuration every other one inherits from.
function Configuration(const AProject: IOTAProject; const AName: string): IOTABuildConfiguration;
var
  All: IOTAProjectOptionsConfigurations;
  I: Integer;
begin
  All := Configurations(AProject);
  if (AName = '') or SameText(AName, 'base') then
    Exit(All.BaseConfiguration);
  for I := 0 to All.ConfigurationCount - 1 do
    if SameText(All.Configurations[I].Name, AName) then
      Exit(All.Configurations[I]);
  raise EBridgeError.Create('not_found', 'no configuration ' + AName);
end;

function ContainsFile(const AProject: IOTAProject; const AFile: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to AProject.GetModuleCount - 1 do
    if SameFile(AProject.GetModule(I).FileName, AFile) then
      Exit(True);
  Result := False;
end;

function ProjectInfo(const AProject: IOTAProject): TJSONObject;
var
  Files, Platforms, Configs: TJSONArray;
  All: IOTAProjectOptionsConfigurations;
  Options: TJSONObject;
  Name, Value: string;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.AddPair('project', AProject.FileName);
  Result.AddPair('target', AProject.ProjectOptions.TargetName);
  Result.AddPair('platform', AProject.CurrentPlatform);
  Result.AddPair('modified', TJSONBool.Create((AProject as IOTAModule).CurrentEditor.Modified));
  Platforms := TJSONArray.Create;
  Result.AddPair('platforms', Platforms);
  for Name in AProject.SupportedPlatforms do
    Platforms.Add(Name);
  All := Configurations(AProject);
  Result.AddPair('config', All.ActiveConfiguration.Name);
  Configs := TJSONArray.Create;
  Result.AddPair('configs', Configs);
  for I := 0 to All.ConfigurationCount - 1 do
    Configs.Add(All.Configurations[I].Name);
  Files := TJSONArray.Create;
  Result.AddPair('files', Files);
  for I := 0 to AProject.GetModuleCount - 1 do
    if AProject.GetModule(I).FileName <> '' then
      Files.Add(AProject.GetModule(I).FileName);
  Options := TJSONObject.Create;
  Result.AddPair('options', Options);
  for Name in ShownOptions do
  begin
    Value := All.ActiveConfiguration.GetValue(Name, True);
    if Value <> '' then
      Options.AddPair(Name, Value);
  end;
end;

function HandleProject(const ACommand: string; const AParams: TJSONObject): TJSONValue;
var
  Project: IOTAProject;
  Config: IOTABuildConfiguration;
  FileName, Name: string;
  Item: TJSONObject;
begin
  Project := OpenProjectByName(ParamStrOf(AParams, 'project'));
  if ACommand = 'project.info' then
    Exit(ProjectInfo(Project));
  if ACommand = 'project.target' then
  begin
    Item := TJSONObject.Create;
    Item.AddPair('project', Project.FileName);
    Item.AddPair('exe', Project.ProjectOptions.TargetName);
    Exit(Item);
  end;
  if (ACommand = 'project.add_file') or (ACommand = 'project.remove_file') or
    (ACommand = 'project.option.set') or (ACommand = 'project.save') then
    RequireCurrent(Project);
  if (ACommand = 'project.add_file') or (ACommand = 'project.remove_file') then
  begin
    FileName := RequireStr(AParams, 'file');
    if ACommand = 'project.add_file' then
    begin
      if not TFile.Exists(FileName) then
        raise EBridgeError.Create('not_found', 'the file does not exist: ' + FileName);
      if not ContainsFile(Project, FileName) then
        Project.AddFile(FileName, True);
    end
    else
    begin
      if not ContainsFile(Project, FileName) then
        raise EBridgeError.Create('not_found', 'the project does not contain ' + FileName);
      Project.RemoveFile(FileName);
    end;
    Item := TJSONObject.Create;
    Item.AddPair('file', FileName);
    Item.AddPair('inProject', TJSONBool.Create(ContainsFile(Project, FileName)));
    Exit(Item);
  end;
  if (ACommand = 'project.option.get') or (ACommand = 'project.option.set') then
  begin
    Name := RequireStr(AParams, 'name');
    Config := Configuration(Project, ParamStrOf(AParams, 'config', 'base'));
    if ACommand = 'project.option.set' then
    begin
      if AParams.GetValue('value') = nil then
        raise EBridgeError.Create('bad_request', 'parameter "value" is required');
      Config.SetValue(Name, ParamStrOf(AParams, 'value'));
      (Project as IOTAModule).MarkModified;
    end;
    Item := TJSONObject.Create;
    Item.AddPair('config', Config.Name);
    Item.AddPair('name', Name);
    Item.AddPair('value', Config.GetValue(Name, False));
    Item.AddPair('inherited', Config.GetValue(Name, True));
    Exit(Item);
  end;
  if ACommand = 'project.save' then
  begin
    Item := TJSONObject.Create;
    Item.AddPair('project', Project.FileName);
    Item.AddPair('saved', TJSONBool.Create((Project as IOTAModule).Save(False, True)));
    Remember(Project);
    Exit(Item);
  end;
  raise EBridgeError.Create('unsupported', 'unknown command: ' + ACommand);
end;

initialization
  States := TDictionary<string, TProjectState>.Create;

finalization
  States.Free;

end.
