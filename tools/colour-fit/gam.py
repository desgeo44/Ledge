import math
exec(open('measure.py').read().split('def png')[0])
exec('def lin'+open('measure.py').read().split('def lin')[1].split('import colorsys')[0])
def ingamut(L,C,h):
    a=C*math.cos(math.radians(h)); b=C*math.sin(math.radians(h))
    l_=L+0.3963377774*a+0.2158037573*b; m_=L-0.1055613458*a-0.0638541728*b; s_=L-0.0894841775*a-1.2914855480*b
    l,m,s=l_**3,m_**3,s_**3
    r=4.0767416621*l-3.3077115913*m+0.2309699292*s; g=-1.2684380046*l+2.6097574011*m-0.3413193965*s; bl=-0.0041960863*l-0.7034186147*m+1.7076147010*s
    return all(-1e-4<=v<=1+1e-4 for v in (r,g,bl))
def maxC(L,h):
    lo,hi=0,.4
    for _ in range(20):
        m=(lo+hi)/2
        if ingamut(L,m,h): lo=m
        else: hi=m
    return lo
names=['tyler-seeyouagain','carti-location','sza-openarms','mac-woods','tyler-wharf','yachty-coldsunday','kanye-flashing','drake-janice','rema-calmdown','asap-punkrocky','snot-highiq','saintjhn-roses']
spot=[(88,36,5),(100,3,10),(14,46,71),(53,53,53),(1,59,55),(98,20,16),(97,0,62),(64,40,48),(37,60,2),(82,39,48),(26,30,129),(97,20,37)]
text=[(251,196,139),(254,191,180),(172,209,240),(205,205,205),(133,220,211),(254,191,178),(255,184,222),(229,197,207),(189,215,161),(247,191,200),(179,205,254),(255,188,195)]
import colorsys
for n,s,t in zip(names,spot,text):
    L,C,h=oklch(*s); tL,tC,th=oklch(*t)
    hh,ll,ss=colorsys.rgb_to_hls(*(v/255 for v in s))
    th_,tl,ts=colorsys.rgb_to_hls(*(v/255 for v in t))
    print('%-18s bg L%.3f C%.3f max%.3f (%.0f%%) HSL s%.2f l%.2f | text C%.3f max%.3f (%.0f%%) HSL s%.2f l%.2f'%(n,L,C,maxC(L,h),100*C/maxC(L,h) if maxC(L,h) else 0,ss,ll,tC,maxC(tL,th),100*tC/maxC(tL,th) if maxC(tL,th) else 0,ts,tl))
