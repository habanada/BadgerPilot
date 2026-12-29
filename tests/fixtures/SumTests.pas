// SPDX-FileCopyrightText: 2026 Selahattin Erkoc
// SPDX-License-Identifier: MIT
unit SumTests;

interface

uses
  DUnitX.TestFramework;

type
  [TestFixture]
  TSumTests = class
  public
    [Test]
    procedure Passes;
    [Test]
    procedure Fails;
    [Test]
    [Ignore('not ready')]
    procedure Skipped;
  end;

implementation

procedure TSumTests.Passes;
begin
  Assert.AreEqual(4, 2 + 2);
end;

procedure TSumTests.Fails;
begin
  Assert.AreEqual(5, 2 + 2, 'sum is wrong');
end;

procedure TSumTests.Skipped;
begin
  Assert.Fail;
end;

initialization
  TDUnitX.RegisterTestFixture(TSumTests);

end.
