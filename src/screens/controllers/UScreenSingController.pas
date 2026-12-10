{* UltraStar Deluxe - Karaoke Game
 *
 * UltraStar Deluxe is the legal property of its developers, whose names
 * are too numerous to list here. Please refer to the COPYRIGHT
 * file distributed with this source distribution.
 *
 * This program is free software; you can redistribute it and/or
 * modify it under the terms of the GNU General Public License
 * as published by the Free Software Foundation; either version 2
 * of the License, or (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program; see the file COPYING. If not, write to
 * the Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
 * Boston, MA 02110-1301, USA.
 *
 *}



unit UScreenSingController;

interface

{$IFDEF FPC}
  {$MODE Delphi}
{$ENDIF}

{$I switches.inc}

uses
  UAvatars,
  UCommon,
  UFiles,
  UGraphicClasses,
  UHookableEvent,
  UIni,
  ULongqGolden,
  ULongqSeekMath,
  ULyrics,
  UMenu,
  UMusic,
  UPath,
  URenderer,
  UScreenSingView,
  USingScores,
  USkins,
  USongs,
  UThemes,
  UTime,
  sdl2,
  SysUtils,
  UText;

type
  TLyricsSyncSource = class(TSyncSource)
    function GetClock(): real; override;
  end;

  TMusicSyncSource = class(TSyncSource)
    function GetClock(): real; override;
  end;

  TTimebarMode = (
    tbmCurrent,   // current song position
    tbmRemaining, // remaining time
    tbmTotal      // total time
  );

type
  TScreenSingController = class(TMenu)
  private
    StartNote, EndNote:     TPos;
    fCountIn: boolean;
    fStartTime, fFirstNote: real;
    fCountInTarget: real; // longq: note the count-in runs into (first note, or the S-skip target)

    procedure LoadNextSong();
    procedure SongError();
    procedure ResetLinesAndLyrics();
    procedure ClearLyricEngines();
    procedure CalculateStartTime;
    procedure SaveLocalScores;
    // longq seek: jump within the song without counting jumped-over notes as misses
    procedure SeekResetSkips();
    procedure SeekMarkSkipped(FromBeat, ToBeat: integer);
    procedure SkipIntro();
  public
    // longq seek: per track, note value / lines removed from the max score by seeking
    SeekSkippedValue: array [0..1] of integer;
    SeekSkippedLines: array [0..1] of integer;
    SeekLineSkipped:  array [0..1] of array of boolean;
    // longq: score snapshot at each line start; a backward seek restores the one at the line it lands in, so only
    // the points earned after that point are taken away (operator 2026-11-11: "rewind resets the score to 0")
    SeekSnaps: array of record
      Beat: integer;
      Score, ScoreLine, ScoreGolden, ScoreLast: array of real;
      SkipValue, SkipLines: array [0..1] of integer;
      LineSkipped: array [0..1] of array of boolean;
      Gold: TLongqGoldSnap; // longq: bonus spots hit so far
    end;
    LongqLastBackPlan: TLongqBackPlan; // longq: last rewind decision (autotest log)
    LongqRestartArmedAt: cardinal; // longq: SDL ticks of the first R press, 0 = not armed
    procedure SeekSnapshot(Beat: integer);
    procedure SeekTo(NewPosition: real);
    function SeekScoreValue(Track: integer): integer;
  public
    CheckPlayerConfigOnNextSong: boolean;
    eSongLoaded: THookableEvent; //< event is called after lyrics of a song are loaded on OnShow
    Paused:     boolean; //pause Mod
    NumEmptySentences: array [0..1] of integer;
    // views
    fShowVisualization: boolean;
    fShowBackground: boolean;

    fCurrentVideo: IVideo;
    fVideoClip:    IVideo;
    fLyricsSync: TLyricsSyncSource;
    fMusicSync: TMusicSyncSource;
    fTimebarMode: TTimebarMode;

    PlayMidi: boolean;

    removeVoice: boolean;
    fShowWebcam: boolean;

    // TODO: delete this?
    Act_MD5Song: string;

    MedleyStart, MedleyEnd: real;

    Lyrics: TLyricEngine;
    LyricsDuetP1: TLyricEngine;
    LyricsDuetP2: TLyricEngine;

    // score manager:
    Scores: TSingScores;

    //the song was sung to the end
    SungToEnd: boolean;

    // some settings to be set by plugins
    Settings: record
      Finish: Boolean; //< if true, screen will finish on next draw

      OscilloscopeVisible: Boolean; //< shows or hides oscilloscope
      LyricsVisible:       Boolean; //< shows or hides lyrics
      NotesVisible:        array [0..IMaxPlayerCount-1] of Boolean; //< if NotesVisible[playerIndex] is set the notes for the specified player are visible. By default all players notes are visible
      ScoresVisible:       Boolean; //< shows or hides scores
      AvatarsVisible:      Boolean; //< shows or hides avatars
      TimeBarVisible:      Boolean; //< shows or hides timebar
      InputVisible:        Boolean; //< shows or hides input (sung notes)

      PlayerEnabled:  Integer; //< defines whether a player can score atm

      SoundEnabled:   Boolean; //< mute or unmute sound
    end;

    // MIDI
    ChannelOff  : integer;

    MidiFadeIn: boolean;
    MidiFadeOut: boolean;
    FadeTime: cardinal;

    InfoMessageBG: cardinal;
    InfoMessageText: cardinal;

    MessageTime: cardinal;
    MessageTimeFade: cardinal;

    TextMedleyFadeOut: boolean;
    TextMedleyFadeTime: cardinal;

    // names
    PlayerNames: array [1..IMaxPlayerCount] of UTF8String;
    PlayerDuetNames:array [1..IMaxPlayerCount] of UTF8String;

    Tex_Background: TTexture;
    Tex_BackgroundAspectRatio: single;
    // controls both background image and video
    BackgroundAspectCorrection: TAspectCorrection;
    FadeOut: boolean;

    procedure ClearSettings;
    procedure AllNotesVisible(visible: boolean);
    procedure ApplySettings; //< applies changes of settings record
    procedure EndSong;

    constructor Create; override;
    destructor Destroy; override;
    procedure OnShow; override;
    procedure OnShowFinish; override;
    procedure OnHide; override;
    function Draw: boolean; override;

    function ParseInput(PressedKey: cardinal; CharCode: UCS4Char;
      PressedDown: boolean): boolean; override;

    function FinishedMusic: boolean;

    procedure AutoSendScore;
    procedure AutoSaveScore;

    procedure Finish; virtual;
    procedure Pause; // toggle pause
    procedure UpdateMedleyStats(medley_end: boolean);
    procedure OnSentenceEnd(Track: integer; SentenceIndex: cardinal);     // for linebonus + singbar
    procedure OnSentenceChange(Track: integer; SentenceIndex: cardinal);  // for golden notes
    property CountIn: boolean read fCountIn write fCountIn;
    property FirstNote: real read fFirstNote;
    property CountInTarget: real read fCountInTarget;
  end;

var screenSingViewRef: TScreenSingView;
    TotalTime:              real;

const
  ID='ID_022';   //for help system

implementation

uses
  UDatabase,
  UDisplay,
  UDLLManager,
  UDraw,
  UGraphic,
  UHelp,
  ULanguage,
  ULog,
  UNote,
  URecord,
  UParty,
  UPathUtils,
  USong,
  UScreenPopup,
  UUnicodeUtils,
  UWebcam,
  UWebSDK,
  Classes,
  Math,
  ULongqAutotest,
  ULongqCoverViz,
  ULongqReadingLayout,
  ULongqTranspose;

const
  MAX_MESSAGE = 3;
  MINIMUM_START_TIME = 3;

// method for input parsing. if false is returned, getnextwindow
// should be checked to know the next window to load;

function TScreenSingController.ParseInput(PressedKey: Cardinal; CharCode: UCS4Char;
  PressedDown: boolean): boolean;
var
  SDL_ModState: word;
  i1:           integer;
  Color:        TRGB;
  ResumeAfterHelp: boolean;
  NewPosition:  real;
  NN, NI:       integer;
begin
  Result := true;
  if (PressedDown) then
  begin // key down

    SDL_ModState := SDL_GetModState and (KMOD_LSHIFT + KMOD_RSHIFT
    + KMOD_LCTRL + KMOD_RCTRL + KMOD_LALT  + KMOD_RALT);

    // longq: any other key disarms a pending R restart
    if PressedKey <> SDLK_R then
      LongqRestartArmedAt := 0;

    // check normal keys
    case PressedKey of
      SDLK_Q:
      begin
        // when not ask before exit then finish now
        if (Ini.AskbeforeDel <> 1) then
          Finish
        // else just pause and let the popup make the work
        else if not Paused then
          Pause;

        Result := false;
        Exit;
      end;

      // restart song
      // longq (operator 2026-11-12: one key must never lose a run): R only arms the restart, a second R
      // within 2 s restarts; any other key in between disarms it
      SDLK_R:
      begin
        if ScreenSong.Mode = smMedley then Exit;
        if (SDL_ModState <> 0) or (LongqRestartArmedAt = 0) or (SDL_GetTicks - LongqRestartArmedAt > 2000) then
        begin
          if SDL_ModState = 0 then
          begin
            LongqRestartArmedAt := Max(1, SDL_GetTicks);
            screenSingViewRef.WriteMessage('Press R again to restart the song');
          end;
          Exit;
        end;
        LongqRestartArmedAt := 0;
        for i1 := 0 to High(Player) do
        with Player[i1] do
        begin
          ResetScores;

          ScoreLast      := 0;

          LastSentencePerfect := false;
        end;
        SeekResetSkips();
        AudioPlayback.SetPosition(fStartTime);
        fCountInTarget := fFirstNote;
        if (fStartTime < CurrentSong.Start) then
          fCountIn := true;
        if (Assigned(fCurrentVideo)) then
           fCurrentVideo.Position := CurrentSong.VideoGAP + CurrentSong.Start;// + (CurrentSong.gap / 1000.0 - 5.0);
        Scores.KillAllPopUps;
        // setup score manager
        Scores.ClearPlayers; // clear old player values
        Color.R := 0;
        Color.G := 0;
        Color.B := 0;

        // add new players
        for i1 := 0 to PlayersPlay - 1 do
        begin
          Scores.AddPlayer(Tex_ScoreBG[i1], Color);
        end;

        LyricsState.SetCurrentTime(fStartTime);
        LyricsState.UpdateBeats();
        ClearLyricEngines;
        ResetLinesAndLyrics;

        Scores.Init;
        Exit;
      end;

      // show visualization
      SDLK_V:
      begin
        if fShowWebcam then
        begin
          Webcam.Release;
          fShowWebCam:=false;
        end;
        if ((fShowBackground = true) and (Ini.VideoEnabled = 1) and CurrentSong.Video.IsSet())
                             or (fShowVisualization and not CurrentSong.Background.IsSet()) then //switch to video
        begin
          Log.LogStatus('decided to switch to video', 'UScreenSing.ParseInput');
          fShowBackground := false;
          fCurrentVideo := nil;
          fShowVisualization := false;
          fCurrentVideo := fVideoClip;
          if (Assigned(fCurrentVideo)) then
          begin
            fCurrentVideo.SetAspectCorrection(BackgroundAspectCorrection);
            fCurrentVideo.Position := CurrentSong.VideoGAP + AudioPlayback.Position;
          end;
          Log.LogStatus('finished switching to video', 'UScreenSing.ParseInput');
        end
        else
        begin
          if fShowVisualization and CurrentSong.Background.IsSet() then
          begin //switch to Background only
            Log.LogStatus('decided to switch to background', 'UScreenSing.ParseInput');
            fShowBackground := true;
            fCurrentVideo := nil;
            fShowVisualization := false;
            Log.LogStatus('finished switching to background', 'UScreenSing.ParseInput');
          end
          else
          begin //Video is currently visible, change to visualization
            Log.LogStatus('decided to switch to visualization', 'UScreenSing.ParseInput');
            fShowVisualization := true;
            fCurrentVideo := Visualization.Open(PATH_NONE);
            fCurrentVideo.play;
            Log.LogStatus('finished switching to visualization', 'UScreenSing.ParseInput');
          end;
        end;
        Exit;
      end;

      // show Webcam
      SDLK_W:
      begin
        if (fShowWebCam = false) then
        begin
          fCurrentVideo := nil;
          fShowVisualization := false;
          fShowBackground := false;
          Webcam.Restart;
          if (Webcam.Capture = nil) then
          begin
            fShowWebCam := false;
            fShowBackground := true;
            ScreenPopupError.ShowPopup(Language.Translate('SING_OPTIONS_WEBCAM_NO_WEBCAM'))
          end
          else
            fShowWebCam := true;
        //  ChangeEffectLastTick := SDL_GetTicks;
        //  SelectsS[WebcamParamsSlide].Visible := true;
        //  LastTickFrame := SDL_GetTicks;
        end
        else
        begin
          Webcam.Release;
          fShowWebCam:=false;
        end;

        Exit;
      end;

      // pause
      SDLK_P:
      begin
        Pause;
        Exit;
      end;

      // toggle time display: running time/remaining time/total time / SHIFT: show/hide time bar
      SDLK_T:
      begin
        if (SDL_ModState = KMOD_LSHIFT) then
        begin
          if (ScreenSong.Mode <> smNormal) and (ScreenSong.Mode <> smMedley) then
            Exit;

          ScreenSing.Settings.TimeBarVisible := not ScreenSing.Settings.TimeBarVisible;
          Exit;
        end
        else
        begin
          if (fTimebarMode = High(TTimebarMode)) then
            fTimebarMode := Low(TTimebarMode)
          else
            Inc(fTimebarMode);

          Ini.SingTimebarMode := Ord(fTimebarMode);
          Ini.SaveSingTimebarMode;
          Exit;
        end;
      end;

      // skip intro / SHIFT: show/hide score display
      SDLK_S:
      begin
        if (SDL_ModState = KMOD_LSHIFT) then
        begin
          if (ScreenSong.Mode <> smNormal) and (ScreenSong.Mode <> smMedley) then
            Exit;

          ScreenSing.Settings.ScoresVisible := not ScreenSing.Settings.ScoresVisible;
          Exit;
        end
        else
        begin
          SkipIntro();
          Exit;
        end;
      end;

      // SHIFT: show/hide oscilloscope
      SDLK_O:
      begin
        if (SDL_ModState = KMOD_LSHIFT) then
        begin
          if (ScreenSong.Mode <> smNormal) and (ScreenSong.Mode <> smMedley) then
            Exit;

          ScreenSing.Settings.OscilloscopeVisible := not ScreenSing.Settings.OscilloscopeVisible;
          Exit;
        end;
      end;

      // SHIFT: show/hide notes
      SDLK_N:
      begin
        if (SDL_ModState = KMOD_LSHIFT) then
        begin
          if (ScreenSong.Mode <> smNormal) and (ScreenSong.Mode <> smMedley) then
            Exit;

          if (ScreenSing.Settings.NotesVisible[0]) then begin
            // if first player is currently visible, set all players to not visible
            AllNotesVisible(false);
          end else begin
            // else set all players to visible
            AllNotesVisible(true);
          end;
          Exit;
        end;
      end;

      // SHIFT: show/hide notes
      SDLK_L:
      begin
        if (SDL_ModState = KMOD_LSHIFT) then
        begin
          if (ScreenSong.Mode <> smNormal) and (ScreenSong.Mode <> smMedley) then
            Exit;

          ScreenSing.Settings.LyricsVisible := not ScreenSing.Settings.LyricsVisible;
          Exit;
        end;
      end;

      // SHIFT: show/hide avatars and player names
      SDLK_A:
      begin
        if (SDL_ModState = KMOD_LSHIFT) then
        begin
          if (ScreenSong.Mode <> smNormal) and (ScreenSong.Mode <> smMedley) then
            Exit;

          ScreenSing.Settings.AvatarsVisible := not ScreenSing.Settings.AvatarsVisible;
          Exit;
        end
        else
        begin
          BackgroundAspectCorrection := TAspectCorrection((Ord(BackgroundAspectCorrection)+1) mod (Ord(High(TAspectCorrection))+1));
          if (Assigned(fCurrentVideo)) then
          begin
            fCurrentVideo.SetAspectCorrection(BackgroundAspectCorrection);
          end;
        end;
      end;

      // SHIFT: show/hide microphone input/sung notes
      SDLK_I:
      begin
        if (SDL_ModState = KMOD_LSHIFT) then
        begin
          if (ScreenSong.Mode <> smNormal) and (ScreenSong.Mode <> smMedley) then
            Exit;

          ScreenSing.Settings.InputVisible := not ScreenSing.Settings.InputVisible;
          Exit;
        end;
      end;

      // SHIFT: show/hide (toggle) all display elements
      SDLK_H:
      begin
        if (SDL_ModState = KMOD_LSHIFT) then
        begin
          if (ScreenSong.Mode <> smNormal) and (ScreenSong.Mode <> smMedley) then
            Exit;

          if (ScreenSing.Settings.NotesVisible[0]) then begin
            // if first player is currently visible, set all players to not visible
            AllNotesVisible(false);
          end else begin
            // else set all players to visible
            AllNotesVisible(true);
          end;
          // synchronize show/hide of all other elements with NotesVisible
          ScreenSing.Settings.LyricsVisible       := (ScreenSing.Settings.NotesVisible[0]);
          ScreenSing.Settings.ScoresVisible       := (ScreenSing.Settings.NotesVisible[0]);
          ScreenSing.Settings.AvatarsVisible      := (ScreenSing.Settings.NotesVisible[0]);
          ScreenSing.Settings.TimeBarVisible      := (ScreenSing.Settings.NotesVisible[0]);
          ScreenSing.Settings.InputVisible        := (ScreenSing.Settings.NotesVisible[0]);
          ScreenSing.Settings.OscilloscopeVisible := (ScreenSing.Settings.NotesVisible[0]);
          Exit;
        end
        else if IsPlainHelpKey(PressedKey) then
        begin
          ResumeAfterHelp := not Paused;
          if ResumeAfterHelp then
            Pause;
          ScreenPopupHelp.ShowFromKey(PressedKey, ResumeAfterHelp);
        end;
      end;
    end;

    // check special keys
    case PressedKey of
      SDLK_ESCAPE,
      SDLK_BACKSPACE:
      begin
        // record sound hack:
        //Sound[0].BufferLong
        if ScreenSong.Mode = smMedley then
          PlaylistMedley.NumMedleySongs := PlaylistMedley.CurrentMedleySong;

        Finish;
        FadeOut := true;
        AudioPlayback.PlaySound(SoundLib.Back);
      end;

      SDLK_SPACE:
      begin
        Pause;
      end;

      SDLK_K:
      begin
        AudioPlayback.ToggleKaraoke;
      end;

      // longq seek keys (operator 2026-11-10): 1 = -15 s, 2 = -5 s, 3 = +5 s, 4 = +15 s.
      // Same path as Right/Left: audio, video, lyrics and scoring move together; clamped to
      // the song; no-op in medley and while paused.
      SDLK_1, SDLK_2, SDLK_3, SDLK_4:
      begin
        if SDL_ModState = 0 then
          case PressedKey of
            SDLK_1: SeekTo(AudioPlayback.Position - 15.0);
            SDLK_2: SeekTo(AudioPlayback.Position - 5.0);
            SDLK_3: SeekTo(AudioPlayback.Position + 5.0);
            SDLK_4: SeekTo(AudioPlayback.Position + 15.0);
          end;
      end;

      // longq transpose (operator 2026-11-11): [ = key down, ] = key up, 1 semitone per press,
      // -6..+6, remembered per song. Song audio is pitch-shifted (tempo kept), the notes move along.
      SDLK_LEFTBRACKET, SDLK_RIGHTBRACKET:
      begin
        if (SDL_ModState = 0) and (ScreenSong.Mode <> smMedley) then
        begin
          if PressedKey = SDLK_LEFTBRACKET then
            i1 := Max(-LONGQ_TRANSPOSE_MAX, LongqTransposeSemis - 1)
          else
            i1 := Min(LONGQ_TRANSPOSE_MAX, LongqTransposeSemis + 1);
          if i1 <> LongqTransposeSemis then
          begin
            LongqTransposeNotes(CurrentSong, i1 - LongqTransposeSemis);
            // longq: bars already sung on this line move with their notes (drawn relative to the line's BaseNote,
            // which just moved), so a hit stays drawn on its note
            for NN := 0 to High(Player) do
              for NI := 0 to Min(Player[NN].HighNote, High(Player[NN].Note)) do
                Player[NN].Note[NI].Tone := Player[NN].Note[NI].Tone + (i1 - LongqTransposeSemis);
            LongqTransposeSemis := i1;
            LongqTransposeSave(CurrentSong, i1);
          end;
          if i1 = 0 then
            screenSingViewRef.WriteMessage('Key: original')
          else if i1 > 0 then
            screenSingViewRef.WriteMessage('Key: +' + IntToStr(i1))
          else
            screenSingViewRef.WriteMessage('Key: ' + IntToStr(i1));
        end;
        Exit;
      end;

      // longq seek: Right/Left (or Ctrl+Right/Left) = +/- 5 s.
      // Plain arrows because macOS grabs Ctrl+arrows for Spaces.
      SDLK_RIGHT:
      begin
        if (SDL_ModState and not (KMOD_LCTRL + KMOD_RCTRL)) = 0 then
          SeekTo(AudioPlayback.Position + 5.0);
      end;

      SDLK_LEFT:
      begin
        if (SDL_ModState and not (KMOD_LCTRL + KMOD_RCTRL)) = 0 then
          SeekTo(AudioPlayback.Position - 5.0);
      end;

      SDLK_TAB:
      begin
        if (SDL_ModState = KMOD_LCTRL) then // change visualization preset
        begin
          if fShowVisualization then
            fCurrentVideo.Position := now; // move to a random position

          if (fShowWebcam) then
          begin
            if (Ini.WebCamEffect < 10) then
              Ini.WebCamEffect := Ini.WebCamEffect + 1
            else
              Ini.WebCamEffect := 0;
          end;
        end
        else // show help popup
        begin
          ResumeAfterHelp := not Paused;
          if ResumeAfterHelp then
            Pause;
          ScreenPopupHelp.ShowPopup(ResumeAfterHelp);
        end;
      end;
    end;
  end;
end;

procedure TScreenSingController.Pause;
begin
  if (not Paused) then  // enable pause
  begin
    // pause time
    Paused := true;

    LyricsState.Pause();

    // pause music
      AudioPlayback.Pause;

    // pause video
    if (fCurrentVideo <> nil) then
      fCurrentVideo.Pause;

  end
  else              // disable pause
  begin
    LyricsState.Start();

    // play music
      AudioPlayback.Play;

    // video
    if (fCurrentVideo <> nil) then
      fCurrentVideo.Pause;

    Paused := false;
  end;
end;

constructor TScreenSingController.Create;
begin
  inherited Create;
  ScreenSing := self;
  screenSingViewRef := TScreenSingView.Create();
  CheckPlayerConfigOnNextSong := true;
  // for now: default to letterbox but preserve aspect between songs
  BackgroundAspectCorrection := acoLetterBox;

  ClearSettings;
end;

destructor TScreenSingController.Destroy;
begin
  FreeAndNil(screenSingViewRef);
  Lyrics.Free;
  LyricsDuetP1.Free;
  LyricsDuetP2.Free;
  fLyricsSync.Free;
  fMusicSync.Free;
  eSongLoaded.Free;
  Scores.Free;
  Tex_Background.Free;
  inherited;
end;

procedure TScreenSingController.OnShow;
var
  BadPlayer: integer;
  Col, ColP1, ColP2: TRGB;
begin
  inherited;

  Log.LogStatus('Begin', 'OnShow');
  LongqRestartArmedAt := 0;

  if not Help.SetHelpID(ID) then
    Log.LogWarn('No Entry for Help-ID ' + ID, 'ScreenSingController');

  FadeOut := false;

  screenSingViewRef.CloseMessage();

  //the song was sung to the end
  SungToEnd := false;

  ClearSettings;
  Party.CallBeforeSing;

  // prepare players
  SetLength(Player, PlayersPlay);

  //Reset Player Medley stats
  if (ScreenSong.Mode = smMedley) then
  begin
    PlaylistMedley.CurrentMedleySong:=1;

    PlaylistMedley.NumPlayer := PlayersPlay;
    SetLength(PlaylistMedley.Stats, 0);
  end;

  fTimebarMode := TTimebarMode(Ini.SingTimebarMode);

  if (ScreenSong.Mode = smMedley) then
    CatSongs.Selected := PlaylistMedley.Song[PlaylistMedley.CurrentMedleySong-1];

  CurrentSong := CatSongs.Song[CatSongs.Selected];

  {for I := 0 to High(screenSingViewRef.StaticDuet) do
    Statics[screenSingViewRef.StaticDuet[I]].Visible := CurrentSong.isDuet and (PlayersPlay > 1);}
  Statics[screenSingViewRef.StaticLyricsBarDuet].Visible := CurrentSong.isDuet and (PlayersPlay > 1);

  Statics[screenSingViewRef.SongNameStatic].Visible := false;
  Text[screenSingViewRef.SongNameText].Visible := false;

  BadPlayer := AudioInputProcessor.CheckPlayersConfig(PlayersPlay);
  // longq (operator 2026-11-29): "it should work for all 1-4 mics, doesnt matter if a mic is connected or not":
  // never pop the no-mic warning; an unplugged player just scores nothing.
  if False and (BadPlayer <> 0) and CheckPlayerConfigOnNextSong then
  begin
    ScreenPopupError.ShowPopup(
        Format(Language.Translate('ERROR_PLAYER_NO_DEVICE_ASSIGNMENT'),
        [BadPlayer]));
    // do not show the warning again, unless something sets this to true again
    CheckPlayerConfigOnNextSong := false;
  end;

  if (CurrentSong.isDuet) then
  begin
    if (PlayersPlay = 4) then
    begin
      screenSingViewRef.ColPlayer[0] := GetPlayerColor(Ini.PlayerColor[0]);
      screenSingViewRef.ColPlayer[1] := GetPlayerColor(Ini.PlayerColor[1]);
      screenSingViewRef.ColPlayer[2] := GetPlayerColor(Ini.PlayerColor[2]);
      screenSingViewRef.ColPlayer[3] := GetPlayerColor(Ini.PlayerColor[3]);
    end;
  end;

  // set custom options
  if (CurrentSong.isDuet) and (PlayersPlay <> 1) then
  begin
    ColP1 := GetPlayerColor(Ini.PlayerColor[0]);
    ColP2 := GetPlayerColor(Ini.PlayerColor[1]);

    LyricsDuetP1.FontFamily := Ini.LyricsFont;
    LyricsDuetP2.FontFamily := Ini.LyricsFont;

    LyricsDuetP1.FontStyle := Ini.LyricsStyle;
    LyricsDuetP2.FontStyle := Ini.LyricsStyle;

    // set custom options
    LyricsDuetP1.LineColor_act.R := ColP1.R;
    LyricsDuetP1.LineColor_act.G := ColP1.G;
    LyricsDuetP1.LineColor_act.B := ColP1.B;
    LyricsDuetP1.LineColor_act.A := 1;

    LyricsDuetP2.LineColor_act.R := ColP2.R;
    LyricsDuetP2.LineColor_act.G := ColP2.G;
    LyricsDuetP2.LineColor_act.B := ColP2.B;
    LyricsDuetP2.LineColor_act.A := 1;

    if (Ini.JukeboxActualLineColor = High(UIni.IActualLineColor)) then
      Col := GetJukeboxLyricOtherColor(1)
    else
      Col := GetLyricGrayColor(Ini.JukeboxActualLineColor);
    LyricsDuetP1.LineColor_en.R := Col.R;
    LyricsDuetP1.LineColor_en.G := Col.G;
    LyricsDuetP1.LineColor_en.B := Col.B;
    LyricsDuetP1.LineColor_en.A := 1;

    LyricsDuetP2.LineColor_en.R := Col.R;
    LyricsDuetP2.LineColor_en.G := Col.G;
    LyricsDuetP2.LineColor_en.B := Col.B;
    LyricsDuetP2.LineColor_en.A := 1;

    if (Ini.JukeboxNextLineColor = High(UIni.INextLineColor)) then
      Col := GetJukeboxLyricOtherColor(2)
    else
      Col := GetLyricGrayColor(Ini.JukeboxNextLineColor);
    LyricsDuetP1.LineColor_dis.R := Col.R;
    LyricsDuetP1.LineColor_dis.G := Col.G;
    LyricsDuetP1.LineColor_dis.B := Col.B;
    LyricsDuetP1.LineColor_dis.A := 1;

    LyricsDuetP2.LineColor_dis.R := Col.R;
    LyricsDuetP2.LineColor_dis.G := Col.G;
    LyricsDuetP2.LineColor_dis.B := Col.B;
    LyricsDuetP2.LineColor_dis.A := 1;

  end
  else
  begin

    Lyrics.FontFamily := Ini.LyricsFont;
    Lyrics.FontStyle := Ini.LyricsStyle;

    if (Ini.JukeboxSingLineColor = High(UIni.ISingLineColor)) then
      Col := GetJukeboxLyricOtherColor(0)
    else
      Col := GetLyricColor(Ini.JukeboxSingLineColor);
    Lyrics.LineColor_act.R := Col.R;
    Lyrics.LineColor_act.G := Col.G;
    Lyrics.LineColor_act.B := Col.B;
    Lyrics.LineColor_act.A := 1;

    if (Ini.JukeboxActualLineColor = High(UIni.IActualLineColor)) then
      Col := GetJukeboxLyricOtherColor(1)
    else
      Col := GetLyricGrayColor(Ini.JukeboxActualLineColor);
    Lyrics.LineColor_en.R := Col.R;
    Lyrics.LineColor_en.G := Col.G;
    Lyrics.LineColor_en.B := Col.B;
    Lyrics.LineColor_en.A := 1;

    if (Ini.JukeboxNextLineColor = High(UIni.INextLineColor)) then
      Col := GetJukeboxLyricOtherColor(2)
    else
      Col := GetLyricGrayColor(Ini.JukeboxNextLineColor);
    Lyrics.LineColor_dis.R := Col.R;
    Lyrics.LineColor_dis.G := Col.G;
    Lyrics.LineColor_dis.B := Col.B;
    Lyrics.LineColor_dis.A := 1;
  end;

  // deactivate pause
  Paused := false;

  LoadNextSong();

  Log.LogStatus('End', 'OnShow');
end;

procedure TScreenSingController.onShowFinish;
var
  PlayerIndex: integer;
begin
  // hide cursor on singscreen show
  Display.SetCursor;

  // clear the scores of all players
  for PlayerIndex := 0 to High(Player) do
    with Player[PlayerIndex] do
    begin
      ResetScores;

      ScoreLast      := 0;

      LastSentencePerfect := false;

      Track          := 0;
      if CurrentSong.isDuet then
      begin
        if ScreenSong.DuetChange then
          Track := (PlayerIndex + 1) mod 2
        else
          Track := PlayerIndex mod 2;
      end;
    end;

  // prepare music
  // Important: AudioPlayback must not be initialized in onShow() as TScreenSong
  // uses stops AudioPlayback in onHide() which interferes with TScreenSings onShow.
  PlayMidi := false;
  MidiFadeIn := false;

  if (not Assigned(CurrentSong.Karaoke)) or (CurrentSong.Karaoke = PATH_NONE) then
    AudioPlayback.Open(CurrentSong.Path.Append(CurrentSong.Audio), nil)
  else
    AudioPlayback.Open(CurrentSong.Path.Append(CurrentSong.Audio), CurrentSong.Path.Append(CurrentSong.Karaoke));

  if ScreenSong.Mode = smMedley then
    AudioPlayback.SetVolume(0.1)
  else
    AudioPlayback.SetVolume(1.0);
  //AudioPlayback.Position := CurrentSong.Start;
    if ((fStartTime < CurrentSong.Start) and (fStartTime > 0)) then
      AudioPlayback.StartTime := CurrentSong.Start;
  AudioPlayback.Position := LyricsState.GetCurrentTime();


  // set time
  if (CurrentSong.Finish > 0) then
    LyricsState.TotalTime := CurrentSong.Finish / 1000
  else
  begin
    LyricsState.TotalTime := AudioPlayback.Length;
  end;

  LyricsState.UpdateBeats();

  // synchronize music
  if Ini.SyncTo = Ord(stLyrics) then
    AudioPlayback.SetSyncSource(fLyricsSync)
  else
    AudioPlayback.SetSyncSource(nil);

  // synchronize lyrics (do not set this before AudioPlayback is initialized)
  if Ini.SyncTo = Ord(stMusic) then
    LyricsState.SetSyncSource(fMusicSync)
  else
    LyricsState.SetSyncSource(nil);

  // start lyrics
  LyricsState.Start(true);

  // start music
  if ScreenSong.Mode = smMedley then
    AudioPlayback.FadeIn(CurrentSong.Medley.FadeIn_time, 1.0)
  else
    AudioPlayback.Play();

  // Send Score
  Act_MD5Song := CurrentSong.MD5;

  // start timer
  CountSkipTimeSet;

end;

procedure TScreenSingController.SongError();
var
  I, len:  integer;

begin
  if ScreenSong.Mode <> smMedley then
  begin
    // error loading song -> go back to previous screen and show some error message
    Display.AbortScreenChange;

    // select new song in party mode
    if ScreenSong.Mode = smPartyClassic then
      ScreenSong.SelectRandomSong();

    if (Length(CurrentSong.LastError) > 0) then
      ScreenPopupError.ShowPopup(Format(Language.Translate(CurrentSong.LastError), [CurrentSong.ErrorLineNo]))
    else
      ScreenPopupError.ShowPopup(Language.Translate('ERROR_CORRUPT_SONG'));
    // FIXME: do we need this?
    CurrentSong.Path := CatSongs.Song[CatSongs.Selected].Path;
    Exit;
  end
  else
  begin
    if (PlaylistMedley.CurrentMedleySong<PlaylistMedley.NumMedleySongs) then
    begin
      //Error Loading Song in Medley Mode -> skip actual Medley Song an go on if possible
      len := Length(PlaylistMedley.Song);
      for I := PlaylistMedley.CurrentMedleySong - 1 to len - 2 do
        PlaylistMedley.Song[I] := PlaylistMedley.Song[I+1];

      SetLength(PlaylistMedley.Song, Len-1);
      Dec(PlaylistMedley.NumMedleySongs);
      LoadNextSong;
      Exit;
    end
    else
    begin
      if (PlaylistMedley.NumMedleySongs=1) then
      begin
        //Error Loading Song in Medley Mode -> Go back to Song Screen and Show some Error Message
        Display.AbortScreenChange;

        // select new song in party mode
        if ScreenSong.Mode = smPartyClassic then
          ScreenSong.SelectRandomSong();

        if (Length(CurrentSong.LastError) > 0) then
          ScreenPopupError.ShowPopup(Format(Language.Translate(CurrentSong.LastError), [CurrentSong.ErrorLineNo]))
        else
          ScreenPopupError.ShowPopup(Language.Translate('ERROR_CORRUPT_SONG'));

        // FIXME: do we need this?
        CurrentSong.Path := CatSongs.Song[CatSongs.Selected].Path;
        Exit;
      end
      else
      begin
        //Error Loading Song in Medley Mode -> Finish actual round
        len := Length(PlaylistMedley.Song);
        SetLength(PlaylistMedley.Song, len-1);
        Dec(PlaylistMedley.NumMedleySongs);
        Finish;
        Exit;
      end;
    end;
  end;
end;

procedure TScreenSingController.LoadNextSong();
var
  Color:      TRGB;
  Index:      integer;
  VideoFile:  IPath;
  BgFile:     IPath;
  CoverViz:   IVideo;
  success:    boolean;
  AudioEnd:   real;

begin
  // background texture (garbage disposal)
  FreeAndNil(Tex_Background);

  // reset video playback engine
  fCurrentVideo := nil;

  // setup score manager
  Scores.ClearPlayers; // clear old player values
  Color.R := 0;
  Color.G := 0;
  Color.B := 0;

  // add new players
  for Index := 0 to PlayersPlay - 1 do
  begin
    Scores.AddPlayer(Tex_ScoreBG[Index], Color);
  end;

  Scores.Init; // get positions for players

  // FIXME: sets path and filename to ''
  ResetSingTemp;

  PlaylistMedley.ApplausePlayed := false;

  if ScreenSong.Mode = smMedley then
  begin
    if length(PlaylistMedley.Song) >= PlaylistMedley.CurrentMedleySong then
    begin
      CatSongs.Selected := PlaylistMedley.Song[PlaylistMedley.CurrentMedleySong-1];
    end
    else
    begin
      SongError;
      Exit;
    end;
  end;

  CurrentSong := CatSongs.Song[CatSongs.Selected];
  if (not Assigned(AudioPlayback)) or (AudioPlayback.Length = 0) or (CurrentSong.Path.Append(CurrentSong.Audio).ToNative <> AudioPlayback.GetFileName) then
  begin
    if (not Assigned(CurrentSong.Karaoke)) or (CurrentSong.Karaoke = PATH_NONE) then
      AudioPlayback.Open(CurrentSong.Path.Append(CurrentSong.Audio), nil)
    else
      AudioPlayback.Open(CurrentSong.Path.Append(CurrentSong.Audio), CurrentSong.Path.Append(CurrentSong.Karaoke));
  end;

  AudioEnd := 0;
  if Assigned(AudioPlayback) then
    AudioEnd := AudioPlayback.Length; // unfortunately only works when the song is already playing

  if (CurrentSong.Finish > 0) and (CurrentSong.Finish / 1000 < AudioEnd) then
    AudioEnd := CurrentSong.Finish / 1000;

  success := false;
  // FIXME: bad style, put the try-except into loadsong() and not here
  try
    success := CurrentSong.Analyse(false, ScreenSong.DuetChange, ScreenSong.RapToFreestyle, true, AudioEnd, true); // and CurrentSong.LoadSong();
  except
    on E: EInOutError do Log.LogWarn(E.Message, 'TScreenSing.LoadNextSong');
  end;

  if (not success) then
  begin
    LongqTransposeSemis := 0;
    SongError();
    Exit;
  end;

  // longq transpose: the saved key of this song (the notes were just reloaded unshifted).
  // Medley keeps the original key (one key per song would jump between medley parts).
  if ScreenSong.Mode = smMedley then
    LongqTransposeSemis := 0
  else
    LongqTransposeSemis := LongqTransposeLoad(CurrentSong);
  // autotest: LONGQ_AUTOTEST_TRANSPOSE=<semis> forces a key for the run (not saved)
  if AutotestActive and (GetEnvironmentVariable('LONGQ_AUTOTEST_TRANSPOSE') <> '') then
    LongqTransposeSemis := EnsureRange(StrToIntDef(GetEnvironmentVariable('LONGQ_AUTOTEST_TRANSPOSE'), 0),
      -LONGQ_TRANSPOSE_MAX, LONGQ_TRANSPOSE_MAX);
  LongqTransposeNotes(CurrentSong, LongqTransposeSemis);

  if ScreenSong.Mode = smMedley then
  begin
    if (CurrentSong.Medley.Source < msCalculated) or (Length(CurrentSong.Tracks) = 0) then
    begin
      SongError();
      Exit;
    end;

    if Length(CurrentSong.Tracks[0].Lines) = 0 then
    begin
      SongError();
      Exit;
    end;
  end;

  CalculateStartTime;
  if (fStartTime < CurrentSong.Start) then
  begin
    fCountIn := true;
    AudioPlayback.Position := fStartTime;
    if (fStartTime > 0) then
      AudioPlayback.StartTime := CurrentSong.Start;
  end
  else
    fCountIn := false;

  // Set up Medley timings
  if ScreenSong.Mode = smMedley then
  begin
    CurrentSong.SetMedleyMode();

    if (PlaylistMedley.NumMedleySongs > 1) then
      Text[screenSingViewRef.SongNameText].Text := IntToStr(PlaylistMedley.CurrentMedleySong) +
        '/' + IntToStr(PlaylistMedley.NumMedleySongs) + ': ' +
        CurrentSong.Artist + ' - ' + CurrentSong.Title
    else
      Text[screenSingViewRef.SongNameText].Text := CurrentSong.Artist + ' - ' + CurrentSong.Title;

    //medley start and end timestamps
    StartNote := FindNote(CurrentSong.Medley.StartBeat - round(CurrentSong.BPM*CurrentSong.Medley.FadeIn_time/60));
    MedleyStart := GetTimeFromBeat(CurrentSong.Tracks[0].Lines[StartNote.line].Notes[0].StartBeat);

    //check Medley-Start
    if (MedleyStart+CurrentSong.Medley.FadeIn_time*0.5>GetTimeFromBeat(CurrentSong.Medley.StartBeat)) then
      MedleyStart := GetTimeFromBeat(CurrentSong.Medley.StartBeat) - CurrentSong.Medley.FadeIn_time;
    if MedleyStart<0 then
      MedleyStart := 0;

    MedleyEnd := GetTimeFromBeat(CurrentSong.Medley.EndBeat) + CurrentSong.Medley.FadeOut_time;
  end;

  {*
   * == Background ==
   * We have five types of backgrounds:
   *   + Blank        : Nothing has been set, this is our fallback
   *   + Picture      : Picture has been set, and exists - otherwise we fallback
   *   + Video        : Video has been set, and exists - otherwise we fallback
   *   + Visualization: + Off                 : No visualization
   *                    + WhenNoVideo         : Overwrites blank and picture
   *                    + WhenNoVideoAndImage : Overwrites blank
   *                    + On                  : Overwrites blank, picture and video
   *}

  {*
   * set background to: video
   * Note: ffmpeg / this is also used for many background formats"
   *}
  fShowVisualization := false;
  VideoFile := CurrentSong.Path.Append(CurrentSong.Video);
  if (Ini.VideoEnabled = 1) and CurrentSong.Video.IsSet() and VideoFile.IsFile then
  begin
    fVideoClip := VideoPlayback.Open(VideoFile);
    if (fVideoClip <> nil) then
    begin
      fCurrentVideo := fVideoClip;
      fCurrentVideo.SetAspectCorrection(BackgroundAspectCorrection);
      fShowVisualization := false;
      if ScreenSong.Mode = smMedley then
        fCurrentVideo.Position := CurrentSong.VideoGAP + MedleyStart
      else
        fCurrentVideo.Position := CurrentSong.VideoGAP + CurrentSong.Start;
      fCurrentVideo.Play;
    end;
  end;

  {*
   * set background to: picture
   *}
  if (CurrentSong.Background.IsSet) then
  begin
    BgFile := CurrentSong.Path.Append(CurrentSong.Background);
    try
      Tex_Background := Renderer.LoadTexture(BgFile);
      Tex_BackgroundAspectRatio := Tex_Background.W / Tex_Background.H;
      fShowBackground := fCurrentVideo = nil;
    except
      Log.LogError('Background could not be loaded: ' + BgFile.ToNative);
      FreeAndNil(Tex_Background);
    end;
  end
  else
  begin
    FreeAndNil(Tex_Background);
  end;

  {*
   * set background to: visualization (Overwrites all)
   *}
  if (TVisualizerOption(Ini.VisualizerOption) in [voOn]) then
  begin
    fShowVisualization := true;
    fCurrentVideo := Visualization.Open(PATH_NONE);
    if (fCurrentVideo <> nil) then
      fCurrentVideo.Play;
  end

  {*
   * set background to: visualization (if video and image is not set)
   *}
  else if (TVisualizerOption(Ini.VisualizerOption) in [voWhenNoVideoAndImage]) and
     (not CurrentSong.Background.IsSet) and (fVideoClip = nil) then
  begin
    fShowVisualization := true;
    fCurrentVideo := Visualization.Open(PATH_NONE);
    if fCurrentVideo <> nil then
      fCurrentVideo.Play;
  end

  {*
   * set background to: visualization (Videos are still shown)
   *}
  else if ((TVisualizerOption(Ini.VisualizerOption) in [voWhenNoVideo]) and
     (fVideoClip = nil)) then
  begin
    fShowVisualization := true;
    fCurrentVideo := Visualization.Open(PATH_NONE);
    if fCurrentVideo <> nil then
      fCurrentVideo.Play;
  end;

  {*
   * longq: generative cover-art visualizer (Options > Graphics > Cover Art: Auto = songs
   * without a video, also when Visualization is Off; Always = every song)
   *}
  if LongqCoverVizWanted(fVideoClip <> nil) then
  begin
    CoverViz := LongqCoverVizOpen(CurrentSong);
    if CoverViz <> nil then
    begin
      fCurrentVideo := CoverViz;
      fShowVisualization := true;
      fShowBackground := false;
      fCurrentVideo.Play;
    end;
  end;

  // prepare lyrics timer
  LyricsState.Reset();

  if ScreenSong.Mode = smMedley then
  begin
    LyricsState.SetCurrentTime(MedleyStart);
    LyricsState.StartTime := CurrentSong.Gap;
    LyricsState.TotalTime := MedleyEnd;
  end
  else
  begin
    LyricsState.SetCurrentTime(fStartTime);
    LyricsState.StartTime := CurrentSong.Gap;
    if CurrentSong.Finish > 0 then
      LyricsState.TotalTime := CurrentSong.Finish / 1000
    else
      LyricsState.TotalTime := AudioPlayback.Length;
  end;

  LyricsState.UpdateBeats();

  // prepare and start voice-capture
  AudioInput.CaptureStart;

  // main text
  ClearLyricEngines;

  if (CurrentSong.isDuet) and (PlayersPlay <> 1) then
  begin
    // initialize lyrics by filling its queue
    while (not LyricsDuetP1.IsQueueFull) and
          (LyricsDuetP1.LineCounter <= High(CurrentSong.Tracks[0].Lines)) do
    begin
      LyricsDuetP1.AddLine(@CurrentSong.Tracks[0].Lines[LyricsDuetP1.LineCounter]);
    end;

    // initialize lyrics by filling its queue
    while (not LyricsDuetP2.IsQueueFull) and
          (LyricsDuetP2.LineCounter <= High(CurrentSong.Tracks[1].Lines)) do
    begin
      LyricsDuetP2.AddLine(@CurrentSong.Tracks[1].Lines[LyricsDuetP2.LineCounter]);
    end;
  end
  else
  begin
    // initialize lyrics by filling its queue
    while (not Lyrics.IsQueueFull) and
          (Lyrics.LineCounter <= High(CurrentSong.Tracks[0].Lines)) do
    begin
      Lyrics.AddLine(@CurrentSong.Tracks[0].Lines[Lyrics.LineCounter]);
    end;
  end;

  // kill all stars not killed yet (goldenstarstwinkle mod)
  GoldenRec.SentenceChange(0);
  if (CurrentSong.isDuet) and (PlayersPlay <> 1) then
    GoldenRec.SentenceChange(1);

  // set position of line bonus - line bonus end
  // set number of empty sentences for line bonus
  NumEmptySentences[0] := 0;
  NumEmptySentences[1] := 0;
  SeekResetSkips();

  if (CurrentSong.isDuet) and (PlayersPlay <> 1) then
  begin
    for Index := Low(CurrentSong.Tracks[1].Lines) to High(CurrentSong.Tracks[1].Lines) do
      if CurrentSong.Tracks[1].Lines[Index].ScoreValue = 0 then
        Inc(NumEmptySentences[1]);

    for Index := Low(CurrentSong.Tracks[0].Lines) to High(CurrentSong.Tracks[0].Lines) do
      if CurrentSong.Tracks[0].Lines[Index].ScoreValue = 0 then
        Inc(NumEmptySentences[0]);
  end
  else
  begin
    for Index := Low(CurrentSong.Tracks[0].Lines) to High(CurrentSong.Tracks[0].Lines) do
      if CurrentSong.Tracks[0].Lines[Index].ScoreValue = 0 then
        Inc(NumEmptySentences[0]);
  end;

  eSongLoaded.CallHookChain(False);

  if (ScreenSong.Mode = smMedley) and (PlaylistMedley.CurrentMedleySong>1) then
    onShowFinish;
end;

// Forces the notes (lines) and lyrics to reset to the start of the song
procedure TScreenSingController.ResetLinesAndLyrics();
var
  i1: integer;

begin
  for i1 := 0 to High(CurrentSong.Tracks) do
  begin
    CurrentSong.Tracks[i1].CurrentLine := 0;
    OnSentenceChange(i1, 0);
  end;
end;

{ ---------------------------------------------------------------------------
  longq seek
  Seeking forward removes the jumped-over note beats and touched lines from the
  maximum score, and rescales points already earned, so a perfect singer still
  ends at 10000 and skipped notes are not misses. Seeking backward resets the
  scores (as upstream does, against re-singing for points) and then treats
  everything before the new position as skipped.
  --------------------------------------------------------------------------- }

function TScreenSingController.SeekScoreValue(Track: integer): integer;
begin
  Result := CurrentSong.Tracks[Track].ScoreValue;
  if (Track >= 0) and (Track <= 1) then
    Result := Result - SeekSkippedValue[Track];
  if Result < 1 then
    Result := 1;
end;

procedure TScreenSingController.SeekResetSkips();
var
  T: integer;
begin
  LongqGoldenPrepare(CurrentSong); // longq: golden pool weights (Track/Line.ScoreValue), spots, pops reset
  SetLength(SeekSnaps, 0);
  for T := 0 to High(Player) do
    Player[T].LongqSkipped := false; // longq: 10000 only without skipped notes
  for T := 0 to 1 do
  begin
    SeekSkippedValue[T] := 0;
    SeekSkippedLines[T] := 0;
    if (CurrentSong <> nil) and (T <= High(CurrentSong.Tracks)) then
      SetLength(SeekLineSkipped[T], Length(CurrentSong.Tracks[T].Lines))
    else
      SetLength(SeekLineSkipped[T], 0);
    if Length(SeekLineSkipped[T]) > 0 then
      FillChar(SeekLineSkipped[T][0], Length(SeekLineSkipped[T]) * SizeOf(boolean), 0);
  end;
end;

// beats in [FromBeat, ToBeat) are treated as never sung
procedure TScreenSingController.SeekMarkSkipped(FromBeat, ToBeat: integer);
var
  T, MaxT, L, N, Overlap, LineValue, PlayerIndex: integer;
  OldDen, NewDen, OldLines, NewLines: integer;
  ScoreFactorNotes, ScoreFactorLines: real;
  Frag: PLineFragment;
begin
  if ToBeat <= FromBeat then
    Exit;

  MaxT := 0;
  if (CurrentSong.isDuet) and (PlayersPlay <> 1) then
    MaxT := 1;

  for T := 0 to MaxT do
  begin
    if T > High(CurrentSong.Tracks) then
      Break;
    if Length(SeekLineSkipped[T]) <> Length(CurrentSong.Tracks[T].Lines) then
      SetLength(SeekLineSkipped[T], Length(CurrentSong.Tracks[T].Lines));

    OldDen := SeekScoreValue(T);
    OldLines := Max(1, Length(CurrentSong.Tracks[T].Lines) - NumEmptySentences[T] - SeekSkippedLines[T]);

    for L := 0 to High(CurrentSong.Tracks[T].Lines) do
    begin
      LineValue := 0;
      for N := 0 to High(CurrentSong.Tracks[T].Lines[L].Notes) do
      begin
        Frag := @CurrentSong.Tracks[T].Lines[L].Notes[N];
        if (Frag.NoteType = ntFreestyle) or (Frag.Duration <= 0) then
          Continue;
        Overlap := Min(Frag.StartBeat + Frag.Duration, ToBeat) - Max(Frag.StartBeat, FromBeat);
        if Overlap > 0 then
          Inc(LineValue, Overlap * LongqNoteWeight(T, Frag.NoteType));
      end;
      if LineValue > 0 then
      begin
        Inc(SeekSkippedValue[T], LineValue);
        if (CurrentSong.Tracks[T].Lines[L].ScoreValue > 0) and not SeekLineSkipped[T][L] then
        begin
          SeekLineSkipped[T][L] := true;
          Inc(SeekSkippedLines[T]);
        end;
      end;
    end;

    NewDen := SeekScoreValue(T);
    NewLines := Max(1, Length(CurrentSong.Tracks[T].Lines) - NumEmptySentences[T] - SeekSkippedLines[T]);
    ScoreFactorNotes := OldDen / NewDen;
    ScoreFactorLines := OldLines / NewLines;

    for PlayerIndex := 0 to PlayersPlay - 1 do
    begin
      if (not CurrentSong.isDuet) or (PlayerIndex mod 2 = T) or (PlayersPlay = 1) then
      begin
        Player[PlayerIndex].LongqSkipped := Player[PlayerIndex].LongqSkipped or (SeekSkippedValue[T] > 0);
        Player[PlayerIndex].Score       := Player[PlayerIndex].Score * ScoreFactorNotes;
        Player[PlayerIndex].ScoreGolden := Player[PlayerIndex].ScoreGolden * ScoreFactorNotes;
        Player[PlayerIndex].ScoreLine   := Player[PlayerIndex].ScoreLine * ScoreFactorLines;
        // the next line's perfection starts counting from here
        Player[PlayerIndex].ScoreLast   := LongqLineBase(PlayerIndex, T, Player[PlayerIndex].Score, Player[PlayerIndex].ScoreGolden);
      end;
    end;
  end;
end;

procedure TScreenSingController.SeekSnapshot(Beat: integer);
var
  K, i1, T: integer;
begin
  K := Length(SeekSnaps);
  if (K > 0) and (SeekSnaps[K - 1].Beat >= Beat) then
  begin
    if SeekSnaps[K - 1].Beat > Beat then
      Exit; // never record behind the newest one
    Dec(K);   // same line start (other duet track): refresh
  end;
  SetLength(SeekSnaps, K + 1);
  with SeekSnaps[K] do
  begin
    SetLength(Score, Length(Player)); SetLength(ScoreLine, Length(Player));
    SetLength(ScoreGolden, Length(Player)); SetLength(ScoreLast, Length(Player));
    for i1 := 0 to High(Player) do
    begin
      Score[i1] := Player[i1].Score; ScoreLine[i1] := Player[i1].ScoreLine;
      ScoreGolden[i1] := Player[i1].ScoreGolden; ScoreLast[i1] := Player[i1].ScoreLast;
    end;
    for T := 0 to 1 do
    begin
      SkipValue[T] := SeekSkippedValue[T]; SkipLines[T] := SeekSkippedLines[T];
      LineSkipped[T] := Copy(SeekLineSkipped[T], 0, Length(SeekLineSkipped[T]));
    end;
    Gold := LongqGoldenSave;
  end;
  SeekSnaps[K].Beat := Beat;
end;

procedure TScreenSingController.SeekTo(NewPosition: real);
var
  OldBeatD, NewBeatD, T, MaxT, L, N, i1, K: integer;
  Color: TRGB;
  LStarts, LEnds, SnapBeats: array of integer;
  Spans: array of TLongqSpan;
  Plan: TLongqBackPlan;
  function BeatDAt(Time: real): integer;
  begin
    Result := Floor(-0.5 + GetMidBeat(Time - (LyricsState.StartTime + Ini.MicDelay) / 1000));
  end;
begin
  if Paused or (CurrentSong = nil) then
    Exit;
  if (ScreenSong.Mode = smMedley) then
    Exit;

  if NewPosition < 0 then
    NewPosition := 0;
  if (AudioPlayback.Length > 1) and (NewPosition > AudioPlayback.Length - 1) then
    NewPosition := AudioPlayback.Length - 1;

  OldBeatD := LyricsState.CurrentBeatD;
  NewBeatD := BeatDAt(NewPosition);
  Plan.Reset := false;

  if NewPosition < AudioPlayback.Position then
  begin
    // backward (ULongqSeekMath): land on the start of the line we seek into (or on the target in a gap) and
    // restore the score of that moment; a part jumped over by a forward seek stays skipped (finding 8293)
    SetLength(LStarts, CurrentSong.Tracks[0].High + 1);
    SetLength(LEnds, Length(LStarts));
    for L := 0 to High(LStarts) do
    begin
      LStarts[L] := CurrentSong.Tracks[0].Lines[L].StartBeat;
      LEnds[L] := LStarts[L];
      for N := 0 to High(CurrentSong.Tracks[0].Lines[L].Notes) do
        with CurrentSong.Tracks[0].Lines[L].Notes[N] do
          LEnds[L] := Max(LEnds[L], StartBeat + Duration);
    end;
    SetLength(Spans, 0);
    for T := 0 to High(CurrentSong.Tracks) do
      for L := 0 to High(CurrentSong.Tracks[T].Lines) do
        for N := 0 to High(CurrentSong.Tracks[T].Lines[L].Notes) do
          with CurrentSong.Tracks[T].Lines[L].Notes[N] do
            if (NoteType <> ntFreestyle) and (Duration > 0) then
            begin
              SetLength(Spans, Length(Spans) + 1);
              Spans[High(Spans)].A := StartBeat; Spans[High(Spans)].B := StartBeat + Duration;
            end;
    SetLength(SnapBeats, Length(SeekSnaps));
    for K := 0 to High(SeekSnaps) do
      SnapBeats[K] := SeekSnaps[K].Beat;
    Plan := LongqPlanBack(LStarts, LEnds, Spans, SnapBeats,
      Floor(GetMidBeat(NewPosition - LyricsState.StartTime / 1000)), Max(OldBeatD, LyricsState.CurrentBeat));
    LongqLastBackPlan := Plan;
    K := Plan.Snap;
    if not Plan.LandExact then
      NewPosition := Max(0, GetTimeFromBeat(Plan.Land) - 0.001);
    NewBeatD := BeatDAt(NewPosition);
  end;

  if (NewPosition < AudioPlayback.Position) and not Plan.Reset then
  begin
    if K >= 0 then
    begin
      for i1 := 0 to High(Player) do
        if i1 <= High(SeekSnaps[K].Score) then
          with Player[i1] do
          begin
            Score := SeekSnaps[K].Score[i1];
            ScoreLine := SeekSnaps[K].ScoreLine[i1];
            ScoreGolden := SeekSnaps[K].ScoreGolden[i1];
            ScoreLast := SeekSnaps[K].ScoreLast[i1];
          end;
      for T := 0 to 1 do
      begin
        SeekSkippedValue[T] := SeekSnaps[K].SkipValue[T];
        SeekSkippedLines[T] := SeekSnaps[K].SkipLines[T];
        SeekLineSkipped[T] := Copy(SeekSnaps[K].LineSkipped[T], 0, Length(SeekSnaps[K].LineSkipped[T]));
      end;
      LongqGoldenRestore(SeekSnaps[K].Gold);
      for i1 := 0 to High(Player) do // longq: skipped-notes cap follows the restored skip state
      begin
        T := Min(1, i1 mod 2);
        if (not CurrentSong.isDuet) or (PlayersPlay = 1) then T := 0;
        Player[i1].LongqSkipped := SeekSkippedValue[T] > 0;
        Player[i1].Score := Player[i1].Score; // re-run UpdateIntScores
      end;
      if Plan.MarkTo > Plan.MarkFrom then
        SeekMarkSkipped(Plan.MarkFrom, Plan.MarkTo);
    end;
    for i1 := 0 to High(Player) do
      Player[i1].LastSentencePerfect := false;
    SetLength(SeekSnaps, Plan.Keep); // later snapshots re-record themselves when their line is reached again
    Scores.KillAllPopUps;
    Scores.ClearPlayers;
    for i1 := 0 to PlayersPlay - 1 do
    begin
      if (CurrentSong.isDuet) and (PlayersPlay <> 1) then
        Color := GetPlayerColor(Ini.PlayerColor[i1])
      else
        Color := GetPlayerColor(Ini.SingColor[i1]);
      Scores.AddPlayer(Tex_ScoreBG[i1], Color);
    end;
    Scores.Init;
  end
  else if NewPosition < AudioPlayback.Position then
  begin
    // backward before the first line: reset scores like upstream, then skip everything before here
    for i1 := 0 to High(Player) do
      with Player[i1] do
      begin
        ResetScores;
        ScoreLast := 0;
        LastSentencePerfect := false;
      end;
    Scores.KillAllPopUps;
    Scores.ClearPlayers;
    for i1 := 0 to PlayersPlay - 1 do
    begin
      if (CurrentSong.isDuet) and (PlayersPlay <> 1) then
        Color := GetPlayerColor(Ini.PlayerColor[i1])
      else
        Color := GetPlayerColor(Ini.SingColor[i1]);
      Scores.AddPlayer(Tex_ScoreBG[i1], Color);
    end;
    Scores.Init;
    SeekResetSkips();
    SeekMarkSkipped(Low(integer) div 2, NewBeatD);
  end
  else
  begin
    // longq: remember the score at the seek point, so a later rewind into the jumped-over part restores it
    // and keeps that part skipped (finding 8293: it fell back to the last line start actually played)
    SeekSnapshot(OldBeatD + 1);
    SeekMarkSkipped(OldBeatD + 1, NewBeatD);
  end;

  AudioPlayback.SetPosition(NewPosition);
  LyricsState.SetCurrentTime(NewPosition);
  LyricsState.UpdateBeats();
  ClearLyricEngines;

  // re-select the current line of each track and refill the lyric engines
  MaxT := 0;
  if (CurrentSong.isDuet) and (PlayersPlay <> 1) then
    MaxT := 1;
  for T := 0 to MaxT do
  begin
    CurrentSong.Tracks[T].CurrentLine := 0;
    for L := 0 to CurrentSong.Tracks[T].High do
      if LyricsState.CurrentBeat >= CurrentSong.Tracks[T].Lines[L].StartBeat then
        CurrentSong.Tracks[T].CurrentLine := L;
    NewSentence(T, Self);
  end;

  if (Assigned(fCurrentVideo)) then
    fCurrentVideo.Position := CurrentSong.VideoGAP + NewPosition;
end;

// jump to ~2 s before the next sung line when that is more than 5 s away
procedure TScreenSingController.SkipIntro();
const
  SKIP_MIN_AHEAD = 6.0; // operator 2026-11-10: under 6 s away = no-op
var
  T, L, N, NextBeat, LastBeat: integer;
  NextNote: real;
begin
  // longq: S = jump to 5 s before the NEXT note (any point in the song, not only the intro),
  // then run the normal count-in into that note. Nothing happens if it is < 6 s away.
  if Paused or (ScreenSong.Mode = smMedley) then
    Exit;
  NextBeat := MaxInt;
  LastBeat := 0;
  for T := 0 to High(CurrentSong.Tracks) do
    for L := 0 to High(CurrentSong.Tracks[T].Lines) do
      for N := 0 to High(CurrentSong.Tracks[T].Lines[L].Notes) do
        with CurrentSong.Tracks[T].Lines[L].Notes[N] do
        begin
          if StartBeat + Duration > LastBeat then
            LastBeat := StartBeat + Duration;
          if (StartBeat > LyricsState.CurrentBeatD) and (StartBeat < NextBeat) and (Duration > 0) then
            NextBeat := StartBeat;
        end;
  if NextBeat = MaxInt then
  begin
    // #5091: S in the outro ends the song like a natural end; 1 s lets MicDelay-late notes score first
    if (LastBeat > 0) and (AudioPlayback.Position >= GetTimeFromBeat(LastBeat) + 1) then
      EndSong;
    Exit;
  end;
  NextNote := GetTimeFromBeat(NextBeat);
  // only worth it when it saves >= 2 s (the jump lands 5 s before the note)
  if NextNote - AudioPlayback.Position < SKIP_MIN_AHEAD then
    Exit;
  SeekTo(NextNote - 5);
  fCountInTarget := NextNote;
  fCountIn := true;
end;

procedure TScreenSingController.ClearLyricEngines();
var
  ReadingMode, StackMode: integer;
  Furigana, Double: boolean;
  RScale, ExtUp, ExtDown: real;
  Bar, BarDuet: TLongqReadStack;

  procedure ApplyStack(Engine: TLyricEngine; const LB: TThemeLyricBar; const L: TLongqReadStack; On: boolean);
  var
    SlotH: real;
  begin
    if not On then
    begin
      // stock geometry
      Engine.UpperLineY := LB.UpperY;
      Engine.UpperLineH := LB.UpperH;
      Engine.LowerLineY := LB.LowerY;
      Engine.LowerLineH := LB.LowerH;
      Engine.BaseLineH := LB.UpperH;
      Engine.ReadOffset := 0;
      Exit;
    end;
    // slot height so the engine's "font = 0.9 x slot, centred" puts the lyric cell at the stack position
    SlotH := L.LineSize / 0.9;
    Engine.BaseLineH := SlotH;
    Engine.UpperLineH := SlotH;
    Engine.LowerLineH := SlotH;
    Engine.UpperLineY := L.UpperTop - (SlotH - L.LineSize) / 2;
    Engine.LowerLineY := L.LowerTop - (SlotH - L.LineSize) / 2;
    Engine.ReadOffset := L.ReadTop - Engine.UpperLineY;
    if Engine.ReadOffset = 0 then
      Engine.ReadOffset := 0.001;
    Engine.ReadingScale := L.ReadScale;
  end;

begin
  Lyrics.Clear(CurrentSong.BPM);
  LyricsDuetP1.Clear(CurrentSong.BPM);
  LyricsDuetP2.Clear(CurrentSong.BPM);

  // longq: annotations only for songs with a matching .reading. CJK charts (operator 2026-11-11): the
  // romaji line is on unless the player picked the original script only for this song (song menu /
  // L), and it goes under the current line unless Reading line = Above. Kanji + furigana (ruby above)
  // stays an option, default Off.
  Furigana := CurrentSong.HasReading and CurrentSong.HasFurigana and (Ini.Furigana = 1);
  ReadingMode := 0;
  if CurrentSong.HasReading then
  begin
    if CurrentSong.ReadingChoice then
    begin
      if not CurrentSong.ReadingOff then
        ReadingMode := IfThen(Ini.ReadingLine = 1, 1, 2);
    end
    else
      ReadingMode := Ini.ReadingLine;
  end;
  if Furigana and (ReadingMode = 0) then
    Furigana := false;
  // furigana + Reading line Below = kana ruby above the kanji and romaji under the lyric
  Double := Furigana and (ReadingMode = 2);
  if Furigana and not Double then
    ReadingMode := 1;
  Lyrics.DoubleLine := Double;
  LyricsDuetP1.DoubleLine := Double;
  LyricsDuetP2.DoubleLine := Double;
  Lyrics.ReadingDim := Ini.ReadingDim = 1;
  LyricsDuetP1.ReadingDim := Ini.ReadingDim = 1;
  LyricsDuetP2.ReadingDim := Ini.ReadingDim = 1;
  Lyrics.ReadingMode := ReadingMode;
  Lyrics.FuriganaMode := Furigana;
  LyricsDuetP1.ReadingMode := ReadingMode;
  LyricsDuetP1.FuriganaMode := Furigana;
  LyricsDuetP2.ReadingMode := ReadingMode;
  LyricsDuetP2.FuriganaMode := Furigana;
  RScale := IReadingSizeVals[Ini.ReadingSize];
  Lyrics.ReadingScale := RScale;
  LyricsDuetP1.ReadingScale := RScale;
  LyricsDuetP2.ReadingScale := RScale;

  // operator 2026-11-11 ("USDX was designed to never override the lyrics overlay", "just less space
  // between line 1 and 2"): no more Reading space = Grow. Current line, its romaji and the next line
  // sit compact in the lyric box; the box grows only into the strip the note lanes of this player
  // count never use (ULongqReadingLayout, proven by longq/rltest). Note lanes stay stock.
  LongqNotesShift := 0;
  StackMode := IfThen(ReadingMode = 1, 1, 2);
  ExtUp := LongqMaxExtUp(Theme.Sing.StaticLyricsBar.Y, PlayersPlay);
  ExtDown := LongqMaxExtDownDuet(Theme.Sing.StaticLyricsBarDuet.Y + Theme.Sing.StaticLyricsBarDuet.H, PlayersPlay);
  if CurrentSong.isDuet and (PlayersPlay > 1) then
  begin
    // both duet bars get the same font sizes
    ExtUp := Min(ExtUp, ExtDown);
    ExtDown := ExtUp;
  end;
  Bar := LongqReadingStack(Theme.Sing.StaticLyricsBar.Y, Theme.Sing.StaticLyricsBar.H, Theme.LyricBar.UpperH,
    StackMode, RScale, ExtUp, false);
  BarDuet := LongqReadingStack(Theme.Sing.StaticLyricsBarDuet.Y, Theme.Sing.StaticLyricsBarDuet.H,
    Theme.LyricBarDuetP1.UpperH, StackMode, RScale, ExtDown, true);
  ApplyStack(Lyrics, Theme.LyricBar, Bar, ReadingMode <> 0);
  ApplyStack(LyricsDuetP2, Theme.LyricBarDuetP2, Bar, ReadingMode <> 0);
  ApplyStack(LyricsDuetP1, Theme.LyricBarDuetP1, BarDuet, ReadingMode <> 0);
  with Statics[screenSingViewRef.StaticLyricsBar].Texture do
    if ReadingMode <> 0 then
    begin
      Y := Bar.BoxY;
      H := Bar.BoxH;
    end
    else
    begin
      Y := Theme.Sing.StaticLyricsBar.Y;
      H := Theme.Sing.StaticLyricsBar.H;
    end;
  with Statics[screenSingViewRef.StaticLyricsBarDuet].Texture do
    if ReadingMode <> 0 then
    begin
      Y := BarDuet.BoxY;
      H := BarDuet.BoxH;
    end
    else
    begin
      Y := Theme.Sing.StaticLyricsBarDuet.Y;
      H := Theme.Sing.StaticLyricsBarDuet.H;
    end;
  if ReadingMode <> 0 then
    Log.LogStatus(Format('reading stack: %dp mode %d box %.1f+%.1f font %.1f romaji %.1f gap %.1f L1->L2 %.1f',
      [PlayersPlay, StackMode, Bar.BoxY, Bar.BoxH, Bar.LineSize, Bar.ReadSize, Bar.Gap,
       Bar.LowerTop - Bar.UpperTop]), 'ClearLyricEngines');
end;

procedure TScreenSingController.CalculateStartTime;
var
  I, StartBeat: integer;
begin
  StartBeat := MaxInt;
  for I := Low(CurrentSong.Tracks) to High(CurrentSong.Tracks) do
    StartBeat := Min(StartBeat, CurrentSong.Tracks[I].Lines[0].Notes[0].StartBeat);
  fFirstNote := (CurrentSong.GAP / 1000) + ((StartBeat * 60) / CurrentSong.BPM);
  fCountInTarget := fFirstNote;
  if ((fFirstNote - CurrentSong.Start) < MINIMUM_START_TIME) then
    fStartTime := fFirstNote - MINIMUM_START_TIME
  else
    fStartTime := CurrentSong.Start;
end;

procedure TScreenSingController.ClearSettings;
begin
  Settings.Finish := False;
  Settings.OscilloscopeVisible := Boolean(Ini.Oscilloscope);
  Settings.LyricsVisible := True;
  AllNotesVisible(true);
  Settings.ScoresVisible := True;
  Settings.AvatarsVisible := True;
  Settings.TimeBarVisible := True;
  Settings.InputVisible := True;
  Settings.PlayerEnabled := high(Integer);
  Settings.SoundEnabled := True;
end;

procedure TScreenSingController.AllNotesVisible(visible: boolean);
var
  I: integer;
begin
  for I := 0 to High(ScreenSing.Settings.NotesVisible) do begin
    ScreenSing.Settings.NotesVisible[I] := visible;
  end;
end;

{ applies changes of settings record }
procedure TScreenSingController.ApplySettings;
begin
  //
end;

procedure TScreenSingController.EndSong;
begin
  Settings.Finish := True;
end;

{ longq (operator 2026-12-10): export the song clock (seconds, same clock the lyrics use) to
  ~/Music/LiveVocal/karaokefx.pos about every 250 ms so Karaoke FX can follow key changes inside a song.
  Runs in Draw only (never in the audio callback). Atomic: write tmp, rename. Removed on leaving the sing screen. }
var
  KfxPosNext: cardinal = 0;

procedure KfxPosWrite;
var
  Path, Tmp: string;
  T: Text;
begin
  if SDL_GetTicks < KfxPosNext then Exit;
  KfxPosNext := SDL_GetTicks + 250;
  Path := GetEnvironmentVariable('HOME') + '/Music/LiveVocal/karaokefx.pos';
  Tmp := Path + '.tmp';
  try
    AssignFile(T, Tmp);
    Rewrite(T);
    WriteLn(T, FormatFloat('0.000', LyricsState.GetCurrentTime()));
    CloseFile(T);
    RenameFile(Tmp, Path);
  except
    // Karaoke FX is optional; never disturb the game
  end;
end;

procedure KfxPosRemove;
begin
  KfxPosNext := 0;
  DeleteFile(GetEnvironmentVariable('HOME') + '/Music/LiveVocal/karaokefx.pos');
end;

procedure TScreenSingController.OnHide;
begin
  KfxPosRemove; // longq (operator 2026-12-10)
  LongqTransposeSemis := 0; // menus and previews play in the original key
  // close video files
  fVideoClip := nil;
  fCurrentVideo := nil;

  // background texture
  FreeAndNil(Tex_Background);
  if fShowWebcam then
        begin
          Webcam.Release;
          fShowWebCam:=false;
        end;
  Background.OnFinish;
  Display.SetCursor(cshIgnoreSingScreen);
end;

function TScreenSingController.Draw: boolean;
var
  V1:     boolean;
  V1TwoP: boolean;   // position of score box in two player mode
  V1ThreeP: boolean; // position of score box in three player mode
  V2R:    boolean;
  V2M:    boolean;
  V3R:    boolean;
  VDuet1ThreeP: boolean;
  VDuet2M:    boolean;
  VDuet3R:    boolean;
  V1FourP: boolean;
  V2FourP: boolean;
  V3FourP: boolean;
  V4FourP: boolean;
  V1SixP: boolean;
  V2SixP: boolean;
  V3SixP: boolean;
  V4SixP: boolean;
  V5SixP: boolean;
  V6SixP: boolean;
  V1DuetFourP: boolean;
  V2DuetFourP: boolean;
  V3DuetFourP: boolean;
  V4DuetFourP: boolean;
  V1DuetSixP: boolean;
  V2DuetSixP: boolean;
  V3DuetSixP: boolean;
  V4DuetSixP: boolean;
  V5DuetSixP: boolean;
  V6DuetSixP: boolean;
begin
  V1     := false;
  V1TwoP := false;
  V1ThreeP := false;
  V2R    := false;
  V2M    := false;
  V3R    := false;

  VDuet1ThreeP := false;
  VDuet2M := false;
  VDuet3R := false;

  V1FourP := false;
  V2FourP := false;
  V3FourP := false;
  V4FourP := false;

  V1SixP := false;
  V2SixP := false;
  V3SixP := false;
  V4SixP := false;
  V5SixP := false;
  V6SixP := false;

  V1DuetFourP := false;
  V2DuetFourP := false;
  V3DuetFourP := false;
  V4DuetFourP := false;

  V1DuetSixP := false;
  V2DuetSixP := false;
  V3DuetSixP := false;
  V4DuetSixP := false;
  V5DuetSixP := false;
  V6DuetSixP := false;

  case PlayersPlay of
    1:
    begin
      V1     := true;
    end;
    2:
    begin
      V1TwoP := true;
      V2R    := true;
    end;
    3:
    begin
      if (CurrentSong.isDuet) then
      begin
        VDuet1ThreeP := true;
        VDuet2M := true;
        VDuet3R := true;
      end
      else
      begin
        V1ThreeP := true;
        V2M    := true;
        V3R    := true;
      end;
    end;
    4:
    begin // double screen
      if (Screens = 2) then
      begin
        V1TwoP := true;
        V2R    := true;
      end
      else
      begin
        if (CurrentSong.isDuet) then
        begin
          V1DuetFourP := true;
          V2DuetFourP := true;
          V3DuetFourP := true;
          V4DuetFourP := true;
        end
        else
        begin
          V1FourP := true;
          V2FourP := true;
          V3FourP := true;
          V4FourP := true;
        end;
      end;
    end;
    6:
    begin // double screen
      if (Screens = 2) then
      begin
        if (CurrentSong.isDuet) then
        begin
          VDuet1ThreeP := true;
          VDuet2M := true;
          VDuet3R := true;
        end
        else
        begin
          V1ThreeP := true;
          V2M    := true;
          V3R    := true;
        end;
      end
      else
      begin
       if (CurrentSong.isDuet) then
        begin
          V1DuetSixP := true;
          V2DuetSixP := true;
          V3DuetSixP := true;
          V4DuetSixP := true;
          V5DuetSixP := true;
          V6DuetSixP := true;
        end
        else
        begin
          V1SixP := true;
          V2SixP := true;
          V3SixP := true;
          V4SixP := true;
          V5SixP := true;
          V6SixP := true;
        end;
      end;
    end;
  end;

  Text[screenSingViewRef.TextP1].Visible           := V1 and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP1TwoP].Visible       := V1TwoP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP2R].Visible          := V2R and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP1ThreeP].Visible     := V1ThreeP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP2M].Visible          := V2M and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP3R].Visible          := V3R and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextDuetP1ThreeP].Visible := VDuet1ThreeP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextDuetP2M].Visible      := VDuet2M and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextDuetP3R].Visible      := VDuet3R and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP1FourP].Visible      := V1FourP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP2FourP].Visible      := V2FourP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP3FourP].Visible      := V3FourP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP4FourP].Visible      := V4FourP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP1SixP].Visible       := V1SixP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP2SixP].Visible       := V2SixP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP3SixP].Visible       := V3SixP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP4SixP].Visible       := V4SixP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP5SixP].Visible       := V5SixP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP6SixP].Visible       := V6SixP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP1DuetFourP].Visible  := V1DuetFourP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP2DuetFourP].Visible  := V2DuetFourP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP3DuetFourP].Visible  := V3DuetFourP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP4DuetFourP].Visible  := V4DuetFourP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP1DuetSixP].Visible   := V1DuetSixP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP2DuetSixP].Visible   := V2DuetSixP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP3DuetSixP].Visible   := V3DuetSixP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP4DuetSixP].Visible   := V4DuetSixP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP5DuetSixP].Visible   := V5DuetSixP and ScreenSing.Settings.AvatarsVisible;
  Text[screenSingViewRef.TextP6DuetSixP].Visible   := V6DuetSixP and ScreenSing.Settings.AvatarsVisible;

  Result := screenSingViewRef.Draw();
  KfxPosWrite; // longq (operator 2026-12-10)
  AutotestOnSingFrame; // longq
