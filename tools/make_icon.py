# Draws the app icon (a 0-7000 rpm tach face) and renders every Android size.
# Needs Python with Playwright: python make_icon.py  (writes res/ and PNGs here)
import math, sys
from playwright.sync_api import sync_playwright

SWEEP=345.0; LO=700.0; HI=7000.0
START=90+(360-SWEEP)/2   # canvas degrees, 0 = 3 o'clock, clockwise

def ang(v): return math.radians(START+(v-LO)/(HI-LO)*SWEEP)
def pt(cx,cy,r,a): return (cx+r*math.cos(a), cy+r*math.sin(a))

def dial(cx,cy,R,labels=True,rpm=True):
    o=[]
    o.append(f'<circle cx="{cx}" cy="{cy}" r="{R}" fill="url(#bezel)"/>')
    o.append(f'<circle cx="{cx}" cy="{cy}" r="{R*0.955}" fill="#3a3a3c"/>')
    o.append(f'<circle cx="{cx}" cy="{cy}" r="{R*0.93}" fill="url(#face)"/>')
    # red line 6000-7000
    r_arc=R*0.80; a0=ang(6000); a1=ang(7000)
    x0,y0=pt(cx,cy,r_arc,a0); x1,y1=pt(cx,cy,r_arc,a1)
    o.append(f'<path d="M{x0:.3f},{y0:.3f} A{r_arc},{r_arc} 0 0 1 {x1:.3f},{y1:.3f}" stroke="#d32f2f" stroke-width="{R*0.07:.3f}" fill="none"/>')
    v=LO
    while v<=HI+0.1:
        a=ang(v); major=abs(v%1000)<0.1; half=abs(v%500)<0.1
        if major or half:
            ri=R*(0.70 if major else 0.76); ro=R*0.86
            x0,y0=pt(cx,cy,ri,a); x1,y1=pt(cx,cy,ro,a)
            w=R*(0.045 if major else 0.025)
            o.append(f'<line x1="{x0:.3f}" y1="{y0:.3f}" x2="{x1:.3f}" y2="{y1:.3f}" stroke="#f3ead2" stroke-width="{w:.3f}" stroke-linecap="butt"/>')
        if major and labels:
            x,y=pt(cx,cy,R*0.53,a)
            o.append(f'<text x="{x:.3f}" y="{y:.3f}" font-family="DejaVu Sans, Arial, sans-serif" font-weight="700" font-size="{R*0.20:.3f}" fill="#f3ead2" text-anchor="middle" dominant-baseline="central">{int(v/1000)}</text>')
        v+=500 if v%500==0 else (500-v%500)
    if rpm:
        o.append(f'<text x="{cx}" y="{cy-R*0.24:.3f}" font-family="DejaVu Sans, Arial, sans-serif" font-weight="700" font-size="{R*0.11:.3f}" fill="#bdb6a3" text-anchor="middle" letter-spacing="{R*0.01:.3f}">RPM</text>')
    # needle between 4 and 5
    a=ang(4450)
    x1,y1=pt(cx,cy,R*0.82,a); x0,y0=pt(cx,cy,-R*0.18,a)
    o.append(f'<line x1="{x0:.3f}" y1="{y0:.3f}" x2="{x1:.3f}" y2="{y1:.3f}" stroke="#ff3b30" stroke-width="{R*0.055:.3f}" stroke-linecap="round"/>')
    o.append(f'<circle cx="{cx}" cy="{cy}" r="{R*0.10:.3f}" fill="url(#hub)"/>')
    return '\n'.join(o)

DEFS='''<defs>
<linearGradient id="bezel" x1="0" y1="0" x2="1" y2="1">
 <stop offset="0" stop-color="#f4f4f4"/><stop offset="0.45" stop-color="#9a9a9a"/>
 <stop offset="0.55" stop-color="#d9d9d9"/><stop offset="1" stop-color="#5c5c5c"/></linearGradient>
<radialGradient id="face" cx="0.5" cy="0.4" r="0.65">
 <stop offset="0" stop-color="#26262a"/><stop offset="1" stop-color="#0b0b0c"/></radialGradient>
<radialGradient id="hub" cx="0.4" cy="0.35" r="0.7">
 <stop offset="0" stop-color="#e6e6e6"/><stop offset="1" stop-color="#4a4a4a"/></radialGradient>
</defs>'''
BG="#1c1c1e"

def svg(kind):
    if kind=='play':      # full square, Play applies its own mask
        body=f'<rect width="108" height="108" fill="{BG}"/>'+dial(54,54,46)
    elif kind=='legacy':  # round icon on transparent
        body=dial(54,54,53)
    elif kind=='fg':      # adaptive foreground: keep inside the 66 dp safe circle
        body=dial(54,54,33)
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 108 108" width="SIZE" height="SIZE">{DEFS}{body}</svg>'

jobs=[('play',512,'play_store_512.png')]
for d,s in [('mdpi',48),('hdpi',72),('xhdpi',96),('xxhdpi',144),('xxxhdpi',192)]:
    jobs.append(('legacy',s,f'res/mipmap-{d}/ic_launcher.png'))
for d,s in [('mdpi',108),('hdpi',162),('xhdpi',216),('xxhdpi',324),('xxxhdpi',432)]:
    jobs.append(('fg',s,f'res/mipmap-{d}/ic_launcher_foreground.png'))
jobs.append(('play',1024,'preview_1024.png'))
import os
with sync_playwright() as p:
    b=p.chromium.launch(); pg=b.new_page(device_scale_factor=1)
    for kind,size,out in jobs:
        os.makedirs(os.path.dirname(out) or '.',exist_ok=True)
        pg.set_viewport_size({'width':size,'height':size})
        pg.set_content('<html><body style="margin:0;background:transparent">'+svg(kind).replace('SIZE',str(size))+'</body></html>')
        pg.locator('svg').screenshot(path=out, omit_background=(kind!='play'))
    b.close()
print('ok')
