{* longq: per-mic latency calibration, pure math + a thread-safe capture recorder.
 *
 * No game units: compiled by the offline test longq/lattest/lattest.pas.
 *
 * Measurement: the game plays a click track (LATC_CLICKS chirps at LATC_BPM) through the normal
 * music path while the mic is held to the speaker. The capture thread hands every block to a
 * TLatRecorder together with the wall clock at arrival; the main thread logs
 * (wall clock, AudioPlayback.Position) once per frame. Then
 *   click wall time  = click position + median(wall - position)          (playback clock map)
 *   sample k arrives = median(block arrival - block end index / rate) + k / rate   (capture map)
 *   onset k_i        = peak of the normalised cross-correlation with the chirp
 *   loop delay_i     = arrival(k_i) - click wall time_i
 * Result = median(loop delay_i) over the clicks found; rejected when fewer than LATC_MIN_FOUND
 * clicks are found or their spread (max - min) is above LATC_MAX_SPREAD_MS.
 * The scoring offset adds half the pitch-analysis window (the analyser looks at the newest
 * 4096 samples, so the window centre lags the newest sample by 2048 samples).
 *}
unit ULongqLatency;

{$IFDEF FPC}
  {$MODE OBJFPC}{$H+}
{$ENDIF}

interface

uses
  SyncObjs;

const
  LATC_CLICKS        = 8;
  LATC_BPM           = 60;      // 1 s apart: the search window (0.9 s) never reaches the next click
  LATC_LEADIN_S      = 1.0;     // silence before the first click
  LATC_TAIL_S        = 1.2;     // silence after the last click (catches long delays)
  LATC_CHIRP_MS      = 6.0;
  LATC_CHIRP_F0      = 1200.0;
  LATC_CHIRP_F1      = 7000.0;
  LATC_MIN_FOUND     = 6;
  LATC_MAX_SPREAD_MS = 15.0;
  LATC_MAX_DELAY_S   = 0.9;     // search window after each click
  LATC_MIN_CORR      = 0.30;    // normalised xcorr peak needed to count a click
  LATC_ANALYSIS_WIN  = 4096;    // TCaptureBuffer.AnalysisBuffer length

type
  TSingleArray = array of single;
  TDoubleArray = array of double;
  TIntArray    = array of integer;

  TLatResult = record
    Ok: boolean;
    Found: integer;          // clicks found (of LATC_CLICKS)
    LoopMs: double;          // median speaker->mic loop delay vs the game clock
    SpreadMs: double;        // max - min of the found clicks
    OffsetMs: integer;       // scoring offset = LoopMs + half analysis window, rounded
    Delays: TDoubleArray;    // per click, ms (NaN = not found)
    Reason: string;          // why not Ok
  end;

  { Collects capture blocks (mono S16) with their arrival wall clock. Thread-safe. }
  TLatRecorder = class
  private
    FLock: TCriticalSection;
    FSamples: TSingleArray;
    FCount: integer;
    FBlockEnd: TIntArray;      // sample count after each block
    FBlockTime: TDoubleArray;  // wall clock at block arrival, s
    FBlocks: integer;
    FFrameWall, FFramePos: TDoubleArray;
    FFrames: integer;
    FMaxSamples: integer;
  public
    SampleRate: integer;
    constructor Create(ARate: integer; MaxSeconds: double);
    destructor Destroy; override;
    { capture thread }
    procedure AddBlock(Data: PSmallInt; Count: integer; WallTime: double);
    { main thread, once per frame while the click track plays }
    procedure AddFrame(WallTime, PlaybackPos: double);
    { analysis (call after capture stopped) }
    function Analyze(const ClickPos: TDoubleArray; const Chirp: TSingleArray): TLatResult;
    function SampleCount: integer;
    function MaxAbs: single;
  end;

