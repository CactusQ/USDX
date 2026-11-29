{* UltraStar Deluxe - Karaoke Game
 *
 * longq: scripted self-test, active only when the environment variable
 * LONGQ_AUTOTEST is set. No effect on normal runs.
 *
 *   LONGQ_AUTOTEST=1  LONGQ_AUTOTEST_SONG=<title substring>
 *
 * The game goes main menu -> song -> sing with 1 player at game volume 0,
 * then: skip intro (S), waits for a sung line, screenshot, seek +5 s (Right),
 * screenshot, seek -5 s (Left), screenshot, quits. Every step is logged with
 * the prefix "AUTOTEST" (Error.log in the log dir); screenshots land in the
 * user dir's screenshots folder.
 *
 * This program is free software; you can redistribute it and/or
 * modify it under the terms of the GNU General Public License
 * as published by the Free Software Foundation; either version 2
 * of the License, or (at your option) any later version.
 *}

unit ULongqAutotest;

interface

{$IFDEF FPC}
  {$MODE Delphi}
{$ENDIF}

{$I switches.inc}

var
  AutotestActive: boolean = false;
  AutotestSong:   UTF8String = '';

procedure AutotestInit;
procedure AutotestLog(const Msg: string);
{ called from TScreenMain.Draw }
procedure AutotestOnMainMenu;
{ called from TScreenSong.Draw }
procedure AutotestOnSongScreen;
{ called at the end of TScreenSong.Draw (LONGQ_AUTOTEST_MENUSHOT screenshots) }
procedure AutotestAfterSongScreen;
{ called at the end of TScreenSingController.Draw }
procedure AutotestOnSingFrame;
procedure AutotestAfterDisplayFrame;

implementation

uses
  ULongqGolden,
  SysUtils,
  Math,
  StrUtils,
  sdl2,
  UDataBase,
  UDisplay,
  UGraphic,
  UIni,
  ULog,
  UMusic,
  ULongqPrefetch,
  UNote,
  UScreenSingController,
  UThemes,
  USong,
  USongs,
  UScreenSongJumpto,
  ULongqCoverViz,
  URenderer;

var
  StartedSong: boolean = false;
  ScoreTransitionTest: boolean = false;
  ScoreExitStarted: boolean = false;
  ScoreScreenSince: cardinal = 0;
  HighScoresSince: cardinal = 0;
  ReturnedToSongsSince: cardinal = 0;
  CheckedScoreFrames: integer = 0;
  Step: integer = 0;
  StepTime: cardinal = 0;
  FirstNoteTime: real = 0;
  GapAt: real = -1;
  GapLen: real = 0;
  RubyAt: real = -1;
  CountTarget: real = 0;
  Jumped: boolean = false;
  Frames: cardinal = 0;
  SeekLoopN: integer = 0;
  NumKeyDone: integer = 0;
  NumKeyStart: real = 0;
  SeekLoopDone: integer = 0;
  FrameT0: cardinal = 0;
  FrameLast: cardinal = 0;
  FrameWorst: cardinal = 0;

{$IFDEF DARWIN}
type
  TDlInfo = record
    dli_fname: PChar; dli_fbase: Pointer; dli_sname: PChar; dli_saddr: Pointer;
  end;
function dladdr(Addr: Pointer; var Info: TDlInfo): longint; cdecl; external 'c';
function backtrace(Buf: PPointer; Size: longint): longint; cdecl; external 'c';
procedure backtrace_symbols_fd(Buf: PPointer; Size: longint; Fd: longint); cdecl; external 'c';
var
  DumpedStack: boolean = false;

{ longq: crash backtraces name the image + nearest symbol (lldb is not available here) }
function DlBackTrace(Addr: CodePointer): ShortString;
var
  I: TDlInfo;
  Frames: array[0..63] of Pointer;
  N: longint;
begin
  if not DumpedStack then
  begin
    DumpedStack := true;
    N := backtrace(@Frames[0], 64);
    backtrace_symbols_fd(@Frames[0], N, 2);
  end;
  FillChar(I, SizeOf(I), 0);
  if (dladdr(Addr, I) <> 0) and (I.dli_fname <> nil) then
  begin
    Result := ShortString(Format('  $%p %s +$%x', [Addr, ExtractFileName(string(I.dli_fname)),
      PtrUInt(Addr) - PtrUInt(I.dli_fbase)]));
    if I.dli_sname <> nil then
      Result := Result + ShortString(Format(' %s+%d', [string(I.dli_sname), PtrUInt(Addr) - PtrUInt(I.dli_saddr)]));
  end
  else
    Result := ShortString(Format('  $%p', [Addr]));
