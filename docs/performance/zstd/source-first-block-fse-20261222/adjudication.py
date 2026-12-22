"""Compare the release owner's decision with the independently checked, complete measurements."""
from archive import STAGES, dirname, load
from measurements import MULTI, TARGET, tables

def verify_performance(root, release):
    raw = load(release/'performance.json')
    ident = load(release/'identity.json')
    assert raw['candidate'] == ident['revision']
    assert raw['src_tree'] == ident['src'] == '846c1a7164cae5cae38838daed778db4d693c43a'
    assert raw['clock_elf'] == ident['clock_elf']
    checks = {}
    received = {}
    failed = {}
    unresolved_confirmations = {}
    for name in ('primary','extended','confirmation','extended-confirmation'):
        folder = root/dirname(STAGES[name])
        if not folder.exists():
            assert name=='extended-confirmation' and not raw['extended_weak']
            continue
        completion = load(folder/'completed-phases.json')
        r = tables(folder/'per-row.csv')
        checks[name] = {k:float(v['direct']) for k,v in r.items()}
        if name in ('primary','extended'):
            assert completion == raw[name]
            assert load(folder/'summary.json')['below_floor'] == raw[name+'_weak']
        else:
            assert completion == raw['confirmations'][folder.name]
            for k, v in checks[name].items():
                received[k] = min(received.get(k,v),v)
                if v<0.98:
                    unresolved_confirmations['confirmation/'+folder.name+'/'+k] = v
    assert raw['confirmed'] == received
    assert set(raw['confirmations']) == {dirname(STAGES[k]) for k in checks if 'confirmation' in k}
    failed.update(unresolved_confirmations)
    for name in ('primary','extended'):
        for k,v in checks[name].items():
            if v < 0.98 and received.get(k,0)<0.98:
                failed[name+'/'+k] = v
    groups=load(root/dirname(STAGES['primary'])/'summary.json')['groups']
    for name in ('original-64k','independent-offset'):
        g=groups[name]['direct']
        if g[0]<1.03 or g[1]<=1:
            failed['group/'+name]=g
    if min(checks['primary'][TARGET],received.get(TARGET,0))<1.20:
        failed['Dickens 64 KiB target']=[checks['primary'][TARGET],received.get(TARGET)]
    if received.get(MULTI,0)<0.98:
        failed['earlier repeated multi-block regression']=received.get(MULTI)
    assert raw['unresolved'] == failed and raw['passed'] == (not failed)
    print('Release owner performance decision:',raw['passed'],'unresolved:',failed,flush=True)
