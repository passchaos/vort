import argparse
import hashlib
import json
import math
import os
import pathlib
import random
import resource
import statistics
import subprocess
import time

ap = argparse.ArgumentParser()
ap.add_argument('baseline')
ap.add_argument('candidate')
ap.add_argument('out')
ap.add_argument('--cores', default='3,13,0')
ap.add_argument('--visits', type=int, default=2)
ap.add_argument('--rows', nargs='+')
ap.add_argument('--resume', action='store_true')
args = ap.parse_args()
base, cand = pathlib.Path(args.baseline), pathlib.Path(args.candidate)
out = pathlib.Path(args.out)
out.mkdir(parents=True, exist_ok=args.resume)
fixtures = pathlib.Path('/home/passchaos/project-z/.vort-zstd-frozen-fixtures-20261216/fixtures')
ref = pathlib.Path('/home/passchaos/project-z/vort-reference-zstd-default-asm-20261215/lib/libzstd.so.1.6.0')
cores = [int(c) for c in args.cores.split(',')]
sha = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
identities = {'baseline': sha(base), 'candidate': sha(cand), 'reference': sha(ref)}
corpora = ('dickens', 'mozilla', 'mr', 'nci', 'ooffice', 'osdb', 'reymont', 'samba', 'sao', 'webster', 'x-ray', 'xml')
rows = args.rows or [f'{c}.{s}.{l}.{life}' for c in corpora for s in ('65536', '1048576', 'full') for l in (3, 19) for life in ('cold', 'prepared')]
if args.resume:
    plan = json.loads((out / 'plan.json').read_text())
    assert plan['identities'] == identities and plan['rows'] == rows
    assert plan['args']['cores'] == args.cores and plan['args']['visits'] == args.visits
    prior = json.loads((out / 'incomplete.json').read_text())
    completed = prior['complete_rows']
    assert [r['row'] for r in completed] == rows[:len(completed)]
    for r in completed:
        for sample in r['samples']:
            d = json.loads((out / sample['report']).read_text())
            assert d['provenance']['executable_sha256'] == identities['baseline' if sample['role']=='B' else 'candidate']
    epoch = str(time.time_ns())
    (out / f'incomplete-{epoch}.json').write_text(json.dumps(prior, indent=2) + '\n')
    print('resume', epoch, 'completed rows', len(completed), flush=True)
else:
    completed = []
    epoch = 'initial'
    (out / 'plan.json').write_text(json.dumps({'args': vars(args), 'identities': identities, 'rows': rows,
        'qualification': {'cpu_ratio_min': 0.95, 'pair_ratio_max': 1.2, 'sibling_busy_max': 0.01, 'child_attempts': 16},
        'claim_scope': 'development host; scheduled CPU and sibling guards; no dedicated-host ranking'}, indent=2) + '\n')

def ticks(cpu):
    for line in pathlib.Path('/proc/stat').read_text().splitlines():
        f = line.split()
        if f[0] == f'cpu{cpu}':
            return [int(x) for x in f[1:9]]
    raise ValueError(cpu)

