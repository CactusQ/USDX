{* longq: on-demand songs (operator 2026-11-29). A search with no local hit lists downloadable songs; Enter queues one;
 * a worker (longq/ondemand/ondemand.py, LaunchAgent com.longnguyen.usdx-ondemand) builds a quick lyrics-only chart into
 * songs/_QUICK_LYRICS and the game adds it live.
 *
 * Files in ~/.local/share/usdx_ai/ondemand (all paths from $HOME):
 *   requests.tsv   game appends "<epoch> TAB <query>"
 *   suggest.tsv    "#<epoch> TAB <query>" then "artist TAB title TAB seconds TAB group(A|T|M) TAB label" rows or "!<error>"; written by `ondemand.py --suggest`
 *   state.tsv      id, status(queued|working|ready|failed|acked), query, info, epoch, step, pct, eta_s   (one row per request;
 *                  'acked' = played or dismissed, the list ignores it)
 *   played.tsv     game appends the chart path of every song that reached the singing screen (ACK: leaves the downloads list)
 *   dismissed.tsv  game appends "id TAB state-epoch" when the player removes a row (X / Backspace in the downloads list)
 * A RETRY is another request line for the same query: the worker takes it as a fresh attempt (widened lyrics search).
 * The game never does network I/O: it spawns the helper detached and polls the files (1 stat per poll).
 *
 * Pure string helpers + small file I/O, no game units: tested by longq/odtest/odtest.pas.
 *}
unit ULongqOnDemand;

interface

{$IFDEF FPC}
  {$MODE Delphi}
{$ENDIF}

uses
  Classes;

type
  TLqOdReq = record
    Id, Status, Query, Info, Step: UTF8String;
    Pct, Eta: integer;
    Epoch: int64;
  end;
  TLqOdReqs = array of TLqOdReq;

  TLqOdSug = record
    Artist, Title: UTF8String;
    Secs: integer;
    Group: char;          // 'A' artist matched the query, 'T' title matched, 'M' other
    VerLabel: UTF8String; // 'live', 'remix'... for a non-studio version, else ''
  end;
  TLqOdSugs = array of TLqOdSug;

{ one search string: control chars and tabs -> space, runs of spaces squeezed, trimmed }
function LqOdCleanQuery(const Q: UTF8String): UTF8String;
{ same, lower-cased (ASCII) for comparing a typed query with a stored one }
function LqOdQueryKey(const Q: UTF8String): UTF8String;
function LqOdParseState(const Text: UTF8String): TLqOdReqs;
{ Query = the query the suggestions belong to; Err <> '' when the helper reported an error }
function LqOdParseSuggest(const Text: UTF8String; out Query, Err: UTF8String): TLqOdSugs;
function LqOdFindReq(const Reqs: TLqOdReqs; const Query: UTF8String): integer;
{ last two path components ("Artist - Title (quick)/Artist - Title.txt"): the same chart under another songs root still matches
  (internal songs folder -> SongDir1 on the SSD). Finding 15668. }
function LqOdPathTail(const Path: UTF8String): UTF8String;
{ key of one state row for dismissed.tsv: "id TAB state-epoch" (a row that fails again later has a new epoch and shows again) }
function LqOdDismissKey(const R: TLqOdReq): UTF8String;
{ downloads-list ACK (operator 2026-12-11): True when the row must not be listed: status 'acked' (the worker pruned it), a ready
  row whose chart was sung (PlayedTails = LqOdPathTail of every played.tsv line), or a ready/failed row the player dismissed
  (Dismissed = LqOdDismissKey lines). Nil lists count as empty. }
function LqOdReqHidden(const R: TLqOdReq; PlayedTails, Dismissed: TStrings): boolean;
function LqOdFmtSecs(Secs: integer): UTF8String;     // 307 -> '5:07'
function LqOdFmtEta(Eta: integer): UTF8String;       // 12 -> '12 s', 95 -> '2 min'
function LqOdStepLabel(const Step: UTF8String): UTF8String;
{ longq (operator 2026-11-29 16:58/17:4x): card badge of an on-demand song in the year slot. MetaJson = .ondemand.json text
  ('' when the song is no on-demand song), Played = it was sung once. "NEW" until first played; "scored soon" while the
  scored chart is still being built; "lyrics only" when the backfill gave up; nothing once scored and played. }
