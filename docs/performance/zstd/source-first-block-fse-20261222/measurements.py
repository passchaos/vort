"""Replay adjacent-pair timing records and compare old and corrected observations by condition."""
import csv
import io
import json
import subprocess
import sys

from archive import STAGES, dirname, load, sha

BASE = '8a94cc7e2c75eec9db0867d0d90d10f4d08a495564f0e3098fe8d6bd15556934'
OLD = 'dff686b3e57af936616007df0ee5ff0c2102499e581f72bb4bb8b4276a88837e'
NEW = '765b4bc45f6d879372188a80a39387d952d442c8a5b868b8d79d494bc8a397f2'
TARGET = 'dickens.65536.L3.cap65536-staging'
MULTI = 'dickens.1048576.L19.cap65536-staging'

def digest(path):
    return sha(path.read_bytes())

def tables(path):
    with path.open(newline='') as stream:
        rows = list(csv.DictReader(stream))
    data = {r['condition']: r for r in rows}
    assert len(rows) == len(data)
    return data

def run(path, *args):
    subprocess.run([sys.executable, '-B', str(path), *map(str, args)], cwd=path.parent, check=True)

def clock(folder, elf):
    completion = load(folder/'completed-phases.json')
    phases = completion['phases']
    assert phases[0] == 'clock' and len(set(phases)) == len(phases)
    reg = load(folder/'registration.json')
    assert digest(folder/'inputs.json') == reg['inputs_sha256']
    first = load(folder/'clock/plan.json')
    assert len(reg['slots']) == len(set(map(tuple,reg['slots'])))
    assert reg['slots'] == first['slots']
    assert (first['cpu'], first['peer']) == (6, 14)
    assert first['guard'] == {'cpu_wall': 0.95, 'peer_limit': 0.01, 'batch_spread': 1.2}
    for i, phase in enumerate(phases):
        segment = folder/phase
        plan = load(segment/'plan.json')
        assert plan['sha256'] == {'candidate': elf, 'base': BASE}
        assert plan['source'] == 'f48ce57ea4dc59a4d22bde23fb50b1183c8e4dc8'
        if i:
            prior = folder/phases[i-1]
            assert plan['initial_plan_sha256'] == digest(folder/'clock/plan.json')
            assert plan['preceding_ledger_sha256'] == digest(prior/'attempts.jsonl')
            assert plan['slots'] == load(prior/'terminal.json')['missing']
            for key, value in first.items():
                if key not in ('slots','per_slot_limit'):
                    assert plan[key] == value
        terminal = load(segment/'terminal.json')
        assert terminal['ledger_sha256'] == digest(segment/'attempts.jsonl')
    assert not terminal['missing']
    run(folder/'analyze.py', *phases)
    for name,key in [('summary.json','summary_sha256'),('per-row.csv','per_row_sha256')]:
        assert digest(folder/name) == completion[key]
    summary = load(folder/'summary.json')
    rows = tables(folder/'per-row.csv')
    assert summary['sampled'] == summary['planned'] == len(reg['slots'])
    assert not summary['incomplete']
    total, accepted, children = map(sum, zip(*summary['counts'].values()))
    assert accepted == summary['planned'] and children == total*2
    return dict(receipt=completion, groups=summary['groups'], below_floor=summary['below_floor'],
                conditions=len(rows), slots=accepted, attempted_pairs=total,
                rejected_pairs=total-accepted, child_reports=children)

def compare(old, new):
    before, after = tables(old/'per-row.csv'), tables(new/'per-row.csv')
    assert before.keys() == after.keys() and len(before) == 72
    stream = io.StringIO(newline='')
    common = ['group','condition','plain_bytes','wire_bytes','slots']
    values = ['direct','lower','upper','normalized','candidate_ref','baseline_ref']
    columns = common + [role+'_'+k for role in ('previous','first_output') for k in values]
    writer = csv.DictWriter(stream, fieldnames=columns, lineterminator='\n')
    writer.writeheader()
    for key, a in before.items():
        b = after[key]
        assert all(a[k] == b[k] for k in common)
        row = {k: a[k] for k in common}
        for prefix, src in [('previous',a), ('first_output',b)]:
            row.update({prefix+'_'+k: src[k] for k in values})
        writer.writerow(row)
    return stream.getvalue()

