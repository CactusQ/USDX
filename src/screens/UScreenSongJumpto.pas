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
 * $URL: svn://basisbit@svn.code.sf.net/p/ultrastardx/svn/trunk/src/screens/UScreenSongJumpto.pas $
 * $Id: UScreenSongJumpto.pas 2199 2010-03-14 20:56:20Z brunzelchen $
 *}

unit UScreenSongJumpto;

interface

{$IFDEF FPC}
  {$MODE Delphi}
{$ENDIF}

{$I switches.inc}

uses
  UDisplay,
  UFiles,
  UMenu,
  UMusic,
  USongs,
  UThemes,
  ULongqOnDemand,
  ULongqTagMatch,
  sdl2,
  SysUtils;

type
  TScreenSongJumpto = class(TMenu)
    private
      //For ChangeMusic
      fLastPlayed: integer;
      fVisible: boolean;
      fSelectType: TSongFilter;
      fVisSongs: integer;
      fTagRow: array[0..13] of integer;
      fTagNames: TLqTagArray;
      fTagCounts: TLqCountArray;
      fFilterChips: TLqTagArray;
      fTagSel: integer;
      // longq on-demand songs (operator 2026-11-29): panel rows have a kind; the download list is a submenu
      fRowKind: array of integer;     // RK_*
      fRowIdx: array of integer;      // chip index / suggestion index
      fRowText, fRowStat: array of UTF8String;
      fRowId: array of UTF8String;    // request id of a RK_REQ row (retry / dismiss / jump), else ''
      fRowPct: array of integer;      // progress bar of a request row, -1 none
      fHadTop: boolean;
      fSubMenu: boolean;
      fSugs: TLqOdSugs;
      fSugKey, fWantKey: UTF8String;  // key of the suggestions held / of the query that wants some
      fSugState: integer;             // 0 none, 1 searching, 2 have list, 3 failed
      fSugSpawnAt: cardinal;
      fLastTyped, fNextPoll: cardinal;

      procedure SetTextFound(Count: Cardinal);
      // longq tag list under the search box (operator 2026-11-15 "when I search show those available tags
      // to filter against ... as a list"): rows for the word being typed, Up/Down pick, Enter applies
      procedure Refilter;
      procedure UpdateTagRows;
      procedure ApplyTag(Index: integer);
      procedure BuildRows;
      procedure BuildSubRows;
      procedure OpenSub;
      procedure CloseSub;
      procedure PollSuggest;
      procedure EnterRow;
      // downloads list actions (operator 2026-12-11): Enter on a ready row jumps to the song, on a failed row retries;
      // R retries, X / Delete / Backspace removes a finished row
      procedure RetrySelected;
      procedure DismissSelected;
      procedure JumpToSong(const R: TLqOdReq);
      function SelectedReq(out R: TLqOdReq): boolean;
      function SelectableRow(I: integer): boolean;
      procedure MoveSel(Dir: integer);
      function DownloadWanted: UTF8String;

      //Visible //Whether the Menu should be Drawn
      //Whether the Menu should be Drawn
      procedure SetVisible(Value: boolean);
    public
      constructor Create; override;

      function ParseInput(PressedKey: cardinal; CharCode: UCS4Char; PressedDown: boolean): boolean; override;
      procedure OnShow; override;
      function Draw: boolean; override;
      // re-apply the typed search after the song list changed (a download finished)
      procedure LongqRefilter;

      property Visible: boolean read fVisible write SetVisible;
  end;

const
  ID='ID_016';   //for help system
  RK_CHIP     = 0;
  RK_DOWNLOAD = 1;   // top row: opens the download submenu
  RK_REQUESTS = 2;   // opens the submenu with only the requests
  RK_SONG     = 3;   // a downloadable song: Enter requests it
  RK_HEAD     = 4;   // section header, not selectable
  RK_REQ      = 5;   // a request with its progress, not selectable
  RK_NOTE     = 6;   // plain info row, not selectable

implementation

uses
  UGraphic,
  UHelp,
  UIni,
  ULanguage,
  ULog,
  UMain,
  UParty,
  URenderer,
  UScreenSong,
  ULongqOdGame,
  UText,
  UUnicodeUtils;

