{* longq: master volume + in-game loudness normalisation (operator 2026-11-29).
 *   - the output device (Universal Audio Thunderbolt) has no macOS volume, so the Karaoke FX panel "Game volume" slider
 *     (~/Music/LiveVocal/karaokefx.gamevol, 0..100) is the MASTER: it scales music, preview and stems together via the
 *     mixer's app volume, so their ratios stay (operator 2026-11-29 newest ruling: no F11/F12 keys).
 *   - loudness: ~/.local/share/usdx_ai/loudness.tsv (path TAB lufs TAB true-peak dBTP TAB mtime) is filled by the
 *     night scan / on-demand worker. Gain (dB) = -14 - lufs, never raising the true peak above -1 dBTP; turning down is
 *     always allowed; a missing row = 0 dB. Audio files are never modified.
 * Pure Pascal (no game units) so longq/odtest can test it headless.
 *}
unit ULongqVolume;

interface

{$IFDEF FPC}
  {$MODE Delphi}
{$ENDIF}

const
  LQ_TARGET_LUFS = -14.0;
  LQ_TP_CEIL = -1.0;
  LQ_MAX_BOOST_DB = 9.0;
  LQ_MASTER_MAX = 200;   // operator 12-10: game volume up to 200%; above 100 the boost still stops at -1 dBTP

var
  LqMasterPct: integer = 100;
  LqCurrentAudio: UTF8String = '';   // file of the song that is open in the playback (set by TAudioPlaybackBase.Open)

function LqMasterStep(Pct, Dir: integer): integer;
{ reads the slider file by CONTENT (FileAge has 1-2 s resolution); true when the master changed }
function LqMasterPoll(const Path: UTF8String): boolean;
function LqMasterAmp(Pct: integer): single;
function LqLoudGainDb(Lufs, Tp: double): double;
function LqDbToAmp(Db: double): single;
{ gain (linear) for one audio file; 1.0 when the table has no row }
function LqLoudGainAmp(const Mp3Path: UTF8String): single;
{ master * loudness gain for one audio file }
function LqVolOutputAmp(const Mp3Path: UTF8String): single;
function LqLoudTablePath: UTF8String;
procedure LqLoudSetTable(const Path: UTF8String);
function LqLoudParseLine(const Line: UTF8String; out Key: UTF8String; out Lufs, Tp: double): boolean;

implementation

uses
  Classes,
  Math,
  SysUtils;

var
  TablePath: UTF8String = '';
  Keys: TStringList = nil;
  Lufs, Tps: array of double;
  TableAge: longint = -2;
  NextCheck: int64 = 0;

function LqMasterStep(Pct, Dir: integer): integer;
begin
  if Pct mod 5 = 0 then
    Result := Pct + Dir * 5
  else if Dir > 0 then
    Result := (Pct div 5 + 1) * 5
  else
    Result := (Pct div 5) * 5;
  if Result < 0 then
    Result := 0;
  if Result > LQ_MASTER_MAX then
    Result := LQ_MASTER_MAX;
end;

function LqMasterPoll(const Path: UTF8String): boolean;
var
  F: TextFile;
  V: integer;
  Line: string;
begin
  Result := false;
  try
    AssignFile(F, Path);
    Reset(F);
    try
      ReadLn(F, Line);
    finally
      CloseFile(F);
    end;
    if not TryStrToInt(Trim(Line), V) then
      Exit;
    if V < 0 then V := 0;
    if V > LQ_MASTER_MAX then V := LQ_MASTER_MAX;
    if V <> LqMasterPct then
    begin
      LqMasterPct := V;
      Result := true;
    end;
  except
  end;
end;

function LqMasterAmp(Pct: integer): single;
begin
  if Pct < 0 then
    Pct := 0;
  if Pct > LQ_MASTER_MAX then
    Pct := LQ_MASTER_MAX;
  Result := Pct / 100;   // linear: same feel as the Karaoke FX "Game volume" slider always had
end;

function LqDbToAmp(Db: double): single;
begin
  Result := Power(10.0, Db / 20.0);
end;

function LqLoudGainDb(Lufs, Tp: double): double;
begin
  Result := LQ_TARGET_LUFS - Lufs;
  if Result > LQ_MAX_BOOST_DB then
    Result := LQ_MAX_BOOST_DB;
  if Tp + Result > LQ_TP_CEIL then   // never clip: a boost stops where the true peak reaches -1 dBTP
    Result := LQ_TP_CEIL - Tp;
  // a quiet track whose peak already sits at the ceiling gets 0, never a cut caused by the cap alone
  if (Result < 0) and (LQ_TARGET_LUFS - Lufs >= 0) then
    Result := 0;
end;