def summaries(root, previous):
    locations = {k: root/dirname(v) for k,v in STAGES.items()}
    primary, conf = locations['primary'], locations['confirmation']
    oldext, newext = locations['previous-extended'], locations['extended']
    oldclock = previous/'evidence'/dirname('fse-clock')
    assert (newext/'inputs.json').read_bytes() == (oldext/'inputs.json').read_bytes()
    oldreg, newreg = (load(d/'registration.json') for d in (oldext,newext))
    for key in ('slots','groups','baseline_sha256','baseline_source','full_registry','inputs_sha256','order','guard'):
        assert oldreg[key] == newreg[key],key
    assert oldreg['primary_plan'] == digest(oldclock/'clock/plan.json')
    assert newreg['primary_plan'] == digest(primary/'clock/plan.json')
    assert newreg['previous_extended'] == digest(oldext/'completed-phases.json')
    preg = load(primary/'registration.json')
    assert preg['prior_complete_sha256'] == digest(oldclock/'completed-phases.json')
    oldshape = previous/'evidence'/dirname('fse-shape')
    native = locations['contracts']
    assert (native/'candidate.patch').read_bytes() == (primary/'candidate.patch').read_bytes()
    assert (native/'parent.patch').read_bytes() == (oldshape/'candidate.patch').read_bytes()
    for d, src in [(conf,primary),(newext,primary),(oldext,oldclock)]:
        assert (d/'candidate.patch').read_bytes() == (src/'candidate.patch').read_bytes()
    creg = load(conf/'registration.json')
    assert creg['selection_receipts'][primary.name] == load(primary/'completed-phases.json')
    assert set(creg['groups']['below-floor']) == set(load(primary/'summary.json')['below_floor'])
    assert len(creg['groups']['fixed-anchors']) == 9 and MULTI in creg['groups']['fixed-anchors']
    outputs = {}
    stages = {}
    for name, d in [('primary',primary),('confirmation',conf),('previous-extended',oldext),('extended',newext)]:
        stages[name] = clock(d, OLD if d==oldext else NEW)
        outputs[name+'-rows.csv'] = (d/'per-row.csv').read_bytes()
    assert [stages[k]['conditions'] for k in stages] == [80,10,72,72]
    if stages['extended']['below_floor']:
        d = locations['extended-confirmation']
        reg = load(d/'registration.json')
        assert set(stages['extended']['below_floor']) <= set(tables(d/'per-row.csv'))
        assert reg['selection_receipts'][newext.name] == load(newext/'completed-phases.json')
        assert (d/'candidate.patch').read_bytes() == (primary/'candidate.patch').read_bytes()
        stages['extended-confirmation'] = clock(d, NEW)
        outputs['extended-confirmation-rows.csv'] = (d/'per-row.csv').read_bytes()
    old_confirmation = tables(previous/'long-batches/primary/per-row.csv')
    spotlight = {}
    for label, data in [('previous-long',old_confirmation),('primary',tables(primary/'per-row.csv')),
                        ('confirmation',tables(conf/'per-row.csv')),('previous-extended',tables(oldext/'per-row.csv')),
                        ('extended',tables(newext/'per-row.csv'))]:
        spotlight[label] = {key:{k:float(data[key][k]) for k in ('direct','lower','upper','candidate_ref')}
                            for key in (TARGET, MULTI, 'dickens.full.L19.cap65536-staging') if key in data}
    outputs['extended-comparison.csv'] = compare(oldext,newext).encode()
    outputs['results.json'] = (json.dumps(dict(
        baseline=BASE, previous_candidate=OLD, candidate=NEW, stages=stages, dickens=spotlight,
        previous_confirmed_controls_below_floor=load(previous/'long-batches/primary/summary.json')['below_floor'],
        comparison_scope='Each epoch compares its candidate with f48 on the same input and matched lifecycle. The two 72-row epochs used separate timing attempts.',
    ), indent=2)+'\n').encode()
    return outputs
