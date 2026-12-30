// SPDX-FileCopyrightText: 2026 Selahattin Erkoc
// SPDX-License-Identifier: MIT
unit LocalsTests;

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TLocalsTests = class
  private
    // The line holding the marker "@" is the stop line.
    procedure Expect(const ARoutine, ANames: string; const ALines: array of string);
  public
    [Test]
    procedure ParametersLocalsAndResult;
    [Test]
    procedure MethodHasSelf;
    [Test]
    procedure NestedRoutineWinsOverOuter;
    [Test]
    procedure OuterBodyAfterNestedRoutine;
    [Test]
    procedure TypeDeclarationsAreSkipped;
    [Test]
    procedure InlineVariablesCountFromTheirLine;
    [Test]
    procedure AnonymousMethod;
    [Test]
    procedure CommentsAndStringsAreIgnored;
    [Test]
    procedure ProceduralTypesAreNoRoutines;
    [Test]
    procedure LineOutsideOfBodies;
  end;

implementation

uses
  System.SysUtils, BadgerPilot.Locals;

procedure TLocalsTests.Expect(const ARoutine, ANames: string; const ALines: array of string);
var
  Source: string;
  Stop, I: Integer;
  Found: TRoutineLocals;
begin
  Source := '';
  Stop := 0;
  for I := 0 to High(ALines) do
  begin
    Source := Source + ALines[I] + sLineBreak;
    if ALines[I].Contains('{@}') then
      Stop := I + 1;
  end;
  Assert.IsTrue(FindRoutineLocals(Source, Stop, Found), 'no routine found');
  Assert.AreEqual(ARoutine, Found.Routine);
  Assert.AreEqual(ANames, string.Join(',', Found.Names));
end;

procedure TLocalsTests.ParametersLocalsAndResult;
begin
  Expect('Sum', 'A,B,C,Buffer,I,Total,Result', [
    'unit U; interface implementation',
    'function Sum(const A, B: Integer; var C: string; out Buffer: array of Byte): Integer;',
    'var',
    '  I: Integer;',
    '  Total: record X, Y: Integer; end;',
    'begin',
    '  Result := A; {@}',
    'end;',
    'end.']);
end;

procedure TLocalsTests.MethodHasSelf;
begin
  Expect('TCart.Add', 'Price,Self', [
    'implementation',
    'procedure TCart.Add(Price: Currency = 0);',
    'begin',
    '  if Price > 0 then begin FSum := Price; end; {@}',
    'end;']);
end;

procedure TLocalsTests.NestedRoutineWinsOverOuter;
begin
  Expect('Inner', 'Y,Z', [
    'implementation',
    'procedure Outer(X: Integer);',
    'var A: Integer;',
    '  procedure Inner(Y: Integer);',
    '  var Z: Integer;',
    '  begin',
    '    Z := Y; {@}',
    '  end;',
    'begin',
    'end;']);
end;

procedure TLocalsTests.OuterBodyAfterNestedRoutine;
begin
  Expect('Outer', 'X,A', [
    'implementation',
    'procedure Outer(X: Integer);',
    'var A: Integer;',
    '  procedure Inner;',
    '  begin',
    '  end;',
    'begin',
    '  case X of 1: A := 1; end; {@}',
    'end;']);
end;

procedure TLocalsTests.TypeDeclarationsAreSkipped;
begin
  Expect('Run', 'N', [
    'program P;',
    'type',
    '  TForward = class;',
    '  TEmpty = class(Exception);',
    '  TThing = class',
    '    type TInner = record case Boolean of True: (A: Integer); end;',
    '    class procedure Make; static;',
    '    procedure Go(Value: Integer);',
    '  end;',
    'procedure Run(N: Integer);',
    'begin',
    '  Writeln(N); {@}',
    'end;',
    'begin',
    'end.']);
end;

procedure TLocalsTests.InlineVariablesCountFromTheirLine;
begin
  Expect('Go', 'I,Name,E', [
    'implementation',
    'procedure Go;',
    'begin',
    '  for var I := 0 to 1 do ;',
    '  var Name: string := '''';',
    '  try except on E: Exception do {@} end;',
    '  var Later := 2;',
    'end;']);
end;

procedure TLocalsTests.AnonymousMethod;
begin
  Expect('anonymous method', 'Value,Twice,Result', [
    'implementation',
    'procedure Go;',
    'var List: TList;',
    'begin',
    '  List.Sort(function(const Value: Integer): Integer',
    '    var Twice: Integer;',
    '    begin',
    '      Result := Value * 2; {@}',
    '    end);',
    'end;']);
end;

procedure TLocalsTests.CommentsAndStringsAreIgnored;
begin
  Expect('Go', 'S', [
    'implementation',
    '{ procedure Fake; begin }',
    'procedure Go;',
    'var S: string; // end; begin',
    'begin',
    '  S := ''end; procedure x''; (* end *)',
    '  S := ''''; {@}',
    'end;']);
end;

procedure TLocalsTests.ProceduralTypesAreNoRoutines;
begin
  Expect('Go', 'Callback,Other', [
    'implementation',
    'type TProc = reference to procedure(Hidden: Integer);',
    'procedure Go;',
    'var',
    '  Callback: function(Wrong: Integer): Integer;',
    '  Other: Integer;',
    'begin',
    '  Other := 1; {@}',
    'end;']);
end;

procedure TLocalsTests.LineOutsideOfBodies;
var
  Found: TRoutineLocals;
begin
  Assert.IsFalse(FindRoutineLocals('implementation' + sLineBreak + 'procedure A; forward;' + sLineBreak +
    'procedure B; begin end;', 1, Found));
end;

initialization
  TDUnitX.RegisterTestFixture(TLocalsTests);

end.