end;

function TScreenSingController.FinishedMusic: boolean;
begin
  Result := AudioPlayback.Finished;
end;

procedure TScreenSingController.Finish;
var
  I, J:     integer;
  len, num: integer;

begin
  Log.LogStatus('TScreenSingController.Finish', 'TScreenSingController.Finish');
  AudioInput.CaptureStop;
  AudioPlayback.Stop;
  AudioPlayback.SetSyncSource(nil);

  if (ScreenSong.Mode = smNormal) and SungToEnd then
  begin
    SaveLocalScores;

    if (Length(DllMan.Websites) > 0) then
    begin
      AutoSendScore;
      AutoSaveScore;
    end;
  end;

  LyricsState.Stop();
  LyricsState.SetSyncSource(nil);
  KfxPosRemove; // longq (operator 2026-12-10)

  // kill all stars and effects
  GoldenRec.KillAll;

  if (Ini.SavePlayback = 1) then
  begin
    Log.BenchmarkStart(0);
    Log.LogVoice(0);
    if (PlayersPlay > 1) then
      Log.LogVoice(1);
    if (PlayersPlay > 2) then
      Log.LogVoice(2);
    Log.BenchmarkEnd(0);
    Log.LogBenchmark('Creating files', 0);
  end;

  SetFontItalic(false);

  if ScreenSong.Mode = smMedley then
  begin
    if not FadeOut then
    begin
      if Length(PlaylistMedley.Stats) = 0 then
        UpdateMedleyStats(false);

      for I := 0 to PlayersPlay - 1 do
        PlaylistMedley.Stats[Length(PlaylistMedley.Stats) - 1].Player[I] := Player[I];

      Inc(PlaylistMedley.CurrentMedleySong);
      if PlaylistMedley.CurrentMedleySong <= PlaylistMedley.NumMedleySongs then
      begin
        LoadNextSong;
      end
      else
      begin
        //build sums
        len := Length(PlaylistMedley.Stats);
        num := PlaylistMedley.NumPlayer;

        SetLength(PlaylistMedley.Stats, len + 1);
        SetLength(PlaylistMedley.Stats[len].Player, num);
        for I := 0 to num - 1 do
        begin
          PlaylistMedley.Stats[len].Player[I].Name := PlaylistMedley.Stats[0].Player[I].Name;
          PlaylistMedley.Stats[len].Player[I].Level := PlaylistMedley.Stats[0].Player[I].Level;
          PlaylistMedley.Stats[len].Player[I].TeamID := PlaylistMedley.Stats[0].Player[I].TeamID;
          PlaylistMedley.Stats[len].Player[I].PlayerID := PlaylistMedley.Stats[0].Player[I].PlayerID;
          PlaylistMedley.Stats[len].Player[I].HighNote := -1;
          PlaylistMedley.Stats[len].Player[I].LengthNote := 0;
          SetLength(PlaylistMedley.Stats[len].Player[I].Note, 0);
          PlaylistMedley.Stats[len].Player[I].ResetScores;
        end;

        for J := 0 to len - 1 do
        begin
          for I := 0 to num - 1 do
          begin
            PlaylistMedley.Stats[len].Player[I].Score :=
              PlaylistMedley.Stats[len].Player[I].Score +
              PlaylistMedley.Stats[J].Player[I].Score;

            PlaylistMedley.Stats[len].Player[I].ScoreLine :=
              PlaylistMedley.Stats[len].Player[I].ScoreLine +
              PlaylistMedley.Stats[J].Player[I].ScoreLine;

            PlaylistMedley.Stats[len].Player[I].ScoreGolden :=
              PlaylistMedley.Stats[len].Player[I].ScoreGolden +
              PlaylistMedley.Stats[J].Player[I].ScoreGolden;
          end; //of for I
        end; //of for J

        //build mean on sum
        for I := 0 to num - 1 do
        begin
          PlaylistMedley.Stats[len].Player[I].Score := round(
            PlaylistMedley.Stats[len].Player[I].Score / len);

          PlaylistMedley.Stats[len].Player[I].ScoreLine := round(
            PlaylistMedley.Stats[len].Player[I].ScoreLine / len);

          PlaylistMedley.Stats[len].Player[I].ScoreGolden := round(
            PlaylistMedley.Stats[len].Player[I].ScoreGolden / len);
        end;

        Party.CallAfterSing;
        FadeOut:=true;
      end;
    end;
  end
  else
  begin
    SetLength(PlaylistMedley.Stats, 1);
    SetLength(PlaylistMedley.Stats[0].Player, PlayersPlay);
    for I := 0 to PlayersPlay - 1 do
      PlaylistMedley.Stats[0].Player[I] := Player[I];

    PlaylistMedley.Stats[0].SongArtist := CurrentSong.Artist;
    PlaylistMedley.Stats[0].SongTitle := CurrentSong.Title;

    if not FadeOut then
      Party.CallAfterSing;

    FadeOut := true;
  end;

