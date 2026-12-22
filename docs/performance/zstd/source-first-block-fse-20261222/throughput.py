"""Compute absolute decoded MiB/s and retained byte counts from the qualified adjacent pairs."""
import csv
import io
import json
from statistics import geometric_mean, median

from archive import load

def rows(label, folder):
    observations = {}
    contract = {}
    for phase in load(folder/'completed-phases.json')['phases']:
        stage = folder/phase
        with (stage/'attempts.jsonl').open() as attempts:
            for line in attempts:
                attempt = json.loads(line)
                if not attempt['qualified']:
                    continue
                row = attempt['row']
                result = {}
                for role, side in attempt['sides'].items():
                    j = load(stage/side['file'])
                    for implementation, key in [('vort', role), ('reference', role+'_reference')]:
                        batch_ns = median(x[implementation+'_ns'] for x in j['pairs'])
                        result[key] = j['input_bytes'] * j['iterations'] * 1e9 / (2**20 * batch_ns)
                    scope = dict(
                        plain_bytes=j['input_bytes'], wire_bytes=j['encoded_bytes'],
                        callback_cap=j['read_size'], iterations=j['iterations'], rounds=j['rounds'],
                        vort_retained_bytes=sum(j['retained']['vort'].values()),
                        reference_retained_bytes=sum(j['retained']['reference'].values()),
                        vort_reads=j['callbacks']['vort']['read_calls'],
                        vort_writes=j['callbacks']['vort']['write_calls'],
                        reference_reads=j['callbacks']['reference']['read_calls'],
                        reference_writes=j['callbacks']['reference']['write_calls'])
                    assert contract.setdefault(row, scope) == scope
                observations.setdefault(row, []).append(result)
    for row, obs in sorted(observations.items()):
        gm = lambda k: geometric_mean([x[k] for x in obs])
        yield dict(stage=label,condition=row,slots=len(obs),**contract[row],
                   baseline_mib_s=gm('B'),reference_with_baseline_mib_s=gm('B_reference'),
                   candidate_mib_s=gm('C'),reference_with_candidate_mib_s=gm('C_reference'))

def table(directories):
    stream = io.StringIO(newline='')
    w = None
    for label, path in directories:
        for r in rows(label,path):
            if w is None:
                w = csv.DictWriter(stream, fieldnames=list(r), lineterminator='\n')
                w.writeheader()
            w.writerow(r)
    return stream.getvalue().encode()
