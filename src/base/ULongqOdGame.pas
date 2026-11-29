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
{ filled bar }
procedure LqOdGameDrawBar(X, Y, W, H: single; Pct: integer);

implementation

uses
  Classes,
  SysUtils,
  sdl2,
  UDisplay,
  UGraphic,
  UMenu,
  URenderer,
  USongs,
  UText;

const
  POLL_MS      = 250;
  TOAST_MS     = 7000;
  MAX_TRIES    = 120;   // 30 s of retries for a live add that cannot run yet (not on the song screen)

type
  TPendingAdd = record
    Id, Txt: UTF8String;
    Tries: integer;
  end;

var
  Reqs: TLqOdReqs;
  Optimistic: TLqOdReqs;
  OptimisticAt: array of cardinal;
  Handled: TStringList;       // request ids already dealt with (live-added or seen as already listed)
  Pending: array of TPendingAdd;
  Toasts: TStringList;
  ToastUntil: cardinal;
  NextPoll: cardinal;
  FirstPoll: boolean = true;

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

function LqOdGameRequests: TLqOdReqs;
var
  I, N, Pass, Recent: integer;
begin
  SetLength(Result, 0);
  for Pass := 0 to 2 do
  begin
    Recent := 0;
    for I := High(Optimistic) downto 0 do
      if (Pass = 1) and (LqOdFindReq(Reqs, Optimistic[I].Query) < 0) then
      begin
        N := Length(Result);
        SetLength(Result, N + 1);
        Result[N] := Optimistic[I];
      end;
    for I := High(Reqs) downto 0 do
    begin
      if ((Pass = 0) and (Reqs[I].Status = 'working')) or
         ((Pass = 1) and (Reqs[I].Status = 'queued')) or
         ((Pass = 2) and ((Reqs[I].Status = 'ready') or (Reqs[I].Status = 'failed')) and (Recent < 4)) then
      begin
        N := Length(Result);
        SetLength(Result, N + 1);
        Result[N] := Reqs[I];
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
  if (LqOdFindReq(Reqs, Query) >= 0) or (LqOdFindReq(Optimistic, Query) >= 0) then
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
begin
  Toasts.Add(Text);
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
      if not FirstPoll then
        AddToast('Could not get: ' + R.Query);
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
          AddToast('Ready: ' + SongNameFromTxt(Pending[I].Txt));
          Done := true;
        end;
      except
        // never let a failed live add take the game down; the next start finds the song by folder scan
        AddToast('Ready: ' + SongNameFromTxt(Pending[I].Txt) + '  (restart to list it)');
        Done := true;
      end;
    end
    else if (Display <> nil) and (Display.CurrentScreen <> @ScreenSing) and (Pending[I].Tries = 0) then
      AddToast('Ready: ' + SongNameFromTxt(Pending[I].Txt) + '  (shows up in the song list)');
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
  I: integer;
  S: UTF8String;
  W: single;
  OnSing, JumptoOpen: boolean;
begin
  OnSing := (Display <> nil) and (Display.CurrentScreen = @ScreenSing);
  if OnSing then
    Exit;
  JumptoOpen := (ScreenSongJumpto <> nil) and ScreenSongJumpto.Visible;
  Renderer.DepthTest := false;
  SetFontFamily(0);
  SetFontStyle(ftRegular);
  SetFontItalic(false);
  SetFontSize(21);
  // toast: newest message, a few seconds
  if (Toasts.Count > 0) and (ToastUntil = 0) then
    ToastUntil := SDL_GetTicks + TOAST_MS;
  if Toasts.Count > 0 then
  begin
    S := Toasts[0];
    W := TextWidth(S) + 28;
    Renderer.DrawQuad(400 - W / 2, 548, 0.98, W, 34, 0.1, 0.45, 0.2, 0.92);
    SetFontColor(1, 1, 1, 1);
    SetFontPos(400 - W / 2 + 14, 553);
    PrintText(S);
    if SDL_GetTicks > ToastUntil then
    begin
      Toasts.Delete(0);
      ToastUntil := 0;
    end;
  end
  else if not JumptoOpen then
  begin
    // mini progress for the request being built (the search panel shows its own list)
    Rows := LqOdGameRequests;
    for I := 0 to High(Rows) do
      if Rows[I].Status = 'working' then
      begin
        S := 'Getting ' + Rows[I].Query + '  ' + IntToStr(Rows[I].Pct) + '%';
        W := TextWidth(S) + 28;
        Renderer.DrawQuad(400 - W / 2, 548, 0.98, W, 40, 0, 0, 0, 0.8);
        SetFontColor(1, 1, 1, 1);
        SetFontPos(400 - W / 2 + 14, 551);
        PrintText(S);
        LqOdGameDrawBar(400 - W / 2 + 14, 577, W - 28, 5, Rows[I].Pct);
        Break;
      end;
  end;
  Renderer.DepthTest := true;
end;

procedure LqOdGameFrame;
var
  Now: cardinal;
begin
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
  end;
  if (Toasts.Count > 0) or (LqOdGameActive > 0) then
    DrawOverlay;
end;

initialization
  Handled := TStringList.Create;
  Toasts := TStringList.Create;
finalization
  Handled.Free;
  Toasts.Free;
end.
