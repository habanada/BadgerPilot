// SPDX-FileCopyrightText: 2026 Selahattin Erkoc
// SPDX-License-Identifier: MIT
program BadgerPilotMcp;

{$APPTYPE CONSOLE}

uses
  BadgerPilot.Config in '..\plugin\BadgerPilot.Config.pas',
  BadgerPilot.Mcp in 'BadgerPilot.Mcp.pas';

begin
  RunMcpServer;
end.