{ Chirp click (Hann windowed linear sweep), amplitude 1. }
function LatMakeChirp(Rate: integer): TSingleArray;
{ Click track: mono float, click start positions (s) in ClickPos. }
function LatMakeClickTrack(Rate: integer; const Chirp: TSingleArray; out ClickPos: TDoubleArray): TSingleArray;
{ Write mono float as a 16-bit stereo WAV. }
function LatWriteWav(const FileName: string; Rate: integer; const Data: TSingleArray; Gain: single): boolean;
{ Normalised cross-correlation peak of Tmpl inside Rec[From..To] (start index of the match). }
function LatFindOnset(const Rec: TSingleArray; Count: integer; const Tmpl: TSingleArray;
  From, ToIdx: integer; out Corr: double): integer;
{ Core analysis with explicit clock maps (used by TLatRecorder.Analyze and by tests). }
function LatAnalyze(const Rec: TSingleArray; Count, Rate: integer;
  const BlockEnd: TIntArray; const BlockTime: TDoubleArray; NBlocks: integer;
  const FrameWall, FramePos: TDoubleArray; NFrames: integer;
  const ClickPos: TDoubleArray; const Chirp: TSingleArray): TLatResult;
function LatMedian(const A: TDoubleArray; N: integer): double;
{ Scoring offset for a loop delay. }
function LatOffsetMs(LoopMs: double; Rate: integer): integer;

implementation

uses
  Math, SysUtils, Classes;

function LatOffsetMs(LoopMs: double; Rate: integer): integer;
begin
  if Rate <= 0 then Rate := 44100;
  Result := Round(LoopMs + 1000.0 * (LATC_ANALYSIS_WIN div 2) / Rate);
end;

function LatMakeChirp(Rate: integer): TSingleArray;
var
  N, i: integer;
  t, T0, k, w: double;
begin
  N := Round(Rate * LATC_CHIRP_MS / 1000);
  SetLength(Result, N);
  T0 := N / Rate;
  k := (LATC_CHIRP_F1 - LATC_CHIRP_F0) / T0;
  for i := 0 to N - 1 do
  begin
    t := i / Rate;
    w := 0.5 - 0.5 * Cos(2 * Pi * i / (N - 1));
    Result[i] := w * Sin(2 * Pi * (LATC_CHIRP_F0 * t + 0.5 * k * t * t));
  end;
end;

function LatMakeClickTrack(Rate: integer; const Chirp: TSingleArray; out ClickPos: TDoubleArray): TSingleArray;
var
  Total, i, j, Start: integer;
  Beat: double;
begin
  Beat := 60.0 / LATC_BPM;
  Total := Round(Rate * (LATC_LEADIN_S + (LATC_CLICKS - 1) * Beat + LATC_TAIL_S)) + Length(Chirp);
  SetLength(Result, Total);
  for i := 0 to Total - 1 do Result[i] := 0;
  SetLength(ClickPos, LATC_CLICKS);
  for i := 0 to LATC_CLICKS - 1 do
  begin
    Start := Round(Rate * (LATC_LEADIN_S + i * Beat));
    ClickPos[i] := Start / Rate;
    for j := 0 to High(Chirp) do
      Result[Start + j] := Chirp[j];
  end;
end;

function LatWriteWav(const FileName: string; Rate: integer; const Data: TSingleArray; Gain: single): boolean;
var
  F: TFileStream;
  i: integer;
  v: SmallInt;
  DataBytes: longword;
  procedure W32(x: longword); begin F.WriteBuffer(x, 4); end;
  procedure W16(x: word); begin F.WriteBuffer(x, 2); end;
  procedure WS(const s: AnsiString); begin F.WriteBuffer(s[1], 4); end;
begin
  Result := false;
  try
    F := TFileStream.Create(FileName, fmCreate);
    try
      DataBytes := Length(Data) * 4;
      WS('RIFF'); W32(36 + DataBytes); WS('WAVE');
      WS('fmt '); W32(16); W16(1); W16(2); W32(Rate); W32(Rate * 4); W16(4); W16(16);
      WS('data'); W32(DataBytes);
      for i := 0 to High(Data) do
      begin
        v := SmallInt(EnsureRange(Round(Data[i] * Gain * 32767), -32767, 32767));
        F.WriteBuffer(v, 2);
        F.WriteBuffer(v, 2);
      end;
      Result := true;
    finally
      F.Free;
    end;
  except
    Result := false;
  end;
end;

function LatMedian(const A: TDoubleArray; N: integer): double;
var
  B: TDoubleArray;
  i, j: integer;
  t: double;