def child(binary, role, row, cpu, sibling, directory, index):
    name, size, level, life = row.split('.')
    iters = {'65536': 100, '1048576': 12, 'full': 1}[size]
    for attempt in range(16):
        path = directory / f'{index}.{role}.{attempt}.json'
        cmd = ['taskset', '-c', str(cpu), str(binary), '--codec', 'zstd',
            '--input', str(fixtures / f'{name}.{size}.plain'),
            '--encoded-input', str(fixtures / f'{name}.{size}.zstd.{level}.wire'),
            '--reference', str(ref), '--lifecycle', life, '--iterations', str(iters),
            '--warmup', '2', '--rounds', '6', '--output', str(path)]
        tb, ub = ticks(sibling), resource.getrusage(resource.RUSAGE_CHILDREN)
        start = time.monotonic_ns()
        run = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        elapsed = time.monotonic_ns() - start
        ta, ua = ticks(sibling), resource.getrusage(resource.RUSAGE_CHILDREN)
        if run.returncode:
            (directory / f'{path.stem}.stderr').write_text(run.stderr)
            raise RuntimeError((row, role, run.returncode, run.stderr))
        report = json.loads(path.read_text())
        assert report['reference_version'] == '1.6.0'
        assert report['provenance']['executable_sha256'] == identities['baseline' if role == 'B' else 'candidate']
        vp = [p['vort_ns'] for p in report['pairs']]
        rp = [p['reference_ns'] for p in report['pairs']]
        cpu_ratio = ((ua.ru_utime - ub.ru_utime) + (ua.ru_stime - ub.ru_stime)) * 1e9 / elapsed
        pair_ratio = max(max(vp) / min(vp), max(rp) / min(rp))
        total = sum(a - b for a, b in zip(ta, tb))
        busy = 1 - ((ta[3] - tb[3]) + (ta[4] - tb[4])) / total if total else 0.0
        good = cpu_ratio >= 0.95 and pair_ratio <= 1.2 and busy <= 0.01
        receipt = {'report': str(path.relative_to(out)), 'role': role, 'cpu': cpu, 'sibling': sibling,
            'elapsed_ns': elapsed, 'cpu_ratio': cpu_ratio, 'pair_ratio': pair_ratio,
            'sibling_before': tb, 'sibling_after': ta, 'sibling_busy': busy,
            'qualified': good, 'command': cmd, 'exit_code': run.returncode}
        (directory / f'{path.stem}.receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
        if good:
            return {'report': receipt['report'], 'role': role,
                'ratio': statistics.median(r / v for r, v in zip(rp, vp)),
                'vort_ns': statistics.median(vp) / iters, 'reference_ns': statistics.median(rp) / iters,
                'input_bytes': report['input_bytes'], 'encoded_bytes': report['encoded_bytes']}
    return None

results = list(completed)
for row in rows[len(completed):]:
    accepted = None
    for cpu in cores:
        sibling = next(c for c in map(int, pathlib.Path(f'/sys/devices/system/cpu/cpu{cpu}/topology/thread_siblings_list').read_text().strip().split(',')) if c != cpu)
        directory = out / 'reports' / row.split('.')[0] / '.'.join(row.split('.')[1:]) / str(cpu) / epoch
        directory.mkdir(parents=True)
        samples = []
        for visit in range(args.visits):
            for i, role in enumerate('BCCB' if visit % 2 == 0 else 'CBBC'):
                sample = child(base if role == 'B' else cand, role, row, cpu, sibling, directory, 4 * visit + i)
                if sample is None:
                    break
                samples.append(sample)
            else:
                continue
            break
        if len(samples) == 4 * args.visits:
            b = statistics.median(s['ratio'] for s in samples if s['role'] == 'B')
            c = statistics.median(s['ratio'] for s in samples if s['role'] == 'C')
            accepted = {'row': row, 'cpu': cpu, 'speedup': c / b, 'b_over_ref': b, 'c_over_ref': c, 'samples': samples}
            break
    if accepted is None:
        (out / 'incomplete.json').write_text(json.dumps({'failed_row': row, 'complete_rows': results}, indent=2) + '\n')
        raise RuntimeError(f'no qualified complete window for {row}')
    results.append(accepted)
    print(f'{row:34s} cpu={cpu} speedup={accepted["speedup"]:.5f} C/ref={c:.5f}', flush=True)

gm = lambda xs: math.exp(statistics.mean(math.log(x) for x in xs))
rng = random.Random(20261218)
draws = []
for _ in range(4000):
    ratios = []
    for r in results:
        b = [s['ratio'] for s in r['samples'] if s['role'] == 'B']
        c = [s['ratio'] for s in r['samples'] if s['role'] == 'C']
        ratios.append(statistics.median(rng.choices(c, k=len(c))) / statistics.median(rng.choices(b, k=len(b))))
    draws.append(gm(ratios))
draws.sort()
summary = {'complete': True, 'rows': results, 'geomean': gm(r['speedup'] for r in results),
    'ci95_conditional_child_bootstrap': [draws[100], draws[3899]],
    'min': min(r['speedup'] for r in results), 'below_0_98': [r['row'] for r in results if r['speedup'] < .98],
    'b_over_ref': gm(r['b_over_ref'] for r in results), 'c_over_ref': gm(r['c_over_ref'] for r in results),
    'identities': identities, 'ci_scope': 'fixed corpus and qualified windows; no host or corpus-selection uncertainty'}
(out / 'summary.json').write_text(json.dumps(summary, indent=2) + '\n')
print(json.dumps({k:v for k,v in summary.items() if k != 'rows'}), flush=True)
