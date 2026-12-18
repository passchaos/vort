import argparse
import json
import math
import pathlib
import statistics
import subprocess

ap = argparse.ArgumentParser()
ap.add_argument('baseline')
ap.add_argument('candidate')
ap.add_argument('out')
ap.add_argument('rows', nargs='*')
ap.add_argument('--cpu', type=int, default=3)
ap.add_argument('--visits', type=int, default=1)
ap.add_argument('--pmu', action='store_true')
args = ap.parse_args()
out = pathlib.Path(args.out)
out.mkdir(parents=True, exist_ok=False)
fixtures = pathlib.Path('/home/passchaos/project-z/.vort-zstd-frozen-fixtures-20261216/fixtures')
ref = '/home/passchaos/project-z/vort-reference-zstd-default-asm-20261215/lib/libzstd.so.1.6.0'
results = []
args.pmu = True
rows = args.rows or [f'{c}.{size}.{level}.{life}' for c in ('dickens','mozilla','mr','nci','ooffice','osdb','reymont','samba','sao','webster','x-ray','xml') for size in ('65536','1048576','full') for level in (3,19) for life in ('cold','prepared')]
for row in rows:
    name, size, level, life = row.split('.')
    iters = {'65536': 200, '1048576': 12, 'full': 1}[size]
    roles = {'B': [], 'C': []}
    for visit in range(args.visits):
        for i, role in enumerate('BCCB' if visit % 2 == 0 else 'CBBC'):
            report = out / f'{row}.{visit}.{i}.{role}.json'
            cmd = ['taskset', '-c', str(args.cpu), args.baseline if role == 'B' else args.candidate,
                   '--codec', 'zstd', '--input', str(fixtures / f'{name}.{size}.plain'),
                   '--encoded-input', str(fixtures / f'{name}.{size}.zstd.{level}.wire'),
                   '--reference', ref, '--lifecycle', life, '--iterations', str(iters),
                   '--warmup', '2', '--rounds', '6', '--output', str(report)]
            if args.pmu:
                cmd += ['--perf-group', 'branch-misses']
            r = subprocess.run(cmd, capture_output=True, text=True)
            (out / f'{report.stem}.stderr').write_text(r.stderr)
            if r.returncode:
                raise RuntimeError((r.returncode, r.stderr))
            d = json.loads(report.read_text())
            p = d['pairs']
            item = {'ref_ratio': statistics.median(q['reference_ns'] / q['vort_ns'] for q in p),
                    'ns': statistics.median(q['vort_ns'] / iters for q in p)}
            if args.pmu:
                for k in ('instructions', 'cycles', 'third_event'):
                    item[k] = statistics.median(q['vort_counters'][k] / iters for q in p)
            roles[role].append(item)
    b = {k: statistics.median(v[k] for v in roles['B']) for k in roles['B'][0]}
    c = {k: statistics.median(v[k] for v in roles['C']) for k in roles['C'][0]}
    result = {'row': row, 'baseline': b, 'candidate': c, 'speedup': c['ref_ratio'] / b['ref_ratio'],
              'roles': roles}
    if args.pmu:
        result['instructions_ratio'] = c['instructions'] / b['instructions']
        result['cycles_ratio'] = c['cycles'] / b['cycles']
    results.append(result)
    print(row, 'instructions C/B', round(result['instructions_ratio'],6), 'cycles C/B diagnostic',round(result['cycles_ratio'],6),flush=True)
summary = {'rows': results, 'instructions_geomean_c_over_b': math.exp(statistics.mean(math.log(r['instructions_ratio']) for r in results)),
           'args': vars(args), 'timing_scope': 'timing ineligible; diagnostic development host', 'below_instruction_floor': [r['row'] for r in results if r['instructions_ratio'] > 1/.98]}
(out / 'summary.json').write_text(json.dumps(summary, indent=2) + '\n')
print(json.dumps({k:v for k,v in summary.items() if k!='rows'}),flush=True)