function LqLoudTablePath: UTF8String;
begin
  if TablePath <> '' then
    Exit(TablePath);
  Result := GetEnvironmentVariable('HOME') + '/.local/share/usdx_ai/loudness.tsv';
end;

procedure LqLoudSetTable(const Path: UTF8String);
begin
  TablePath := Path;
  TableAge := -2;
  NextCheck := 0;
end;

function LqLoudParseLine(const Line: UTF8String; out Key: UTF8String; out Lufs, Tp: double): boolean;
var
  P: TStringList;
  FS: TFormatSettings;
begin
  Result := false;
  Key := '';
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';
  P := TStringList.Create;
  try
    P.Delimiter := #9;
    P.StrictDelimiter := true;
    P.DelimitedText := Line;
    if (P.Count < 3) or (P[0] = '') or (P[0][1] = '#') then
      Exit;
    if not TryStrToFloat(P[1], Lufs, FS) then
      Exit;
    if not TryStrToFloat(P[2], Tp, FS) then
      Exit;
    Key := P[0];
    Result := true;
  finally
    P.Free;
  end;
end;

function TailKey(const Path: UTF8String): UTF8String; forward;

procedure Reload;
var
  L: TStringList;
  I, N, F: integer;
  K: UTF8String;
  A, B: double;
begin
  if Keys = nil then
  begin
    Keys := TStringList.Create;
  end;
  Keys.Clear;
  Keys.Sorted := true;
  Keys.Duplicates := dupIgnore;   // rows are read newest first: the newest row of a path is the one kept
  SetLength(Lufs, 0);
  SetLength(Tps, 0);
  L := TStringList.Create;
  try
    try
      L.LoadFromFile(LqLoudTablePath);
    except
      Exit;
    end;
    for I := L.Count - 1 downto 0 do
      if LqLoudParseLine(L[I], K, A, B) then
      begin
        N := Length(Lufs);
        SetLength(Lufs, N + 1);
        SetLength(Tps, N + 1);
        Lufs[N] := A;
        Tps[N] := B;
        if not Keys.Find(K, F) then   // AddObject would overwrite the object of an ignored duplicate
          Keys.AddObject(K, TObject(PtrInt(N)));
        if (TailKey(K) <> K) and not Keys.Find('tail:' + TailKey(K), F) then
          Keys.AddObject('tail:' + TailKey(K), TObject(PtrInt(N)));
      end;
  finally
    L.Free;
  end;
end;

{ "Folder/file.mp3": still matches when the song folder is reached through another prefix (symlink, moved library) }
function TailKey(const Path: UTF8String): UTF8String;
var
  I, N: integer;
begin
  Result := Path;
  N := 0;
  for I := Length(Path) downto 1 do
    if Path[I] = '/' then
    begin
      Inc(N);
      if N = 2 then
      begin
        Result := Copy(Path, I + 1, MaxInt);
        Exit;
      end;
    end;
end;

function Lookup(const Path: UTF8String; out A, B: double): boolean;
var
  Age: longint;
  Now: int64;
  I: integer;
begin
  Result := false;
  Now := trunc(SysUtils.Now * 86400);
  if Now >= NextCheck then
  begin
    NextCheck := Now + 5;
    Age := FileAge(LqLoudTablePath);
    if Age <> TableAge then
    begin
      TableAge := Age;
      if Age = -1 then
      begin
        if Keys <> nil then
          Keys.Clear;
        SetLength(Lufs, 0);
      end
      else
        Reload;
    end;
  end;
  if (Keys = nil) or (Keys.Count = 0) then
    Exit;
  if not Keys.Find(Path, I) then
    if not Keys.Find('tail:' + TailKey(Path), I) then
      Exit;
  A := Lufs[PtrInt(Keys.Objects[I])];
  B := Tps[PtrInt(Keys.Objects[I])];
  Result := true;
end;

function LqLoudGainAmp(const Mp3Path: UTF8String): single;
var
  A, B: double;
begin
  Result := 1.0;
  if (Mp3Path <> '') and Lookup(Mp3Path, A, B) then
    Result := LqDbToAmp(LqLoudGainDb(A, B));
end;

function LqVolOutputAmp(const Mp3Path: UTF8String): single;
var
  A, B, Db: double;
begin
  Result := LqMasterAmp(LqMasterPct) * LqLoudGainAmp(Mp3Path);
  if Result <= 1.0 then
    Exit;
  // above unity (master > 100): never distort (#10673). Unknown peak = no boost; known peak stops at -1 dBTP.
  if (Mp3Path = '') or not Lookup(Mp3Path, A, B) then
    Exit(Min(Result, 1.0));
  Db := LQ_TP_CEIL - B;
  if Db < 0 then
    Db := 0;
  Result := Min(Result, LqDbToAmp(Db));
end;

finalization
  Keys.Free;
end.
