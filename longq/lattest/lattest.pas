{ longq: offline test of ULongqLatency (no game, no audio device).
  Synthetic mic recordings with a known speaker->mic loop delay must come back within 2 ms. }
program lattest;
{$MODE OBJFPC}{$H+}
uses SysUtils, Math, ULongqLatency;

var
  Fails: integer = 0;

function Gauss: double;
begin
  Result := Sqrt(-2 * Ln(Max(Random, 1e-12))) * Cos(2 * Pi * Random);
end;

{ LoopMs: true delay. Jitter clocks, add echo + noise + speaker band-limit. DropClicks: clicks to mute.
  WobbleMs: per-click random extra delay (to test the spread gate). }
function Run(LoopMs: double; MicRate: integer; Noise: double; Gain: double; DropClicks: integer;
  WobbleMs: double; out R: TLatResult): boolean;
const
  PLAY_RATE = 44100;
  BLOCK = 512;
var
  Chirp44, ChirpMic, Track, Rec: TSingleArray;
  ClickPos: TDoubleArray;
  BlockEnd: TIntArray; BlockTime: TDoubleArray;
  FrameWall, FramePos: TDoubleArray;
  N, k, i, nb, nf, idx, c: integer;
  C0, PlayOfs, w, p, frac, lp, dly: double;
  Wob: array[0..LATC_CLICKS-1] of double;
  Muted: array[0..LATC_CLICKS-1] of boolean;
begin
  Chirp44 := LatMakeChirp(PLAY_RATE);
  ChirpMic := LatMakeChirp(MicRate);
  Track := LatMakeClickTrack(PLAY_RATE, Chirp44, ClickPos);
  PlayOfs := 10.0;      // wall = pos + 10 s
  C0 := 9.7;            // capture map: arrival(k) = C0 + k / MicRate
  for c := 0 to LATC_CLICKS-1 do
  begin
    if Odd(c) then Wob[c] := WobbleMs else Wob[c] := -WobbleMs;
    Muted[c] := c < DropClicks;
  end;
  N := Round(MicRate * (Length(Track) / PLAY_RATE + 1.5));
  SetLength(Rec, N);
  lp := 0;
  for k := 0 to N - 1 do
  begin
    w := C0 + k / MicRate;                    // wall time this sample becomes available
    // which click is near? use its wobble
    p := w - PlayOfs - LoopMs / 1000;         // track position heard in this sample
    c := Round((p - LATC_LEADIN_S) / (60 / LATC_BPM));
    if (c >= 0) and (c < LATC_CLICKS) then p := p - Wob[c] / 1000;
    Rec[k] := 0;
    if (p >= 0) then
    begin
      idx := Floor(p * PLAY_RATE);
      frac := p * PLAY_RATE - idx;
      if idx + 1 < Length(Track) then
      begin
        if not ((c >= 0) and (c < LATC_CLICKS) and Muted[c]) then
          Rec[k] := Gain * ((1 - frac) * Track[idx] + frac * Track[idx + 1]);
        // room echo 23 ms later at 40 %
        dly := p - 0.023;
        if dly >= 0 then
        begin
          idx := Floor(dly * PLAY_RATE);
          if (idx < Length(Track)) and not ((c >= 0) and (c < LATC_CLICKS) and Muted[c]) then
            Rec[k] := Rec[k] + 0.4 * Gain * Track[idx];
        end;
      end;
    end;
    // one-pole lowpass ~ cheap speaker/mic colouring
    lp := lp + 0.6 * (Rec[k] - lp);
    Rec[k] := lp + Noise * Gauss;
  end;
  // capture blocks with +-3 ms arrival jitter
  nb := N div BLOCK;
  SetLength(BlockEnd, nb); SetLength(BlockTime, nb);
  for i := 0 to nb - 1 do
  begin
    BlockEnd[i] := (i + 1) * BLOCK;
    BlockTime[i] := C0 + BlockEnd[i] / MicRate + (Random * 2 - 1) * 0.003;
  end;
  // frames at 60 fps, position jitter +-3 ms, stepwise position (20 ms granularity) like a decoder
  nf := Round((Length(Track) / PLAY_RATE) * 60);
  SetLength(FrameWall, nf); SetLength(FramePos, nf);
  for i := 0 to nf - 1 do
  begin
    FrameWall[i] := PlayOfs + i / 60;
    FramePos[i] := i / 60 + (Random * 2 - 1) * 0.003;
  end;
  R := LatAnalyze(Rec, N, MicRate, BlockEnd, BlockTime, nb, FrameWall, FramePos, nf, ClickPos, ChirpMic);
  Result := R.Ok;
