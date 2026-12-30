// SPDX-FileCopyrightText: 2026 Selahattin Erkoc
// SPDX-License-Identifier: MIT
unit InspectWork;

interface

type
  TCounter = class
  private
    FTotal: Integer;
  public
    function Add(ALimit: Integer): Integer;
  end;

procedure StartWorker;
procedure Fail(const AReason: string);

implementation

uses
  System.SysUtils, System.Classes;

function TCounter.Add(ALimit: Integer): Integer;
var
  I: Integer;
  Name: string;
begin
  Name := 'counter';
  for I := 1 to ALimit do
    FTotal := FTotal + I; // loop
  Result := FTotal + Length(Name);
end;

procedure WorkerLoop;
begin
  while True do
    TThread.Sleep(20);
end;

procedure StartWorker;
begin
  TThread.CreateAnonymousThread(
    procedure
    begin
      WorkerLoop;
    end).Start;
  TThread.Sleep(200);
end;

procedure Fail(const AReason: string);
var
  Code: Integer;
begin
  Code := 42;
  raise EInvalidOpException.CreateFmt('%s %d', [AReason, Code]); // raise
end;

end.
