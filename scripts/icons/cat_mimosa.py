"""Cat-holding-a-mimosa app icons as 1024x1024 SVG. Rendered by scripts/make-app-icons.sh."""
# Cat holding a mimosa: four icon styles, 1024x1024 SVG.
def flute(x, y, s=1.0, rim="#ffffff", glass="rgba(255,255,255,.35)", juice="#ffa31a", juice2="#ff7a00", stroke=None, sw=0):
    # bowl from y to y+260*s, stem to y+400*s, foot ellipse
    w = 120 * s
    h = 270 * s
    st = f' stroke="{stroke}" stroke-width="{sw}" stroke-linejoin="round"' if stroke else ''
    bowl = f"M{x-w/2},{y} L{x+w/2},{y} C{x+w/2},{y+h*0.75} {x+w*0.2},{y+h} {x},{y+h} C{x-w*0.2},{y+h} {x-w/2},{y+h*0.75} {x-w/2},{y} Z"
    lvl = y + h * 0.22
    liquid = f"M{x-w/2+4*s},{lvl} L{x+w/2-4*s},{lvl} C{x+w/2-4*s},{y+h*0.76} {x+w*0.19},{y+h-6*s} {x},{y+h-6*s} C{x-w*0.19},{y+h-6*s} {x-w/2+4*s},{y+h*0.76} {x-w/2+4*s},{lvl} Z"
    stem_top, stem_bot = y + h, y + h + 140 * s
    out = f'''
  <defs><linearGradient id="j{int(x)}" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{juice}"/><stop offset="1" stop-color="{juice2}"/></linearGradient></defs>
  <path d="{bowl}" fill="{glass}"{st}/>
  <path d="{liquid}" fill="url(#j{int(x)})"/>
  <circle cx="{x-18*s}" cy="{lvl+60*s}" r="{7*s}" fill="#fff" opacity=".7"/>
  <circle cx="{x+14*s}" cy="{lvl+110*s}" r="{5*s}" fill="#fff" opacity=".6"/>
  <circle cx="{x-4*s}" cy="{lvl+160*s}" r="{4*s}" fill="#fff" opacity=".5"/>
  <path d="M{x-w/2+14*s},{y+18*s} C{x-w/2+14*s},{y+h*0.6} {x-w*0.18},{y+h*0.86} {x-w*0.08},{y+h*0.92}" fill="none" stroke="#fff" stroke-opacity=".55" stroke-width="{9*s}" stroke-linecap="round"/>
  <rect x="{x-8*s}" y="{stem_top-4*s}" width="{16*s}" height="{stem_bot-stem_top+4*s}" rx="{8*s}" fill="{rim}"{st}/>
  <ellipse cx="{x}" cy="{stem_bot}" rx="{62*s}" ry="{16*s}" fill="{rim}"{st}/>
  <circle cx="{x+w/2-6*s}" cy="{y+2*s}" r="{30*s}" fill="#ff8c1a"/><circle cx="{x+w/2-6*s}" cy="{y+2*s}" r="{22*s}" fill="#ffb347"/>
  <path d="M{x+w/2-6*s},{y-20*s} L{x+w/2-6*s},{y+24*s} M{x+w/2-28*s},{y+2*s} L{x+w/2+16*s},{y+2*s}" stroke="#ff8c1a" stroke-width="{3*s}"/>'''
    return out