function LqOdBadge(const MetaJson: UTF8String; Played: boolean; const YearText: UTF8String): UTF8String;
{ value of "scored" in .ondemand.json ('' when absent) }
function LqOdScoredValue(const MetaJson: UTF8String): UTF8String;
{ single-quoted for /bin/sh }
function LqOdShellQuote(const S: UTF8String): UTF8String;
function LqOdSuggestCommand(const Query: UTF8String): UTF8String;

function LqOdDir: UTF8String;
{ append a request; False when the query is empty }
function LqOdRequest(const Query: UTF8String): boolean;
{ run `ondemand.py --suggest` detached; the game never waits for it }
procedure LqOdSpawnSuggest(const Query: UTF8String);
{ re-read files only when their modification time changed since the last call }
function LqOdPollState(var Reqs: TLqOdReqs): boolean;
function LqOdPollSuggest(var Sugs: TLqOdSugs; var Query, Err: UTF8String): boolean;

implementation

uses
  DateUtils,
  SysUtils,
  Unix;

function LqOdPathTail(const Path: UTF8String): UTF8String;
var
  I, Cuts: integer;
  P: UTF8String;
begin
  P := Trim(Path);
  Cuts := 0;
  Result := P;
  for I := Length(P) downto 1 do
    if P[I] = '/' then
    begin
      Inc(Cuts);
      if Cuts = 2 then
      begin
        Result := Copy(P, I + 1, MaxInt);
        Exit;
      end;
    end;
end;

function LqOdDismissKey(const R: TLqOdReq): UTF8String;
begin
  Result := R.Id + #9 + IntToStr(R.Epoch);
end;

function LqOdReqHidden(const R: TLqOdReq; PlayedTails, Dismissed: TStrings): boolean;
begin
  Result := true;
  if R.Status = 'acked' then
    Exit;
  if (R.Status = 'ready') and (PlayedTails <> nil) and (R.Info <> '') and (PlayedTails.IndexOf(LqOdPathTail(R.Info)) >= 0) then
    Exit;
  if ((R.Status = 'ready') or (R.Status = 'failed')) and (Dismissed <> nil) and (Dismissed.IndexOf(LqOdDismissKey(R)) >= 0) then
    Exit;
  Result := false;
end;

var
  StateAge, SugAge: longint;

function LqOdCleanQuery(const Q: UTF8String): UTF8String;
var
  I: integer;
  LastSpace: boolean;
begin
  Result := '';
  LastSpace := true;
  for I := 1 to Length(Q) do
  begin
    if Q[I] < ' ' then
    begin
      if not LastSpace then
        Result := Result + ' ';
      LastSpace := true;
    end
    else if Q[I] = ' ' then
    begin
      if not LastSpace then
        Result := Result + ' ';
      LastSpace := true;
    end
    else
    begin
      Result := Result + Q[I];
      LastSpace := false;
    end;
  end;
  Result := Trim(Result);
end;

function LqOdQueryKey(const Q: UTF8String): UTF8String;
var
  I: integer;
begin
  Result := LqOdCleanQuery(Q);
  for I := 1 to Length(Result) do
    if Result[I] in ['A'..'Z'] then
      Result[I] := Chr(Ord(Result[I]) + 32);
end;

function SplitTabs(const Line: UTF8String; out Parts: TStringList): boolean;
var
  Start, I: integer;