end;
{$ENDIF}

procedure AutotestInit;
begin
  {$IFDEF DARWIN}
  if GetEnvironmentVariable('LONGQ_AUTOTEST') <> '' then
    BackTraceStrFunc := @DlBackTrace;
  {$ENDIF}
  AutotestActive := GetEnvironmentVariable('LONGQ_AUTOTEST') <> '';
  ScoreTransitionTest := AutotestActive and (GetEnvironmentVariable('LONGQ_AUTOTEST_SCORE_TRANSITION') <> '');
  AutotestSong := GetEnvironmentVariable('LONGQ_AUTOTEST_SONG');
  SeekLoopN := StrToIntDef(GetEnvironmentVariable('LONGQ_AUTOTEST_SEEKLOOP'), 0);
  if AutotestActive then
    AutotestLog('active, song filter "' + AutotestSong + '"');
end;

procedure AutotestLog(const Msg: string);
begin
  Log.LogError('AUTOTEST ' + Msg, 'longq');
end;

var
  MenuSince: cardinal = 0;
  SongScreenSince: cardinal = 0;
  WentToSongScreen: boolean = false;

{ wait until a screen has been up for Ms (fades finished) }
function UpFor(var Since: cardinal; Ms: cardinal): boolean;
begin
  if Since = 0 then
    Since := SDL_GetTicks;
  Result := SDL_GetTicks - Since >= Ms;
end;

procedure AutotestOnMainMenu;
begin
  if not AutotestActive or StartedSong or WentToSongScreen then
    Exit;
  if not UpFor(MenuSince, 1500) then
    Exit;
  WentToSongScreen := true;
  AutotestLog('main menu reached -> song screen');
  Display.FadeTo(@ScreenSong);
end;

var
  MenuShotStep: integer = 0;
  MenuShotTime: cardinal = 0;
  PendingShot: string = '';

procedure LogPick(const What: string);
var
  S: TSong;
begin
  if (ScreenSong.Interaction < 0) or (ScreenSong.Interaction > High(CatSongs.Song)) then
    Exit;
  S := CatSongs.Song[ScreenSong.Interaction];
  AutotestLog(Format('%s: entry %d, %s - %s, chart %s, versions %d, song menu visible %s',
    [What, ScreenSong.Interaction, S.Artist, S.Title, S.FileName.ToUTF8, Length(S.VersionGroup),
     BoolToStr(ScreenSongMenu.Visible, true)]));
end;

{ LONGQ_AUTOTEST_MENUSHOT=1: screenshots of the lyric-version picker on the song screen (no singing):
  entry, L (next version), Enter (song menu, Lyrics row), Right (version in the menu), then quit }
procedure MenuShots;
var
  I, V: integer;
  Due: boolean;
begin
  Due := SDL_GetTicks - MenuShotTime >= 1500;
  case MenuShotStep of
    0: begin
         for I := 0 to High(CatSongs.Song) do
           AutotestLog(Format('menushot entry %d: visible %s main %s, %s - %s',
             [I, BoolToStr(CatSongs.Song[I].Visible, true), BoolToStr(CatSongs.Song[I].Main, true),
              CatSongs.Song[I].Artist, CatSongs.Song[I].Title]));
         V := 0;
         for I := 0 to High(CatSongs.Song) do
           if CatSongs.Song[I].Visible then
           begin
             if not CatSongs.Song[I].Main and
                ((AutotestSong = '') or (Pos(LowerCase(AutotestSong), LowerCase(CatSongs.Song[I].Title)) > 0)) then
             begin
               ScreenSong.SkipTo(V, I); // roulette mode counts visible songs, the others take the index
               Break;
             end;
             Inc(V);
           end;
         LogPick('menushot select');
         MenuShotStep := 1; MenuShotTime := SDL_GetTicks;
       end;
    1: if Due then begin PendingShot := 'song_screen'; MenuShotStep := 2; MenuShotTime := SDL_GetTicks; end;
    2: if Due then begin ScreenSong.ParseInput(SDLK_L, 0, true); LogPick('after L');
         PendingShot := ''; MenuShotStep := 3; MenuShotTime := SDL_GetTicks; end;
    3: if Due then begin PendingShot := 'after_L'; MenuShotStep := 4; MenuShotTime := SDL_GetTicks; end;
    4: if Due then begin ScreenSong.ParseInput(SDLK_RETURN, 0, true); LogPick('after Enter');
         MenuShotStep := 5; MenuShotTime := SDL_GetTicks; end;
    5: if Due then begin PendingShot := 'song_menu'; MenuShotStep := 6; MenuShotTime := SDL_GetTicks; end;
    6: if Due then begin ScreenSong.ParseInput(SDLK_RIGHT, 0, true); LogPick('after Right in menu');
         MenuShotStep := 7; MenuShotTime := SDL_GetTicks; end;
    7: if Due then begin PendingShot := 'song_menu_right'; MenuShotStep := 8; MenuShotTime := SDL_GetTicks; end;
    8: if Due then begin AutotestLog('menushot done, quitting'); StartedSong := true; Halt(0); end;
  end;
