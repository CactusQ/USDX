{* longq: in-game side of on-demand songs (operator 2026-11-29). Once per frame (TDisplay.Draw): polls the worker's
 * state file about 4 times a second (one stat each), adds a finished song to the open song list WITHOUT a restart,
 * shows the "Ready: artist - title" toast and a small progress bar for the request that is being built.
 * The game never does network I/O. See ULongqOnDemand.pas for the file protocol.
 *}
unit ULongqOdGame;

interface

{$IFDEF FPC}
  {$MODE Delphi}
{$ENDIF}

{$I switches.inc}

uses
  ULongqOnDemand;

{ called once per frame after the screen has been drawn }
procedure LqOdGameFrame;
{ requests worth showing: running first, then queued, then the last few finished/failed; never internal text }
function LqOdGameRequests: TLqOdReqs;
{ number of requests that are queued or being built }
function LqOdGameActive: integer;
{ queue one download; the row shows up at once (before the worker has written its state) }
function LqOdGameSubmit(const Query: UTF8String): boolean;
{ text for one row: 'Building 42%  about 20 s' / 'Queued' / 'Ready' / 'Not found' }
function LqOdGameStatusText(const R: TLqOdReq): UTF8String;
{ the query the user typed -> the artist - title shown to him }
function LqOdGameShowName(const R: TLqOdReq): UTF8String;
{ short right-hand text of a row: '42% · ~35 s' / 'Queued' / 'Ready' / 'Failed' }
function LqOdGameCompact(const R: TLqOdReq): UTF8String;
{ the request that belongs to a downloadable song (query 'Artist - Title'), or -1 }
function LqOdGameFind(const Reqs: TLqOdReqs; const Query: UTF8String): integer;
{ one request row by id; False when it is gone from the list }
function LqOdGameReqById(const Id: UTF8String; out R: TLqOdReq): boolean;
{ RETRY (operator 2026-12-11): ask for the same query again; the worker takes it as a fresh attempt. The row shows as queued at
  once. True when a request line was written. }
function LqOdGameRetry(const R: TLqOdReq): boolean;
{ remove a finished row (ready or failed) from the list; the song stays in the library }
procedure LqOdGameDismiss(const R: TLqOdReq);
{ the "N new" dot on the corner pill goes away once the Downloads list was opened }
procedure LqOdGameMarkSeen;
{ filled bar }
procedure LqOdGameDrawBar(X, Y, W, H: single; Pct: integer);
{ year slot text of a song card: YearText, plus "NEW" / "scored soon" / "lyrics only" for an on-demand song (folder holds
  .ondemand.json). SongDir ends with the path delimiter, TxtPath is the full chart path. }
function LqOdGameCardBadge(const SongDir, TxtPath, YearText: UTF8String): UTF8String;

implementation

uses
  Classes,
  DateUtils,
  Math,
  SysUtils,
  sdl2,
  UDisplay,
  UGraphic,
  UIni,
  UMenu,
  ULongqState,
  ULongqVolume,
  UMusic,
  URenderer,
  USongs,
  UText;

const
  POLL_MS      = 250;
  TOAST_MS     = 4000;
  MAX_TRIES    = 7200;  // 30 min of retries for a live add that cannot run yet (not on the song screen)

type
  TPendingAdd = record
    Id, Txt: UTF8String;
    Tries: integer;
    Told: boolean;   // the Ready toast was shown already
  end;

var
  Reqs: TLqOdReqs;
  Optimistic: TLqOdReqs;
  OptimisticAt: array of cardinal;
  Handled: TStringList;       // request ids already dealt with (live-added or seen as already listed)
  Pending: array of TPendingAdd;
  Toasts: TStringList;
  NextPoll: cardinal;
  FirstPoll: boolean = true;
  EvAge: longint = -2;
  EvSeen: integer = -1;       // event rows already turned into toasts (kept in events.seen: survives a restart)
  Unseen: integer = 0;
  ToastStart: array of cardinal;
  Played: TStringList = nil;  // charts sung once (played.tsv)
  PlayedTails: TStringList = nil;   // LqOdPathTail of every played chart (ACK: a played download leaves the list)
  Dismissed: TStringList = nil;     // dismissed.tsv keys (LqOdDismissKey)
  Retrying: TStringList = nil;      // LqOdDismissKey of failed rows asked again; shown as queued until the worker rewrites the row
  RetryAt: array of cardinal;
  MetaCache: TStringList;     // song dir=.ondemand.json text ('' = no on-demand song)
  MetaFlush: cardinal = 0;

