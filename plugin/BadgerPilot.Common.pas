{
  SPDX-FileCopyrightText: 2026 Selahattin Erkoc
  SPDX-License-Identifier: MIT
}
unit BadgerPilot.Common;

interface

uses
  System.SysUtils, System.Classes, System.JSON, System.SyncObjs;

type
  EBridgeError = class(Exception)
  private
    FCode: string;
  public
    constructor Create(const ACode, AMessage: string);
    property Code: string read FCode;
  end;

  TBridgeContext = record
    class var BaseDir: string;
    class var IdeDir: string;
    class var JobId: string;
    class var Busy: Boolean;
  end;

function ParamStrOf(const AParams: TJSONObject; const AName: string; const ADefault: string = ''): string;
function ParamIntOf(const AParams: TJSONObject; const AName: string; ADefault: Integer = 0): Integer;
function ParamBoolOf(const AParams: TJSONObject; const AName: string; ADefault: Boolean = False): Boolean;
function RequireStr(const AParams: TJSONObject; const AName: string): string;
function SameFile(const A, B: string): Boolean;
function ReadTextFile(const AFile: string): string;
function NormalizedText(const AText: string): string;
function TextHash(const AText: string): string;
function IsoNow: string;
procedure WriteTextAtomic(const AFile, AText: string);
procedure AppendLine(const AFile, ALine: string);

implementation

uses
  System.IOUtils, System.DateUtils, System.Hash, Winapi.Windows;

var
  LogLock: TCriticalSection;

constructor EBridgeError.Create(const ACode, AMessage: string);
begin
  inherited Create(AMessage);
  FCode := ACode;
end;

function ParamStrOf(const AParams: TJSONObject; const AName, ADefault: string): string;
var
  Value: string;
begin
  if (AParams <> nil) and AParams.TryGetValue<string>(AName, Value) then
    Result := Value
  else
    Result := ADefault;
  // The IDE does not resolve paths with forward slashes.
  if SameText(AName, 'project') or SameText(AName, 'file') then
    Result := Result.Replace('/', '\');
end;

function ParamIntOf(const AParams: TJSONObject; const AName: string; ADefault: Integer): Integer;
var
  Value: Integer;
begin
  if (AParams <> nil) and AParams.TryGetValue<Integer>(AName, Value) then
    Result := Value
  else
    Result := ADefault;
end;

function ParamBoolOf(const AParams: TJSONObject; const AName: string; ADefault: Boolean): Boolean;
var
  Value: Boolean;
begin
  if (AParams <> nil) and AParams.TryGetValue<Boolean>(AName, Value) then
    Result := Value
  else
    Result := ADefault;
end;

function RequireStr(const AParams: TJSONObject; const AName: string): string;
begin
  Result := ParamStrOf(AParams, AName);
  if Result = '' then
    raise EBridgeError.Create('bad_request', 'parameter "' + AName + '" is required');
end;

function SameFile(const A, B: string): Boolean;
begin
  if (A = '') or (B = '') then
    Exit(False);
  try
    Result := SameText(TPath.GetFullPath(A), TPath.GetFullPath(B));
  except
    on Exception do
      Result := SameText(A, B);
  end;
end;

function ReadTextFile(const AFile: string): string;
var
  Bytes: TBytes;
  Encoding: TEncoding;
  Skip: Integer;
begin
  Bytes := TFile.ReadAllBytes(AFile);
  Encoding := nil;
  Skip := TEncoding.GetBufferEncoding(Bytes, Encoding, TEncoding.Default);
  if Skip = 0 then
  begin
    try
      Result := TEncoding.UTF8.GetString(Bytes);
      if (Result <> '') or (Length(Bytes) = 0) then
        Exit;
    except
      on EEncodingError do
        ;
    end;
  end;
  Result := Encoding.GetString(Bytes, Skip, Length(Bytes) - Skip);
end;

function NormalizedText(const AText: string): string;
begin
  Result := StringReplace(AText, #13#10, #10, [rfReplaceAll]);
  while (Result <> '') and (Result[Length(Result)] = #10) do
    SetLength(Result, Length(Result) - 1);
end;

function TextHash(const AText: string): string;
begin
  Result := THashSHA2.GetHashString(NormalizedText(AText));
end;

function IsoNow: string;
begin
  Result := DateToISO8601(Now, False);
end;

procedure WriteTextAtomic(const AFile, AText: string);
var
  Temp: string;
begin
  Temp := AFile + '.tmp';
  TFile.WriteAllText(Temp, AText, TEncoding.UTF8);
  if not MoveFileEx(PChar(Temp), PChar(AFile), MOVEFILE_REPLACE_EXISTING) then
    TFile.WriteAllText(AFile, AText, TEncoding.UTF8);
end;

procedure AppendLine(const AFile, ALine: string);
begin
  LogLock.Enter;
  try
    try
      TFile.AppendAllText(AFile, ALine + sLineBreak, TEncoding.UTF8);
    except
      on Exception do
        ;
    end;
  finally
    LogLock.Leave;
  end;
end;

initialization
  LogLock := TCriticalSection.Create;

finalization
  LogLock.Free;

end.