end;

procedure TScreenSingController.OnSentenceEnd(Track: integer; SentenceIndex: cardinal); //ToDo: split and redo
var
  PlayerIndex: byte;
  CurrentPlayer: PPLayer;
  CurrentScore: real;
  Line:      PLine;
  LinePerfection: real;  // perfection of singing performance on the current line
  Rating:    integer;
  LineScore: real;
  LineBonus: real;
  MaxSongScore: integer; // max. points for the song (without line bonus)
  MaxLineScore: real;    // max. points for the current line
const
  // TODO: move this to a better place
  MAX_LINE_RATING = 8;        // max. rating for singing performance
begin
  Line := @CurrentSong.Tracks[Track].Lines[SentenceIndex];

  // check for empty sentence
  if Line.ScoreValue <= 0 then
    Exit;

  // longq seek: lines jumped over (fully or partly) give no line bonus
  if (Track <= 1) and (integer(SentenceIndex) < Length(SeekLineSkipped[Track])) and
     SeekLineSkipped[Track][SentenceIndex] then
    Exit;

  // set max song score
  MaxSongScore := LongqNotesPool(Track); // longq: golden pool aware (stock 9000)

  // Note: ScoreValue is the sum of all note values of the song
  // longq: with the golden pool, line perfection counts normal notes only (a missed bonus costs its own points)
  MaxLineScore := MaxSongScore * (LongqLineBonusValue(Track, SentenceIndex) / SeekScoreValue(Track));

  for PlayerIndex := 0 to High(Player) do
  begin
    if (not CurrentSong.isDuet) or (PlayerIndex mod 2 = Track) or (PlayersPlay = 1)then
    begin
      CurrentPlayer := @Player[PlayerIndex];
      CurrentScore  := LongqLineBase(PlayerIndex, Track, CurrentPlayer.Score, CurrentPlayer.ScoreGolden);

      // line bonus

      // points for this line
      LineScore := CurrentScore - CurrentPlayer.ScoreLast;

      // check for lines with low points
      if MaxLineScore <= 2 then
        LinePerfection := 1
      else
        // determine LinePerfection
        // Note: the "+2" extra points are a little bonus so the player does not
        // have to be that perfect to reach the bonus steps.
        LinePerfection := LineScore / (MaxLineScore - 2);

      // clamp LinePerfection to range [0..1]
      if LinePerfection < 0 then
        LinePerfection := 0
      else if LinePerfection > 1 then
        LinePerfection := 1;

      // line-bonus points (same for each line, no matter how long the line is)
      LineBonus := MAX_SONG_LINE_BONUS / Max(1, Length(CurrentSong.Tracks[Track].Lines) -
        NumEmptySentences[Track] - SeekSkippedLines[Track]);
      // apply line-bonus
      CurrentPlayer.ScoreLine :=
        CurrentPlayer.ScoreLine + LineBonus * LinePerfection;

      // spawn rating pop-up
      Rating := Round(LinePerfection * MAX_LINE_RATING);
      Scores.SpawnPopUp(PlayerIndex, Rating, CurrentPlayer.ScoreTotalInt);

      // PerfectLineTwinkle (effect), part 1
      if Ini.EffectSing = 1 then
        CurrentPlayer.LastSentencePerfect := (LinePerfection >= 1);

      // refresh last score
      CurrentPlayer.ScoreLast := CurrentScore;
    end;
  end;

  // PerfectLineTwinkle (effect), part 2
  if Ini.EffectSing = 1 then
  begin
    GoldenRec.SpawnPerfectLineTwinkle;

    for PlayerIndex := 0 to High(Player) do
    begin
      CurrentPlayer := @Player[PlayerIndex];
      CurrentPlayer.LastSentencePerfect := false;
    end;
  end;

  // longq: this line's last notes + bonus land up to MicDelay after the next line started; fold them into that
  // line's snapshot so a rewind to it keeps them
  if (Length(SeekSnaps) > 0) and (Integer(SentenceIndex) < CurrentSong.Tracks[Track].High)
    and (SeekSnaps[High(SeekSnaps)].Beat = CurrentSong.Tracks[Track].Lines[SentenceIndex + 1].StartBeat) then
    with SeekSnaps[High(SeekSnaps)] do
      for PlayerIndex := 0 to High(Player) do
        if PlayerIndex <= High(Score) then
        begin
          Score[PlayerIndex] := Player[PlayerIndex].Score; ScoreLine[PlayerIndex] := Player[PlayerIndex].ScoreLine;
          ScoreGolden[PlayerIndex] := Player[PlayerIndex].ScoreGolden; ScoreLast[PlayerIndex] := Player[PlayerIndex].ScoreLast;
        end;
  if (Length(SeekSnaps) > 0) and (Integer(SentenceIndex) < CurrentSong.Tracks[Track].High)
    and (SeekSnaps[High(SeekSnaps)].Beat = CurrentSong.Tracks[Track].Lines[SentenceIndex + 1].StartBeat) then
    SeekSnaps[High(SeekSnaps)].Gold := LongqGoldenSave;
