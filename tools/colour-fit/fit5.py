exec(open('base5.py').read())
ANCH=12
def hw(W,h):
    x=(h%360)/30; i=int(x)%ANCH; t=x-int(x); return W[i]*(1-t)+W[(i+1)%ANCH]*t
def pred(n,P):
    W,p,tL,k,g,c0,c1,al=P
    best=None
    for area,L,C,h in stats[n]:
        if area<0.003: continue
        sc=C**al*area**p*math.exp(-k*(L-tL)**2)*hw(W,h)
        if best is None or sc>best[0]: best=(sc,C,h)
    if best is None or best[0]<g: return (0,0)
    sc,C,h=best; v=min(1,max(0,(C-c0)/c1)); Cb=MAXC[int(h)%360]*v
    return (Cb*math.cos(math.radians(h)),Cb*math.sin(math.radians(h)))
def obj(P,names,pal):
    hits=0;e=0
    for n in names:
        x=snap(pred(n,P),pal); t=tgt[n]; d=math.hypot(x[0]-t[0],x[1]-t[1]); hits+=d<0.015; e+=min(math.hypot(pred(n,P)[0]-t[0],pred(n,P)[1]-t[1]),0.15)
    return hits-0.5*e
def fit(names,seed=0,iters=3000):
    pal=palette(names); rnd=random.Random(seed)
    P=[[1.0]*ANCH,0.3,0.5,5,0.02,0.02,0.07,1.0]; best=obj(P,names,pal)
    for it in range(iters):
        Q=[list(P[0])]+P[1:]; r=rnd.randrange(8)
        if r==0: i=rnd.randrange(ANCH); Q[0][i]=max(0.02,min(1.5,Q[0][i]*math.exp(rnd.gauss(0,0.5))))
        elif r==1: Q[1]=max(0,min(1,Q[1]+rnd.gauss(0,0.1)))
        elif r==2: Q[2]=max(0.2,min(0.8,Q[2]+rnd.gauss(0,0.05)))
        elif r==3: Q[3]=max(0,min(40,Q[3]+rnd.gauss(0,4)))
        elif r==4: Q[4]=max(0,Q[4]*math.exp(rnd.gauss(0,0.4)) if Q[4]>0 else 0.005)
        elif r==5: Q[5]=max(0,min(0.06,Q[5]+rnd.gauss(0,0.008)))
        elif r==6: Q[6]=max(0.01,min(0.15,Q[6]+rnd.gauss(0,0.01)))
        else: Q[7]=max(0.3,min(3,Q[7]+rnd.gauss(0,0.2)))
        o=obj(Q,names,pal)
        if o>=best: best,P=o,Q
    return P,pal
def family_hit(x,t):
    tc=math.hypot(*t); c=math.hypot(*x)
    if tc<0.035: return c<0.045
    if c<0.02: return False
    return abs((math.degrees(math.atan2(x[1],x[0]))-math.degrees(math.atan2(t[1],t[0]))+180)%360-180)<=25