end;

{ LONGQ_AUTOTEST_TAGSHOT=1 (lane usdx-fork-tags-1115): song card with tags, J search, type "kpop", tag list,
  Down (row picked), Enter (#K-pop chip, filtered list), then quit. Screenshots in the user dir's screenshots. }
procedure TagShots;
var
  Due: boolean;
  C: AnsiChar;
begin
  Due := SDL_GetTicks - MenuShotTime >= 1500;
  case MenuShotStep of
    0: begin LogPick('tagshot start'); MenuShotStep := 1; MenuShotTime := SDL_GetTicks; end;
    1: if Due then begin PendingShot := 'tag_card'; MenuShotStep := 2; MenuShotTime := SDL_GetTicks; end;
    2: if Due then begin ScreenSong.ParseInput(SDLK_J, Ord('j'), true);
         AutotestLog('tagshot J, search visible ' + BoolToStr(ScreenSongJumpto.Visible, true));
         for C in AnsiString('kpop') do
           ScreenSong.ParseInput(0, Ord(C), true);
         AutotestLog('tagshot typed kpop');
         MenuShotStep := 3; MenuShotTime := SDL_GetTicks; end;
    3: if Due then begin PendingShot := 'tag_list'; MenuShotStep := 4; MenuShotTime := SDL_GetTicks; end;
    4: if Due then begin ScreenSong.ParseInput(SDLK_DOWN, 0, true); MenuShotStep := 5; MenuShotTime := SDL_GetTicks; end;
    5: if Due then begin PendingShot := 'tag_list_down'; MenuShotStep := 6; MenuShotTime := SDL_GetTicks; end;
    6: if Due then begin ScreenSong.ParseInput(SDLK_RETURN, 0, true);
         AutotestLog('tagshot Enter, search visible ' + BoolToStr(ScreenSongJumpto.Visible, true) +
           ', visible songs ' + IntToStr(CatSongs.VisibleSongs));
         MenuShotStep := 7; MenuShotTime := SDL_GetTicks; end;
    7: if Due then begin PendingShot := 'tag_chip'; MenuShotStep := 8; MenuShotTime := SDL_GetTicks; end;
    8: if Due then begin ScreenSong.ParseInput(SDLK_ESCAPE, 0, true); MenuShotStep := 9; MenuShotTime := SDL_GetTicks; end;
    9: if Due then begin PendingShot := 'tag_filtered_list'; MenuShotStep := 10; MenuShotTime := SDL_GetTicks; end;
    10: if Due then begin AutotestLog('tagshot done, quitting'); StartedSong := true; Halt(0); end;
  end;
end;

procedure AutotestAfterSongScreen;
begin
  if not AutotestActive or (PendingShot = '') then
    Exit;
  AutotestLog('screenshot ' + PendingShot);
  Display.SaveScreenShot;
  PendingShot := '';
end;

procedure AutotestOnSongScreen;
var
  I, D, K: integer;
begin
  if not AutotestActive or StartedSong then
    Exit;
  if not UpFor(SongScreenSince, 2500) then
    Exit;
  if GetEnvironmentVariable('LONGQ_AUTOTEST_MENUSHOT') <> '' then
  begin
    MenuShots;
    Exit;
  end;
  if GetEnvironmentVariable('LONGQ_AUTOTEST_TAGSHOT') <> '' then
  begin
    TagShots;
    Exit;
  end;
  for I := 0 to High(CatSongs.Song) do
    if (not CatSongs.Song[I].Main) and
       ((AutotestSong = '') or (Pos(LowerCase(AutotestSong), LowerCase(CatSongs.Song[I].Title)) > 0)) then
    begin
      StartedSong := true;
      AutotestLog(Format('starting song %d: %s - %s', [I, CatSongs.Song[I].Artist, CatSongs.Song[I].Title]));
      // highscores from the score DB (proves the promoted build reads the existing Ultrastar.db)
      DataBase.ReadScore(CatSongs.Song[I], 5);
      for D := 0 to 2 do
        for K := 0 to System.High(CatSongs.Song[I].Score[D]) do
          AutotestLog(Format('highscore difficulty %d #%d: %s %d (%s)', [D, K + 1,
            CatSongs.Song[I].Score[D][K].Name, CatSongs.Song[I].Score[D][K].Score, CatSongs.Song[I].Score[D][K].Date]));
      ScreenSong.Interaction := I;
      if ScoreTransitionTest then
      begin
        ScreenSong.SelectPlayers;
        Exit;
      end;
      PlayersPlay := StrToIntDef(GetEnvironmentVariable('LONGQ_AUTOTEST_PLAYERS'), 1); // 2 = duet both tracks
      // what the player-name screen normally does before singing
      LoadPlayersColors;
      Theme.ThemeScoreLoad;
      if ScreenSing = nil then
        ScreenSing := TScreenSingController.Create;
      ScreenSong.StartSong;
      Exit;
    end;
  AutotestLog('no song matches "' + AutotestSong + '", quitting');
  StartedSong := true;
  Halt(3);
end;

procedure Shot(const Name: string);
begin
  AutotestLog(Format('screenshot %s at %.2f s', [Name, AudioPlayback.Position]));
  Display.SaveScreenShot(not ScoreTransitionTest);
end;

{ Sample the completed framebuffer before SwapBuffers, including frames within a fade. }
procedure CheckScoreTransitionFrame;
var
  Pixels, Pixel: PByte;
  RowSize, X, Y, White: integer;
begin
  Pixels := Renderer.GetFrameBufferData(RowSize);
  try
    White := 0;
    for Y := 0 to 15 do
      for X := 0 to 15 do
      begin
        Pixel := Pixels + RowSize * ((2 * Y + 1) * ScreenH div 32) +
          3 * ((2 * X + 1) * ScreenW div 32);
        if (Pixel[0] >= 245) and (Pixel[1] >= 245) and (Pixel[2] >= 245) then
          Inc(White);
      end;
    Inc(CheckedScoreFrames);
    if White >= 250 then
    begin
      Shot('post_score_white_frame');
      AutotestLog(Format('CHECK post-score frame FAIL: %d/256 white samples', [White]));
      Halt(4);
    end;
  finally
    FreeMem(Pixels);
  end;
end;

procedure AutotestAfterDisplayFrame;
begin
  if not ScoreTransitionTest or not StartedSong then
    Exit;
  if ScoreExitStarted then
    CheckScoreTransitionFrame;
  if Display.NextScreen <> nil then
    Exit;
  if Display.CurrentScreen^ = ScreenName then
  begin
    Display.ParseInput(SDLK_RETURN, 0, true);
    // The scratch config intentionally has no assigned microphones.
    ScreenSing.CheckPlayerConfigOnNextSong := false;
  end
  else if Display.CurrentScreen^ = ScreenScore then
  begin
    if not ScoreExitStarted and UpFor(ScoreScreenSince, 500) then
    begin
      Shot('score');
      if GetEnvironmentVariable('LONGQ_AUTOTEST_EMPTY_SCORES') = '' then
      begin
        DataBase.AddScore(CurrentSong, Player[0].Level, Length(CurrentSong.Tracks),
          1 shl Player[0].Track, 'Autotest', 1000);
        DataBase.WriteScore(CurrentSong);
      end;
      ScoreExitStarted := true;
    end;
    if ScoreExitStarted then
      Display.ParseInput(SDLK_ESCAPE, 0, true);
  end
  else if Display.CurrentScreen^ = ScreenHighScores then
  begin
    if UpFor(HighScoresSince, 500) then
    begin
      Shot('high_scores');
      with Theme.HighScores do
        if Pos('SING_TOP_5_CHARTS', UpperCase(TextTitle.Text + TextWhereAmI.Text +
            TextContinue.Text + TextNavigate.Text)) > 0 then
        begin
          AutotestLog('CHECK post-score labels FAIL: untranslated legacy key');
          Halt(4);
        end;
      Display.ParseInput(SDLK_RETURN, 0, true);
    end;
  end
  else if ScoreExitStarted and (Display.CurrentScreen^ = ScreenSong) and
          UpFor(ReturnedToSongsSince, 500) then
  begin
    Shot('post_score_song_select');
    if (GetEnvironmentVariable('LONGQ_AUTOTEST_EMPTY_SCORES') = '') and (HighScoresSince = 0) then
    begin
      AutotestLog('CHECK post-score transition FAIL: high scores never shown');
      Halt(4);
    end;
    AutotestLog(Format('CHECK post-score transition PASS: %d frames checked', [CheckedScoreFrames]));
    Halt(0);
  end;
end;

procedure LogScore(const What: string);
var
  T: integer;
  Remaining: integer;
begin
  T := 0;
  Remaining := CurrentSong.Tracks[T].ScoreValue - ScreenSing.SeekSkippedValue[T];
  AutotestLog(Format('%s: pos %.2f s, beatD %d, line %d, skipped value %d/%d, skipped lines %d, empty lines %d, ' +
    'max note points left %.0f, score %d (notes %.1f golden %.1f line %.1f)',
    [What, AudioPlayback.Position, LyricsState.CurrentBeatD, CurrentSong.Tracks[T].CurrentLine,
     ScreenSing.SeekSkippedValue[T], CurrentSong.Tracks[T].ScoreValue, ScreenSing.SeekSkippedLines[T],
     ScreenSing.NumEmptySentences[T],
     Remaining * LongqNotesPool(T) / ScreenSing.SeekScoreValue(T),
     Player[0].ScoreTotalInt, Player[0].Score, Player[0].ScoreGolden, Player[0].ScoreLine]));
end;

function NextNoteTime: real;
var
  T, L, N, Best: integer;
begin
  Best := MaxInt;
  for T := 0 to System.High(CurrentSong.Tracks) do
    for L := 0 to System.High(CurrentSong.Tracks[T].Lines) do
      for N := 0 to System.High(CurrentSong.Tracks[T].Lines[L].Notes) do
        with CurrentSong.Tracks[T].Lines[L].Notes[N] do
          if (StartBeat > LyricsState.CurrentBeatD) and (StartBeat < Best) and (Duration > 0) then
            Best := StartBeat;
  if Best = MaxInt then
    Result := -1
  else
    Result := GetTimeFromBeat(Best);
end;

{ first note start after time A over all tracks; -1 when a note is still sounding at A }
function NextNoteAfter(A: real): real;
var
  T, L, N: integer;
  S0, E0: real;
begin
  Result := 1e9;
  for T := 0 to System.High(CurrentSong.Tracks) do
    for L := 0 to System.High(CurrentSong.Tracks[T].Lines) do
      for N := 0 to System.High(CurrentSong.Tracks[T].Lines[L].Notes) do
      begin
        S0 := GetTimeFromBeat(CurrentSong.Tracks[T].Lines[L].Notes[N].StartBeat);
        E0 := GetTimeFromBeat(CurrentSong.Tracks[T].Lines[L].Notes[N].StartBeat +
                              CurrentSong.Tracks[T].Lines[L].Notes[N].Duration);
        if (S0 < A - 0.01) and (E0 > A + 0.01) then
        begin
          Result := -1;
          Exit;
        end;
        if (S0 >= A - 0.01) and (S0 < Result) and (CurrentSong.Tracks[T].Lines[L].Notes[N].Duration > 0) then
          if S0 > A + 0.01 then Result := S0;
      end;
  if Result = 1e9 then
    Result := -1;
end;

function VideoPos: string;
begin
  if Assigned(ScreenSing.fCurrentVideo) then
    // the video runs at song time + VIDEOGAP
    Result := Format('video %.2f s (= song %.2f s)', [ScreenSing.fCurrentVideo.Position,
      ScreenSing.fCurrentVideo.Position - CurrentSong.VideoGAP])
  else
    Result := 'no video';
end;

procedure Key(K: cardinal; const Name: string; Mods: word = 0);
begin
  LogScore('before ' + Name);
  SDL_SetModState(Mods);
  ScreenSing.ParseInput(K, 0, true);
  SDL_SetModState(KMOD_NONE);
  LogScore('after ' + Name);
end;

{ independent of ULongqSeekMath: start of the track-0 line holding time T, or T when it is in a gap / before line 1 }
function BackLanding(T: real): real;
var
  L, N, Beat, LastEnd: integer;
begin
  Result := T;
  Beat := Floor(GetMidBeat(T - LyricsState.StartTime / 1000));
  for L := System.High(CurrentSong.Tracks[0].Lines) downto 0 do
    if Beat >= CurrentSong.Tracks[0].Lines[L].StartBeat then
    begin
      LastEnd := CurrentSong.Tracks[0].Lines[L].StartBeat;
      for N := 0 to System.High(CurrentSong.Tracks[0].Lines[L].Notes) do
        with CurrentSong.Tracks[0].Lines[L].Notes[N] do
          LastEnd := Max(LastEnd, StartBeat + Duration);
      if Beat < LastEnd then
        Result := GetTimeFromBeat(CurrentSong.Tracks[0].Lines[L].StartBeat);
      Exit;
    end;
end;

{ seek keys: 0..3 = keys 1..4 from here, 4 = key 1 near the start (clamp 0), 5 = key 4 near the end }
procedure NumKeyCheck(Which: integer);
const
  Keys: array[0..3] of cardinal = (SDLK_1, SDLK_2, SDLK_3, SDLK_4);
  Deltas: array[0..3] of real = (-15, -5, 5, 15);
var
  K: integer;
  Before, After, Want, Len: real;
  LineOk: boolean;
begin
  Len := AudioPlayback.Length;
  if Which = 0 then
    NumKeyStart := AudioPlayback.Position;
  case Which of
    4: begin ScreenSing.SeekTo(3); K := 0; end;
    5: begin ScreenSing.SeekTo(Len - 8); K := 3; end;
  else
    K := Which;
    if AudioPlayback.Position < 40 then
      ScreenSing.SeekTo(40); // room for -15 s
  end;
  Before := AudioPlayback.Position;
  Want := Before + Deltas[K];
  if Want < 0 then Want := 0;
  if Want > Len - 1 then Want := Len - 1;
  // backward keys land on the start of the line the target falls in (gap: the target itself), never on an
  // older line that was played before a forward seek (finding 8293)
  if Deltas[K] < 0 then
  begin
    Want := BackLanding(Want);
    if Want < 0 then Want := 0; // line 0 can start before the audio (lead-in); playback clamps at 0
  end;
  Key(Keys[K], Format('key %d (%.0f s)', [K + 1, Deltas[K]]));
  After := AudioPlayback.Position;
  // the current lyric line must be the one at the new time
  LineOk := (CurrentSong.Tracks[0].CurrentLine >= 0) and
    ((CurrentSong.Tracks[0].CurrentLine = 0) or
     (LyricsState.CurrentBeat >= CurrentSong.Tracks[0].Lines[CurrentSong.Tracks[0].CurrentLine].StartBeat));
  AutotestLog(Format('CHECK key %d%s: pos %.2f -> %.2f s, want %.2f, error %.3f s, lyric line %d %s -> %s; %s',
    [K + 1, IfThen(Which >= 4, ' (clamp)', ''), Before, After, Want, After - Want,
     CurrentSong.Tracks[0].CurrentLine, IfThen(LineOk, 'ok', 'STALE'),
     IfThen((Abs(After - Want) <= 0.15) and LineOk, 'PASS', 'FAIL'), VideoPos]));
  if Which = 5 then
    ScreenSing.SeekTo(NumKeyStart); // back before the song can end (end is checked per frame)
end;

{ (a) S from here: before/after/target/video, (e) nothing when the next note is < 7 s away }
procedure SkipCheck(const Name: string);
var
  Before, Next, After: real;
begin
  Before := AudioPlayback.Position;
  Next := NextNoteTime;
  Key(SDLK_S, Name);
  After := AudioPlayback.Position;
  Jumped := Abs(After - Before) > 0.5;
  if Next - Before >= 6 then
    AutotestLog(Format('CHECK %s: pos %.2f -> %.2f s, next note %.2f s, target %.2f s, error %.3f s -> %s; %s',
      [Name, Before, After, Next, Next - 5, After - (Next - 5),
       IfThen(Abs(After - (Next - 5)) <= 0.1, 'PASS', 'FAIL'), VideoPos]))
  else
    AutotestLog(Format('CHECK %s: next note %.2f s is only %.2f s away (< 6 s): pos %.2f -> %.2f s -> %s',
      [Name, Next, Next - Before, Before, After, IfThen(Abs(After - Before) < 0.1, 'PASS (no jump)', 'FAIL (jumped)')]));
  CountTarget := Next;
end;

procedure AutotestOnSingFrame;
var
  Now: cardinal;
  T, L, N: integer;
  A, B: real;
  Tr: ^TLines;
  Vis: boolean;
begin
  if not AutotestActive or (CurrentSong = nil) then
    Exit;
  AudioPlayback.SetVolume(0);
  if ScoreTransitionTest then
  begin
    if ScreenSing.ShowFinish and UpFor(StepTime, 1500) and (Step = 0) then
    begin
      Step := 1;
      Shot('sing');
      ScreenSing.SeekTo(Max(0, AudioPlayback.Length - 2));
    end;
    Exit;
  end;
  Now := SDL_GetTicks;
  // frame pacing over the whole run (seeks/screenshots included, so this is a floor)
  if FrameT0 = 0 then FrameT0 := Now
  else if Now - FrameLast > FrameWorst then FrameWorst := Now - FrameLast;
  FrameLast := Now;
  Inc(Frames);
  if (Step > 0) and (Now - StepTime < 1500) then
    Exit;
  case Step of
    0: begin
         FirstNoteTime := GetTimeFromBeat(CurrentSong.Tracks[0].Lines[0].Notes[0].StartBeat);
         AutotestLog(Format('sing screen up: duet=%s reading=%s furigana=%s, first note at %.2f s, %s',
           [BoolToStr(CurrentSong.isDuet, true), BoolToStr(CurrentSong.HasReading, true),
            BoolToStr(CurrentSong.HasFurigana, true), FirstNoteTime, VideoPos]));
         SkipCheck('S in intro');
       end;
    1: if not Jumped then
       begin
         AutotestLog('no jump in the intro (first note < 6 s away): count-in checks n/a here');
         Step := 2;
       end
       else begin
         AutotestLog(Format('CHECK count-in visible after S: %s (pos %.2f s, counting to %.2f s)',
           [BoolToStr(ScreenSing.CountIn, 'PASS', 'FAIL'), AudioPlayback.Position, ScreenSing.CountInTarget]));
         Shot('countin_after_intro_skip');
       end;
    2: begin
         // (c) the count-in ends exactly at the note
         if ScreenSing.CountIn then
           Exit;
         AutotestLog(Format('CHECK count-in ended at pos %.2f s, note %.2f s -> %s; %s',
           [AudioPlayback.Position, CountTarget,
            IfThen(AudioPlayback.Position - CountTarget < 0.2, 'PASS', 'FAIL'), VideoPos]));
       end;
    3: if AudioPlayback.Position < FirstNoteTime + 2 then Exit else Shot('reading_line');
    4: SkipCheck('S mid-line');
    5: begin
         Vis := ScreenSing.Settings.ScoresVisible;
         Key(SDLK_S, 'Shift+S', KMOD_LSHIFT);
         AutotestLog(Format('CHECK Shift+S toggles scores: %s -> %s -> %s',
           [BoolToStr(Vis, true), BoolToStr(ScreenSing.Settings.ScoresVisible, true),
            IfThen(Vis <> ScreenSing.Settings.ScoresVisible, 'PASS', 'FAIL')]));
         Key(SDLK_S, 'Shift+S again', KMOD_LSHIFT);
       end;
    6: Key(SDLK_RIGHT, 'seek +5 s (Right)');
    7: Shot('after_seek_forward');
    8: Key(SDLK_LEFT, 'seek -5 s (Left)');
    9: if NumKeyDone < 6 then
       begin
         // keys 1/2/3/4 (-15/-5/+5/+15 s) and the clamps at song start and end
         NumKeyCheck(NumKeyDone);
         Inc(NumKeyDone);
         Dec(Step);
       end
       else
         Shot('after_seek_back');
    10: begin
         // longest instrumental gap (>= 10 s, no track singing) after the current position
         GapAt := -1;
         for T := 0 to System.High(CurrentSong.Tracks) do
           for L := 0 to System.High(CurrentSong.Tracks[T].Lines) do
           begin
             Tr := @CurrentSong.Tracks[T];
             if System.Length(Tr.Lines[L].Notes) = 0 then Continue;
             N := System.High(Tr.Lines[L].Notes);
             A := GetTimeFromBeat(Tr.Lines[L].Notes[N].StartBeat + Tr.Lines[L].Notes[N].Duration);
             B := NextNoteAfter(A);
             if (A > AudioPlayback.Position) and (B > 0) and (B - A >= 10) and ((GapAt < 0) or (B - A > GapLen)) then
             begin
               GapAt := A; GapLen := B - A;
             end;
           end;
         if GapAt < 0 then
         begin
           AutotestLog('no instrumental gap >= 10 s after this point, gap test skipped');
           Step := 13;
         end
         else
         begin
           AutotestLog(Format('instrumental gap %.2f..%.2f s (%.1f s): seeking to %.2f s',
             [GapAt, GapAt + GapLen, GapLen, GapAt + 1]));
           ScreenSing.SeekTo(GapAt + 1);
         end;
       end;
    11: SkipCheck('S in gap');
    12: begin
         AutotestLog(Format('CHECK count-in visible after gap S: %s',
           [BoolToStr(ScreenSing.CountIn, 'PASS', 'FAIL')]));
         Shot('countin_after_gap_skip');
       end;
    13: begin
         if ScreenSing.CountIn then
           Exit;
         if GapAt >= 0 then
           AutotestLog(Format('CHECK gap count-in ended at pos %.2f s, note %.2f s -> %s; %s',
             [AudioPlayback.Position, CountTarget,
              IfThen(AudioPlayback.Position - CountTarget < 0.2, 'PASS', 'FAIL'), VideoPos]));
       end;
    14: begin
         // first line with kanji ruby: show it while sung
         RubyAt := -1;
         Tr := @CurrentSong.Tracks[0];
         for L := 0 to System.High(Tr.Lines) do
           for N := 0 to System.High(Tr.Lines[L].Notes) do
             if (RubyAt < 0) and (((CurrentSong.HasFurigana) and (Pos('{', Tr.Lines[L].Notes[N].Surface) > 0)) or
                ((not CurrentSong.HasFurigana) and (Trim(Tr.Lines[L].Notes[N].Reading) <> '') and
                 (Trim(Tr.Lines[L].Notes[N].Reading) <> Trim(Tr.Lines[L].Notes[N].Text)))) then
               RubyAt := GetTimeFromBeat(Tr.Lines[L].Notes[N].StartBeat);
         if RubyAt < 0 then
         begin
           AutotestLog('no annotated (ruby/romanized) note in this song');
           Step := 15;
         end
         else
         begin
           AutotestLog(Format('kanji ruby note at %.2f s, seeking there', [RubyAt]));
           ScreenSing.SeekTo(RubyAt - 0.3);
         end;
       end;
    15: if RubyAt >= 0 then Shot('furigana_line');
    16: if SeekLoopDone < SeekLoopN * 3 then
       begin
         // crash soak: Left / Right / S, SeekLoopN times each (LONGQ_AUTOTEST_SEEKLOOP)
         if AudioPlayback.Position > AudioPlayback.Length - 25 then
           ScreenSing.SeekTo(20);
         case SeekLoopDone mod 3 of
           0: Key(SDLK_LEFT, Format('soak %d/%d Left', [SeekLoopDone div 3 + 1, SeekLoopN]));
           1: Key(SDLK_RIGHT, Format('soak %d/%d Right', [SeekLoopDone div 3 + 1, SeekLoopN]));
           2: Key(SDLK_S, Format('soak %d/%d S', [SeekLoopDone div 3 + 1, SeekLoopN]));
         end;
         Inc(SeekLoopDone);
         if SeekLoopDone = SeekLoopN * 3 then
           AutotestLog(Format('CHECK soak: %d x Left/Right/S without a crash -> PASS', [SeekLoopN]));
         Dec(Step);
       end
       else
       begin
         LogScore('done');
         if Now > FrameT0 then
           AutotestLog(Format('FPS avg %.1f over %.1f s (%d frames), worst frame %d ms, visualizer option=%s',
             [Frames * 1000 / (Now - FrameT0), (Now - FrameT0) / 1000, Frames, FrameWorst,
              IVisualizer[Ini.VisualizerOption]]));
         AutotestLog(Format('AUDIO callbacks %d, late (underrun) %d, slowest %.2f ms of a %.2f ms budget, prefetch empty %d',
           [LongqAudioCallbacks, LongqAudioLate, LongqAudioMaxUs / 1000, LongqAudioBudgetUs / 1000, LongqPrefetchEmpty]));
         if LongqPSCalls > 0 then
           AutotestLog(Format('TRANSPOSE shifter %d calls, %d frames, %.1f ms total, max %.2f ms, resets %d, flushes %d',
             [LongqPSCalls, LongqPSFrames, LongqPSUs / 1000, LongqPSMaxUs / 1000, LongqPSResets, LongqPSFlushes]));
         if LongqCoverVizReport <> '' then
           AutotestLog('VIZ ' + LongqCoverVizReport);
         AutotestLog('finished, quitting');
         Halt(0);
       end;
  end;
  Inc(Step);
  StepTime := Now;
end;

end.
