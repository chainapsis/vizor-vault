#!/usr/bin/env python3
"""Index the fixed sixteen native-owned public-fixture catalog entries."""
import argparse
from collections import Counter
import html
import json
from pathlib import Path
import struct
import subprocess

PROFILES = {'light': 'light', 'dark': 'dark', 'dense-light': 'dense_light', 'dense-dark': 'dense_dark'}
LOOKUP = {'create-words-warning': 'create-words', 'passphrase-setup': 'passphrase-entry',
          'account-connect-background': 'privacy-cover'}
TITLES = {'create-words': 'Write down your recovery words', 'create-words-warning': 'Write down your recovery words',
          'create-confirm': 'Confirm your backup', 'restore-entry': 'Restore wallet', 'restore-invalid': 'Restore wallet',
          'passphrase-setup': 'Open a passphrase wallet', 'recovery-words': 'Your recovery words',
          'privacy-cover': 'Vizor Vault', 'account-connect-background': 'Vizor Vault'}


def write(path, value):
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False) + '\n')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--baseline', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--source', required=True)
    parser.add_argument('--label', default='Vault native catalogue')
    args = parser.parse_args()
    out = args.output.resolve()
    baseline = json.loads(args.baseline.read_text())
    entries = [e for e in baseline['entries'] if e.get('capture_owner') == 'Advanced: native platform catalog']
    assert len(entries) == 16 and len({(e['flow'], e['screen_id']) for e in entries}) == 16
    states = {'ios': {}, 'android': {}}
    for p in (out / 'ios').glob('*.json'):
        d = json.loads(p.read_text())
        if isinstance(d, dict) and 'screen_id' in d:
            states['ios'].setdefault(d['screen_id'], {})[d['profile']] = d
    for p in (out / 'android').glob('polish-*-metrics-*.json'):
        for d in json.loads(p.read_text()):
            states['android'].setdefault(d['screen_id'], {})[d['profile']] = d
    qa_path = out / 'work/image-qa.json'
    qa = json.loads(qa_path.read_text()) if qa_path.exists() else {'excluded_os_images': []}
    rejected = set(qa['excluded_os_images'])
    variants = {'ios': [], 'android': []}
    referenced = set()
    for platform in states:
        for base in entries:
            sid = base['screen_id']; lookup = LOOKUP.get(sid, sid)
            e = {k: base[k] for k in ['flow', 'step', 'screen_id', 'state', 'title']}
            e.update(title=TITLES.get(sid, e['title']), platform=platform, segments={}, actual_geometry={}, profile_missing={})
            for profile, key in PROFILES.items():
                metric = states[platform].get(lookup, {}).get(profile)
                files = sorted((out/platform).glob(f'polish-{platform}-{lookup}-{profile}-s*.png'),
                               key=lambda p: int(p.stem.rsplit('-s', 1)[1]))
                direct = out/platform/f'polish-{platform}-{lookup}-{profile}.png'
                if not files and direct.exists(): files = [direct]
                files = [p for p in files if str(p.relative_to(out)) not in rejected]
                if files:
                    names = [str(p.relative_to(out)) for p in files]
                    e[key] = names[0] if len(names) == 1 else names
                    e['segments'][key] = names; referenced.update(names)
                    if metric:
                        if platform == 'android':
                            metric = dict(metric)
                            metric['configured_font_scale'] = metric.pop('actual_body_text_scale', None)
                            metric['rendered_scale_note'] = 'API36 nonlinear font scaling: configured scale is not a measured uniform glyph ratio; see header_geometry font_px.'
                        e['actual_geometry'][key] = metric
                else:
                    if platform == 'ios' and 'auth' in sid or platform == 'ios' and sid in {'remove-passcode', 'auto-close-disable-passcode'}:
                        reason = 'Actual devicePasscode access-control probes returned LocalAuthentication -1020 before any OS sheet appeared. No OS pending/denied/error prompt was fabricated.'
                    elif platform == 'android' and sid in {'auto-close-disable-passcode', 'remove-passcode'}:
                        reason = ('OS capture policy redacted the actual system credential window; raw observation is preserved under work, not promoted.'
                                  if str(direct.relative_to(out)) in rejected else
                                  (metric or {}).get('missing', 'No capturable system credential window was observed.'))
                    else:
                        reason = 'No supported real protected-custody key on this disposable emulator; the actual OS protected-key pending/denied/error route was not fabricated or replaced with a synthetic prompt.'
                    e['profile_missing'][key] = reason
            keyboard = {}
            if platform == 'ios':
                for profile, key in PROFILES.items():
                    p = out/platform/f'polish-ios-{lookup}-{profile}-keyboard.png'
                    if p.exists(): keyboard[key] = str(p.relative_to(out)); referenced.add(str(p.relative_to(out)))
            if keyboard: e['system_keyboard'] = keyboard
            if sid == 'passphrase-setup':
                e['actual_route'] = 'Settings > Open a passphrase wallet'
                e['note'] = 'Historical First run ID/flow preserved exactly for replacement. There is no first-run passphrase setup; these are the actual post-setup native editor, not an invented onboarding screen.'
                masked = {}
                for profile, key in PROFILES.items():
                    fs = sorted((out/platform).glob(f'polish-{platform}-passphrase-masked-{profile}-s*.png'))
                    if fs: masked[key] = [str(f.relative_to(out)) for f in fs]
                if platform == 'ios':
                    # Secure UITextField glyphs are absent in drawHierarchy body
                    # snapshots. Keep them raw, and present actual compositor
                    # captures of the fixed public masked input instead.
                    e['masked_input_limits'] = 'Filled secure fields render blank in UIKit component snapshots. Normal-size compositor supplements show the actual public masked input; dense filled-glyph raster is unavailable, not a plaintext fallback.'
                    masked = {}
                    for profile, key in PROFILES.items():
                        f = out/platform/f'polish-ios-passphrase-masked-{profile}-keyboard.png'
                        if f.exists(): masked[key] = [str(f.relative_to(out))]
                if masked:
                    e['masked_input'] = masked
                    for fs in masked.values(): referenced.update(fs)
            if sid == 'create-words-warning':
                e['note'] = 'Warning and public word grid share the real native first page. This entry intentionally references the same capture as create-words.'
            if sid in {'create-words', 'create-words-warning', 'recovery-words'}:
                e['fixture'] = 'Public BIP39 vector only: 23 abandon + art. Never a user wallet or random secret.'
            if sid in {'privacy-cover', 'account-connect-background'} and platform == 'ios':
                compositor = {}
                for profile, key in PROFILES.items():
                    f = out/platform/f'polish-ios-privacy-cover-{profile}.png'
                    if f.exists(): compositor[key] = [str(f.relative_to(out))]; referenced.add(str(f.relative_to(out)))
                if compositor: e['system_compositor'] = compositor
            if sid == 'account-connect-background':
                e['note'] = 'The same real SceneDelegate/Recents privacy cover is shown. This is native lifecycle-cover appearance, not an additional account page or physical account-QR lifecycle acceptance.'
            if not e['segments']: e['missing'] = ' | '.join(sorted(set(e['profile_missing'].values())))
            variants[platform].append(e)
    images = []
    for name in sorted(referenced):
        p = out/name; b = p.read_bytes(); assert b[:8] == b'\x89PNG\r\n\x1a\n'; w,h = struct.unpack('>II', b[16:24])
        images.append({'path':name, 'platform':name.split('/')[0], 'width':w, 'height':h})
    metadata = {'schema':'vizor-vault.screen-catalog.v1', 'generated':'2026-10-25', 'source_revision':args.source,
                'capture_harness_revision':subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip(),
                'synthetic_only':True, 'source_manifest':str(args.baseline.resolve()),
                'viewports':[{'name':name,'width':320 if name.startswith('dense') else 375,
                              'height':568 if name.startswith('dense') else 812,
                              'requested_text_scale':2 if name.startswith('dense') else 1,'requested_pixel_ratio':3} for name in PROFILES],
                'limits':['Requested iOS200% uses native accessibilityLarge Dynamic Type; measured33/17=1.941176, not an exact200% pass.',
                          'Native body DPR3 and actual geometry/insets are recorded. OS compositor captures retain the actual owned Simulator pixel dimensions; no upscaling or relabeling.',
                          'Android body captures exclude the system IME. FLAG_SECURE was not disabled; OS redacted observations are not accepted prompt images.',
                          'Component fixtures and synthetic custody establish appearance only, not hardware authentication, real-secret accessibility, optical or physical acceptance.'],
                'images':images,'image_count':len(images),'image_count_by_platform':dict(Counter(i['platform'] for i in images))}
    supplement = []
    for platform, platform_states in states.items():
        for profile, metric in sorted(platform_states.get('dice-base-words', {}).items()):
            files = sorted((out/platform).glob(f'polish-{platform}-dice-base-words-{profile}-s*.png'),
                           key=lambda p: int(p.stem.rsplit('-s', 1)[1]))
            if files:
                supplement.append({'platform':platform, 'state':'dice-base-words', 'profile':profile,
                                   'geometry':metric, 'images':[str(f.relative_to(out)) for f in files]})
    mapping_path = out/'work/source-mapping.json'
    metadata['source_mapping'] = json.loads(mapping_path.read_text()) if mapping_path.exists() else None
    metadata['n12_long_header_supplement'] = {'inventory_entry':False,
        'note':'Public synthetic recomputation-base state, not a wallet backup or new fixed16 inventory ID. Full scroll, actual typography; no automatic font shrinking.',
        'profiles':supplement}
    metadata['limits'].extend([
        'Android configured_font_scale is a setting, not a uniform measured glyph ratio. API36 text roles scale nonlinearly; actual header pixels are retained.',
        'iOS normal compositor keyboard captures retain actual1170x2532 pixels, separate from375x812/320x568 component profiles.',
        'Current2031 iOS privacy cover is an actual opaque black native cover in both themes, not a missing capture or fabricated OS sheet.',
    ])
    counts = {p:{'entries':16,'rendered':sum('missing' not in e for e in es),'missing':sum('missing' in e for e in es)} for p,es in variants.items()}
    merged=[]
    for base in entries:
        pair={p:next(e for e in es if e['screen_id']==base['screen_id']) for p,es in variants.items()}
        primary=pair['ios'] if 'missing' not in pair['ios'] else pair['android']
        merged.append({**primary,'platform_variants':pair})
    write(out/'manifest.json',{**metadata,'entries':merged,'counts':counts,'platform_manifests':{p:f'{p}/manifest.json' for p in variants}})
    for p, es in variants.items():
        local=json.loads(json.dumps(es))
        for e in local:
            for key in PROFILES.values():
                if key in e: e[key]=[Path(f).name for f in e[key]] if isinstance(e[key],list) else Path(e[key]).name
            for field in ['segments','masked_input','system_compositor']:
                if field in e:e[field]={k:[Path(f).name for f in fs] for k,fs in e[field].items()}
            if 'system_keyboard' in e:e['system_keyboard']={k:Path(f).name for k,f in e['system_keyboard'].items()}
        imgs=[{**i,'path':Path(i['path']).name} for i in images if i['platform']==p]
        local_metadata = dict(metadata)
        local_metadata['n12_long_header_supplement'] = {**metadata['n12_long_header_supplement'],
            'profiles':[{**row,'images':[Path(name).name for name in row['images']]}
                        for row in supplement if row['platform'] == p]}
        write(out/p/'manifest.json',{**local_metadata,'platform':p,'entries':local,'images':imgs,'image_count':len(imgs),'counts':counts[p]})
    parts=['<!doctype html><meta charset="utf-8"><title>Vault native catalogue</title><style>body{font:16px system-ui;margin:32px;background:#eee;color:#182224}section{margin:36px 0}article{background:white;padding:18px;margin:12px 0}.grid{display:flex;gap:12px;flex-wrap:wrap}figure{margin:0;width:240px}img{width:240px;height:auto}figcaption{font-size:13px;margin:8px 0}code{font-size:13px}</style>',
           f'<h1>{html.escape(args.label)} — public fixtures only</h1><p>Product {html.escape(args.source)}. Exactly16 original flow/ID pairs. Click images for original DPR3/full scroll. Missing OS sheets are explicit. iOS dense is measured194.1%, requested200%.</p>']
    for e in merged:
        parts.append(f'<section><h2>{html.escape(e["flow"])} · {html.escape(e["screen_id"])}</h2>')
        for p, v in e['platform_variants'].items():
            parts.append(f'<article><h3>{p}: {html.escape(v["title"])}</h3><p>{html.escape(v.get("note",v.get("fixture","")))}</p><p>{html.escape(v.get("masked_input_limits",""))}</p>')
            if 'missing' in v:parts.append('<p>NOT CAPTURED: '+html.escape(v['missing'])+'</p>')
            for key, fs in v['segments'].items():
                parts.append('<h4>'+key+'</h4><div class="grid">')
                for n,f in enumerate(fs):parts.append(f'<figure><a href="{f}"><img loading="lazy" src="{f}"></a><figcaption>Segment{n+1}/{len(fs)}</figcaption></figure>')
                parts.append('</div>')
            for field in ['masked_input','system_keyboard','system_compositor']:
                for key, fs in v.get(field,{}).items():
                    fs=[fs] if isinstance(fs,str) else fs
                    parts.append(f'<h4>{field} · {key}</h4><div class="grid">')
                    for f in fs:parts.append(f'<figure><a href="{f}"><img loading="lazy" src="{f}"></a></figure>')
                    parts.append('</div>')
            parts.append('</article>')
        parts.append('</section>')
    parts.append('<section><h2>N12 public recomputation-base supplement</h2><p>Outside the fixed16 inventory. Actual long heading and full-scroll coverage; synthetic input only.</p>')
    for row in supplement:
        parts.append('<h3>'+html.escape(row['platform']+' · '+row['profile'])+'</h3><div class="grid">')
        for name in row['images']:
            parts.append(f'<figure><a href="{name}"><img loading="lazy" src="{name}"></a></figure>')
        parts.append('</div>')
    parts.append('</section>')
    (out/'index.html').write_text('\n'.join(parts))
    (out/'index.md').write_text('# '+args.label+'\n\nOpen [gallery](index.html) and [manifest](manifest.json). Public fixtures only. Product '+args.source+'.\n\n'+json.dumps(counts,indent=2)+'\n')
    print(json.dumps({'counts':counts,'referenced_images':len(images)}))

if __name__=='__main__':main()
