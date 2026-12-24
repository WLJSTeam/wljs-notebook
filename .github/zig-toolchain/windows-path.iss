[Code]
const
  PathOwnerKey = 'Software\WLJS\ZigInstaller';

// Read the registry type so a PATH containing %variables% keeps its original semantics.
function RegGetValueType(Key: Integer; SubKey, Name: String; Flags: Cardinal;
  var ValueType: Cardinal; Data, Size: LongWord): Longint;
  external 'RegGetValueW@advapi32.dll stdcall';

procedure ReadUserPath(var Value: String; var Kind: Cardinal);
var
  Status: Longint;
begin
  Status := RegGetValueType(HKCU, 'Environment', 'Path', $1000FFFF, Kind, 0, 0);
  if Status = 2 then begin
    Value := '';
    Kind := 2;  // REG_EXPAND_SZ for a new value
  end else if (Status <> 0) or ((Kind <> 1) and (Kind <> 2)) or
      not RegQueryStringValue(HKCU, 'Environment', 'Path', Value) then
    RaiseException('Could not read the user PATH.');
end;

procedure WriteUserPath(const Value: String; Kind: Cardinal);
var
  Written: Boolean;
begin
  if Kind = 1 then
    Written := RegWriteStringValue(HKCU, 'Environment', 'Path', Value)
  else
    Written := RegWriteExpandStringValue(HKCU, 'Environment', 'Path', Value);
  if not Written then RaiseException('Could not update the user PATH.');
end;

function ExpandEnvironmentStrings(Source, Dest: String; Capacity: Cardinal): Cardinal;
  external 'ExpandEnvironmentStringsW@kernel32.dll stdcall';

function PathIndex(const Entries: TArrayOfString; const Dir: String; Kind: Cardinal): Integer;
var
  I: Integer;
  Entry, Expanded: String;
  Capacity: Cardinal;
begin
  for I := GetArrayLength(Entries) - 1 downto 0 do begin
    Entry := RemoveQuotes(Trim(Entries[I]));
    if (Kind = 2) and (Pos('%', Entry) > 0) then begin
      Capacity := ExpandEnvironmentStrings(Entry, '', 0);
      if Capacity > 0 then begin
        SetLength(Expanded, Capacity);
        if ExpandEnvironmentStrings(Entry, Expanded, Capacity) = Capacity then
          Entry := Copy(Expanded, 1, Capacity - 1);
      end;
    end;
    if CompareText(RemoveBackslashUnlessRoot(PathNormalizeSlashes(Entry)), Dir) = 0 then begin
      Result := I;
      exit;
    end;
  end;
  Result := -1;
end;

procedure RemoveAddedPath;
var
  Dir, Value: String;
  Entries: TArrayOfString;
  Kind: Cardinal;
  Index, I: Integer;
begin
  if not RegQueryStringValue(HKCU, PathOwnerKey, 'AddedPath', Dir) then exit;
  ReadUserPath(Value, Kind);
  Entries := StringSplitEx(Value, [';'], '"', stAll);
  Index := PathIndex(Entries, Dir, 1);
  if Index >= 0 then begin
    for I := Index to GetArrayLength(Entries) - 2 do Entries[I] := Entries[I + 1];
    SetArrayLength(Entries, GetArrayLength(Entries) - 1);
    WriteUserPath(StringJoin(';', Entries), Kind);
  end;
  RegDeleteValue(HKCU, PathOwnerKey, 'AddedPath');
  RegDeleteKeyIfEmpty(HKCU, PathOwnerKey);
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Dir, Entry, Value, OldDir: String;
  Kind: Cardinal;
begin
  if CurStep <> ssPostInstall then exit;
  Dir := ExpandConstant('{app}');
  if RegQueryStringValue(HKCU, PathOwnerKey, 'AddedPath', OldDir) then
    if (CompareText(Dir, OldDir) <> 0) or not WizardIsTaskSelected('addtopath') then
      RemoveAddedPath;
  if not WizardIsTaskSelected('addtopath') then exit;
  ReadUserPath(Value, Kind);
  if PathIndex(StringSplitEx(Value, [';'], '"', stAll), Dir, Kind) >= 0 then exit;
  Entry := Dir;
  if Pos(';', Entry) > 0 then Entry := '"' + Entry + '"';
  if Value <> '' then Entry := ';' + Entry;
  WriteUserPath(Value + Entry, Kind);
  if not RegWriteStringValue(HKCU, PathOwnerKey, 'AddedPath', Dir) then begin
    WriteUserPath(Value, Kind);
    RaiseException('Could not record the Zig PATH entry.');
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then RemoveAddedPath;
end;