begin
  if N <= 0 then Exit(NaN);
  SetLength(B, N);
  for i := 0 to N - 1 do B[i] := A[i];
  for i := 1 to N - 1 do
  begin
    t := B[i]; j := i - 1;
    while (j >= 0) and (B[j] > t) do begin B[j + 1] := B[j]; Dec(j); end;
    B[j + 1] := t;
  end;
  if Odd(N) then Result := B[N div 2]
  else Result := 0.5 * (B[N div 2 - 1] + B[N div 2]);
end;

function LatFindOnset(const Rec: TSingleArray; Count: integer; const Tmpl: TSingleArray;
  From, ToIdx: integer; out Corr: double): integer;
var
  M, i, j: integer;
  TE, s, e, c, best: double;
begin
  Result := -1; Corr := 0;
  M := Length(Tmpl);
  if M = 0 then Exit;
  if From < 0 then From := 0;
  if ToIdx > Count - M then ToIdx := Count - M;
  if ToIdx < From then Exit;
  TE := 0;
  for j := 0 to M - 1 do TE := TE + Tmpl[j] * Tmpl[j];
  // running window energy
  e := 0;
  for j := 0 to M - 1 do e := e + Rec[From + j] * Rec[From + j];
  best := -1;
  for i := From to ToIdx do
  begin
    if i > From then
      e := e - Rec[i - 1] * Rec[i - 1] + Rec[i + M - 1] * Rec[i + M - 1];
    s := 0;
    for j := 0 to M - 1 do s := s + Rec[i + j] * Tmpl[j];
    if e > 1e-12 then c := s / Sqrt(e * TE) else c := 0;
    if c > best then begin best := c; Result := i; end;
  end;
  Corr := best;
end;

function LatAnalyze(const Rec: TSingleArray; Count, Rate: integer;
  const BlockEnd: TIntArray; const BlockTime: TDoubleArray; NBlocks: integer;
  const FrameWall, FramePos: TDoubleArray; NFrames: integer;
  const ClickPos: TDoubleArray; const Chirp: TSingleArray): TLatResult;
var
  Tmp, Good: TDoubleArray;
  i, n, k, kFrom, kTo: integer;
  CapOfs, PlayOfs, ClickWall, Corr, Arrive, Med, Lo, Hi: double;
begin
  Result.Ok := false; Result.Found := 0; Result.LoopMs := 0; Result.SpreadMs := 0;
  Result.OffsetMs := 0; Result.Reason := '';
  SetLength(Result.Delays, Length(ClickPos));
  for i := 0 to High(Result.Delays) do Result.Delays[i] := NaN;

  if (NBlocks < 4) or (Count < Rate) then
  begin Result.Reason := 'no mic data'; Exit; end;
  if NFrames < 10 then
  begin Result.Reason := 'no playback clock'; Exit; end;

  // capture map: arrival(k) = CapOfs + k / Rate
  SetLength(Tmp, NBlocks);
  for i := 0 to NBlocks - 1 do Tmp[i] := BlockTime[i] - BlockEnd[i] / Rate;
  CapOfs := LatMedian(Tmp, NBlocks);
  // playback map: wall = position + PlayOfs (only frames where the track was running)
  SetLength(Tmp, NFrames);
  n := 0;
  for i := 0 to NFrames - 1 do
    if FramePos[i] > 0.05 then begin Tmp[n] := FrameWall[i] - FramePos[i]; Inc(n); end;
  if n < 10 then
  begin Result.Reason := 'no playback clock'; Exit; end;
  PlayOfs := LatMedian(Tmp, n);

  SetLength(Good, Length(ClickPos));
  n := 0;
  for i := 0 to High(ClickPos) do
  begin
    ClickWall := ClickPos[i] + PlayOfs;
    // sample index that arrives at ClickWall (zero delay) .. + max delay
    kFrom := Floor((ClickWall - CapOfs) * Rate) - Round(0.005 * Rate);
    kTo := kFrom + Round(LATC_MAX_DELAY_S * Rate);
    k := LatFindOnset(Rec, Count, Chirp, kFrom, kTo, Corr);
    if (k < 0) or (Corr < LATC_MIN_CORR) then Continue;
    Arrive := CapOfs + (k + Length(Chirp) div 2) / Rate;
    // the click's own centre is at ClickPos + chirp/2 as well
    Result.Delays[i] := 1000.0 * (Arrive - (ClickWall + (Length(Chirp) div 2) / Rate));
    Good[n] := Result.Delays[i];
    Inc(n);
  end;

  if n = 0 then
  begin Result.Reason := 'no clicks heard (mic too far from the speaker or volume too low)'; Exit; end;

  // drop outliers (> 20 ms from the median: echoes, bumps)
  Med := LatMedian(Good, n);
  k := 0;
  for i := 0 to High(Result.Delays) do
    if not IsNan(Result.Delays[i]) then
    begin
      if Abs(Result.Delays[i] - Med) > 20 then
        Result.Delays[i] := NaN
      else
      begin Good[k] := Result.Delays[i]; Inc(k); end;
    end;
  n := k;
  Result.Found := n;
  if n = 0 then begin Result.Reason := 'clicks unstable'; Exit; end;
  Lo := Good[0]; Hi := Good[0];
  for i := 1 to n - 1 do
  begin
    if Good[i] < Lo then Lo := Good[i];
    if Good[i] > Hi then Hi := Good[i];
  end;
  Result.LoopMs := LatMedian(Good, n);
  Result.SpreadMs := Hi - Lo;
  Result.OffsetMs := LatOffsetMs(Result.LoopMs, Rate);
  if n < LATC_MIN_FOUND then
    Result.Reason := Format('only %d of %d clicks heard', [n, Length(ClickPos)])
  else if Result.SpreadMs > LATC_MAX_SPREAD_MS then
    Result.Reason := Format('clicks spread %.0f ms (max %.0f)', [Result.SpreadMs, LATC_MAX_SPREAD_MS])
  else if Result.LoopMs < 0 then
    Result.Reason := 'negative delay (clock problem)'
  else
    Result.Ok := true;
