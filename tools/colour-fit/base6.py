import json,math,random
exec(open('gam.py').read().split('names=')[0])
data=json.load(open('pixels.json'))+json.load(open('pixels2.json'))+json.load(open('pixels3.json'))+json.load(open('pixels4.json'))
spot={'tyler-seeyouagain':(88,36,5),'carti-location':(100,3,10),'sza-openarms':(14,46,71),'mac-woods':(53,53,53),'tyler-wharf':(1,59,55),'yachty-coldsunday':(98,20,16),'kanye-flashing':(97,0,62),'drake-janice':(64,40,48),'rema-calmdown':(37,60,2),'asap-punkrocky':(82,39,48),'snot-highiq':(26,30,129),'saintjhn-roses':(97,20,37)}
for l in open('spot2.txt').read().splitlines():
    n,r,g,b=l.split(); spot[n]=(int(r),int(g),int(b))
for l in open('auto/bg.txt').read().splitlines():
    i,r,g,b,share,txt=l.split()
    if i in ('17','32','40'): continue
    spot['auto'+i]=(int(r),int(g),int(b))
keep=open('p2/keep.txt').read().split()
for l in open('p2/bg.txt').read().splitlines():
    i,r,g,bb,share=l.split()
    if i in keep: spot['p2_'+i]=(int(r),int(g),int(bb))
def ab(c):
    L,C,h=oklch(*c); return (C*math.cos(math.radians(h)),C*math.sin(math.radians(h)))
tgt={n:ab(c) for n,c in spot.items()}
MAXC=[maxC(0.32,d) for d in range(360)]
B=24; stats={}
for d in data:
    bins=[[0,0,0,0,0] for _ in range(B)]
    for L,a,b in d['px']:
        C=math.hypot(a,b)
        if C<0.03 or L<=0.12 or L>=0.97: continue
        h=math.degrees(math.atan2(b,a))%360
        e=bins[int(h/15)%B]; e[0]+=1; e[1]+=L; e[2]+=a; e[3]+=b; e[4]+=C
    tot=len(d['px']); win=[]
    for i in range(B):
        w=[bins[(i+j)%B] for j in (-1,0,1)]; cnt=sum(e[0] for e in w)
        if cnt==0 or bins[i][0]==0: continue
        a=sum(e[2] for e in w); b=sum(e[3] for e in w)
        win.append((cnt/tot, sum(e[1] for e in w)/cnt, sum(e[4] for e in w)/cnt, math.degrees(math.atan2(b,a))%360))
    stats[d['name']]=win
NAMES=[n for n in tgt if n in stats]
# Spotify's palette: distinct backgrounds, near-duplicates merged
def palette(names):
    P=[]
    for n in names:
        t=tgt[n]
        if all(math.hypot(t[0]-p[0],t[1]-p[1])>0.015 for p in P): P.append(t)
    return P
def snap(x,P): return min(P,key=lambda p: math.hypot(x[0]-p[0],x[1]-p[1]))
def same(x,t): return math.hypot(x[0]-t[0],x[1]-t[1])<0.015
