{
  SPDX-FileCopyrightText: 2026 Selahattin Erkoc
  SPDX-License-Identifier: MIT
}
// Finds the routine that contains a source line and lists the names visible as its parameters and locals.
// The reader works on the source text only: conditional compilation is not evaluated.
unit BadgerPilot.Locals;

interface

uses
  System.SysUtils, System.Generics.Collections;

type
  TRoutineLocals = record
    Routine: string;
    FirstLine: Integer;
    LastLine: Integer;
    Names: TArray<string>;
  end;

// False if no routine body contains ALine. Lines are one-based.
function FindRoutineLocals(const ASource: string; ALine: Integer; out ALocals: TRoutineLocals): Boolean;

implementation

uses
  System.Character;

type
  TToken = record
    Text: string;
    Line: Integer;
    IsWord: Boolean;
  end;

  TLocalName = record
    Name: string;
    Line: Integer;
  end;

  TReader = class
  private
    FTokens: TList<TToken>;
    FPos: Integer;
    FTarget: Integer;
    FFound: Boolean;
    FResult: TRoutineLocals;
    procedure Tokenize(const ASource: string);
    function AtEnd: Boolean;
    function Peek(AOffset: Integer = 0): string;
    function Line: Integer;
    function IsName(AOffset: Integer = 0): Boolean;
    function StartsRoutine: Boolean;
    function StartsTypeBody: Boolean;
    procedure SkipTypeBody;
    procedure ReadParameters(ANames: TList<TLocalName>);
    procedure ReadVarSection(ANames: TList<TLocalName>);
    procedure ReadBody(ANames: TList<TLocalName>);
    procedure ReadRoutine;
    procedure Add(ANames: TList<TLocalName>; const AName: string; ALine: Integer);
  public
    constructor Create(const ASource: string; ATarget: Integer);
    destructor Destroy; override;
    function Run(out ALocals: TRoutineLocals): Boolean;
  end;

function OneOf(const AText: string; const AWords: array of string): Boolean;
var
  Item: string;
begin
  for Item in AWords do
    if SameText(AText, Item) then
      Exit(True);
  Result := False;
end;

constructor TReader.Create(const ASource: string; ATarget: Integer);
begin
  inherited Create;
  FTokens := TList<TToken>.Create;
  FTarget := ATarget;
  Tokenize(ASource);
end;

destructor TReader.Destroy;
begin
  FTokens.Free;
  inherited;
end;

// Comments, directives and string literals are dropped.
procedure TReader.Tokenize(const ASource: string);
var
  I, N, Current, Start: Integer;

  function At(AIndex: Integer): Char;
  begin
    if AIndex <= N then
      Result := ASource[AIndex]
    else
      Result := #0;
  end;

  procedure Push(const AText: string; AWord: Boolean);
  var
    Token: TToken;
  begin
    Token.Text := AText;
    Token.Line := Current;
    Token.IsWord := AWord;
    FTokens.Add(Token);
  end;

  procedure Step;
  begin
    if At(I) = #10 then
      Inc(Current);
    Inc(I);
  end;

var
  C: Char;
  Quotes: Integer;