end;

{ TLatRecorder }

constructor TLatRecorder.Create(ARate: integer; MaxSeconds: double);
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  SampleRate := ARate;
  FMaxSamples := Round(ARate * MaxSeconds);
  SetLength(FSamples, FMaxSamples);
  SetLength(FBlockEnd, 4096);
  SetLength(FBlockTime, 4096);
  SetLength(FFrameWall, 8192);
  SetLength(FFramePos, 8192);
end;

destructor TLatRecorder.Destroy;
begin
  FLock.Free;
  inherited;
end;

procedure TLatRecorder.AddBlock(Data: PSmallInt; Count: integer; WallTime: double);
var
  i: integer;
begin
  FLock.Enter;
  try
    if (FBlocks > High(FBlockEnd)) or (FCount + Count > FMaxSamples) then Exit;
    for i := 0 to Count - 1 do
    begin
      FSamples[FCount] := Data^ / 32768.0;
      Inc(FCount);
      Inc(Data);
    end;
    FBlockEnd[FBlocks] := FCount;
    FBlockTime[FBlocks] := WallTime;
    Inc(FBlocks);
  finally
    FLock.Leave;
  end;
end;

procedure TLatRecorder.AddFrame(WallTime, PlaybackPos: double);
begin
  if FFrames > High(FFrameWall) then Exit;
  FFrameWall[FFrames] := WallTime;
  FFramePos[FFrames] := PlaybackPos;
  Inc(FFrames);
end;

function TLatRecorder.SampleCount: integer;
begin
  FLock.Enter;
  Result := FCount;
  FLock.Leave;
end;

function TLatRecorder.MaxAbs: single;
var
  i: integer;
begin
  Result := 0;
  FLock.Enter;
  try
    for i := 0 to FCount - 1 do
      if Abs(FSamples[i]) > Result then Result := Abs(FSamples[i]);
  finally
    FLock.Leave;
  end;
end;

function TLatRecorder.Analyze(const ClickPos: TDoubleArray; const Chirp: TSingleArray): TLatResult;
begin
  FLock.Enter;
  try
    Result := LatAnalyze(FSamples, FCount, SampleRate, FBlockEnd, FBlockTime, FBlocks,
      FFrameWall, FFramePos, FFrames, ClickPos, Chirp);
  finally
    FLock.Leave;
  end;
end;

end.
