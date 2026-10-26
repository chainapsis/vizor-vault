#!/usr/bin/env python3
"""Index ordered host frames without claiming native motion acceptance."""
import argparse
import csv
from collections import defaultdict
import html
import json
from pathlib import Path
from PIL import Image, ImageDraw


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    args = parser.parse_args()
    root = args.directory
    doc = json.loads((root/'frames.json').read_text())
    groups = defaultdict(list)
    for frame in doc['frames']:
        assert (root/frame['file']).is_file(), frame['file']
        groups[(frame['scenario'], frame['viewport'])].append(frame)
    rows = []
    with (root/'frame-order.csv').open('w', newline='') as f:
        writer = csv.writer(f)
        writer.writerow(['scenario','viewport','frame','time_ms','app_busy','back_enabled','qr_changing','network_busy','file'])
        for key, frames in groups.items():
            frames.sort(key=lambda x:x['frame'])
            assert [x['time_ms'] for x in frames] == list(range(0,len(frames)*16,16)), key
            for x in frames:
                s=x['renderState']
                writer.writerow([*key,x['frame'],x['time_ms'],s['appBusy'],s['backEnabled'],s['qrChanging'],s['networkBusy'],x['file']])
            width, height = 184, 420
            sheet=Image.new('RGB',(width*8,height),'#e9e9e5');draw=ImageDraw.Draw(sheet)
            for col,index in enumerate([0,1,5,10,11,15,25,35]):
                x=frames[index]; image=Image.open(root/x['file']).convert('RGB');image.thumbnail((width,height-35))
                sheet.paste(image,(col*width,30));draw.text((col*width+4,5),f"{x['time_ms']} ms",fill='#202b2b')
            name=f'{key[0]}-{key[1]}-contact.jpg';sheet.save(root/name,quality=85)
            rows.append(f'<article><h2>{html.escape(" / ".join(key))}</h2><a href="{name}"><img loading="lazy" src="{name}" alt="Ordered eight-frame contact sheet"></a></article>')
    data=json.dumps(doc['frames']).replace('</','<\\/')
    page='''<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Vault Settings — controlled host frames</title>
<style>body{margin:32px auto;max-width:1440px;padding:0 20px;background:#f8f7f3;color:#202b2b;font:16px system-ui}img{max-width:100%}article{padding:20px 0;border-top:1px solid #bbb}button,select,input{font:inherit;padding:8px}#viewer{display:grid;grid-template-columns:minmax(180px,340px) 1fr;gap:24px}#screen{max-height:700px}pre{white-space:pre-wrap;max-height:650px;overflow:auto}small{display:block;margin:12px 0}</style>
<h1>Vizor Vault · Settings transitions</h1><p>Production source __SOURCE__. DPR 3. Host Flutter frames at 16 ms with a 160 ms controlled service reply. Native prompts, camera and device frame timing are unverified.</p><p><a href="frames.json">Frame evidence</a> · <a href="frame-order.csv">Frame order</a></p>
<label>Sequence <select id="sequence"></select></label><label>Frame <input id="frame" type="range" min="0" max="35" value="0"></label><button id="play">Play</button><small id="caption"></small><div id="viewer"><img id="screen" alt="Captured production Settings"><pre id="state"></pre></div>'''
    page = page.replace('__SOURCE__', html.escape(doc['production_revision']))
    page+=''.join(rows)+f'<script>const frames={data};'+'''const keys=[...new Set(frames.map(x=>x.scenario+" / "+x.viewport))];const seq=document.querySelector('#sequence'),slider=document.querySelector('#frame');keys.forEach(k=>seq.add(new Option(k,k)));let timer;function show(){const xs=frames.filter(x=>x.scenario+" / "+x.viewport===seq.value);const x=xs[+slider.value];document.querySelector('#screen').src=x.file;document.querySelector('#caption').textContent=x.time_ms+" ms · frame "+x.frame+" · reply "+(x.replyReleased?"released":"pending");document.querySelector('#state').textContent=JSON.stringify(x.renderState,null,2)}seq.onchange=show;slider.oninput=show;document.querySelector('#play').onclick=()=>{clearInterval(timer);slider.value=0;show();timer=setInterval(()=>{if(+slider.value>=35){clearInterval(timer);return}slider.value=+slider.value+1;show()},16)};show();</script></html>'''
    (root/'index.html').write_text(page)
    print(json.dumps({'sequences':len(groups),'frames':len(doc['frames']),'contact_sheets':len(rows)}))

if __name__=='__main__':
    main()