end;

 // Called on sentence change
 // SentenceIndex: index of the new active sentence
procedure TScreenSingController.OnSentenceChange(Track: integer; SentenceIndex: cardinal);  //ToDo: split and redo
var
  tmp_Lyric: TLyricEngine;
begin
  // goldenstarstwinkle
  GoldenRec.SentenceChange(Track);
  if (CurrentSong <> nil) and (Integer(SentenceIndex) <= CurrentSong.Tracks[Track].High) then
    SeekSnapshot(CurrentSong.Tracks[Track].Lines[SentenceIndex].StartBeat); // longq: rewind keeps earlier points

  if (CurrentSong.isDuet) and (PlayersPlay <> 1) then
  begin
    if (Track = 1) then
      tmp_Lyric := LyricsDuetP2
    else
      tmp_Lyric := LyricsDuetP1;
  end
  else
    tmp_Lyric := Lyrics;

  // fill lyrics queue and set upper line to the current sentence
  while (tmp_Lyric.GetUpperLineIndex() < SentenceIndex) or
    (not tmp_Lyric.IsQueueFull) do
  begin
    // add the next line to the queue or a dummy if no more lines are available
    if (tmp_Lyric.LineCounter <= High(CurrentSong.Tracks[Track].Lines)) then
    begin
      tmp_Lyric.AddLine(@CurrentSong.Tracks[Track].Lines[tmp_Lyric.LineCounter]);
    end
    else
      tmp_Lyric.AddLine(nil);
  end;

