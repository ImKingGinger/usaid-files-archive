import json
from collections import Counter
import os; R=os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
d=json.load(open(R+'/site/public/data/enriched/findings.json')); F=d['findings']
c=Counter(f['status'] for f in F if f['kind']=='external')
L=[]
L.append('# USAID Files: outside claims checked against the documents\n')
L.append(f"Generated {d['generated']}. Machine-readable version: `site/public/data/enriched/findings.json`.\n")
L.append("## Method\n")
L.append("We collected claims about the contents of the USAID Files from X (via the Grok CLI) and from news sites, covering 24 Nov to 4 Dec 2026, across the political spectrum. For each claim we searched the full text of all 459 documents (`texts.json`, 456 with text). A script checks that every quoted excerpt below appears verbatim in the cited document (ignoring whitespace). About a third of the text is OCR or speech-to-text, so check the official PDF or video before republishing a quote. Three Batch 1 files could not be retrieved, so claims that rest on them are marked unverifiable.\n")
L.append("Status labels: **replicated** means the documents say what was claimed. **Partially supported** means a real quote or fact that is overstated, mis-attributed or missing context. **Not supported** means the documents don't say it or say something different. **Unverifiable** means the material isn't in this archive. **Extended** means the claim is correct and the archive holds more than was reported. Every new lead (this archive's own finding) is marked extended.\n")
L.append(f"External claims: {sum(c.values())} ("+', '.join(f'{k}: {v}' for k,v in c.most_common())+f"). New leads: {sum(1 for f in F if f['kind']=='new_lead')}.\n")
def block(f):
    s=[f"### {f['id']} · {f['topic']}\n", f"**Claim:** {f['claim']}  ", f"**Source:** {f['who']}, {f['date']}" + (f" — <{f['url']}>" if f['url'] else '') + "  ", f"**Status:** {f['status']}\n", f"{f['our_analysis']}\n"]
    for e in f['evidence']: s.append(f"- `{e['doc']}`: “{e['quote']}”")
    if not f['evidence']: s.append("- (no matching passage in the archive)")
    s.append('')
    return '\n'.join(s)
secs=[('Replicated',lambda f:f['kind']=='external' and f['status'] in('replicated','extended')),
      ('Contested (partially supported or unverifiable)',lambda f:f['kind']=='external' and f['status'] in('partially supported','unverifiable')),
      ('Not supported',lambda f:f['kind']=='external' and f['status']=='not supported'),
      ('New leads (not reported elsewhere as of 2026-12-04)',lambda f:f['kind']=='new_lead')]
for t,fn in secs:
    sel=[f for f in F if fn(f)]
    L.append(f"\n## {t} ({len(sel)})\n")
    L+= [block(f) for f in sel]
import os; os.makedirs(R+'/research',exist_ok=True)
open(R+'/research/x-findings.md','w').write('\n'.join(L))
print('ok', len(F))
