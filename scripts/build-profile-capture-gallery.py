#!/usr/bin/env python3
"""Group changed profile captures by the existing catalog screen identities."""
import argparse
import html
import json
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('directory', type=Path)
args = parser.parse_args()
root = args.directory.resolve()
raw = json.loads((root / 'captures/manifest.json').read_text())
assert raw['schema'] == 'vizor-vault.profile-capture-records.v1'
groups = {}
files = set()
for item in raw['entries']:
    key = (item['flow'], item['screen_id'])
    groups.setdefault(key, []).append(item)
    for name in item['files']:
        assert Path(name).name == name and name.endswith('.png')
        assert (root / 'captures' / name).is_file(), name
        files.add(name)
manifest = {
    'schema': 'vizor-vault.screen-catalog.v1',
    'scope': raw['scope'], 'production_revision': raw['source'],
    'capture_harness_revision': raw['source'], 'synthetic_only': True,
    'native_visual': 'NOT_RUN', 'fixture_selected_network': raw['fixture_selected_network'],
    'viewports': [dict(name=('320x568-200-' if name.startswith('dense_') else '375x812-') + ('dark' if name.endswith('dark') else 'light'),
                       width=v['width'], height=v['height'], text_scale=v['scale'], device_pixel_ratio=v['dpr'],
                       brightness='dark' if name.endswith('dark') else 'light')
                  for name, v in raw['viewports'][0].items()],
    'details_sheet_contract': {'full_scroll_extent': True, 'insets': ['ios-safe-34', 'android-view-padding-48']},
    'note': raw['note'], 'entries': [],
}
primary_states = {'home-ready': 'selected-fern', 'settings': 'selected-fern',
                  'settings-name-edit': 'open', 'settings-avatar-picker': 'open-fern', 'settings-theme-sheet': 'open'}
sections = []
for (flow, screen_id), variants in groups.items():
    entry = {'flow': flow, 'screen_id': screen_id, 'state': primary_states[screen_id],
             'title': {'home-ready': 'Home', 'settings': 'Settings', 'settings-name-edit': 'Account name', 'settings-avatar-picker': 'Profile image', 'settings-theme-sheet': 'Theme'}[screen_id],
             'note': 'Changed surface only; native channel and OS keyboard substituted.', 'variants': variants}
    for item in variants:
        if item['state'] == primary_states[screen_id] and item['bottom_view_padding'] == 34:
            names = ['captures/' + n for n in item['files']]
            entry[item['viewport']] = names[0] if len(names) == 1 else names
    manifest['entries'].append(entry)
    states = dict.fromkeys(v['state'] for v in variants)
    for state in states:
        cards = []
        for item in variants:
            if item['state'] != state:
                continue
            images = ''.join(
                '<a href="captures/{0}"><img loading="lazy" src="captures/{0}" alt="{1} — segment {2}"></a>'.format(
                    html.escape(name), html.escape(state), i + 1)
                for i, name in enumerate(item['files']))
            cards.append('<article data-view="{0}"><h3>{0}</h3><p>Bottom {1:g} · keyboard {2:g} · {3} segments</p>{4}</article>'.format(
                item['viewport'], item['bottom_view_padding'], item['keyboard_inset'], len(item['files']), images))
        sections.append('<section><h2>{0} / {1} · {2}</h2><div class="grid">{3}</div></section>'.format(
            html.escape(flow), html.escape(screen_id), html.escape(state), ''.join(cards)))
manifest['counts'] = {'screens': len(groups), 'variants': len(raw['entries']), 'referenced_pngs': len(files)}
(root / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
style = '''body{font:15px system-ui,sans-serif;background:#edece6;color:#1f2b2d;margin:0}header{padding:32px;background:#f8f7f3;position:sticky;top:0;z-index:1;border-bottom:1px solid #bfc7c3}h1{margin:0 0 8px}p{line-height:1.6;margin:8px 0}main{padding:24px}h2{font-size:18px;margin:24px 0 16px}.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(210px,1fr));gap:16px}article{border:1px solid #bdc6c2;border-radius:14px;background:#f8f7f3;padding:12px;min-width:0}h3{font-size:15px;margin:0}article p{font-size:12px}img{display:block;width:100%;height:auto;margin:8px 0;border:1px solid #e0e3dd}select{font:inherit;padding:8px;border:1px solid #697c77;border-radius:6px;background:#fff}a{color:inherit}[hidden]{display:none!important}'''
page = '<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Vizor Vault — Profile review</title><style>' + style + '</style><header><h1>Profile · changed surfaces</h1><p>Source <code>' + html.escape(raw['source']) + '</code> · host-only synthetic Mainnet fixture · DPR 3</p><p>All scroll segments included. Blank lower space in keyboard scenes reserves 260dp; the OS keyboard and native channel are not rendered here.</p><label for="view">Viewport </label><select id="view"><option value="all">All</option>' + ''.join('<option>'+v+'</option>' for v in ['light','dark','dense_light','dense_dark']) + '</select> · <a href="manifest.json">Catalog manifest</a></header><main>' + ''.join(sections) + '</main><script>document.getElementById("view").addEventListener("change",e=>document.querySelectorAll("article").forEach(a=>a.hidden=e.target.value!=="all"&&a.dataset.view!==e.target.value));</script></html>'
(root / 'gallery.html').write_text(page)
print(json.dumps(manifest['counts']))
