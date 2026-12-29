{
  SPDX-FileCopyrightText: 2026 Selahattin Erkoc
  SPDX-License-Identifier: MIT
}
unit BadgerPilot.Messages;

interface

uses
  System.Classes, System.JSON;

// Turns the lines of the message view into {file, line, column, code, severity, tool, text} objects.
function Diagnostics(ALines: TStrings; const AProjectFile: string): TJSONArray;

implementation

uses
  System.SysUtils, System.IOUtils, System.RegularExpressions, BadgerPilot.Config;

function SeverityOf(const AKind: string): string;
const
  Severities: array[0..3] of string = ('fatal', 'error', 'warning', 'hint');
var
  Kind, Severity, Word: string;
begin
  Kind := LowerCase(AKind);
  for Severity in Severities do
    for Word in Words('severity', Severity) do
      if Kind.Contains(LowerCase(Word)) then
        Exit(Severity);
  Result := '';
end;

function Diagnostics(ALines: TStrings; const AProjectFile: string): TJSONArray;
var
  Pattern, Position: TRegEx;
  Match, Place: TMatch;
  Line, Severity, Rest, FileName, Full: string;
  Item: TJSONObject;
begin
  Result := TJSONArray.Create;
  // [dcc32 Fehler] Unit.pas(12): E2003 text
  Pattern := TRegEx.Create('^\s*\[([A-Za-z]\w*)\s+([^\]]+)\]\s*(.*)$');
  Position := TRegEx.Create('^(.+?)\((\d+)(?:,(\d+))?\):?\s*(.*)$');
  for Line in ALines do
  begin
    Match := Pattern.Match(Line);
    if not Match.Success then
      Continue;
    Severity := SeverityOf(Match.Groups[2].Value);
    if Severity = '' then
      Continue;
    Item := TJSONObject.Create;
    Result.AddElement(Item);
    Item.AddPair('severity', Severity);
    Item.AddPair('tool', Match.Groups[1].Value);
    Rest := Match.Groups[3].Value.Trim;
    Place := Position.Match(Rest);
    if Place.Success then
    begin
      FileName := Place.Groups[1].Value;
      if TPath.IsRelativePath(FileName) and (AProjectFile <> '') then
      begin
        Full := TPath.GetFullPath(TPath.Combine(ExtractFilePath(AProjectFile), FileName));
        if TFile.Exists(Full) then
          FileName := Full;
      end;
      Item.AddPair('file', FileName);
      Item.AddPair('line', TJSONNumber.Create(StrToIntDef(Place.Groups[2].Value, 0)));
      if (Place.Groups.Count > 3) and (Place.Groups[3].Value <> '') then
        Item.AddPair('column', TJSONNumber.Create(StrToIntDef(Place.Groups[3].Value, 0)));
      if Place.Groups.Count > 4 then
        Rest := Place.Groups[4].Value
      else
        Rest := '';
    end;
    Place := TRegEx.Match(Rest, '^([EFWHX]\d{4})\s+(.*)$');
    if Place.Success then
    begin
      Item.AddPair('code', Place.Groups[1].Value);
      Rest := Place.Groups[2].Value;
    end;
    Item.AddPair('text', Rest);
  end;
end;

end.
