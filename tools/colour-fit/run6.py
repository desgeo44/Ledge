exec(open('fit6.py').read())
import sys
new=[n for n in NAMES if n.startswith('p2_')]; old=[n for n in NAMES if not n.startswith('p2_')]
print(len(NAMES),'covers;',len(palette(NAMES)),'distinct Spotify colours (was',len(palette(old)),')',flush=True)
P5=json.load(open('fit5_params.json')); pal5=palette(old)
print('current app model on the 64 unseen: exact %d/64, family %d/64'%(sum(same(snap(pred(n,P5),pal5),tgt[n]) for n in new),sum(family_hit(snap(pred(n,P5),pal5),tgt[n]) for n in new)),flush=True)
best=None
for s in range(3):
    P,pal=fit(NAMES,s,4000)
    sc=sum(same(snap(pred(n,P),pal),tgt[n]) for n in NAMES)
    if best is None or sc>best[0]: best=(sc,P,pal)
sc,P,pal=best; json.dump(P,open('fit6_params.json','w'))
print('refit on all 126: exact %d/%d, family %d/%d'%(sc,len(NAMES),sum(family_hit(snap(pred(n,P),pal),tgt[n]) for n in NAMES),len(NAMES)),flush=True)
rnd=random.Random(7); order=NAMES[:]; rnd.shuffle(order)
ex=fm=0
for k in range(10):
    test=order[k::10]; train=[n for n in NAMES if n not in test]
    Q,pl=fit(train,k,2500)
    for n in test:
        x=snap(pred(n,Q),pl); ex+=same(x,tgt[n]); fm+=family_hit(x,tgt[n])
    print('fold',k,flush=True)
print('10-fold unseen: exact %d/%d, family %d/%d'%(ex,len(NAMES),fm,len(NAMES)),flush=True)
