program odtest; // longq: unit asserts for ULongqOnDemand (headless, no game)
{$MODE Delphi}
uses SysUtils, Classes, ULongqOnDemand, ULongqVolume, ULongqState;
var Fails: integer = 0; TL: TStringList; KK: UTF8String; LA, LB: double; R: TLqOdReqs; S: TLqOdSugs; Q, E: UTF8String;
procedure Expect(Ok: boolean; const What: string);
begin
  if Ok then WriteLn('PASS ', What) else begin WriteLn('FAIL ', What); Inc(Fails); end;
end;
begin
  Expect(LqOdCleanQuery('  Frank'#9'  Ocean ' + #10 + 'nights ') = 'Frank Ocean nights', 'clean query squeezes tabs/newlines/spaces');
  Expect(LqOdQueryKey('Frank  OCEAN') = 'frank ocean', 'query key lower-cases');
  R := LqOdParseState('aaa'#9'ready'#9'Frank Ocean Nights'#9'/x/y.txt'#9'100'#9'done'#9'100'#9'0'#10 +
                      'bbb'#9'working'#9'Frank Ocean Nikes'#9'Frank Ocean - Nikes'#9'200'#9'lyrics'#9'74'#9'5'#10 +
                      'junk line'#10 + 'ccc'#9'failed'#9'x'#9'no lyrics'#9'300'#10);
  Expect(Length(R) = 3, 'state: 3 rows, junk skipped');
  Expect((R[1].Status = 'working') and (R[1].Pct = 74) and (R[1].Eta = 5) and (R[1].Step = 'lyrics'), 'state: progress fields');
  Expect((R[2].Step = '') and (R[2].Pct = 0), 'state: short row defaults');
  Expect(LqOdFindReq(R, 'frank  ocean NIKES') = 1, 'find request by cleaned query');
  Expect(LqOdFindReq(R, 'nothing') = -1, 'find miss');
  S := LqOdParseSuggest('#123'#9'frank ocean'#10 + 'Frank Ocean'#9'Nights'#9'307'#10 + 'A'#9'B'#9'bad'#10, Q, E);
  Expect((Length(S) = 2) and (S[0].Title = 'Nights') and (S[0].Secs = 307) and (S[1].Secs = 0), 'suggest rows');
  Expect((Q = 'frank ocean') and (E = ''), 'suggest query tag');
  Expect((S[0].Group = 'M') and (S[0].VerLabel = ''), 'suggest group default');
  S := LqOdParseSuggest('#1'#9'q'#10 + 'Frank Ocean'#9'Nights'#9'300'#9'A'#9'live'#10, Q, E);
  Expect((Length(S) = 1) and (S[0].Group = 'A') and (S[0].VerLabel = 'live'), 'suggest group + label');
  S := LqOdParseSuggest('#1'#9'q'#10 + '!boom'#10, Q, E);
  Expect((Length(S) = 0) and (E = 'boom'), 'suggest error line');
  Expect(LqOdFmtSecs(307) = '5:07', 'mm:ss');
  Expect((LqOdFmtEta(12) = '12 s') and (LqOdFmtEta(0) = '1 s') and (LqOdFmtEta(100) = '2 min'), 'eta text');
  Expect(LqOdShellQuote('it''s') = '''it''\''''s''', 'shell quote');
  Expect(Pos('--suggest ''Bruno Mars''', LqOdSuggestCommand('Bruno  Mars')) > 0, 'spawn command');
  Expect(Pos(';', LqOdSuggestCommand('a; rm -rf x')) > 0, 'sanity: semicolon stays inside quotes');
  Expect(Pos('--suggest ''a; rm -rf x'' >', LqOdSuggestCommand('a; rm -rf x')) > 0, 'injection stays quoted');
  // master volume (operator 2026-11-29: F11/F12, 5 % steps)
  Expect(LqMasterStep(100, 1) = 105, 'master steps past 100');
  Expect(LqMasterStep(200, 1) = 200, 'master clamps at 200');
  Expect(LqMasterStep(100, -1) = 95, 'master down 5');
  Expect(LqMasterStep(0, -1) = 0, 'master clamps at 0');
  Expect(LqMasterStep(63, 1) = 65, 'master snaps to the 5 grid when stepping up');
  Expect(Abs(LqMasterAmp(50) - 0.5) < 0.0001, 'master amp is linear');
  Expect(Abs(LqMasterAmp(100) - 1.0) < 0.0001, 'master amp full');
  Expect(Abs(LqMasterAmp(300) - 2.0) < 0.0001, 'master amp caps at 200%');
  // loudness gain
  Expect(Abs(LqLoudGainDb(-8.0, -0.5) - (-6.0)) < 0.0001, 'loud track is turned down to -14 LUFS');
  Expect(Abs(LqLoudGainDb(-20.0, -9.0) - 6.0) < 0.0001, 'quiet track with headroom is lifted 6 dB');
  Expect(Abs(LqLoudGainDb(-20.0, -3.0) - 2.0) < 0.0001, 'lift stops where the true peak reaches -1 dBTP');
  Expect(Abs(LqLoudGainDb(-20.0, 0.5)) < 0.0001, 'quiet track already over the ceiling gets 0, not a cut');
  Expect(Abs(LqLoudGainDb(-30.0, -30.0) - 9.0) < 0.0001, 'boost capped at 9 dB');
  Expect(LqLoudParseLine('/a/b.mp3'#9'-9.5'#9'-0.3'#9'123', KK, LA, LB) and (KK = '/a/b.mp3') and (Abs(LA + 9.5) < 0.001), 'parse row');
  Expect(not LqLoudParseLine('#comment'#9'1'#9'2', KK, LA, LB), 'parse skips comment');
  Expect(not LqLoudParseLine('x'#9'bad'#9'2', KK, LA, LB), 'parse skips bad number');
  TL := TStringList.Create;
  TL.Add('/songs/loud.mp3'#9'-8.0'#9'-0.5'#9'1');
  TL.Add('/songs/quiet.mp3'#9'-20.0'#9'-9.0'#9'1');
  TL.Add('/songs/loud.mp3'#9'-10.0'#9'-0.5'#9'2');
  TL.SaveToFile('/tmp/odtest_loudness.tsv');
  TL.Free;
  LqLoudSetTable('/tmp/odtest_loudness.tsv');
  Expect(Abs(LqLoudGainAmp('/songs/quiet.mp3') - LqDbToAmp(6.0)) < 0.001, 'table lookup quiet');
  Expect(Abs(LqLoudGainAmp('/songs/loud.mp3') - LqDbToAmp(-4.0)) < 0.001, 'newest row for a path wins');
  Expect(LqLoudGainAmp('/songs/none.mp3') = 1.0, 'missing row = 0 dB');
  Expect(Abs(LqLoudGainAmp('/other/root/songs/quiet.mp3') - LqDbToAmp(6.0)) < 0.001, 'folder/file tail matches under another prefix');
  LqMasterPct := 50;
  Expect(Abs(LqVolOutputAmp('/songs/none.mp3') - 0.5) < 0.0001, 'output amp = master x gain');
  LqMasterPct := 200;
  Expect(Abs(LqVolOutputAmp('/songs/quiet.mp3') - LqDbToAmp(8.0)) < 0.001, '200% boost stops at -1 dBTP');
  Expect(Abs(LqVolOutputAmp('/songs/loud.mp3') - 1.0) < 0.001, '200% on a hot song never pushes past unity');
  Expect(Abs(LqVolOutputAmp('/songs/none.mp3') - 1.0) < 0.001, '200% with unknown peak = no boost');
  DeleteFile('/tmp/odtest_loudness.tsv');
  TL := TStringList.Create; TL.Add('40'); TL.SaveToFile('/tmp/odtest_gv'); TL.Free;
  LqMasterPct := 100;
  Expect(LqMasterPoll('/tmp/odtest_gv') and (LqMasterPct = 40), 'slider file read by content');
  Expect(not LqMasterPoll('/tmp/odtest_gv'), 'unchanged content = no change');
  TL := TStringList.Create; TL.Add('55'); TL.SaveToFile('/tmp/odtest_gv'); TL.Free;
  Expect(LqMasterPoll('/tmp/odtest_gv') and (LqMasterPct = 55), 'second write in the same second is seen');
  TL := TStringList.Create; TL.Add('250'); TL.SaveToFile('/tmp/odtest_gv'); TL.Free;
  Expect(LqMasterPoll('/tmp/odtest_gv') and (LqMasterPct = 200), 'slider clamps to 200');
  TL := TStringList.Create; TL.Add('junk'); TL.SaveToFile('/tmp/odtest_gv'); TL.Free;
  Expect(not LqMasterPoll('/tmp/odtest_gv') and (LqMasterPct = 200), 'junk keeps the last value');
  DeleteFile('/tmp/odtest_gv');
  // transport state file
  Expect(LqStateJson('sing', true, '/a/"b".txt', 12.34, 100, 90) =
    '{"screen":"sing","playing":true,"song":"/a/\"b\".txt","pos_s":12.3,"ts":100,"last_input_ts":90,"pid":' + IntToStr(GetProcessID) + '}', 'state json');
  LqStateSetPath('/tmp/odtest_state.json');
  LqStateWrite('menu', false, '', 0, true);
  Expect(FileExists('/tmp/odtest_state.json') and not FileExists('/tmp/odtest_state.json.tmp'), 'state written atomically');
  LqStateRemove;
  Expect(not FileExists('/tmp/odtest_state.json'), 'state removed');
  // card badge (2026-11-29): NEW until played, scored soon while pending, lyrics only when backfill gave up
  Expect(LqOdBadge('', false, '2012') = '2012', 'badge: not on-demand keeps year');
  Expect(LqOdBadge('{"artist": "A"}', false, '') = 'NEW · scored soon', 'badge: new + pending');
  Expect(LqOdBadge('{"artist": "A"}', true, '') = 'scored soon', 'badge: played + pending');
  Expect(LqOdBadge('{"scored": "2026-11-29 19:00:00"}', false, '') = 'NEW', 'badge: scored, unplayed');
  Expect(LqOdBadge('{"scored": "2026-11-29 19:00:00"}', true, '2012') = '2012', 'badge: scored + played = year');
  Expect(LqOdBadge('{'#10' "scored": "in_library:X - Y/X - Y.txt"'#10'}', true, '') = 'lyrics only', 'badge: in library');
  Expect(LqOdBadge('{"scored":"skipped:usdb_no_audio_source"}', false, '2019') = '2019 · NEW · lyrics only', 'badge: skipped + year');
  Expect(LqOdScoredValue('{"scored": 5}') = '', 'scored non-string ignored');
  WriteLn('unit fails=', Fails);
  if Fails > 0 then Halt(1);
end.
