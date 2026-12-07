#!/usr/bin/env python3
"""Upgrade missing/broken/low-res (<300 px) song covers from the iTunes Search API (1000x1000, Deezer when iTunes lacks the artist). Keeps the old file
(new one is '<base> [CO-HD].jpg'), atomic #COVER rewrite (safe while the game runs). Log -> stdout."""
import os,re,sys,json,subprocess,urllib.request,urllib.parse,time,difflib
G=os.path.expanduser('~/Library/Application Support/UltraStarDeluxe2026.2.0/songs')
def width(c):
    o=subprocess.run(['sips','-g','pixelWidth',c],capture_output=True,text=True).stdout; m=re.search(r'pixelWidth: (\d+)',o); return int(m.group(1)) if m else 0
def fix(s): return s.encode('utf-8','surrogateescape').decode('cp1252','replace') if any(0xdc80<=ord(c)<=0xdcff for c in s) else s
def tag(t,k):
    # #5850 1207: a UTF-8 BOM before the first header hid the artist, so iTunes was searched by title alone (wrong art)
    m=re.search(rf'(?im)^﻿?#{k}:(.*)$',t); return m[1].strip() if m else ''
def same_artist(a,b):
    n=lambda s:re.sub(r'\W','',s.lower())
    first=n(re.split(r'(?i),|&| feat\b| ft\b',a)[0])
    return bool(first) and (first in n(b) or difflib.SequenceMatcher(None,n(a),n(b)).ratio()>=0.6)
def upgrade(p,force=False):
    """True = new cover written, False = no confident match, None = nothing to do."""
    root,f=os.path.split(p); t=open(p,encoding='utf-8',errors='surrogateescape').read()
    if not tag(t,'TITLE'): return None
    cur=tag(t,'COVER'); c=os.path.join(root,cur) if cur else ''
    if not force and c and os.path.exists(c) and os.path.getsize(c)>2000 and width(c)>=300: return None
    a=fix(tag(t,'ARTIST')); ti=fix(re.sub(r'\s*[\(\[](AI|FIXED|romaji|kanji|Hangeul|VIDEO|SC)[^)\]]*[\)\]]\s*','',tag(t,'TITLE')).strip())
    try:
        r=json.load(urllib.request.urlopen('https://itunes.apple.com/search?'+urllib.parse.urlencode({'term':f"{re.split(r'(?i),|&| feat\b| ft\b',a)[0]} {ti}",'entity':'song','limit':10}),timeout=20))['results']
        r=[x for x in r if same_artist(a,x['artistName'])]
        if not r:  # iTunes search can list only tribute/karaoke acts (Alanis, 100 gecs): ask Deezer
            q=urllib.parse.urlencode({'q':f"{re.split(r'(?i),|&| feat\b| ft\b',a)[0]} {ti}",'limit':10})
            r=[{'artistName':x['artist']['name'],'trackName':x['title'],'collectionName':x['album']['title'],'artworkUrl100':x['album']['cover_xl']}
               for x in json.load(urllib.request.urlopen('https://api.deezer.com/search?'+q,timeout=20))['data'] if same_artist(a,x['artist']['name']) and x['album'].get('cover_xl')]
        best=max(r,key=lambda x:difflib.SequenceMatcher(None,(a+' '+ti).lower(),(x['artistName']+' '+x['trackName']).lower()).ratio(),default=None)
        if not best or difflib.SequenceMatcher(None,ti.lower(),best['trackName'].lower()).ratio()<0.5: print('NOMATCH',ascii(a),ascii(ti)); time.sleep(1); return False
        data=urllib.request.urlopen(best['artworkUrl100'].replace('100x100bb','1000x1000bb'),timeout=30).read()
    except Exception as e: print('ERR',ascii(p),e); time.sleep(3); return False
    fn=os.path.splitext(f)[0]+' [CO-HD].jpg'; out=os.path.join(root,fn); open(out+'.tmp','wb').write(data); os.replace(out+'.tmp',out)
    sub=lambda k,new:re.subn(rf'(?im)^(﻿?)#{k}:.*$',new,t,count=1)
    t2,n=sub('COVER',lambda m:m[1]+'#COVER:'+fn)
    if not n: t2,n=sub('TITLE',lambda m:m[0]+'\n#COVER:'+fn)
    open(p+'.tmp','w',encoding='utf-8',errors='surrogateescape').write(t2); os.replace(p+'.tmp',p)
    print('OK',ascii(a),ascii(ti),'->',ascii(best['collectionName'])); time.sleep(1.5); return True
def selftest():
    assert tag('﻿#ARTIST:100 gecs\n#TITLE:x','ARTIST')=='100 gecs'
    assert same_artist('100 gecs, Dylan Brady','100 gecs') and same_artist('Jordin Sparks feat. Chris Brown','Jordin Sparks')
    assert not same_artist('','Anyone') and not same_artist('100 gecs','Alex G')
    print('selftest OK')
if __name__=='__main__':
    if '--selftest' in sys.argv: selftest(); raise SystemExit
    done=[upgrade(os.path.join(root,f)) for root,_,fs in os.walk(G) for f in fs if f.lower().endswith('.txt')]
    print('DONE ok',done.count(True),'fail',done.count(False))