def cat(fur, ear_in, nose, eye, stroke=None, sw=0, belly=None, stripes=None, eyes="happy", blush=None, cx=430, cy=500):
    st = f' stroke="{stroke}" stroke-width="{sw}" stroke-linejoin="round" stroke-linecap="round"' if stroke else ''
    o = []
    # body
    o.append(f'<path d="M{cx-250},1024 C{cx-260},800 {cx-170},690 {cx},690 C{cx+170},690 {cx+260},800 {cx+250},1024 Z" fill="{fur}"{st}/>')
    if belly: o.append(f'<path d="M{cx-120},1024 C{cx-120},860 {cx-70},780 {cx},780 C{cx+70},780 {cx+120},860 {cx+120},1024 Z" fill="{belly}"/>')
    # ears
    o.append(f'<path d="M{cx-200},{cy-80} L{cx-175},{cy-300} L{cx-40},{cy-190} Z" fill="{fur}"{st}/>')
    o.append(f'<path d="M{cx+200},{cy-80} L{cx+175},{cy-300} L{cx+40},{cy-190} Z" fill="{fur}"{st}/>')
    o.append(f'<path d="M{cx-168},{cy-120} L{cx-160},{cy-250} L{cx-80},{cy-185} Z" fill="{ear_in}"/>')
    o.append(f'<path d="M{cx+168},{cy-120} L{cx+160},{cy-250} L{cx+80},{cy-185} Z" fill="{ear_in}"/>')
    # head
    o.append(f'<ellipse cx="{cx}" cy="{cy}" rx="245" ry="210" fill="{fur}"{st}/>')
    if stripes:
        for dx in (-40, 0, 40):
            o.append(f'<path d="M{cx+dx},{cy-205} L{cx+dx*0.8},{cy-150}" stroke="{stripes}" stroke-width="18" stroke-linecap="round"/>')
        o.append(f'<path d="M{cx-245},{cy+10} L{cx-190},{cy+20} M{cx-240},{cy+55} L{cx-190},{cy+55}" stroke="{stripes}" stroke-width="16" stroke-linecap="round"/>')
        o.append(f'<path d="M{cx+245},{cy+10} L{cx+190},{cy+20} M{cx+240},{cy+55} L{cx+190},{cy+55}" stroke="{stripes}" stroke-width="16" stroke-linecap="round"/>')
    # eyes
    if eyes == "happy":
        for ex in (cx-95, cx+95):
            o.append(f'<path d="M{ex-38},{cy+5} Q{ex},{cy-40} {ex+38},{cy+5}" fill="none" stroke="{eye}" stroke-width="20" stroke-linecap="round"/>')
    elif eyes == "open":
        for ex in (cx-95, cx+95):
            o.append(f'<ellipse cx="{ex}" cy="{cy-5}" rx="30" ry="40" fill="{eye}"/><circle cx="{ex+10}" cy="{cy-20}" r="11" fill="#fff"/>')
    elif eyes == "shades":
        o.append(f'<path d="M{cx-175},{cy-40} L{cx+175},{cy-40} L{cx+160},{cy+30} Q{cx+95},{cy+60} {cx+30},{cy+20} L{cx},{cy-5} L{cx-30},{cy+20} Q{cx-95},{cy+60} {cx-160},{cy+30} Z" fill="#14141a"/>')
        o.append(f'<path d="M{cx-140},{cy-20} L{cx-90},{cy-20}" stroke="#fff" stroke-opacity=".5" stroke-width="10" stroke-linecap="round"/>')
    if blush:
        o.append(f'<ellipse cx="{cx-150}" cy="{cy+70}" rx="34" ry="20" fill="{blush}"/><ellipse cx="{cx+150}" cy="{cy+70}" rx="34" ry="20" fill="{blush}"/>')
    # nose + mouth
    o.append(f'<path d="M{cx-22},{cy+50} L{cx+22},{cy+50} L{cx},{cy+76} Z" fill="{nose}" stroke="{nose}" stroke-width="10" stroke-linejoin="round"/>')
    o.append(f'<path d="M{cx},{cy+80} Q{cx-10},{cy+115} {cx-45},{cy+105} M{cx},{cy+80} Q{cx+10},{cy+115} {cx+45},{cy+105}" fill="none" stroke="{eye}" stroke-width="10" stroke-linecap="round"/>')
    # whiskers
    for side in (-1, 1):
        for k, dy in enumerate((-8, 22)):
            o.append(f'<path d="M{cx+side*130},{cy+60+dy} L{cx+side*235},{cy+40+dy*1.6}" stroke="{eye}" stroke-opacity=".55" stroke-width="7" stroke-linecap="round"/>')
    return "\n  ".join(o)