end;

function TLyricsSyncSource.GetClock(): real;
begin
  Result := LyricsState.GetCurrentTime();
end;

function TMusicSyncSource.GetClock(): real;
begin
  Result := AudioPlayback.Position;
end;

procedure TScreenSingController.UpdateMedleyStats(medley_end: boolean);   //TODO: view or controller? unsure
var
  len, num, I : integer;

begin
  len := Length(PlaylistMedley.Stats);
  num := PlaylistMedley.NumPlayer;

  if (PlaylistMedley.CurrentMedleySong > len) and
    (PlaylistMedley.CurrentMedleySong <= PlaylistMedley.NumMedleySongs) then
  begin
    inc(len);
    SetLength(PlaylistMedley.Stats, len);
    SetLength(PlaylistMedley.Stats[len - 1].Player, num);
    PlaylistMedley.Stats[len-1].SongArtist := CurrentSong.Artist;
    PlaylistMedley.Stats[len-1].SongTitle := CurrentSong.Title;
  end;

  if PlaylistMedley.CurrentMedleySong <= PlaylistMedley.NumMedleySongs then
    for I := 0 to num - 1 do
      PlaylistMedley.Stats[len - 1].Player[I] := Player[I];

  if medley_end and not PlaylistMedley.ApplausePlayed and
    (PlaylistMedley.CurrentMedleySong<=PlaylistMedley.NumMedleySongs) then
  begin
    PlaylistMedley.ApplausePlayed:=true;

    AudioPlayback.Fade(CurrentSong.Medley.FadeOut_time, 0.1);
    AudioPlayback.PlaySound(SoundLib.Applause);
  end;
