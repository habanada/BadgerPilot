// SPDX-FileCopyrightText: 2026 Selahattin Erkoc
// SPDX-License-Identifier: MIT
unit BadgerPilot.Clipboard;

// Compiler messages can only be copied out of the message view, so the clipboard is borrowed for a moment.
// All IDE instances of a Windows session take turns, and the previous content is put back in every format
// that holds data of its own.

interface

uses
  System.SysUtils;

// Runs AWork with the clipboard to itself. False: the clipboard was not available, AWork did not run.
function BorrowClipboard(const AWork: TProc): Boolean;

implementation

uses
  Winapi.Windows, System.Generics.Collections, Vcl.Forms;

const
  LockName = 'Local\BadgerPilot.Clipboard';
  LockTimeoutMs = 10000;
  OpenAttempts = 40;
  OpenPauseMs = 50;

type
  TItem = record
    Format: UINT;
    Data: TBytes;
    Metafile: HENHMETAFILE;
  end;

function OpenWithRetry: Boolean;
var
  I: Integer;
begin
  for I := 1 to OpenAttempts do
  begin
    // An owner window is required, otherwise SetClipboardData fails after EmptyClipboard.
    if OpenClipboard(Application.Handle) then
      Exit(True);
    Sleep(OpenPauseMs);
  end;
  Result := False;
end;

// Formats without a memory block of their own: GDI handles, which Windows also offers as a DIB or an
// enhanced metafile, owner drawn formats, and the references of OLE to the object of the source.
function IsCopyable(AFormat: UINT): Boolean;
var
  Name: array[0..63] of Char;
  Text: string;
begin
  case AFormat of
    CF_BITMAP, CF_METAFILEPICT, CF_PALETTE, CF_OWNERDISPLAY, CF_DSPBITMAP, CF_DSPMETAFILEPICT,
    CF_DSPENHMETAFILE, CF_GDIOBJFIRST..CF_GDIOBJLAST:
      Exit(False);
  end;
  if GetClipboardFormatName(AFormat, Name, Length(Name)) > 0 then
  begin
    Text := Name;
    if SameText(Text, 'DataObject') or SameText(Text, 'Ole Private Data') then
      Exit(False);
  end;
  Result := True;
end;

procedure Save(AItems: TList<TItem>);
var
  Item: TItem;
  Handle: THandle;
  Source: Pointer;
  Size: NativeUInt;
  Format: UINT;
begin
  Format := EnumClipboardFormats(0);
  while Format <> 0 do
  begin
    if IsCopyable(Format) then
    begin
      Handle := GetClipboardData(Format);
      if Handle <> 0 then
      begin
        Item := Default(TItem);
        Item.Format := Format;
        if Format = CF_ENHMETAFILE then
        begin
          Item.Metafile := CopyEnhMetaFile(HENHMETAFILE(Handle), nil);
          if Item.Metafile <> 0 then
            AItems.Add(Item);
        end
        else
        begin
          Size := GlobalSize(Handle);
          Source := GlobalLock(Handle);
          if Source <> nil then
          try
            SetLength(Item.Data, Size);
            if Size > 0 then
              Move(Source^, Item.Data[0], Size);
            AItems.Add(Item);
          finally
            GlobalUnlock(Handle);
          end;
        end;
      end;
    end;
    Format := EnumClipboardFormats(Format);
  end;
end;

procedure Restore(AItems: TList<TItem>);
var
  Item: TItem;
  Handle: HGLOBAL;
  Target: Pointer;
begin
  EmptyClipboard;
  for Item in AItems do
    if Item.Format = CF_ENHMETAFILE then
    begin
      // The clipboard owns the handle after a successful call.
      if SetClipboardData(Item.Format, Item.Metafile) = 0 then
        DeleteEnhMetaFile(Item.Metafile);
    end
    else if Length(Item.Data) > 0 then
    begin
      Handle := GlobalAlloc(GMEM_MOVEABLE, Length(Item.Data));
      if Handle = 0 then
        Continue;
      Target := GlobalLock(Handle);
      Move(Item.Data[0], Target^, Length(Item.Data));
      GlobalUnlock(Handle);
      if SetClipboardData(Item.Format, Handle) = 0 then
        GlobalFree(Handle);
    end;
end;

function BorrowClipboard(const AWork: TProc): Boolean;
var
  Lock: THandle;
  Items: TList<TItem>;
begin
  Result := False;
  Lock := CreateMutex(nil, False, LockName);
  if Lock = 0 then
    Exit;
  try
    // An abandoned lock belonged to an instance that ended; it is taken over.
    if not (WaitForSingleObject(Lock, LockTimeoutMs) in [WAIT_OBJECT_0, WAIT_ABANDONED]) then
      Exit;
    try
      Items := TList<TItem>.Create;
      try
        // Without a saved copy the content stays untouched.
        if not OpenWithRetry then
          Exit;
        try
          Save(Items);
        finally
          CloseClipboard;
        end;
        try
          AWork();
          Result := True;
        finally
          if OpenWithRetry then
          try
            Restore(Items);
          finally
            CloseClipboard;
          end;
        end;
      finally
        Items.Free;
      end;
    finally
      ReleaseMutex(Lock);
    end;
  finally
    CloseHandle(Lock);
  end;
end;

end.
