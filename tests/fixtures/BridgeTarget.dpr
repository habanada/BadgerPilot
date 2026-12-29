// SPDX-FileCopyrightText: 2026 Selahattin Erkoc
// SPDX-License-Identifier: MIT
program BridgeTarget;

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  BridgeWork in 'BridgeWork.pas';

begin
  Writeln(SumTo(10));
  if ParamStr(1) = 'exit' then
    Halt(7);
  if ParamStr(1) = 'raise' then
    RaiseError('requested failure');
  while ParamStr(1) = 'loop' do
    Sleep(50);
end.
