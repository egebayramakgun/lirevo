# SPDX-License-Identifier: GPL-3.0-or-later
# M0-S4 teşhis: onset'ler referans kelime başlangıçlarıyla örtüşüyor mu, zaman eşlemesi doğru mu? (docs/spikes/S4.md)
import json,struct,sys,re,urllib.request,urllib.parse,bisect,random,statistics as st
D='/Users/userege/Desktop/S4-trial/'
m=json.load(open(D+'capture.json')); b=open(D+'features.bin','rb').read(); n=len(b)//52
fr=[struct.unpack_from('<dfff8f',b,i*52) for i in range(n)]
pos=[p for p in m['positions'] if p['playing']]
pt=[p['t'] for p in pos]
def song(t):
    i=bisect.bisect_right(pt,t)-1
    if i<0 or t-pt[i]>0.5: return None
    return pos[i]['position']+(t-pt[i])
T=[];V=[];F=[];R=[]
for f in fr:
    s=song(f[0])
    if s is not None: T.append(s);V.append(f[1]);F.append(f[2]);R.append(f[3])
print('frames mapped',len(T),'song range',round(T[0],1),round(T[-1],1))
# position jitter: check monotonic increments
dt=[T[i+1]-T[i] for i in range(len(T)-1)]
print('song-time step median %.4f min %.4f max %.4f'%(st.median(dt),min(dt),max(dt)), 'negative steps',sum(1 for x in dt if x<0))
q=urllib.parse.urlencode({'artist_name':'Adele','track_name':'Rolling in the Deep','album_name':'21','duration':228})
req=urllib.request.Request('https://lrclib.net/api/get?'+q,headers={'User-Agent':'lirevo-spikes/0.1 (+https://github.com/egebayramakgun/lirevo)'})
d=json.load(urllib.request.urlopen(req))
truth=[int(x)/1000 for x in re.findall(r'^    start_ms: (\d+)',d['lyricsfile'],re.M)]
truth=[t for t in truth if T[0]+1<t<T[-1]-1]
print('truth words in range',len(truth))
def onsets(env,delta):
    out=[];last=-1
    for i in range(len(env)):
        a=max(0,i-3);bb=min(len(env)-1,i+3)
        if env[i]!=max(env[a:bb+1]): continue
        w=env[max(0,i-20):min(len(env),i+11)]; mu=sum(w)/len(w); sd=(sum((x-mu)**2 for x in w)/len(w))**.5
        if env[i]>mu+delta*sd and T[i]-last>=0.06: out.append(T[i]); last=T[i]
    return out
for name,env in (('vocal',V),('full',F)):
  for delta in (0.5,1.0,1.5):
    on=onsets(env,delta)
    rate=len(on)/(T[-1]-T[0])
    best=None
    for off in range(-300,301,10):
        o=[x+off/1000 for x in on]
        errs=[]
        for t in truth:
            i=bisect.bisect_left(o,t); c=[abs(o[j]-t) for j in (i-1,i) if 0<=j<len(o)]
            errs.append(min(c))
        hit=sum(1 for e in errs if e<=0.06)/len(errs)
        if best is None or hit>best[1]: best=(off,hit,st.median(errs))
    # chance level: probability random point within 60ms of an onset
    chance=min(1,rate*0.12)
    print(f'{name} delta {delta}: {len(on)} onsets ({rate:.1f}/s), best offset {best[0]} ms, hit@60ms {best[1]:.2f} (chance ~{chance:.2f}), oracle median {best[2]*1000:.0f} ms')
print('--- eşleme kontrolü: satır başlarında vokal bandı enerji artışı (lag taraması)')
lines=[int(x)/1000 for x in re.findall(r'^- text: .*\n  start_ms: (\d+)',d['lyricsfile'],re.M)]
lines=[t for t in lines if T[0]+2<t<T[-1]-2]
VB=[]
for f in fr:
    s=song(f[0])
    if s is not None: VB.append(sum(f[4+2:4+6])/4)
def mean_between(a,b):
    i=bisect.bisect_left(T,a); j=bisect.bisect_left(T,b)
    return sum(VB[i:j])/max(1,j-i)
for lag in range(-600,601,100):
    diffs=[mean_between(t+lag/1000,t+lag/1000+0.15)-mean_between(t+lag/1000-0.15,t+lag/1000) for t in lines]
    print(f'lag {lag:+5d} ms: ortalama artış {sum(diffs)/len(diffs):+.4f}')
print('--- kelime başlangıcı çevresinde ortalama vokal akısı (z-skoru)')
mu=sum(V)/len(V); sd=(sum((x-mu)**2 for x in V)/len(V))**.5
for lag in range(-200,201,40):
    vals=[]
    for t in truth:
        i=bisect.bisect_left(T,t+lag/1000)
        if 0<i<len(V)-1: vals.append(max(V[i-1:i+2]))
    print(f'lag {lag:+4d} ms: {(sum(vals)/len(vals)-mu)/sd:+.2f}')