function SongNameFromTxt(const Txt: UTF8String): UTF8String;
var
  Dir: UTF8String;
begin
  Dir := ExtractFileName(ExcludeTrailingPathDelimiter(ExtractFilePath(Txt)));
  if (Length(Dir) > 8) and (Copy(Dir, Length(Dir) - 7, 8) = ' (quick)') then
    Dir := Copy(Dir, 1, Length(Dir) - 8);
  Result := Dir;
end;

function LqOdGameShowName(const R: TLqOdReq): UTF8String;
begin
  if (R.Status = 'ready') and (R.Info <> '') then
    Result := SongNameFromTxt(R.Info)
  else
    Result := R.Query;
end;

function LqOdGameStatusText(const R: TLqOdReq): UTF8String;
begin
  if R.Status = 'ready' then
    Result := 'Ready'
  else if R.Status = 'failed' then
    Result := 'Not found'
  else if R.Status = 'queued' then
    Result := 'Queued'
  else
  begin
    Result := LqOdStepLabel(R.Step) + ' ' + IntToStr(R.Pct) + '%';
    if R.Eta > 0 then
      Result := Result + '  about ' + LqOdFmtEta(R.Eta);
  end;
end;

function LqOdGameCompact(const R: TLqOdReq): UTF8String;
begin
  if R.Status = 'ready' then
    Result := 'Ready'
  else if R.Status = 'failed' then
    Result := 'Failed'
  else if (R.Status = 'queued') and (R.Pct <= 0) then
    Result := 'Queued'
  else
  begin
    Result := IntToStr(R.Pct) + '%';
    if R.Eta > 0 then
      Result := Result + ' · ~' + LqOdFmtEta(R.Eta);
  end;
end;

function LqOdGameFind(const Reqs: TLqOdReqs; const Query: UTF8String): integer;
begin
  Result := LqOdFindReq(Reqs, Query);
end;

function LqOdGameActive: integer;
var
  I: integer;
begin
  Result := 0;
  for I := 0 to High(Reqs) do
    if (Reqs[I].Status = 'queued') or (Reqs[I].Status = 'working') then
      Inc(Result);
  for I := 0 to High(Optimistic) do
    if LqOdFindReq(Reqs, Optimistic[I].Query) < 0 then
      Inc(Result);
end;

procedure LoadPlayed; forward;

procedure LoadDismissed;
begin
  if Dismissed <> nil then
    Exit;
  Dismissed := TStringList.Create;
  try
    if FileExists(LqOdDir + '/dismissed.tsv') then
      Dismissed.LoadFromFile(LqOdDir + '/dismissed.tsv');
  except
    Dismissed.Clear;
  end;
end;

{ the state rows as the list shows them: played / dismissed / acked rows dropped, a failed row asked again shown as queued }
function ListedReqs: TLqOdReqs;
var
  I, J, N: integer;
begin
  SetLength(Result, 0);
  LoadPlayed;
  LoadDismissed;
  for I := 0 to High(Reqs) do
  begin
    if LqOdReqHidden(Reqs[I], PlayedTails, Dismissed) then
      Continue;
    N := Length(Result);
    SetLength(Result, N + 1);
    Result[N] := Reqs[I];
    if Result[N].Status = 'failed' then
    begin
      J := Retrying.IndexOf(LqOdDismissKey(Result[N]));
      if (J >= 0) and (SDL_GetTicks - RetryAt[J] < 60000) then
      begin
        Result[N].Status := 'queued';
        Result[N].Info := 'retrying';
        Result[N].Step := 'download';
        Result[N].Pct := 0;
      end;
    end;
  end;
end;

function LqOdGameReqById(const Id: UTF8String; out R: TLqOdReq): boolean;
var
  L: TLqOdReqs;
  I: integer;
begin
  Result := false;
  L := ListedReqs;
  for I := 0 to High(L) do
    if L[I].Id = Id then
    begin
      R := L[I];
      Exit(true);
    end;
