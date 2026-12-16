"""Renders the torn-ticket app icon (1024x1024, opaque).
Usage: python3 scripts/make-ticket-icon.py <out.png> <coral|ocean|forest|midnight>"""
import numpy as np, math, sys
from PIL import Image, ImageDraw, ImageFilter
S=1024; K=4; W=S*K
def grad(c1,c2,angle):
    y,x=np.mgrid[0:W,0:W]/W; a=math.radians(angle); t=x*math.cos(a)+y*math.sin(a); t=(t-t.min())/(t.max()-t.min())
    c1=np.array(c1,float);c2=np.array(c2,float); return Image.fromarray((c1*(1-t[...,None])+c2*t[...,None]).astype(np.uint8),'RGB').convert('RGBA')
def glow(img,c,r,col,alpha):
    y,x=np.mgrid[0:W,0:W]; d=np.sqrt((x-c[0])**2+(y-c[1])**2)/r; a=np.clip(1-d,0,1)**2*alpha
    l=np.zeros((W,W,4),np.uint8); l[...,:3]=col; l[...,3]=(a*255).astype(np.uint8); return Image.alpha_composite(img,Image.fromarray(l,'RGBA'))

def render(bg1,bg2,paper,accent,soft,out,tilt=-14,gap=0.05):
    img=grad(bg1,bg2,115); img=glow(img,(W*0.15,W*0.05),W*1.0,(255,235,190),0.45)
    x0,x1=W*0.14,W*0.86; y0,y1=W*0.33,W*0.67; mid=W*0.53; tooth=W*0.028; n=8
    zig=[(mid+(tooth if i%2 else -tooth),y0+(y1-y0)*i/n) for i in range(n+1)]
    tick=Image.new('RGBA',(W,W),(0,0,0,0)); masks=[]
    for side in (0,1):
        m=Image.new('L',(W,W),0); d=ImageDraw.Draw(m)
        d.rounded_rectangle((x0,y0,x1,y1),radius=W*0.055,fill=255)
        nr=W*0.05; d.ellipse((x0-nr,W*0.5-nr,x0+nr,W*0.5+nr),fill=0); d.ellipse((x1-nr,W*0.5-nr,x1+nr,W*0.5+nr),fill=0)
        cut=Image.new('L',(W,W),0); cd=ImageDraw.Draw(cut)
        if side==0: cd.polygon([(0,0)]+zig+[(0,W)],fill=255)   # keep left of zigzag
        else: cd.polygon([(W,0)]+zig+[(W,W)],fill=255)
        from PIL import ImageChops; m=ImageChops.multiply(m,cut)
        dx=-W*gap/2 if side==0 else W*gap/2; dy=-W*0.012 if side==0 else W*0.012
        m=m.transform((W,W),Image.AFFINE,(1,0,-dx,0,1,-dy),resample=Image.BICUBIC); masks.append((m,dx,dy))
    for m,dx,dy in masks:
        layer=Image.new('RGBA',(W,W),paper+(0,)); layer.putalpha(m); tick=Image.alpha_composite(tick,layer)
    d=ImageDraw.Draw(tick)
    # left half: paper plane glyph
    m0,dx,dy=masks[0]; ox,oy=dx,dy
    cx,cy=W*0.33+ox,W*0.5+oy; s=W*0.11
    d.polygon([(cx-s,cy-s*0.15),(cx+s,cy-s*0.55),(cx-s*0.2,cy+s*0.55)],fill=accent)
    d.polygon([(cx-s*0.2,cy+s*0.55),(cx+s,cy-s*0.55),(cx-s*0.05,cy+s*0.05)],fill=soft)
    # right half: lines
    m1,dx,dy=masks[1]
    for i,(w,c) in enumerate([(0.17,accent),(0.12,soft),(0.15,soft)]):
        yy=W*(0.43+i*0.07)+dy; xs=W*0.62+dx
        d.rounded_rectangle((xs,yy,xs+W*w,yy+W*0.032),radius=W*0.016,fill=c)
    tick=tick.rotate(-tilt,center=(W*0.5,W*0.5),resample=Image.BICUBIC)
    sh=Image.new('RGBA',(W,W),(60,10,20,0)); sh.putalpha(tick.getchannel('A').filter(ImageFilter.GaussianBlur(W*0.025)).point(lambda v:v*95//255))
    img=Image.alpha_composite(img,sh.transform((W,W),Image.AFFINE,(1,0,0,0,1,-W*0.03)))
    img=Image.alpha_composite(img,tick)
    img.resize((S,S),Image.LANCZOS).convert('RGB').save(out)


PALETTES = {
    "coral": ((255, 84, 104), (255, 168, 76), (255, 92, 104, 255), (255, 196, 170, 255)),
    "ocean": ((16, 26, 70), (0, 150, 170), (0, 138, 160, 255), (170, 220, 225, 255)),
    "forest": ((20, 90, 70), (60, 200, 140), (14, 120, 90, 255), (170, 225, 200, 255)),
    "midnight": ((12, 12, 36), (70, 50, 140), (98, 70, 200, 255), (200, 190, 240, 255)),
}
bg1, bg2, accent, soft = PALETTES[sys.argv[2]]
render(bg1, bg2, (255, 250, 243), accent, soft, sys.argv[1])