function TScreenSongJumpto.ParseInput(PressedKey: cardinal; CharCode: UCS4Char; PressedDown: boolean): boolean;
begin
  Result := true;
  if (PressedDown) then
  begin // Key Down
    // check normal keys
    if (IsAlphaNumericChar(CharCode) or
        IsPunctuationChar(CharCode)) then
    begin
      if (Interaction = 0) and (not fSubMenu) then
      begin
        Button[0].Text[0].ColR := Theme.SongJumpto.ButtonSearchText.ColR;
        Button[0].Text[0].ColG := Theme.SongJumpto.ButtonSearchText.ColG;
        Button[0].Text[0].ColB := Theme.SongJumpto.ButtonSearchText.ColB;

        Button[0].Text[0].Text := Button[0].Text[0].Text + UCS4ToUTF8String(CharCode);
        Refilter;
        ScreenSong.NextRandomSearchIdx := CatSongs.VisibleSongs;
      end;
    end;

    // check special keys
    case PressedKey of
      SDLK_r:
        RetrySelected;
      SDLK_x,
      SDLK_DELETE:
        DismissSelected;

      SDLK_BACKSPACE:
        begin
          if fSubMenu then
            DismissSelected;
          if (Interaction = 0) and (not fSubMenu) and (Length(Button[0].Text[0].Text) > 0) then
          begin
            Button[0].Text[0].DeleteLastLetter();
            Refilter;
            ScreenSong.NextRandomSearchIdx := CatSongs.VisibleSongs;
          end;
        end;

      SDLK_TAB:
        begin
          ScreenPopupHelp.ShowPopup();
        end;

      SDLK_RETURN,
      SDLK_ESCAPE:
        begin
          if fSubMenu then
          begin
            if PressedKey = SDLK_RETURN then
              EnterRow
            else
              CloseSub;
            Exit;
          end;
          if (PressedKey = SDLK_RETURN) and (fTagSel >= 0) and (fTagSel < Length(fRowKind)) then
          begin
            EnterRow; // longq: a tag becomes a filter chip (search stays open), a download row opens its list
            Exit;
          end;
          SetLength(fTagNames, 0);
          SetLength(fRowKind, 0);
          fTagSel := -1;
          Visible := false;
          AudioPlayback.PlaySound(SoundLib.Back);
          if (fVisSongs = 0) and (Length(Button[0].Text[0].Text) > 0) then
          begin
            //ScreenSong.UnLoadDetailedCover;
            Button[0].Text[0].Text := '';
            CatSongs.SetFilter('', fltAll);
            ScreenSong.NextRandomSearchIdx := CatSongs.VisibleSongs;
            SetTextFound(0);
          end;
        end;

      SDLK_DOWN:
        begin
          MoveSel(1);
          {SelectNext;
          Button[0].Text[0].Selected := (Interaction = 0);}
        end;

      SDLK_UP:
        begin
          MoveSel(-1);
          {SelectPrev;
          Button[0].Text[0].Selected := (Interaction = 0); }
        end;

      SDLK_RIGHT:
        begin
          if fSubMenu then
            Exit;
          if (fTagSel >= 0) and (fTagSel < Length(fRowKind)) and (fRowKind[fTagSel] in [RK_DOWNLOAD, RK_REQUESTS]) then
          begin
            EnterRow;
            Exit;
          end;
          Interaction := 1;
          InteractInc;
          if (Length(Button[0].Text[0].Text) > 0) then
          begin
            SetTextFound(CatSongs.SetFilter(Button[0].Text[0].Text, fSelectType));
            ScreenSong.NextRandomSearchIdx := CatSongs.VisibleSongs;
          end;
          Interaction := 0;
        end;
      SDLK_LEFT:
        begin
          if fSubMenu then
          begin
            CloseSub;
            Exit;
          end;
          Interaction := 1;
          InteractDec;
          if (Length(Button[0].Text[0].Text) > 0) then
          begin
            SetTextFound(CatSongs.SetFilter(Button[0].Text[0].Text, fSelectType));
            ScreenSong.NextRandomSearchIdx := CatSongs.VisibleSongs;
          end;
          Interaction := 0;
        end;
    end;
  end;
end;

constructor TScreenSongJumpto.Create;
var
  ButtonID: integer;
begin
  inherited Create;

  AddText(Theme.SongJumpto.TextFound);

  LoadFromTheme(Theme.SongJumpto);

  ButtonID := AddButton(Theme.SongJumpto.ButtonSearchText);

  if (Length(Button[0].Text) = 0) then
    AddButtonText(14, 20, '');

  Button[ButtonID].Text[0].Writable := true;

  fSelectType := fltAll;
  AddSelectSlide(Theme.SongJumpto.SelectSlideType, PInteger(@fSelectType)^, Theme.SongJumpto.IType);

  Interaction := 0;
  fLastPlayed  := 0;

  for ButtonID := 0 to High(fTagRow) do
  begin
    fTagRow[ButtonID] := AddText(Theme.SongJumpto.ButtonSearchText.X + 6, Theme.SongJumpto.TextFound.Y + 40 + 24 * ButtonID,
      0, 0, 20, 1, 1, 1, '');
    Text[fTagRow[ButtonID]].Visible := false;
  end;
  fTagSel := -1;
  fVisSongs := 0;
