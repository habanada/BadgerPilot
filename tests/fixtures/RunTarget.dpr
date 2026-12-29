// SPDX-FileCopyrightText: 2026 Selahattin Erkoc
// SPDX-License-Identifier: MIT
program RunTarget;

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  Winapi.Windows;

var
  Mode: string;

begin
  ReportMemoryLeaksOnShutdown := True;
  Mode := ParamStr(1);
  Writeln('mode=' + Mode);
  {$IFDEF BRIDGEFLAG}
  Writeln('flag set');
  {$ENDIF}
  if Mode = 'output' then
  begin
    Writeln(ErrOutput, 'to stderr');
    OutputDebugString('debug line one');
    OutputDebugString('debug line two');
    ExitCode := 7;
  end
  else if Mode = 'leak' then
    TObject.Create
  else if Mode = 'box' then
    MessageBox(0, 'a blocking question', 'RunTarget', MB_OK)
  else if Mode = 'sleep' then
    Sleep(60000)
  else if Mode = 'raise' then
    raise EInvalidOpException.Create('unhandled in RunTarget');
end.
