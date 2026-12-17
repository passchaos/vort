import json,glob,os,math,statistics,sys
root=sys.argv[1]
rows={}
for f in glob.glob(os.path.join(root,'*.json')):
    b=os.path.basename(f)[:-5]
    if b=='runs': continue
    key,visit,pos,role=b.rsplit('-',3)
    j=json.load(open(f))
    ratios=[p['reference_ns']/p['vort_ns'] for p in j['pairs']]
    rows.setdefault(key,{}).setdefault(role,[]).append(statistics.median(ratios))
gm=lambda xs: math.exp(sum(math.log(x) for x in xs)/len(xs))
vals=[]; details=[]
for key,d in sorted(rows.items()):
    if 'B' in d and 'C' in d:
        b=statistics.median(d['B']); c=statistics.median(d['C']); r=c/b
        vals.append(r); details.append((r,key,b,c))
print('rows',len(vals),'geomean_norm',round(gm(vals),6))
print('min',min(details),'max',max(details))
for r,key,b,c in sorted(details)[:15]: print(f'{key:34s} norm={r:.4f} B={b:.4f} C={c:.4f}')
print('--- best')
for r,key,b,c in sorted(details,reverse=True)[:10]: print(f'{key:34s} norm={r:.4f} B={b:.4f} C={c:.4f}')