end;

{ show the state row the player saw as queued until the worker rewrites it (new epoch) when it takes the retry }
procedure MarkRetry(const R: TLqOdReq);
var
  N: integer;
begin
  N := Retrying.IndexOf(LqOdDismissKey(R));
  if N < 0 then
  begin
    N := Retrying.Add(LqOdDismissKey(R));
    SetLength(RetryAt, Retrying.Count);
  end;
  RetryAt[N] := SDL_GetTicks;
end;

function LqOdGameRetry(const R: TLqOdReq): boolean;
begin
  Result := false;
  if (R.Status = 'ready') or (LqOdCleanQuery(R.Query) = '') then
    Exit;
  Result := LqOdRequest(R.Query);
  if Result and (R.Status = 'failed') then
    MarkRetry(R);
end;

procedure LqOdGameDismiss(const R: TLqOdReq);
var
  F: TextFile;
begin
  if (R.Status <> 'ready') and (R.Status <> 'failed') then
    Exit;
  LoadDismissed;
  Dismissed.Add(LqOdDismissKey(R));
  try
    ForceDirectories(LqOdDir);
    AssignFile(F, LqOdDir + '/dismissed.tsv');
    if FileExists(LqOdDir + '/dismissed.tsv') then
      Append(F)
    else
      Rewrite(F);
    WriteLn(F, LqOdDismissKey(R));
    CloseFile(F);
  except
  end;
end;

function LqOdGameRequests: TLqOdReqs;
var
  I, N, Pass, Recent: integer;
  L: TLqOdReqs;
begin
  SetLength(Result, 0);
  L := ListedReqs;
  for Pass := 0 to 2 do
  begin
    Recent := 0;
    for I := High(Optimistic) downto 0 do
      if (Pass = 1) and (LqOdFindReq(L, Optimistic[I].Query) < 0) then
      begin
        N := Length(Result);
        SetLength(Result, N + 1);
        Result[N] := Optimistic[I];
      end;
    for I := High(L) downto 0 do
    begin
      if ((Pass = 0) and (L[I].Status = 'working')) or
         ((Pass = 1) and (L[I].Status = 'queued')) or
         ((Pass = 2) and ((L[I].Status = 'ready') or (L[I].Status = 'failed')) and (Recent < 10)) then
      begin
        N := Length(Result);
        SetLength(Result, N + 1);
        Result[N] := L[I];
        if Pass = 2 then
          Inc(Recent);
      end;
    end;
  end;
end;

function LqOdGameSubmit(const Query: UTF8String): boolean;
var
  N: integer;
begin
  Result := LqOdRequest(Query);
  if not Result then
    Exit;
  N := LqOdFindReq(Reqs, Query);
  if (N >= 0) and (Reqs[N].Status = 'failed') then
  begin
    MarkRetry(Reqs[N]);   // asking again for a failed download = RETRY: the line is written, show it as queued at once
    Exit;
  end;
  if (N >= 0) or (LqOdFindReq(Optimistic, Query) >= 0) then
    Exit;
  N := Length(Optimistic);
  SetLength(Optimistic, N + 1);
  SetLength(OptimisticAt, N + 1);
  Optimistic[N].Id := 'local' + IntToStr(N);
  Optimistic[N].Status := 'queued';
  Optimistic[N].Query := LqOdCleanQuery(Query);
  OptimisticAt[N] := SDL_GetTicks;
end;

procedure DropOptimistic;
var
  I, J: integer;
begin
  I := 0;
  while I < Length(Optimistic) do
  begin
    if (LqOdFindReq(Reqs, Optimistic[I].Query) >= 0) or (SDL_GetTicks - OptimisticAt[I] > 20000) then
    begin
      for J := I to High(Optimistic) - 1 do
      begin
        Optimistic[J] := Optimistic[J + 1];
        OptimisticAt[J] := OptimisticAt[J + 1];
      end;
      SetLength(Optimistic, Length(Optimistic) - 1);
      SetLength(OptimisticAt, Length(OptimisticAt) - 1);
    end
    else
      Inc(I);
  end;
end;

procedure AddToast(const Text: UTF8String);
var
  N: integer;