def paw(x, y, fur, toe, stroke=None, sw=0):
    st = f' stroke="{stroke}" stroke-width="{sw}"' if stroke else ''
    return f'''<path d="M{x-150},{y+210} C{x-120},{y+120} {x-80},{y+60} {x-20},{y+40}" stroke="{fur}" stroke-width="86" stroke-linecap="round" fill="none"/>
  <ellipse cx="{x}" cy="{y+20}" rx="64" ry="54" fill="{fur}"{st}/>
  <path d="M{x-22},{y-20} L{x-22},{y+6} M{x+4},{y-26} L{x+4},{y+4} M{x+30},{y-18} L{x+30},{y+8}" stroke="{toe}" stroke-width="8" stroke-linecap="round"/>'''

def icon(bg, body):
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">{bg}\n  {body}\n</svg>'

# Final: Midnight, polished. Glow behind the head so the black cat reads at small sizes; rim light; stars.
def midnight(size_note=""):
    bg = '''<defs>
    <radialGradient id="bg" cx=".45" cy=".42" r=".85"><stop offset="0" stop-color="#11734f"/><stop offset=".55" stop-color="#06301f"/><stop offset="1" stop-color="#021009"/></radialGradient>
    <radialGradient id="glow" cx=".5" cy=".5" r=".5"><stop offset="0" stop-color="#2fd896" stop-opacity=".55"/><stop offset="1" stop-color="#2fd896" stop-opacity="0"/></radialGradient>
  </defs>
  <rect width="1024" height="1024" fill="url(#bg)"/>
  <circle cx="440" cy="520" r="420" fill="url(#glow)"/>
  <circle cx="842" cy="168" r="58" fill="#f7e7b4"/><circle cx="868" cy="150" r="52" fill="#0a3a27" opacity=".0"/>
  <path d="M150,170 l6,16 16,6 -16,6 -6,16 -6,-16 -16,-6 16,-6z" fill="#f7e7b4" opacity=".85"/>
  <path d="M690,110 l4,10 10,4 -10,4 -4,10 -4,-10 -10,-4 10,-4z" fill="#f7e7b4" opacity=".7"/>'''
    body = cat("#15161b", "#4a3040", "#ef8aa3", "#f7d35a", eyes="open", stroke="#2a8f68", sw=6)
    body += flute(760, 330, 1.0, rim="#f7e7b4", glass="rgba(247,231,180,.22)")
    body += paw(760, 640, "#15161b", "#45474f", stroke="#2a8f68", sw=6)
    return icon(bg, body)


def brunch():
    return icon('<defs><linearGradient id="bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#d9fbe9"/><stop offset="1" stop-color="#9eeac6"/></linearGradient></defs><rect width="1024" height="1024" fill="url(#bg)"/>',
        cat("#f39a3d", "#ffc7b8", "#e2557a", "#3a2618", stripes="#d9731f", belly="#ffe2c2", blush="#ff8f8f")
        + flute(760, 330, 1.0, rim="#ffffff", glass="rgba(255,255,255,.55)") + paw(760, 640, "#f39a3d", "#c9661c"))

def sunset():
    return icon('<defs><linearGradient id="bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#ffd27a"/><stop offset=".55" stop-color="#ff8a5c"/><stop offset="1" stop-color="#ff4f7b"/></linearGradient></defs><rect width="1024" height="1024" fill="url(#bg)"/>',
        cat("#fffaf3", "#ffb3c1", "#ff6f91", "#3a2a2a", eyes="shades", blush="#ffb3a7")
        + flute(760, 330, 1.0, rim="#ffffff", glass="rgba(255,255,255,.45)", juice="#ffb52e", juice2="#ff8a00") + paw(760, 640, "#fffaf3", "#e6cfc0"))

def line():
    w = "#ffffff"
    return icon('<rect width="1024" height="1024" fill="#0b7f57"/>',
        cat("#0b7f57", "#0b7f57", w, w, stroke=w, sw=22)
        + flute(760, 330, 1.0, rim="#0b7f57", glass="#0b7f57", stroke=w, sw=18, juice="#ffb347", juice2="#ff8c1a")
        + paw(760, 640, "#0b7f57", w, stroke=w, sw=20))

ICONS = {"midnight": midnight, "brunch": brunch, "sunset": sunset, "line": line}

if __name__ == "__main__":
    import sys
    out = sys.argv[1]
    for name, make in ICONS.items():
        open(f"{out}/{name}.svg", "w").write(make())
