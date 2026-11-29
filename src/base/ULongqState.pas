{* longq: transport state for the other jobs (operator 2026-11-29 17:10 "make sure it's transport aware within game").
 * ~/.local/share/usdx_ai/game_state.json is rewritten about once per second (tmp + rename, so a reader never sees half
 * a file): {"screen":"menu|songselect|sing|score","playing":bool,"song":"<txt path>","pos_s":12.3,"ts":epoch,
 * "last_input_ts":epoch,"pid":n}. A file older than 5 s means the game is closed. Python reader: longq/ondemand/usdx_state.py.
 * Pure Pascal (no game units) so longq/odtest can test it.
 *}
unit ULongqState;

interface

{$IFDEF FPC}
  {$MODE Delphi}
{$ENDIF}

function LqStateJsonEsc(const S: UTF8String): UTF8String;
function LqStateJson(const Screen: string; Playing: boolean; const Song: UTF8String; PosS: double;
  Ts, LastInputTs: int64): UTF8String;
{ the key/mouse/joystick timestamp that idle_minutes() is measured from }
procedure LqStateTouch;
{ write the file when at least 1 s passed since the last write (Force: now) }
procedure LqStateWrite(const Screen: string; Playing: boolean; const Song: UTF8String; PosS: double; Force: boolean = false);
procedure LqStateSetPath(const Path: UTF8String);
{ on a clean exit: remove the file so readers see "closed" at once }
procedure LqStateRemove;

implementation

uses
  Classes,
  DateUtils,
  SysUtils;

var
  StatePath: UTF8String = '';
  LastInput: int64 = 0;
  LastWrite: int64 = 0;   // milliseconds

function NowEpoch: int64;
begin
  Result := DateTimeToUnix(Now, false);
end;

function StateFile: UTF8String;
begin
  if StatePath <> '' then
    Exit(StatePath);
  Result := GetEnvironmentVariable('HOME') + '/.local/share/usdx_ai/game_state.json';
end;

procedure LqStateSetPath(const Path: UTF8String);
begin
  StatePath := Path;
  LastWrite := 0;
end;

function LqStateJsonEsc(const S: UTF8String): UTF8String;
var
  I: integer;
begin
  Result := '';
  for I := 1 to Length(S) do
    case S[I] of
      '"': Result := Result + '\"';
      '\': Result := Result + '\\';
      #0..#31: Result := Result + ' ';
    else
      Result := Result + S[I];
    end;
end;

function LqStateJson(const Screen: string; Playing: boolean; const Song: UTF8String; PosS: double;
  Ts, LastInputTs: int64): UTF8String;
var
  FS: TFormatSettings;
begin
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';
  Result := '{"screen":"' + Screen + '","playing":' + LowerCase(BoolToStr(Playing, true)) +
    ',"song":"' + LqStateJsonEsc(Song) + '","pos_s":' + FormatFloat('0.0', PosS, FS) +
    ',"ts":' + IntToStr(Ts) + ',"last_input_ts":' + IntToStr(LastInputTs) +
    ',"pid":' + IntToStr(GetProcessID) + '}';
end;

procedure LqStateTouch;
begin
  LastInput := NowEpoch;
end;

procedure LqStateWrite(const Screen: string; Playing: boolean; const Song: UTF8String; PosS: double; Force: boolean);
var
  Ms: int64;
  F: TextFile;
  Tmp: UTF8String;
begin
  Ms := DateTimeToUnix(Now, false) * 1000 + MilliSecondOf(Now);
  if (not Force) and (Ms - LastWrite < 1000) then
    Exit;
  LastWrite := Ms;
  if LastInput = 0 then
    LastInput := NowEpoch;
  Tmp := StateFile + '.tmp';
  try
    AssignFile(F, Tmp);
    Rewrite(F);
    try
      Write(F, LqStateJson(Screen, Playing, Song, PosS, NowEpoch, LastInput));
    finally
      CloseFile(F);
    end;
    RenameFile(Tmp, StateFile);
  except
    // never let a full disk or a missing folder take the game down
  end;
end;

procedure LqStateRemove;
begin
  try
    DeleteFile(StateFile);
  except
  end;
end;

end.
