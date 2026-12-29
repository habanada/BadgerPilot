// SPDX-FileCopyrightText: 2026 Selahattin Erkoc
// SPDX-License-Identifier: MIT
unit BridgeWork;

interface

function SumTo(ALimit: Integer): Integer;
procedure RaiseError(const AMessage: string);

implementation

uses
  System.SysUtils;

function SumTo(ALimit: Integer): Integer;
var
  I, Total: Integer;
begin
  Total := 0;
  for I := 1 to ALimit do
    Total := Total + I;
  Result := Total; // breakpoint
end;

procedure RaiseError(const AMessage: string);
begin
  raise EInvalidOpException.Create(AMessage);
end;

end.