end;


procedure TScreenSingController.SaveLocalScores;
var
  I: integer;
  Sung: boolean;
  Score: integer;
begin
  Sung := false;

  if ScreenSing.SungToEnd and (not CurrentSong.isDuet or (Ini.DuetScores = 1)) then
  begin
    for I := 0 to PlayersPlay - 1 do
    begin
      Score := Round(Player[I].ScoreTotalInt);
      if Score > 0 then
      begin
        DataBase.AddScore(CurrentSong, Player[I].Level, Length(CurrentSong.Tracks), 1 shl Player[I].Track, Player[I].Name, Score);
        Sung := true;
      end;
    end;
  end;

  if Sung then
    DataBase.WriteScore(CurrentSong);
end;

procedure TScreenSingController.AutoSendScore;
var
  SendInfo: TSendInfo;
  SendStatus: byte;
  Send: boolean;
  TotalScore: integer;
  PlayerIndex, IndexWeb, IndexUser: integer;
begin
  if CurrentSong.isDuet then
    Exit;

  for PlayerIndex := 1 to PlayersPlay do
  begin
    for IndexWeb := 0 to High(DataBase.NetworkUser) do
    begin
      for IndexUser := 0 to High(DataBase.NetworkUser[IndexWeb].Userlist) do
      begin
        Send := false;
        TotalScore := player[PlayerIndex - 1].ScoreTotalInt;

        case (player[PlayerIndex - 1].Level) of
          0: if (TotalScore >= DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoScoreEasy)
              and (DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoMode = 1)
              and (DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoPlayer = PlayerIndex - 1) then
                Send := true;

          1: if (TotalScore >= DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoScoreMedium)
              and (DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoMode = 1)
              and (DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoPlayer = PlayerIndex - 1) then
                Send := true;

          2: if (TotalScore >= DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoScoreHard)
              and (DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoMode = 1)
              and (DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoPlayer = PlayerIndex - 1) then
                Send := true;
        end;

        if (Send) then
        begin

          DllMan.LoadWebsite(IndexWeb);

          SendInfo.Username := DataBase.NetworkUser[IndexWeb].UserList[IndexUser].Username;
          SendInfo.Password := DataBase.NetworkUser[IndexWeb].UserList[IndexUser].Password;
          SendInfo.ScoreInt := player[PlayerIndex - 1].ScoreInt;
          SendInfo.ScoreLineInt := player[PlayerIndex - 1].ScoreLineInt;
          SendInfo.ScoreGoldenInt := player[PlayerIndex - 1].ScoreGoldenInt;
          SendInfo.MD5Song := Act_MD5Song;
          SendInfo.Level := player[PlayerIndex - 1].Level;

          SendStatus := DllMan.WebsiteSendScore(SendInfo);

          case SendStatus of
            0: ScreenPopupError.ShowPopup(Language.Translate('WEBSITE_NO_CONNECTION'));
            2: ScreenPopupError.ShowPopup(Language.Translate('WEBSITE_LOGIN_ERROR'));
            3: ScreenPopupInfo.ShowPopup(Language.Translate('WEBSITE_OK_SEND'));
            4: ScreenPopupError.ShowPopup(Language.Translate('WEBSITE_ERROR_SCORE'));
            5: ScreenPopupError.ShowPopup(Language.Translate('WEBSITE_ERROR_SCORE_DUPLICATED'));
            7: ScreenPopupError.ShowPopup(Language.Translate('WEBSITE_ERROR_SONG'));
          end;

       end;
      end;
    end;
  end;