begin
  Parts := TStringList.Create;
  Start := 1;
  for I := 1 to Length(Line) + 1 do
    if (I > Length(Line)) or (Line[I] = #9) then
    begin
      Parts.Add(Copy(Line, Start, I - Start));
      Start := I + 1;
    end;
  Result := true;
end;

function LqOdParseState(const Text: UTF8String): TLqOdReqs;
var
  Lines, P: TStringList;
  I, N: integer;
begin
  SetLength(Result, 0);
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    for I := 0 to Lines.Count - 1 do
    begin
      SplitTabs(Lines[I], P);
      try
        if P.Count < 5 then
          Continue;
        N := Length(Result);
        SetLength(Result, N + 1);
        Result[N].Id := P[0];
        Result[N].Status := P[1];
        Result[N].Query := P[2];
        Result[N].Info := P[3];
        Result[N].Epoch := StrToInt64Def(P[4], 0);
        Result[N].Step := '';
        Result[N].Pct := 0;
        Result[N].Eta := 0;
        if P.Count > 5 then Result[N].Step := P[5];
        if P.Count > 6 then Result[N].Pct := StrToIntDef(P[6], 0);
        if P.Count > 7 then Result[N].Eta := StrToIntDef(P[7], 0);
      finally
        P.Free;
      end;
    end;
  finally
    Lines.Free;
  end;
end;

function LqOdParseSuggest(const Text: UTF8String; out Query, Err: UTF8String): TLqOdSugs;
var
  Lines, P: TStringList;
  I, N: integer;
  L: UTF8String;
begin
  SetLength(Result, 0);
  Query := '';
  Err := '';
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    for I := 0 to Lines.Count - 1 do
    begin
      L := Lines[I];
      if L = '' then
        Continue;
      if L[1] = '#' then
      begin
        SplitTabs(Copy(L, 2, MaxInt), P);
        try
          if P.Count > 1 then
            Query := P[1];
        finally
          P.Free;
        end;
      end
      else if L[1] = '!' then
        Err := Copy(L, 2, MaxInt)
      else
      begin
        SplitTabs(L, P);
        try
          if P.Count < 3 then
            Continue;
          N := Length(Result);
          SetLength(Result, N + 1);
          Result[N].Artist := P[0];
          Result[N].Title := P[1];
          Result[N].Secs := StrToIntDef(P[2], 0);
          Result[N].Group := 'M';
          if (P.Count > 3) and (P[3] <> '') then
            Result[N].Group := P[3][1];
          Result[N].VerLabel := '';
          if P.Count > 4 then
            Result[N].VerLabel := P[4];
        finally
          P.Free;
        end;
      end;
    end;
  finally
    Lines.Free;
  end;
end;

function LqOdFindReq(const Reqs: TLqOdReqs; const Query: UTF8String): integer;
var
  I: integer;
  K: UTF8String;
begin
  Result := -1;
  K := LqOdQueryKey(Query);
  if K = '' then
    Exit;
  for I := High(Reqs) downto 0 do // newest row of that query wins
    if LqOdQueryKey(Reqs[I].Query) = K then
      Exit(I);
end;

function LqOdFmtSecs(Secs: integer): UTF8String;
begin
  Result := IntToStr(Secs div 60) + ':' + Format('%.2d', [Secs mod 60]);
end;

function LqOdFmtEta(Eta: integer): UTF8String;
begin
  if Eta < 1 then
    Eta := 1;
  if Eta < 90 then
    Result := IntToStr(Eta) + ' s'
  else
    Result := IntToStr((Eta + 30) div 60) + ' min';
end;

function JoinDot(const A, B: UTF8String): UTF8String;
begin
  if A = '' then
    Result := B
  else
    Result := A + ' · ' + B;
end;

function LqOdScoredValue(const MetaJson: UTF8String): UTF8String;
var
  P, Q: integer;
begin
  Result := '';
  P := Pos('"scored"', MetaJson);
  if P = 0 then
    Exit;
  P := P + Length('"scored"');
  while (P <= Length(MetaJson)) and (MetaJson[P] in [' ', ':', #9, #10, #13]) do
    Inc(P);
  if (P > Length(MetaJson)) or (MetaJson[P] <> '"') then
    Exit;
  Q := P + 1;
  while (Q <= Length(MetaJson)) and (MetaJson[Q] <> '"') do
    Inc(Q);
  Result := Copy(MetaJson, P + 1, Q - P - 1);
end;

function LqOdBadge(const MetaJson: UTF8String; Played: boolean; const YearText: UTF8String): UTF8String;
var
  Sc, B: UTF8String;
begin
  Result := YearText;
  if MetaJson = '' then
    Exit;
  Sc := LqOdScoredValue(MetaJson);
  B := '';
  if not Played then
    B := 'NEW';
  if Sc = '' then
    B := JoinDot(B, 'scored soon')
  else if (Pos('skipped:', Sc) = 1) or (Pos('error:', Sc) = 1) or (Pos('in_library:', Sc) = 1) then
    B := JoinDot(B, 'lyrics only');
  if B <> '' then
    Result := JoinDot(YearText, B);
end;

function LqOdStepLabel(const Step: UTF8String): UTF8String;
begin
  if Step = 'download' then Result := 'Downloading'
  else if Step = 'lyrics' then Result := 'Lyrics'
  else if Step = 'chart' then Result := 'Timing'
  else if Step = 'cover' then Result := 'Cover'
  else if Step = 'done' then Result := 'Done'
  else Result := 'Waiting';
end;

function LqOdShellQuote(const S: UTF8String): UTF8String;
var
  I: integer;
begin
  Result := '''';
  for I := 1 to Length(S) do
    if S[I] = '''' then
      Result := Result + '''\'''''
    else
      Result := Result + S[I];
  Result := Result + '''';
end;

function LqOdDir: UTF8String;
begin
  Result := GetEnvironmentVariable('HOME') + '/.local/share/usdx_ai/ondemand';
end;

function LqOdSuggestCommand(const Query: UTF8String): UTF8String;
begin
  // Apple's python3 is enough (stdlib only); prefer the Homebrew one when present
  Result := 'P=/usr/local/bin/python3; [ -x "$P" ] || P=/usr/bin/python3; "$P" "$HOME/src/USDX/longq/ondemand/ondemand.py" --suggest ' +
    LqOdShellQuote(LqOdCleanQuery(Query)) + ' >/dev/null 2>&1 &';
end;

function LqOdRequest(const Query: UTF8String): boolean;
var
  Q, Path: UTF8String;
  F: TextFile;
begin
  Q := LqOdCleanQuery(Query);
  Result := Q <> '';
  if not Result then
    Exit;
  ForceDirectories(LqOdDir);
  Path := LqOdDir + '/requests.tsv';
  AssignFile(F, Path);
  {$I-}
  if FileExists(Path) then
    Append(F)
  else
    Rewrite(F);
  {$I+}
  if IOResult <> 0 then
    Exit(false);
  WriteLn(F, IntToStr(DateTimeToUnix(Now, false)) + #9 + Q);
  CloseFile(F);
end;

procedure LqOdSpawnSuggest(const Query: UTF8String);
begin
  if LqOdCleanQuery(Query) = '' then
    Exit;
  ForceDirectories(LqOdDir);
  fpSystem(LqOdSuggestCommand(Query));
end;

function ReadAll(const Path: UTF8String): UTF8String;
var
  L: TStringList;
begin
  Result := '';
  L := TStringList.Create;
  try
    try
      L.LoadFromFile(Path);
      Result := L.Text;
    except
      Result := '';
    end;
  finally
    L.Free;
  end;
end;

function LqOdPollState(var Reqs: TLqOdReqs): boolean;
var
  Path: UTF8String;
  Age: longint;
begin
  Path := LqOdDir + '/state.tsv';
  Age := FileAge(Path);
  Result := Age <> StateAge;
  if not Result then
    Exit;
  StateAge := Age;
  if Age = -1 then
    SetLength(Reqs, 0)
  else
    Reqs := LqOdParseState(ReadAll(Path));
end;

function LqOdPollSuggest(var Sugs: TLqOdSugs; var Query, Err: UTF8String): boolean;
var
  Path: UTF8String;
  Age: longint;
begin
  Path := LqOdDir + '/suggest.tsv';
  Age := FileAge(Path);
  Result := Age <> SugAge;
  if not Result then
    Exit;
  SugAge := Age;
  if Age = -1 then
  begin
    SetLength(Sugs, 0);
    Query := '';
    Err := '';
  end
  else
    Sugs := LqOdParseSuggest(ReadAll(Path), Query, Err);
end;

initialization
  StateAge := -2;
  SugAge := -2;
end.
