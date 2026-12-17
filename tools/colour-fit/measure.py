import zlib,struct,math,sys
from collections import Counter
def png(path):
    d=open(path,'rb').read(); i=8; idat=b''
    while i<len(d):
        n=struct.unpack('>I',d[i:i+4])[0]; t=d[i+4:i+8]; c=d[i+8:i+8+n]
        if t==b'IHDR': w,h,bd,ct=struct.unpack('>IIBB',c[:10])
        if t==b'IDAT': idat+=c
        i+=12+n
    raw=zlib.decompress(idat); bpp={0:1,2:3,4:2,6:4}[ct]; rows=[]; prev=bytearray(w*bpp); p=0
    for y in range(h):
        f=raw[p]; p+=1; line=bytearray(raw[p:p+w*bpp]); p+=w*bpp
        for x in range(len(line)):
            a=line[x-bpp] if x>=bpp else 0; b=prev[x]; c=prev[x-bpp] if x>=bpp else 0
            if f==1: line[x]=(line[x]+a)&255
            elif f==2: line[x]=(line[x]+b)&255
            elif f==3: line[x]=(line[x]+(a+b)//2)&255
            elif f==4:
                pa,pb,pc=abs(b-c),abs(a-c),abs(a+b-2*c); pr=a if pa<=pb and pa<=pc else (b if pb<=pc else c); line[x]=(line[x]+pr)&255
        rows.append(bytes(line)); prev=line
    return w,h,bpp,rows
def lin(c): c/=255; return c/12.92 if c<=0.04045 else ((c+0.055)/1.055)**2.4
def oklch(r,g,b):
    r,g,b=lin(r),lin(g),lin(b)
    l=(0.4122214708*r+0.5363325363*g+0.0514459929*b)**(1/3); m=(0.2119034982*r+0.6806995451*g+0.1073969566*b)**(1/3); s=(0.0883024619*r+0.2817188376*g+0.6299787005*b)**(1/3)
    L=0.2104542553*l+0.7936177850*m-0.0040720468*s; A=1.9779984951*l-2.4285922050*m+0.4505937099*s; B=0.0259040371*l+0.7827717662*m-0.8086757660*s
    return L,math.hypot(A,B),math.degrees(math.atan2(B,A))%360
import colorsys
names=['tyler-seeyouagain','carti-location','sza-openarms','mac-woods','tyler-wharf','yachty-coldsunday','kanye-flashing','drake-janice','rema-calmdown','asap-punkrocky','snot-highiq','saintjhn-roses']
import os
D=os.environ.get('SCREENSHOTS', 'screenshots') + '/'   # folder of lyrics-screen screenshots
for k,n in enumerate(names):
    w,h,bpp,rows=png(D+'%d.png'%(35+k))
    px=lambda x,y: tuple(rows[y][x*bpp:x*bpp+3])
    # background: most common colour in top band
    cnt=Counter(px(x,y) for y in range(0,h//2,2) for x in range(0,w,2))
    bg=cnt.most_common(1)[0][0]
    # text: most common colour with lightness well above bg, in top band
    bl=oklch(*bg)[0]
    tc=Counter(p for p in cnt.elements() if oklch(*p)[0]>bl+0.3)
    tx=tc.most_common(1)[0][0] if tc else None
    # find player bar: first row from top where pixel (x=w-5) is black-ish below bg region
    by=next(y for y in range(h//3,h) if px(w//2,y)==(0,0,0) or sum(px(w//2,y))<10)
    print(n, 'bg',bg,'%.3f %.3f %.0f'%oklch(*bg),'| text',tx,'%.3f %.3f %.0f'%oklch(*tx) if tx else '', '| bar y',by,'h',h)