begin
  I := 1;
  N := Length(ASource);
  Current := 1;
  while I <= N do
  begin
    C := ASource[I];
    if C = '{' then
    begin
      while (I <= N) and (At(I) <> '}') do
        Step;
      Step;
    end
    else if (C = '(') and (At(I + 1) = '*') then
    begin
      Inc(I, 2);
      while (I <= N) and not ((At(I) = '*') and (At(I + 1) = ')')) do
        Step;
      Inc(I, 2);
    end
    else if (C = '/') and (At(I + 1) = '/') then
    begin
      while (I <= N) and (At(I) <> #10) do
        Inc(I);
    end
    else if C = '''' then
    begin
      Quotes := 0;
      while At(I + Quotes) = '''' do
        Inc(Quotes);
      // A text block opens with an odd number of at least three quotes at the end of a line.
      if (Quotes >= 3) and Odd(Quotes) and CharInSet(At(I + Quotes), [#13, #10]) then
      begin
        var Fence := StringOfChar('''', Quotes);
        Inc(I, Quotes);
        while (I <= N) and (Copy(ASource, I, Quotes) <> Fence) do
          Step;
        Inc(I, Quotes);
      end
      else
      begin
        Inc(I);
        while (I <= N) and (At(I) <> #10) do
        begin
          if At(I) = '''' then
          begin
            Inc(I);
            if At(I) <> '''' then
              Break;
          end;
          Inc(I);
        end;
      end;
      Push('''', False);
    end
    else if C.IsLetter or (C = '_') then
    begin
      Start := I;
      while At(I).IsLetterOrDigit or (At(I) = '_') do
        Inc(I);
      Push(Copy(ASource, Start, I - Start), True);
    end
    else if (C = '&') and (At(I + 1).IsLetter or (At(I + 1) = '_')) then
    begin
      // An escaped identifier is never a keyword.
      Start := I;
      Inc(I);
      while At(I).IsLetterOrDigit or (At(I) = '_') do
        Inc(I);
      Push(Copy(ASource, Start, I - Start), True);
    end
    else if (C = ':') and (At(I + 1) = '=') then
    begin
      Push(':=', False);
      Inc(I, 2);
    end
    else
    begin
      if not C.IsWhiteSpace then
        Push(C, False);
      Step;
    end;
  end;
end;

function TReader.AtEnd: Boolean;
begin
  Result := FPos >= FTokens.Count;
end;

function TReader.Peek(AOffset: Integer): string;
begin
  if (FPos + AOffset >= 0) and (FPos + AOffset < FTokens.Count) then
    Result := FTokens[FPos + AOffset].Text
  else
    Result := '';
end;

function TReader.Line: Integer;
begin
  if FTokens.Count = 0 then
    Exit(0);
  if AtEnd then
    Result := FTokens.Last.Line
  else
    Result := FTokens[FPos].Line;
end;

function TReader.IsName(AOffset: Integer): Boolean;
begin
  Result := (FPos + AOffset >= 0) and (FPos + AOffset < FTokens.Count) and FTokens[FPos + AOffset].IsWord;
end;

// Procedural types ("= procedure", ": function", "reference to procedure") have no body.
function TReader.StartsRoutine: Boolean;
begin
  Result := OneOf(Peek, ['procedure', 'function', 'constructor', 'destructor', 'operator']) and
    not OneOf(Peek(-1), ['=', ':', 'to']);
end;

function TReader.StartsTypeBody: Boolean;
var
  Offset: Integer;
begin
  if SameText(Peek, 'record') then
    Exit(True);
  if not OneOf(Peek, ['class', 'interface', 'object', 'dispinterface']) then
    Exit(False);
  if not ((Peek(-1) = '=') or (SameText(Peek(-1), 'packed') and (Peek(-2) = '='))) then
    Exit(False);
  if SameText(Peek(1), 'of') or (Peek(1) = ';') then
    Exit(False);
  // "class(TBase);" is a complete declaration without a body.
  if Peek(1) = '(' then
  begin
    Offset := 2;
    while (Peek(Offset) <> '') and (Peek(Offset) <> ')') do
      Inc(Offset);
    if Peek(Offset + 1) = ';' then
      Exit(False);
  end;
  Result := True;
end;

procedure TReader.SkipTypeBody;
var
  Depth: Integer;
begin
  Depth := 0;
  repeat
    if StartsTypeBody then
      Inc(Depth)
    else if SameText(Peek, 'end') then
      Dec(Depth);
    Inc(FPos);
  until (Depth <= 0) or AtEnd;
end;

procedure TReader.Add(ANames: TList<TLocalName>; const AName: string; ALine: Integer);
var
  Item: TLocalName;
begin
  for Item in ANames do
    if SameText(Item.Name, AName) then
      Exit;
  Item.Name := AName;
  Item.Line := ALine;
  ANames.Add(Item);
end;

// From "(" to the matching ")". A name is a word that is followed by ",", ":", ";" or ")" before the type.
procedure TReader.ReadParameters(ANames: TList<TLocalName>);
var
  Depth, Brackets: Integer;
  InType: Boolean;
begin
  Depth := 0;
  Brackets := 0;
  InType := False;
  repeat
    if Peek = '(' then
      Inc(Depth)
    else if Peek = ')' then
      Dec(Depth)
    else if Peek = '[' then
      Inc(Brackets)
    else if Peek = ']' then
      Dec(Brackets)
    else if (Depth = 1) and (Brackets = 0) then
    begin
      if Peek = ':' then
        InType := True
      else if Peek = ';' then
        InType := False
      else if not InType and IsName and OneOf(Peek(1), [',', ':', ';', ')']) then
        Add(ANames, Peek, 0);
    end;
    Inc(FPos);
  until (Depth <= 0) or AtEnd;
end;

procedure TReader.ReadVarSection(ANames: TList<TLocalName>);
var
  Pending: TList<string>;
  Depth: Integer;
  Name: string;
begin
  Pending := TList<string>.Create;
  try
    while IsName and OneOf(Peek(1), [',', ':']) do
    begin
      Pending.Clear;
      while IsName do
      begin
        Pending.Add(Peek);
        Inc(FPos);
        if Peek <> ',' then
          Break;
        Inc(FPos);
      end;
      for Name in Pending do
        Add(ANames, Name, 0);
      Depth := 0;
      while not AtEnd do
      begin
        if SameText(Peek, 'record') then
        begin
          SkipTypeBody;
          Continue;
        end;
        if OneOf(Peek, ['(', '[']) then
          Inc(Depth)
        else if OneOf(Peek, [')', ']']) then
          Dec(Depth)
        else if (Peek = ';') and (Depth = 0) then
        begin
          Inc(FPos);
          Break;
        end;
        Inc(FPos);
      end;
    end;
  finally
    Pending.Free;
  end;
end;

// Starts at "begin" or "asm". Variables declared inline count from their line on.
procedure TReader.ReadBody(ANames: TList<TLocalName>);
var
  Depth: Integer;
begin
  Depth := 0;
  while not AtEnd do
  begin
    if OneOf(Peek, ['begin', 'case', 'try', 'asm']) then
      Inc(Depth)
    else if SameText(Peek, 'record') then
    begin
      SkipTypeBody;
      Continue;
    end
    else if SameText(Peek, 'end') then
    begin
      Dec(Depth);
      if Depth = 0 then
        Exit;
    end
    else if StartsRoutine then
    begin
      ReadRoutine;
      Continue;
    end
    else if SameText(Peek, 'var') and IsName(1) then
    begin
      var Offset := 1;
      while IsName(Offset) do
      begin
        if Line <= FTarget then
          Add(ANames, Peek(Offset), Line);
        if Peek(Offset + 1) <> ',' then
          Break;
        Inc(Offset, 2);
      end;
    end
    else if SameText(Peek, 'on') and IsName(1) and (Peek(2) = ':') then
    begin
      if Line <= FTarget then
        Add(ANames, Peek(1), Line);
    end;
    Inc(FPos);
  end;
end;

procedure TReader.ReadRoutine;
var
  Names: TList<TLocalName>;
  Name: string;
  IsFunction, IsMethod: Boolean;
  Angle, First, I: Integer;
begin
  Names := TList<TLocalName>.Create;
  try
    IsFunction := OneOf(Peek, ['function', 'operator']);
    Inc(FPos);
    Name := '';
    // The name with qualifiers and type arguments; anonymous methods have none.
    Angle := 0;
    while not AtEnd and ((IsName and ((Name = '') or Name.EndsWith('.') or (Angle > 0))) or
      (Peek = '.') or (Peek = '<') or (Angle > 0)) do
    begin
      if Peek = '<' then
        Inc(Angle)
      else if Peek = '>' then
        Dec(Angle);
      Name := Name + Peek;
      Inc(FPos);
    end;
    IsMethod := Name.Contains('.');
    if Peek = '(' then
      ReadParameters(Names);
    while not AtEnd do
    begin
      if OneOf(Peek, ['forward', 'external']) then
        Exit;
      if OneOf(Peek, ['begin', 'asm']) then
        Break;
      // A header inside a type, or the end of the unit: there is no body.
      if OneOf(Peek, ['end', 'implementation', 'initialization', 'finalization']) then
        Exit;
      if OneOf(Peek, ['var', 'threadvar']) then
      begin
        Inc(FPos);
        ReadVarSection(Names);
        Continue;
      end;
      if StartsRoutine then
      begin
        ReadRoutine;
        Continue;
      end;
      if StartsTypeBody then
      begin
        SkipTypeBody;
        Continue;
      end;
      Inc(FPos);
    end;
    if AtEnd then
      Exit;
    First := Line;
    if IsMethod then
      Add(Names, 'Self', 0);
    if IsFunction then
      Add(Names, 'Result', 0);
    ReadBody(Names);
    // The innermost body wins: nested routines finish first.
    if not FFound and (FTarget >= First) and (FTarget <= Line) then
    begin
      FFound := True;
      if Name = '' then
        Name := 'anonymous method';
      FResult.Routine := Name;
      FResult.FirstLine := First;
      FResult.LastLine := Line;
      SetLength(FResult.Names, Names.Count);
      for I := 0 to Names.Count - 1 do
        FResult.Names[I] := Names[I].Name;
    end;
    Inc(FPos);
  finally
    Names.Free;
  end;
end;

function TReader.Run(out ALocals: TRoutineLocals): Boolean;
var
  I: Integer;
begin
  FPos := 0;
  // The interface section only declares; bodies start after "implementation".
  for I := 0 to FTokens.Count - 1 do
    if SameText(FTokens[I].Text, 'implementation') then
    begin
      FPos := I + 1;
      Break;
    end;
  while not AtEnd and not FFound do
    if StartsTypeBody then
      SkipTypeBody
    else if StartsRoutine then
      ReadRoutine
    else
      Inc(FPos);
  ALocals := FResult;
  Result := FFound;
end;

function FindRoutineLocals(const ASource: string; ALine: Integer; out ALocals: TRoutineLocals): Boolean;
var
  Reader: TReader;
begin
  Reader := TReader.Create(ASource, ALine);
  try
    Result := Reader.Run(ALocals);
  finally
    Reader.Free;
  end;
end;

end.