begin
  Toasts.Add(Text);
  N := Length(ToastStart);
  SetLength(ToastStart, N + 1);
  ToastStart[N] := 0; // starts counting when it is first drawn (never while singing)
end;

function ReadTextFile(const Path: UTF8String): TStringList;
begin
  Result := TStringList.Create;
  try
    Result.LoadFromFile(Path);
  except
    Result.Clear;
  end;
end;

procedure LqOdGameMarkSeen;
begin
  Unseen := 0;
end;

{ played.tsv: one chart path per line, every song that reached the singing screen once ("new" marker until first played) }
procedure LoadPlayed;
var
  I: integer;
begin
  if Played <> nil then
    Exit;
  Played := TStringList.Create;
  Played.Sorted := true;
  Played.Duplicates := dupIgnore;
  PlayedTails := TStringList.Create;
  try
    if FileExists(LqOdDir + '/played.tsv') then
      Played.LoadFromFile(LqOdDir + '/played.tsv');
  except
    Played.Clear;
  end;
  for I := 0 to Played.Count - 1 do
    PlayedTails.Add(LqOdPathTail(Played[I]));
end;

procedure NotePlayed(const TxtPath: UTF8String);
var
  F: TextFile;
begin
  LoadPlayed;
  if (TxtPath = '') or (Played.IndexOf(TxtPath) >= 0) then
    Exit;
  Played.Add(TxtPath);
  PlayedTails.Add(LqOdPathTail(TxtPath));
  try
    AssignFile(F, LqOdDir + '/played.tsv');
    if FileExists(LqOdDir + '/played.tsv') then
      Append(F)
    else
      Rewrite(F);
    WriteLn(F, TxtPath);
    CloseFile(F);
  except
  end;
end;

function LqOdGameCardBadge(const SongDir, TxtPath, YearText: UTF8String): UTF8String;
var
  I: integer;
  Meta: UTF8String;
  L: TStringList;
