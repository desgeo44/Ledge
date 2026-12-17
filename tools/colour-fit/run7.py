exec(open('fit6.py').read())
# total share of coloured pixels per cover (each pixel counted once: windows are 3 bins wide)
share={n:sum(w[0] for w in stats[n])/3 for n in NAMES}
def pred2(n,P):
    W,p,tL,k,g,c0,c1,al,s0=P
    best=None
    for area,L,C,h in stats[n]:
        if area<0.003: continue
        sc=C**al*area**p*math.exp(-k*(L-tL)**2)*hw(W,h)
        if best is None or sc>best[0]: best=(sc,C,h)
    if best is None or (best[0]<g and share[n]<s0): return (0,0)
    sc,C,h=best; v=min(1,max(0,(C-c0)/c1)); Cb=MAXC[int(h)%360]*v
    return (Cb*math.cos(math.radians(h)),Cb*math.sin(math.radians(h)))
def obj2(P,names,pal):
    r=0
    for n in names:
        q=pred2(n,P); t=tgt[n]
        r+=(math.hypot(snap(q,pal)[0]-t[0],snap(q,pal)[1]-t[1])<0.015)+0.7*family_hit(snap(q,pal),t)-0.5*min(math.hypot(q[0]-t[0],q[1]-t[1]),0.15)
    return r
def fit2(names,seed,iters):
    pal=palette(names); rnd=random.Random(seed)
    P=json.load(open('fit6_params.json'))+[1.0]; best=obj2(P,names,pal)
    for it in range(iters):
        Q=[list(P[0])]+P[1:]; r=rnd.randrange(9)
        if r==0: i=rnd.randrange(ANCH); Q[0][i]=max(0.02,min(1.5,Q[0][i]*math.exp(rnd.gauss(0,0.5))))
        elif r==1: Q[1]=max(0,min(1,Q[1]+rnd.gauss(0,0.1)))
        elif r==2: Q[2]=max(0.2,min(0.8,Q[2]+rnd.gauss(0,0.05)))
        elif r==3: Q[3]=max(0,min(40,Q[3]+rnd.gauss(0,4)))
        elif r==4: Q[4]=max(0,Q[4]*math.exp(rnd.gauss(0,0.4)) if Q[4]>0 else 0.005)
        elif r==5: Q[5]=max(0,min(0.06,Q[5]+rnd.gauss(0,0.008)))
        elif r==6: Q[6]=max(0.01,min(0.15,Q[6]+rnd.gauss(0,0.01)))
        elif r==7: Q[7]=max(0.3,min(3,Q[7]+rnd.gauss(0,0.2)))
        else: Q[8]=max(0.01,min(1.0,Q[8]*math.exp(rnd.gauss(0,0.4))))
        o=obj2(Q,names,pal)
        if o>=best: best,P=o,Q
    return P,pal
rnd=random.Random(7); order=NAMES[:]; rnd.shuffle(order)
ex=fm=0
for k in range(10):
    test=order[k::10]; train=[n for n in NAMES if n not in test]
    Q,pl=fit2(train,k,2500)
    for n in test:
        x=snap(pred2(n,Q),pl); ex+=same(x,tgt[n]); fm+=family_hit(x,tgt[n])
print('new grey rule, 10-fold unseen: exact %d/126, family %d/126'%(ex,fm),flush=True)
P,pal=fit2(NAMES,0,5000); json.dump(P,open('fit7_params.json','w'))
print('fit on all: exact %d/126, family %d/126'%(sum(same(snap(pred2(n,P),pal),tgt[n]) for n in NAMES),sum(family_hit(snap(pred2(n,P),pal),tgt[n]) for n in NAMES)))
print(P)