end;

procedure TScreenSingController.AutoSaveScore;
var
  SendInfo: TSendInfo;
  ScoreFile: TextFile;
  EncryptText: string;
  WebName: UTF8String;
  Save: boolean;
  TotalScore: integer;
  PlayerIndex, IndexWeb, IndexUser: integer;
begin
  if CurrentSong.isDuet then
    Exit;

  for PlayerIndex := 1 to PlayersPlay do
  begin
    for IndexWeb := 0 to High(DataBase.NetworkUser) do
    begin
      for IndexUser := 0 to High(DataBase.NetworkUser[IndexWeb].Userlist) do
      begin
        Save := false;
        TotalScore := player[PlayerIndex - 1].ScoreTotalInt;

        case (player[PlayerIndex - 1].Level) of
          0: if (TotalScore >= DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoScoreEasy)
              and (DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoMode = 2)
              and (DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoPlayer = PlayerIndex - 1) then
                Save := true;

          1: if (TotalScore >= DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoScoreMedium)
              and (DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoMode = 2)
              and (DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoPlayer = PlayerIndex - 1) then
                Save := true;

          2: if (TotalScore >= DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoScoreHard)
              and (DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoMode = 2)
              and (DataBase.NetworkUser[IndexWeb].UserList[IndexUser].AutoPlayer = PlayerIndex - 1) then
                Save := true;
        end;

        if (Save) then
        begin

          DllMan.LoadWebsite(IndexWeb);

          SendInfo.Username := DataBase.NetworkUser[IndexWeb].UserList[IndexUser].Username;
          SendInfo.Password := DataBase.NetworkUser[IndexWeb].UserList[IndexUser].Password;
          SendInfo.ScoreInt := player[PlayerIndex - 1].ScoreInt;
          SendInfo.ScoreLineInt := player[PlayerIndex - 1].ScoreLineInt;
          SendInfo.ScoreGoldenInt := player[PlayerIndex - 1].ScoreGoldenInt;
          SendInfo.MD5Song := Act_MD5Song;
          SendInfo.Level := player[PlayerIndex - 1].Level;

          WebName := DataBase.NetworkUser[IndexWeb].Website;
          EncryptText := DllMan.WebsiteEncryptScore(SendInfo);

          AssignFile(ScoreFile, WebScoresPath.Append(WebName + '.usc').ToNative);

          if FileExists(WebScoresPath.Append(WebName + '.usc').ToNative) then
            Append(ScoreFile)
          else
            Rewrite(ScoreFile);

          WriteLn(ScoreFile, DatetoStr(Now) + '|' + TimetoStr(Now) + '|' + EncryptText);

          Flush(ScoreFile);
          Close(ScoreFile);

          ScreenPopupInfo.ShowPopup(Language.Translate('WEBSITE_SAVE_SCORE'));

       end;
      end;
    end;
  end;
end;

end.