end;

procedure Expect(const Name: string; Cond: boolean; const Info: string);
begin
  if Cond then WriteLn('PASS ', Name, '  ', Info)
  else begin WriteLn('FAIL ', Name, '  ', Info); Inc(Fails); end;
end;

function Info(const R: TLatResult): string;
begin
  Result := Format('ok=%s found=%d loop=%.2fms spread=%.2fms offset=%dms %s',
    [BoolToStr(R.Ok, true), R.Found, R.LoopMs, R.SpreadMs, R.OffsetMs, R.Reason]);
end;

var
  R: TLatResult;
  Ok: boolean;
  L: double;
  Rates: array[0..1] of integer = (44100, 48000);
  Delays: array[0..7] of double = (0.0, 37.0, 85.5, 120.0, 187.3, 250.0, 410.0, 640.0);
  ri, di: integer;
  Worst: double = 0;
  Tot: integer = 0;
begin
  RandSeed := 12345;
  for ri := 0 to 1 do
    for di := 0 to High(Delays) do
    begin
      L := Delays[di];
      Ok := Run(L, Rates[ri], 0.01, 0.15, 0, 0, R);
      Expect(Format('delay %.1f ms @%d', [L, Rates[ri]]), Ok and (Abs(R.LoopMs - L) <= 2.0), Info(R));
      Worst := Max(Worst, Abs(R.LoopMs - L)); Inc(Tot);
    end;
  // quiet mic, more noise
  Ok := Run(150, 48000, 0.03, 0.06, 0, 0, R);
  Expect('quiet+noisy 150 ms', Ok and (Abs(R.LoopMs - 150) <= 2.0), Info(R));
  Worst := Max(Worst, Abs(R.LoopMs - 150)); Inc(Tot);
  // 2 clicks lost: 6 found still OK
  Ok := Run(200, 48000, 0.01, 0.15, 2, 0, R);
  Expect('2 clicks lost -> 6 found ok', Ok and (R.Found = 6) and (Abs(R.LoopMs - 200) <= 2.0), Info(R));
  // 3 lost -> reject
  Ok := Run(200, 48000, 0.01, 0.15, 3, 0, R);
  Expect('3 clicks lost -> rejected', (not Ok) and (R.Found = 5), Info(R));
  // alternating +-9 ms per click -> spread 18 > 15 -> reject
  Ok := Run(200, 48000, 0.01, 0.15, 0, 9, R);
  Expect('wobble +-9 ms -> rejected', (not Ok) and (R.SpreadMs > 15), Info(R));
  // alternating +-5 ms -> spread 10 -> accepted, median ~ 200
  Ok := Run(200, 48000, 0.01, 0.15, 0, 5, R);
  Expect('wobble +-5 ms -> accepted', Ok and (R.SpreadMs < 12) and (Abs(R.LoopMs - 200) <= 5.5), Info(R));
  // no signal at all
  Ok := Run(200, 48000, 0.02, 0.0, 0, 0, R);
  Expect('silence/noise only -> rejected', not Ok, Info(R));
  // offset adds half the analysis window
  Expect('offset 100ms@44.1k = 146', LatOffsetMs(100, 44100) = 146, IntToStr(LatOffsetMs(100, 44100)));
  WriteLn(Format('worst error %.2f ms over %d delay cases', [Worst, Tot]));
  if Fails > 0 then begin WriteLn(Fails, ' FAIL'); Halt(1); end;
  WriteLn('ALL PASS');
end.
