// SPDX-FileCopyrightText: 2026 Selahattin Erkoc
// SPDX-License-Identifier: MIT
program InspectTarget;

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  InspectWork in 'InspectWork.pas';

var
  Counter: TCounter;

begin
  StartWorker;
  if ParamStr(1) = 'raise' then
    Fail('requested failure');
  Counter := TCounter.Create;
  try
    Writeln(Counter.Add(4));
  finally
    Counter.Free;
  end;
end.