end;

procedure TScreenSongJumpto.Refilter;
begin
  SetTextFound(CatSongs.SetFilter(Button[0].Text[0].Text, fSelectType));
  fLastTyped := SDL_GetTicks;
  UpdateTagRows;
end;

procedure TScreenSongJumpto.LongqRefilter;
begin
  if Length(Button[0].Text[0].Text) > 0 then
  begin
    fVisSongs := CatSongs.SetFilter(Button[0].Text[0].Text, fSelectType);
    Text[0].Text := Format(Theme.SongJumpto.SongsFound, [fVisSongs]);
  end;
end;

{ A blank search word offers the top genres. Type #Genre_ followed by a name to narrow the genre list. }
procedure TScreenSongJumpto.UpdateTagRows;
var
  Q: UTF8String;
  I, K, NHits, NKnown, NPop: integer;
  GNames: TLqTagArray;
  GCounts: TLqCountArray;
begin
  Q := Button[0].Text[0].Text;
  Q := Copy(Q, LastDelimiter(' ', Q) + 1, Length(Q));
  SetLength(fTagNames, 0);
  SetLength(fTagCounts, 0);
  SetLength(fFilterChips, 0);
  if Q = '' then
  begin
    // longq (operator 2026-11-29 17:10, newest): empty box shows popularity FIRST ("Biggest hits" 80+, "Well-known"
    // 60+, friendly names only), then the 10 biggest genres with their counts, 10th row "All genres" when there
    // are more. Supersedes "popularity chips hidden" (15:58).
    NHits := 0;
    NKnown := 0;
    for I := 0 to High(CatSongs.Song) do
      if not CatSongs.Song[I].Main then
      begin
        if CatSongs.Song[I].LongqPop >= 80 then Inc(NHits);
        if CatSongs.Song[I].LongqPop >= 60 then Inc(NKnown);
      end;
    CatSongs.LongqTagSuggest('', MaxInt, GNames, GCounts, true);
    if Length(GNames) > 10 then
    begin
      SetLength(GNames, 10);
      SetLength(GCounts, 9);
      GNames[9] := 'All genres...';
    end;
    NPop := 0;
    if NHits > 0 then Inc(NPop);
    if NKnown > NHits then Inc(NPop);
    SetLength(fTagNames, NPop + Length(GNames));
    SetLength(fTagCounts, NPop + Length(GCounts));
    SetLength(fFilterChips, NPop + Length(GNames));
    K := 0;
    if NHits > 0 then
    begin
      fTagNames[K] := 'Biggest hits'; fTagCounts[K] := NHits; fFilterChips[K] := '#Popularity_Hits'; Inc(K);
    end;
    if NKnown > NHits then
    begin
      fTagNames[K] := 'Well-known'; fTagCounts[K] := NKnown; fFilterChips[K] := '#Popularity_Popular'; Inc(K);
    end;
    for I := 0 to High(GNames) do
    begin
      fTagNames[K + I] := GNames[I];
      if I < Length(GCounts) then
      begin
        fTagCounts[K + I] := GCounts[I];
        fFilterChips[K + I] := LqTagChip('Genre_' + GNames[I]);
      end
      else
        fFilterChips[K + I] := '#Genre_';
    end;
    SetLength(fTagCounts, Length(fTagNames) - 1 + Ord(Length(GNames) = Length(GCounts)));
  end
  else if Pos('#genre_', LowerCase(Q)) = 1 then
  begin
    CatSongs.LongqTagSuggest(Copy(Q, 8, MaxInt), MaxInt, fTagNames, fTagCounts, true);
    SetLength(fFilterChips, Length(fTagNames));
    for I := 0 to High(fTagNames) do
      fFilterChips[I] := LqTagChip('Genre_' + fTagNames[I]);
  end
  else
  begin
    if Q[1] = '#' then
      Delete(Q, 1, 1);
    if LqTagNorm(Q) <> '' then
      CatSongs.LongqTagSuggest(Q, 6, fTagNames, fTagCounts);
    SetLength(fFilterChips, Length(fTagNames));
    for I := 0 to High(fTagNames) do
      fFilterChips[I] := LqTagChip(fTagNames[I]);
  end;
  for I := 0 to High(fTagCounts) do
    fTagNames[I] := fTagNames[I] + '   ' + IntToStr(fTagCounts[I]);
  fWantKey := LqOdQueryKey(DownloadWanted);
  BuildRows;
end;

{ the text of the search box without chips: what a download search would be about; '' = none wanted }
function TScreenSongJumpto.DownloadWanted: UTF8String;
var
  T, W: UTF8String;
  P: integer;
begin
  Result := '';
  T := Button[0].Text[0].Text + ' ';
  while T <> '' do
  begin
    P := Pos(' ', T);
    W := Copy(T, 1, P - 1);
    T := Copy(T, P + 1, MaxInt);
    if (W <> '') and (W[1] <> '#') then
      Result := Result + ' ' + W;
  end;
  Result := LqOdCleanQuery(Result);
  if (Length(Result) < 3) or (fVisSongs > 3) then
    Result := '';
end;

function TScreenSongJumpto.SelectableRow(I: integer): boolean;
begin
  Result := (I >= 0) and (I < Length(fRowKind)) and (fRowKind[I] in [RK_CHIP, RK_DOWNLOAD, RK_REQUESTS, RK_SONG, RK_REQ]);
end;

procedure TScreenSongJumpto.MoveSel(Dir: integer);
var
  I: integer;
begin
  I := fTagSel + Dir;
  while (I >= 0) and (I < Length(fRowKind)) and (not SelectableRow(I)) do
    I := I + Dir;
  if I < 0 then
  begin
    if not fSubMenu then
      fTagSel := -1;
    Exit;
  end;
  if I < Length(fRowKind) then
    fTagSel := I;
end;

procedure TScreenSongJumpto.BuildRows;
var
  I, N, Top, Active: integer;
  Q, Msg: UTF8String;
  Reqs: TLqOdReqs;

  procedure Add(Kind, Idx: integer; const Text: UTF8String);
  begin
    N := Length(fRowKind);
    SetLength(fRowKind, N + 1);
    SetLength(fRowIdx, N + 1);
    SetLength(fRowText, N + 1);
    SetLength(fRowStat, N + 1);
    SetLength(fRowPct, N + 1);
    SetLength(fRowId, N + 1);
    fRowId[N] := '';
    fRowKind[N] := Kind;
    fRowIdx[N] := Idx;
    fRowText[N] := Text;
    fRowStat[N] := '';
    fRowPct[N] := -1;
  end;

begin
  if fSubMenu then
  begin
    BuildSubRows;
    Exit;
  end;
  SetLength(fRowKind, 0);
  SetLength(fRowIdx, 0);
  SetLength(fRowText, 0);
  SetLength(fRowStat, 0);
  SetLength(fRowPct, 0);
  SetLength(fRowId, 0);
  Top := 0;
  Q := DownloadWanted;
  // download row on top (operator 16:47): only once a search for this text was started
  if (Q <> '') and (LqOdQueryKey(Q) = fWantKey) and (fSugState <> 0) and (fSugKey = fWantKey) then
  begin
    if (fSugState = 2) and (Length(fSugs) > 0) then
      Msg := 'Download: ' + IntToStr(Length(fSugs)) + ' songs for "' + Q + '"  >'
    else if fSugState = 2 then
      Msg := 'Download: no songs found for "' + Q + '"'
    else if fSugState = 3 then
      Msg := 'Download search is not available right now'
    else
      Msg := 'Looking for "' + Q + '" to download...';
    if (fSugState = 2) and (Length(fSugs) > 0) then
      Add(RK_DOWNLOAD, 0, Msg)
    else
      Add(RK_NOTE, 0, Msg);
    Top := 1;
  end;
  Reqs := LqOdGameRequests;
  Active := Length(Reqs);
  if (Q = '') and (Active > 0) then
  begin
    Add(RK_REQUESTS, 0, 'Downloads: ' + IntToStr(Active) + '  >');
    Top := Top + 1;
  end;
  for I := 0 to High(fTagNames) do
    Add(RK_CHIP, I, fTagNames[I]);
  if (Q <> '') and (Active > 0) then
    Add(RK_REQUESTS, 0, 'Downloads: ' + IntToStr(Active) + '  >');
  // keep the highlighted row on the same item when a row appears or disappears above it
  if (Top > 0) <> fHadTop then
  begin
    if fHadTop then
      Dec(fTagSel)
    else if fTagSel >= 0 then
      Inc(fTagSel);
    fHadTop := Top > 0;
  end;
  if fTagSel >= Length(fRowKind) then
    fTagSel := Length(fRowKind) - 1;
end;

procedure TScreenSongJumpto.BuildSubRows;
var
  G, I, N, J, CntA, CntT: integer;
  Reqs: TLqOdReqs;
  Lab, Head, Name, Key: UTF8String;
  First: boolean;
  Grp: char;

  procedure Add(Kind, Idx: integer; const Text, Stat: UTF8String; Pct: integer);
  begin
    N := Length(fRowKind);
    SetLength(fRowKind, N + 1);
    SetLength(fRowIdx, N + 1);
    SetLength(fRowText, N + 1);
    SetLength(fRowStat, N + 1);
    SetLength(fRowPct, N + 1);
    SetLength(fRowId, N + 1);
    fRowId[N] := '';
    fRowKind[N] := Kind;
    fRowIdx[N] := Idx;
    fRowText[N] := Text;
    fRowStat[N] := Stat;
    fRowPct[N] := Pct;
  end;

begin
  SetLength(fRowKind, 0);
  SetLength(fRowIdx, 0);
  SetLength(fRowText, 0);
  SetLength(fRowStat, 0);
  SetLength(fRowPct, 0);
  SetLength(fRowId, 0);
  Reqs := LqOdGameRequests;
  // running and queued requests first, so they stay in view (operator 2026-11-29: a "Downloads" header with nothing
  // under it); finished ones only count when they are still recent
  if Length(Reqs) > 0 then
  begin
    Add(RK_HEAD, 0, 'Downloads', '', -1);
    for I := 0 to High(Reqs) do
    begin
      if Reqs[I].Status = 'ready' then
        J := 100
      else if Reqs[I].Status = 'failed' then
        J := 0
      else
        J := Reqs[I].Pct;
      Add(RK_REQ, I, LqOdGameShowName(Reqs[I]), LqOdGameCompact(Reqs[I]), J);
      fRowId[High(fRowId)] := Reqs[I].Id;
      if Reqs[I].Status = 'ready' then
        fRowIdx[High(fRowIdx)] := -1; // fully lit
    end;
  end;
  CntA := 0;
  CntT := 0;
  for I := 0 to High(fSugs) do
    if fSugs[I].Group = 'A' then
      Inc(CntA)
    else if fSugs[I].Group = 'T' then
      Inc(CntT);
  if (fSugState = 2) and (LqOdQueryKey(fSugKey) = fWantKey) then
    for G := 0 to 2 do
    begin
      Grp := 'A';
      if G = 1 then Grp := 'T';
      if G = 2 then Grp := 'M';
      if (Grp = 'T') and (CntA >= 3) then
        Continue; // an artist query also finds songs that merely carry that name as title: noise
      First := true;
      for I := 0 to High(fSugs) do
        if fSugs[I].Group = Grp then
        begin
          if First then
          begin
            First := false;
            case G of
              0: Head := 'Songs by ' + fSugs[I].Artist;
              1: Head := 'Songs called "' + LqOdCleanQuery(fSugKey) + '"';
            else
              Head := 'More matches';
            end;
            Add(RK_HEAD, 0, Head, '', -1);
          end;
          Lab := '';
          if fSugs[I].VerLabel <> '' then
            Lab := ' (' + fSugs[I].VerLabel + ')';
          Name := fSugs[I].Artist + ' - ' + fSugs[I].Title + Lab;
          Add(RK_SONG, I, Name, LqOdFmtSecs(fSugs[I].Secs), -1);
          // already requested: the row itself becomes the progress bar
          Key := fSugs[I].Artist + ' - ' + fSugs[I].Title;
          if fSugs[I].VerLabel <> '' then
            Key := Key + ' (' + fSugs[I].VerLabel + ')';
          J := LqOdGameFind(Reqs, Key);
          if J >= 0 then
          begin
            fRowStat[High(fRowStat)] := LqOdGameCompact(Reqs[J]);
            if Reqs[J].Status = 'ready' then
              fRowPct[High(fRowPct)] := 100
            else if Reqs[J].Status = 'failed' then
              fRowPct[High(fRowPct)] := 0
            else
              fRowPct[High(fRowPct)] := Reqs[J].Pct;
            if Reqs[J].Status <> 'failed' then
              fRowIdx[High(fRowIdx)] := I + 100000; // marks "requested": Enter does nothing (a failed one: Enter retries)
          end;
        end;
    end;
  if Length(fRowKind) = 0 then
    Add(RK_NOTE, 0, 'Nothing to show', '', -1);
  if (fTagSel < 0) or (fTagSel >= Length(fRowKind)) or (not SelectableRow(fTagSel)) then
  begin
    fTagSel := -1;
    MoveSel(1);
  end;
end;

procedure TScreenSongJumpto.OpenSub;
begin
  LqOdGameMarkSeen; // the "N new" dot is cleared once the Downloads list was opened
  fSubMenu := true;
  fTagSel := -1;
  BuildSubRows;
end;

procedure TScreenSongJumpto.CloseSub;
begin
  fSubMenu := false;
  fHadTop := false;
  fTagSel := -1;
  UpdateTagRows;
end;

function TScreenSongJumpto.SelectedReq(out R: TLqOdReq): boolean;
begin
  Result := (fTagSel >= 0) and (fTagSel < Length(fRowKind)) and (fRowKind[fTagSel] = RK_REQ) and
            (fTagSel < Length(fRowId)) and (fRowId[fTagSel] <> '') and LqOdGameReqById(fRowId[fTagSel], R);
end;

procedure TScreenSongJumpto.RetrySelected;
var
  Rq: TLqOdReq;
begin
  if fSubMenu and SelectedReq(Rq) then
    LqOdGameRetry(Rq);
end;

procedure TScreenSongJumpto.DismissSelected;
var
  Rq: TLqOdReq;
begin
  if fSubMenu and SelectedReq(Rq) then
    LqOdGameDismiss(Rq);
end;

{ ready row: close the downloads list and filter the song list to that song (the search box holds "Artist Title") }
procedure TScreenSongJumpto.JumpToSong(const R: TLqOdReq);
begin
  CloseSub;
  Button[0].Text[0].Text := StringReplace(LqOdGameShowName(R), ' - ', ' ', [rfReplaceAll]);
  Refilter;
  ScreenSong.NextRandomSearchIdx := CatSongs.VisibleSongs;
  if fVisSongs > 0 then
  begin
    SetLength(fTagNames, 0);
    SetLength(fRowKind, 0);
    fTagSel := -1;
    Visible := false;
    AudioPlayback.PlaySound(SoundLib.Back);
  end;
end;

procedure TScreenSongJumpto.EnterRow;
var
  Sg: TLqOdSug;
  Rq: TLqOdReq;
begin
  if (fTagSel < 0) or (fTagSel >= Length(fRowKind)) then
    Exit;
  case fRowKind[fTagSel] of
    RK_CHIP: ApplyTag(fRowIdx[fTagSel]); // picked tag becomes a filter chip, search stays open
    RK_DOWNLOAD, RK_REQUESTS: OpenSub;
    RK_REQ:
      if SelectedReq(Rq) then
      begin
        if Rq.Status = 'ready' then
          JumpToSong(Rq)
        else if Rq.Status = 'failed' then
          LqOdGameRetry(Rq);
      end;
    RK_SONG:
      if fRowIdx[fTagSel] < 100000 then
      begin
        Sg := fSugs[fRowIdx[fTagSel]];
        if Sg.VerLabel <> '' then
          LqOdGameSubmit(Sg.Artist + ' - ' + Sg.Title + ' (' + Sg.VerLabel + ')')
        else
          LqOdGameSubmit(Sg.Artist + ' - ' + Sg.Title);
      end;
  end;
end;

{ debounce the download search (600 ms after the last key) and pick up its result file }
procedure TScreenSongJumpto.PollSuggest;
var
  Now: cardinal;
  Sugs: TLqOdSugs;
  Query, Err: UTF8String;
  Q: UTF8String;
begin
  Now := SDL_GetTicks;
  Q := DownloadWanted;
  if (Q <> '') and (not fSubMenu) and (LqOdQueryKey(Q) <> fSugKey) and (Now - fLastTyped > 600) then
  begin
    fSugKey := LqOdQueryKey(Q);
    fSugState := 1;
    fSugSpawnAt := Now;
    SetLength(fSugs, 0);
    LqOdSpawnSuggest(Q); // detached helper, returns at once
  end;
  if (Now < fNextPoll) or (fSugState <> 1) then
    Exit;
  fNextPoll := Now + 250;
  if LqOdPollSuggest(Sugs, Query, Err) then
    if LqOdQueryKey(Query) = fSugKey then
    begin
      fSugs := Sugs;
      if Err <> '' then
        fSugState := 3
      else
        fSugState := 2;
    end;
  if (fSugState = 1) and (Now - fSugSpawnAt > 25000) then
    fSugState := 3;
end;

procedure TScreenSongJumpto.ApplyTag(Index: integer);
var
  T, Chip: UTF8String;
begin
  T := Button[0].Text[0].Text;
  Chip := fFilterChips[Index];
  Button[0].Text[0].Text := Copy(T, 1, LastDelimiter(' ', T)) + Chip;
  fTagSel := -1;
  if Chip = '#Genre_' then
    UpdateTagRows
  else
  begin
    Button[0].Text[0].Text := Button[0].Text[0].Text + ' ';
    Refilter;
    ScreenSong.NextRandomSearchIdx := CatSongs.VisibleSongs;
  end;
end;

procedure TScreenSongJumpto.SetVisible(Value: boolean);
begin
//If change from invisible to Visible then OnShow
  if (fVisible = false) and (Value = true) then
    OnShow;

  SetTextInput(Value);
  fVisible := Value;
end;

procedure TScreenSongJumpto.OnShow;
begin
  inherited;

  if not Help.SetHelpID(ID) then
    Log.LogWarn('No Entry for Help-ID ' + ID, 'ScreenSongJumpTo');

  //Reset Screen if no Old Search is Displayed
  if (CatSongs.CatNumShow <> -2) then
  begin
    SelectsS[0].SetSelectOpt(0);

    Button[0].Text[0].Text := '';
    Text[0].Text := Theme.SongJumpto.NoSongsFound;
  end;

  //Select Input
  Interaction := 0;
  Button[0].Text[0].Selected := true;

  fLastPlayed := ScreenSong.Interaction;
  fSubMenu := false;
  fHadTop := false;
  UpdateTagRows;
end;

{ S cut (at a character boundary) and closed with ".." so it is at most MaxW wide in the panel font }
function FitText(const S: UTF8String; MaxW: single): UTF8String;
var
  T: UTF8String;
begin
  SetFontFamily(0);
  SetFontStyle(ftRegular);
  SetFontItalic(false);
  SetFontSize(20);
  Result := S;
  if TextWidth(Result) <= MaxW then
    Exit;
  T := S;
  while (Length(T) > 1) and (TextWidth(T + '..') > MaxW) do
  begin
    Delete(T, Length(T), 1);
    while (Length(T) > 1) and ((Byte(T[Length(T)]) and $C0) = $80) do
      Delete(T, Length(T), 1);
  end;
  Result := TrimRight(T) + '..';
end;

function TScreenSongJumpto.Draw: boolean;
const
  ROW_H = 24;
var
  I, FirstRow, RowCount, Entry: integer;
  PX, PY, PW, RX, RW, RY, StatW, Fill: single;
  S, St: UTF8String;
  Lit: boolean;
  Rq: TLqOdReq;
begin
  Renderer.ClearFrameBuffer(CLEAR_DEPTH);
  for I := 0 to High(fTagRow) do
    Text[fTagRow[I]].Visible := false;
  Result := inherited Draw;
  PollSuggest;
  BuildRows;
  // the header top left shows the whole current query (the song screen resets it on its own after a refilter)
  if Length(Button[0].Text[0].Text) > 0 then
    ScreenSong.ShowCatTLCustom(Format(Theme.SongJumpto.CatText, [LqQueryLabel(Button[0].Text[0].Text)]));
  if Length(fRowKind) = 0 then
    Exit;
  RowCount := Length(fRowKind);
  if RowCount > Length(fTagRow) then
    RowCount := Length(fTagRow);
  FirstRow := 0;
  if fTagSel >= RowCount then
    FirstRow := fTagSel - RowCount + 1;
  // one panel: same x and width as the search box, directly under it, inside the screen
  PX := Theme.SongJumpto.ButtonSearchText.X - 5;
  PW := Theme.SongJumpto.ButtonSearchText.W + 10;
  PY := Theme.SongJumpto.TextFound.Y + 35;
  Renderer.DepthTest := false;
  Renderer.DrawQuad(PX, PY, 0.98, PW, ROW_H * RowCount + 8, 0, 0, 0, 0.88);
  RX := PX + 4;
  RW := PW - 8;
  for I := 0 to RowCount - 1 do
  begin
    Entry := FirstRow + I;
    RY := PY + 4 + ROW_H * I;
    St := fRowStat[Entry];
    // a request row lights up left to right with its progress; ready = fully lit
    Lit := (fRowPct[Entry] >= 0) and (fRowKind[Entry] in [RK_REQ, RK_SONG]);
    if Entry = fTagSel then
      Renderer.DrawQuad(RX, RY, 0.981, RW, ROW_H - 2, 1, 0.85, 0.2, 0.22);
    if Lit then
    begin
      Renderer.DrawQuad(RX, RY, 0.982, RW, ROW_H - 2, 1, 1, 1, 0.10);
      if fRowPct[Entry] >= 100 then
        Renderer.DrawQuad(RX, RY, 0.983, RW, ROW_H - 2, 0.15, 0.65, 0.30, 0.85)
      else if fRowPct[Entry] > 0 then
      begin
        Fill := RW * fRowPct[Entry] / 100;
        Renderer.DrawQuad(RX, RY, 0.983, Fill, ROW_H - 2, 0.20, 0.60, 0.35, 0.60);
      end;
    end;
    // right-hand text first (it decides how much room the name has)
    StatW := 0;
    if St <> '' then
    begin
      SetFontFamily(0);
      SetFontStyle(ftRegular);
      SetFontItalic(false);
      SetFontSize(18);
      StatW := TextWidth(St);
    end;
    S := FitText(fRowText[Entry], RW - 12 - StatW - 10);
    Text[fTagRow[I]].Text := S;
    Text[fTagRow[I]].Y := RY + 1;
    if Entry = fTagSel then
    begin
      Text[fTagRow[I]].ColR := 1; Text[fTagRow[I]].ColG := 0.85; Text[fTagRow[I]].ColB := 0.2;
    end
    else if fRowKind[Entry] in [RK_HEAD, RK_NOTE] then
    begin
      Text[fTagRow[I]].ColR := 0.6; Text[fTagRow[I]].ColG := 0.8; Text[fTagRow[I]].ColB := 1;
    end
    else
    begin
      Text[fTagRow[I]].ColR := 1; Text[fTagRow[I]].ColG := 1; Text[fTagRow[I]].ColB := 1;
    end;
    Text[fTagRow[I]].Visible := true;
    Text[fTagRow[I]].Draw;
    if St <> '' then
    begin
      SetFontFamily(0);
      SetFontStyle(ftRegular);
      SetFontItalic(false);
      SetFontSize(18);
      if Entry = fTagSel then
        SetFontColor(1, 0.85, 0.2, 1)
      else
        SetFontColor(0.9, 0.9, 0.9, 1);
      SetFontPos(RX + RW - StatW - 6, RY + 3);
      PrintText(St);
    end;
  end;
  if fSubMenu then
  begin
    // key help of the downloads list (operator 2026-12-11), one line under the panel
    S := 'Esc: back';
    if SelectedReq(Rq) then
    begin
      if Rq.Status = 'ready' then
        S := 'Enter: go to song   X: remove   Esc: back'
      else if Rq.Status = 'failed' then
        S := 'Enter or R: retry   X: remove   Esc: back'
      else
        S := 'R: retry if stuck   Esc: back';
    end;
    S := FitText(S, PW - 16);
    RY := PY + 8 + ROW_H * RowCount + 2;
    Renderer.DrawQuad(PX, RY, 0.98, PW, 24, 0, 0, 0, 0.88);
    SetFontFamily(0);
    SetFontStyle(ftRegular);
    SetFontItalic(false);
    SetFontSize(18);
    SetFontColor(0.6, 0.8, 1, 1);
    SetFontPos(PX + 8, RY + 3);
    PrintText(S);
  end;
  Renderer.DepthTest := true;
end;

procedure TScreenSongJumpto.SetTextFound(Count: cardinal);
begin
  if (Count = 0) then
  begin
    if LqOdCleanQuery(Button[0].Text[0].Text) <> '' then
      Text[0].Text := 'Not in your library: download below'
    else
      Text[0].Text := Theme.SongJumpto.NoSongsFound;
    if (Length(Button[0].Text[0].Text) = 0) then
      ScreenSong.HideCatTL
    else
      ScreenSong.ShowCatTLCustom(Format(Theme.SongJumpto.CatText, [LqQueryLabel(Button[0].Text[0].Text)]));
  end
  else
  begin
    Text[0].Text := Format(Theme.SongJumpto.SongsFound, [Count]);

    //Set CatTopLeftText
    ScreenSong.ShowCatTLCustom(Format(Theme.SongJumpto.CatText, [LqQueryLabel(Button[0].Text[0].Text)]));
  end;

  //Set visSongs
  fVisSongs := Count;

  //Fix SongSelection
  if (TSongMenuMode(Ini.SongMenu) = smRoulette) then
  begin
    ScreenSong.Interaction := high(CatSongs.Song);
  end;

  if (TSongMenuMode(Ini.SongMenu) in [smChessboard, smList]) then
  begin
    ScreenSong.Interaction := 0;
    ScreenSong.ChessboardMinLine := 0;
    ScreenSong.ListMinLine := 0;
  end;

  ScreenSong.SelectNext;
  ScreenSong.FixSelected;

  ScreenSong.SetScrollRefresh;

  //Play Correct Music
  if (ScreenSong.Interaction <> fLastPlayed) or (CatSongs.VisibleSongs = 0) then
  begin
    if (CatSongs.VisibleSongs > 0) then
      fLastPlayed := ScreenSong.Interaction
    else
      fLastPlayed := -1;

    ScreenSong.ChangeMusic;
  end;
end;

end.