begin
  Result := YearText;
  if SDL_GetTicks >= MetaFlush then
  begin
    MetaCache.Clear;       // the backfill rewrites .ondemand.json: re-read at most every 10 s
    MetaFlush := SDL_GetTicks + 10000;
  end;
  I := MetaCache.IndexOfName(SongDir);
  if I >= 0 then
    Meta := MetaCache.ValueFromIndex[I]
  else
  begin
    Meta := '';
    if FileExists(SongDir + '.ondemand.json') then
    begin
      L := ReadTextFile(SongDir + '.ondemand.json');
      Meta := StringReplace(StringReplace(L.Text, #10, ' ', [rfReplaceAll]), #13, ' ', [rfReplaceAll]);
      L.Free;
      if Meta = '' then
        Meta := '{}';
    end;
    MetaCache.Add(SongDir + '=' + Meta);
  end;
  if Meta = '' then
    Exit;
  LoadPlayed;
  Result := LqOdBadge(Meta, Played.IndexOf(TxtPath) >= 0, YearText);
end;

{ events.tsv: "epoch TAB id TAB ready|failed TAB text", appended by the worker. A row that was not turned into a toast yet
  (game closed, or singing) shows at the next calm moment; events.seen holds how many rows are done. }
procedure PollEvents;
var
  Path: UTF8String;
  Age: longint;
  L, P: TStringList;
  I: integer;
  Ep: int64;
  Nowx: int64;
begin
  Path := LqOdDir + '/events.tsv';
  Age := FileAge(Path);
  if Age = EvAge then
    Exit;
  EvAge := Age;
  if Age = -1 then
    Exit;
  L := ReadTextFile(Path);
  try
    if EvSeen < 0 then
    begin
      EvSeen := L.Count; // first run ever: do not replay history
      P := ReadTextFile(LqOdDir + '/events.seen');
      try
        if P.Count > 0 then
          EvSeen := StrToIntDef(Trim(P[0]), L.Count);
      finally
        P.Free;
      end;
    end;
    Nowx := DateTimeToUnix(Now, false);
    for I := EvSeen to L.Count - 1 do
    begin
      P := TStringList.Create;
      try
        P.Delimiter := #9;
        P.StrictDelimiter := true;
        P.DelimitedText := L[I];
        if P.Count >= 4 then
        begin
          Ep := StrToInt64Def(P[0], 0);
          if Nowx - Ep < 86400 then
          begin
            if P[2] = 'ready' then
              AddToast('Ready: ' + P[3])
            else
              AddToast('Could not get: ' + P[3]);
            Inc(Unseen);
          end;
        end;
      finally
        P.Free;
      end;
    end;
    if L.Count <> EvSeen then
    begin
      EvSeen := L.Count;
      P := TStringList.Create;
      try
        P.Add(IntToStr(EvSeen));
        try
          P.SaveToFile(LqOdDir + '/events.seen');
        except
        end;
      finally
        P.Free;
      end;
    end;
  finally
    L.Free;
  end;
end;

procedure QueueAdd(const R: TLqOdReq);
var
  N: integer;
begin
  N := Length(Pending);
  SetLength(Pending, N + 1);
  Pending[N].Id := R.Id;
  Pending[N].Txt := R.Info;
  Pending[N].Tries := 0;
  Pending[N].Told := false;
end;

procedure NoticeReqs;
var
  I: integer;
  R: TLqOdReq;
begin
  for I := 0 to High(Reqs) do
  begin
    R := Reqs[I];
    if Handled.IndexOf(R.Id + ' ' + R.Status) >= 0 then
      Continue;
    if R.Status = 'ready' then
    begin
      Handled.Add(R.Id + ' ' + R.Status);
      if FirstPoll or Songs.LongqHasSong(R.Info) then
        Continue; // finished before this session or already listed: nothing to add or announce
      QueueAdd(R);
    end
    else if R.Status = 'failed' then
    begin
      Handled.Add(R.Id + ' ' + R.Status);
    end;
  end;
  FirstPoll := false;
end;

procedure RunPending;
var
  I, J: integer;
  Done: boolean;
begin
  if Length(Pending) = 0 then
    Exit;
  I := 0;
  while I < Length(Pending) do
  begin
    Done := false;
    if Songs.LongqHasSong(Pending[I].Txt) then
      Done := true
    else if (Display <> nil) and (Display.CurrentScreen = @ScreenSong) then
    begin
      try
        if ScreenSong.LongqAddSongLive(Pending[I].Txt) then
        begin
          Done := true;
        end;
      except
        // never let a failed live add take the game down; the next start finds the song by folder scan
        Done := true;
      end;
    end;
    if not Done then
    begin
      Inc(Pending[I].Tries);
      if Pending[I].Tries > MAX_TRIES then
        Done := true; // the next game start finds it by folder scan
    end;
    if Done then
    begin
      for J := I to High(Pending) - 1 do
        Pending[J] := Pending[J + 1];
      SetLength(Pending, Length(Pending) - 1);
    end
    else
      Inc(I);
  end;
end;

procedure LqOdGameDrawBar(X, Y, W, H: single; Pct: integer);
begin
  if Pct < 0 then Pct := 0;
  if Pct > 100 then Pct := 100;
  Renderer.DrawQuad(X, Y, 0.99, W, H, 1, 1, 1, 0.25);
  if Pct > 0 then
    Renderer.DrawQuad(X, Y, 0.995, W * Pct / 100, H, 0.3, 0.85, 0.45, 0.95);
end;

procedure DrawOverlay;
var
  Rows: TLqOdReqs;
  I, N, Y: integer;
  S: UTF8String;
  W: single;
  JumptoOpen: boolean;
begin
  // never while singing (operator 2026-11-29 "never distract from game"): events wait in the queue
  if (Display <> nil) and (Display.CurrentScreen = @ScreenSing) then
    Exit;
  JumptoOpen := (ScreenSongJumpto <> nil) and ScreenSongJumpto.Visible;
  Renderer.DepthTest := false;
  SetFontFamily(0);
  SetFontStyle(ftRegular);
  SetFontItalic(false);
  SetFontSize(15);
  Y := 4;
  // slim pill, top right, small and see-through: running request, or the "N new" dot after an unseen result
  S := '';
  if not JumptoOpen then
  begin
    Rows := LqOdGameRequests;
    for I := 0 to High(Rows) do
      if Rows[I].Status = 'working' then
      begin
        S := Rows[I].Query;
        if Length(S) > 28 then
          S := Copy(S, 1, 26) + '..';
        S := S + '  ' + LqOdGameCompact(Rows[I]);
        Break;
      end;
    if (S = '') and (Unseen > 0) then
      S := '* ' + IntToStr(Unseen) + ' new';
    if S <> '' then
    begin
      W := TextWidth(S) + 16;
      Renderer.DrawQuad(796 - W, Y, 0.98, W, 20, 0, 0, 0, 0.45);
      SetFontColor(1, 1, 1, 0.9);
      SetFontPos(796 - W + 8, Y + 2);
      PrintText(S);
      Y := Y + 24;
    end;
  end;
  // toasts: small, top right, stacked (max 3), about 4 s each, never block input
  N := Toasts.Count;
  if N > 3 then
    N := 3;
  SetFontSize(17);
  for I := 0 to N - 1 do
  begin
    if ToastStart[I] = 0 then
      ToastStart[I] := SDL_GetTicks;
    S := Toasts[I];
    if Length(S) > 44 then
      S := Copy(S, 1, 42) + '..';
    W := TextWidth(S) + 20;
    Renderer.DrawQuad(796 - W, Y, 0.98, W, 24, 0.1, 0.45, 0.2, 0.85);
    SetFontColor(1, 1, 1, 1);
    SetFontPos(796 - W + 10, Y + 3);
    PrintText(S);
    Y := Y + 28;
  end;
  I := 0;
  while I < Min(N, Toasts.Count) do
  begin
    if (ToastStart[I] <> 0) and (SDL_GetTicks - ToastStart[I] > TOAST_MS) then
    begin
      Toasts.Delete(I);
      Move(ToastStart[I + 1], ToastStart[I], (High(ToastStart) - I) * SizeOf(cardinal));
      SetLength(ToastStart, Length(ToastStart) - 1);
      Dec(N);
    end
    else
      Inc(I);
  end;
  Renderer.DepthTest := true;
end;

procedure WriteGameState;
var
  Scr: string;
  Playing: boolean;
  SongP: UTF8String;
  Pos: double;
  Pl: IAudioPlayback;
begin
  Scr := 'menu';
  Playing := false;
  SongP := '';
  Pos := 0;
  if (Display <> nil) and (Display.CurrentScreen <> nil) then
  begin
    if Display.CurrentScreen = @ScreenSing then
    begin
      Scr := 'sing';
      Playing := not ScreenSing.Paused;
    end
    else if Display.CurrentScreen = @ScreenScore then
      Scr := 'score'
    else if Display.CurrentScreen = @ScreenSong then
      Scr := 'songselect';
  end;
  try
    if (Scr <> 'menu') and (CatSongs.Selected >= 0) and (CatSongs.Selected <= High(CatSongs.Song)) and
       (not CatSongs.Song[CatSongs.Selected].Main) and Assigned(CatSongs.Song[CatSongs.Selected].Path) then
      SongP := CatSongs.Song[CatSongs.Selected].Path.Append(CatSongs.Song[CatSongs.Selected].FileName).ToUTF8;
    if Scr = 'sing' then
    begin
      NotePlayed(SongP);    // the "NEW" card marker goes away once the song was sung
      Pl := AudioPlayback();
      if Assigned(Pl) then
        Pos := Pl.Position;
    end;
  except
    SongP := '';
  end;
  LqStateWrite(Scr, Playing, SongP, Pos);
end;

procedure LqOdGameFrame;
var
  Now: cardinal;
begin
  WriteGameState;
  Now := SDL_GetTicks;
  if Now >= NextPoll then
  begin
    NextPoll := Now + POLL_MS;
    if LqOdPollState(Reqs) or FirstPoll then
    begin
      DropOptimistic;
      NoticeReqs;
    end;
    DropOptimistic;
    RunPending;
    PollEvents;
  end;
  if (Toasts.Count > 0) or (LqOdGameActive > 0) or (Unseen > 0) then
    DrawOverlay;
end;

initialization
  Handled := TStringList.Create;
  Toasts := TStringList.Create;
  MetaCache := TStringList.Create;
  Retrying := TStringList.Create;
finalization
  Retrying.Free;
  PlayedTails.Free;
  Dismissed.Free;
  Handled.Free;
  Toasts.Free;
  MetaCache.Free;
  Played.Free;
end.
