{
  SPDX-FileCopyrightText: 2026 Selahattin Erkoc
  SPDX-License-Identifier: MIT
}
// Source context and the readable form of a debugger report.
unit BadgerPilot.Report;

interface

uses
  System.SysUtils, System.Classes, System.JSON;

// The lines around ALine with their numbers; the line itself is marked. Nil if the file cannot be read.
function SourceContext(const AFile: string; ALine, AContext: Integer): TJSONArray;
// Markdown text of the report object that debug.report builds.
function ReportText(const AReport: TJSONObject): string;

implementation

uses
  System.IOUtils, BadgerPilot.Common;

function SourceContext(const AFile: string; ALine, AContext: Integer): TJSONArray;
var
  Lines: TStringList;
  I, First, Last: Integer;
  Mark: Char;
begin
  Result := nil;
  if (ALine < 1) or not TFile.Exists(AFile) then
    Exit;
  Lines := TStringList.Create;
  try
    try
      Lines.Text := ReadTextFile(AFile);
    except
      on Exception do
        Exit;
    end;
    if ALine > Lines.Count then
      Exit;
    First := ALine - AContext;
    if First < 1 then
      First := 1;
    Last := ALine + AContext;
    if Last > Lines.Count then
      Last := Lines.Count;
    Result := TJSONArray.Create;
    for I := First to Last do
    begin
      if I = ALine then
        Mark := '>'
      else
        Mark := ' ';
      Result.Add(Format('%s %5d  %s', [Mark, I, Lines[I - 1]]));
    end;
  finally
    Lines.Free;
  end;
end;

procedure AddValues(const AText: TStringBuilder; const ATitle: string; const AList: TJSONValue; const AName: string);
var
  Item: TJSONValue;
begin
  if not (AList is TJSONArray) or (TJSONArray(AList).Count = 0) then
    Exit;
  AText.AppendLine.AppendLine('## ' + ATitle).AppendLine;
  for Item in TJSONArray(AList) do
    AText.AppendLine(Format('- `%s` = `%s`', [Item.GetValue<string>(AName, ''), Item.GetValue<string>('value', '')]));
end;

procedure AddStack(const AText: TStringBuilder; const AStack: TJSONValue);
var
  Frame: TJSONValue;
  Source: TJSONArray;
  Line: TJSONValue;
  FileName: string;
begin
  if not (AStack is TJSONArray) then
    Exit;
  for Frame in TJSONArray(AStack) do
  begin
    FileName := Frame.GetValue<string>('file', '');
    AText.Append(Format('%d. `%s`', [Frame.GetValue<Integer>('frame', 0), Frame.GetValue<string>('call', '')]));
    if FileName <> '' then
      AText.Append(Format(' (%s:%d)', [ExtractFileName(FileName), Frame.GetValue<Integer>('line', 0)]));
    AText.AppendLine;
    if Frame.TryGetValue<TJSONArray>('source', Source) then
    begin
      AText.AppendLine('   ```pascal');
      for Line in Source do
        AText.AppendLine('   ' + Line.Value);
      AText.AppendLine('   ```');
    end;
  end;
end;

// A frame without a symbol is an address inside a system library.
function HasSymbols(const AStack: TJSONValue): Boolean;
var
  Frame: TJSONValue;
  Call: string;
begin
  Result := False;
  if AStack is TJSONArray then
    for Frame in TJSONArray(AStack) do
    begin
      Call := Frame.GetValue<string>('call', '');
      if (Call <> '') and not Call.StartsWith(':') then
        Exit(True);
    end;
end;

function ReportText(const AReport: TJSONObject): string;
var
  Text: TStringBuilder;
  Threads: TJSONArray;
  Thread, Error: TJSONValue;
  Locals: TJSONObject;
  Missing: string;
  Hidden: Integer;
begin
  Text := TStringBuilder.Create;
  try
    Text.AppendLine('# Debugger report').AppendLine;
    Text.AppendLine('- Program: `' + AReport.GetValue<string>('exe', '') + '`');
    Text.AppendLine('- Time: ' + AReport.GetValue<string>('time', ''));
    Text.AppendLine('- State: ' + AReport.GetValue<string>('state', ''));
    if AReport.GetValue<string>('file', '') <> '' then
      Text.AppendLine(Format('- Position: `%s:%d`', [AReport.GetValue<string>('file', ''),
        AReport.GetValue<Integer>('line', 0)]));
    Error := AReport.GetValue('exception');
    if Error <> nil then
      Text.AppendLine(Format('- Exception: `%s` %s', [Error.GetValue<string>('class', ''),
        Error.GetValue<string>('message', '')]));
    Text.AppendLine.AppendLine('## Call stack').AppendLine;
    AddStack(Text, AReport.GetValue('stack'));
    if AReport.TryGetValue<TJSONObject>('locals', Locals) then
      AddValues(Text, 'Variables of ' + Locals.GetValue<string>('routine', ''), Locals.GetValue('variables'), 'name')
    else if AReport.TryGetValue<string>('localsMissing', Missing) then
      Text.AppendLine.AppendLine('## Variables').AppendLine.AppendLine('Not available: ' + Missing + '.');
    Hidden := 0;
    AddValues(Text, 'Watches', AReport.GetValue('watches'), 'expression');
    if AReport.TryGetValue<TJSONArray>('threads', Threads) then
      for Thread in Threads do
      begin
        if Thread.GetValue<Boolean>('current', False) then
          Continue;
        if not HasSymbols((Thread as TJSONObject).GetValue('stack')) then
        begin
          Inc(Hidden);
          Continue;
        end;
        Text.AppendLine.AppendLine(Format('## Thread %d %s', [Thread.GetValue<Int64>('id', 0),
          Thread.GetValue<string>('name', '')])).AppendLine;
        AddStack(Text, (Thread as TJSONObject).GetValue('stack'));
      end;
    if Hidden > 0 then
      Text.AppendLine.AppendLine(Format('Threads without symbols, not listed: %d.', [Hidden]));
    Result := Text.ToString;
  finally
    Text.Free;
  end;
end;

end.
