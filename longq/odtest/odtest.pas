program odtest; // longq: unit asserts for ULongqOnDemand (headless, no game)
{$MODE Delphi}
uses SysUtils, ULongqOnDemand;
var Fails: integer = 0; R: TLqOdReqs; S: TLqOdSugs; Q, E: UTF8String;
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
  WriteLn('unit fails=', Fails);
  if Fails > 0 then Halt(1);
end.
