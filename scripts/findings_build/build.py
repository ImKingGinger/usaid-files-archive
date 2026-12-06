import json, re, sys, os, importlib.util, datetime
import os; BASE=os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),'site','public','data')
T=json.load(open(BASE+'/texts.json')); E=json.load(open(BASE+'/entities.json'))
PEOPLE={p['name'] for p in E['people']}; ORGS={o['id'] for o in E['orgs']}
norm=lambda s: re.sub(r'\s+',' ',s.replace('​','')).strip()
NT={k:norm(v) for k,v in T.items()}
here=os.path.dirname(__file__)
allf=[]
for part in sorted(f for f in os.listdir(here) if f.startswith('part_') and f.endswith('.py')):
    spec=importlib.util.spec_from_file_location(part[:-3], os.path.join(here,part)); m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    allf+=m.F
errs=0
out=[]
for i,f in enumerate(allf,1):
    f=dict(f); f['id']=f'f{i:03d}'
    for ev in f['evidence']:
        if ev['doc'] not in NT: print('NODOC',f['id'],ev['doc']); errs+=1; continue
        if norm(ev['quote']) not in NT[ev['doc']]: print('NOQUOTE',f['id'],ev['doc'],ev['quote'][:80]); errs+=1
    ppl=f.get('people',[]); org=f.get('orgs',[])
    bad=[p for p in ppl if p not in PEOPLE]+[o for o in org if o not in ORGS]
    if bad: print('DROP',f['id'],bad)
    rec={'id':f['id'],'claim':f['claim'],'who':f['who'],'date':f['date'],'url':f['url'],'topic':f['topic'],
         'kind':f.get('kind','external'),'status':f['status'],'our_analysis':f['our_analysis'],
         'evidence':f['evidence'],'entities':{'people':[p for p in ppl if p in PEOPLE],'orgs':[o for o in org if o in ORGS]}}
    assert rec['status'] in ('replicated','partially supported','not supported','unverifiable','extended'), rec['id']
    assert rec['kind'] in ('external','new_lead','community')
    out.append(rec)
os.makedirs(BASE+'/enriched',exist_ok=True)
json.dump({'generated':datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat(),'findings':out},open(BASE+'/enriched/findings.json','w'),indent=1,ensure_ascii=False)
from collections import Counter
print('written',len(out),'errors',errs, Counter(r['status'] for r in out), Counter(r['kind'] for r in out))
