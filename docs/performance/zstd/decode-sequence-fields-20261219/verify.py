"""Replay the public byte checks, PMU instructions and timing qualification offline."""
import hashlib
import json
import math
import shlex
import tarfile
from collections import Counter, defaultdict
from pathlib import Path, PurePosixPath
from statistics import geometric_mean, median


def require(condition, message):
    if not condition:
        raise ValueError(message)


def load_archive(directory):
    for line in (directory / 'SHA256SUMS').read_text().splitlines():
        digest, name = line.split('  ', 1)
        actual = hashlib.sha256((directory / name).read_bytes()).hexdigest()
        require(actual == digest, f'checksum mismatch: {name}')
    data = {}
    with tarfile.open(directory / 'measurements.tar.xz', 'r|xz') as archive:
        for member in archive:
            require(member.isfile() and member.name not in data, member.name)
            payload = archive.extractfile(member).read()
            data[member.name] = json.loads(payload) if member.name.endswith('.json') else payload
    return data


def check_sample(report, row, binary, ctx, schedule):
    name, size, level, life = row.split('.')
    require(report['schema'] == 'vort.decode-compare.v1' and report['codec'] == 'zstd', row)
    require(report['lifecycle_match'] == 'matched-' + life and report['lifecycle'] == life, row)
    apis = {'cold': ('decodeFrameInto', 'ZSTD_decompress'),
            'prepared': ('NativeFrameDecoder.decodeIntoSlice', 'ZSTD_decompressDCtx;retained-DCtx')}
    require((report['vort_api'], report['reference_api']) == apis[life], row)
    for prefix, filename in [('input', f'{name}.{size}.plain'), ('encoded', f'{name}.{size}.zstd.{level}.wire')]:
        path = report['input_path' if prefix == 'input' else 'encoded_input_path']
        fixture = ctx['fixtures'][Path(path).name]
        require(Path(path).name == filename, row)
        require((report[f'{prefix}_sha256'], report[f'{prefix}_bytes']) == fixture, row)
    require(report['reference_version'] == '1.6.0' and report['reference_paths'] == [ctx['reference']], row)
    require(ctx['reference'] in report['loaded_shared_library_paths'], row)
    p = report['provenance']
    require(p['executable_sha256'] == binary, row)
    require(all(p[k] == v for k, v in ctx['build'].items()), row)
    validation = report['validation']
    require(all(validation[k] for k in ('every_iteration_count', 'full_output_per_batch',
                                        'guards_per_batch', 'input_unchanged_per_batch')), row)
    require(validation['prepared_priming'] == (life == 'prepared'), row)
    require(report['alignment']['guard_bytes'] == 64, row)
    _, warm, rounds = schedule
    require((report['iterations'], report['warmup'], report['rounds']) == schedule, row)
    require(len(report['pairs']) == rounds and len(report['warmup_pairs']) == warm, row)
    for index, pair in enumerate(report['warmup_pairs'] + report['pairs']):
        require(pair['pair_id'] == index and pair['first'] == ('vort', 'reference')[index % 2], row)
        require(pair['vort_mix'] == pair['reference_mix'] and min(pair['vort_ns'], pair['reference_ns']) > 0, row)


def check_bytes(data, prefix, candidate, ctx):
    base = prefix + '/bytes/'
    paths = {k for k in data if k.startswith(base)}
    require(paths == {base + r + '.json' for r in ctx['rows']}, prefix + ' byte grid')
    for row in ctx['rows']:
        check_sample(data[base + row + '.json'], row, candidate, ctx, (1, 0, 2))
    return len(paths)


def check_pmu(data, prefix, ids, ctx):
    base = prefix + '/pmu/'
    summary = data[base + 'summary.json']
    args = summary['args']
    require(args['visits'] == 1 and args['cpu'] == 3 and args['pmu'], prefix + ' PMU policy')
    rows = [r['row'] for r in summary['rows']]
    require(rows == args['rows'] and len(set(rows)) == 6, prefix + ' PMU plan')
    ratios = {}
    for row_result in summary['rows']:
        row = row_result['row']
        iters = {'65536': 200, '1048576': 12}[row.split('.')[1]]
        counts = defaultdict(list)
        for index, role in enumerate('BCCB'):
            report = data[f'{base}{row}.0.{index}.{role}.json']
            check_sample(report, row, ids[role], ctx, (iters, 2, 6))
            require(report['provenance']['cpu_affinity'] == str(args['cpu']), row)
            pmu = report['pmu']
            require(pmu['group'] == 'branch_misses' and not pmu['scaled'] and not pmu['reference_counted'], row)
            for pair in report['warmup_pairs'] + report['pairs']:
                counter = pair['vort_counters']
                words = counter['raw_words']
                require(words[:3] == [3, counter['time_enabled'], counter['time_running']], row)
                require(words[1] == words[2] > 0, row)
                require(words[3::2] == [counter[k] for k in ('cycles', 'instructions', 'third_event')], row)
                require(words[4::2] == counter['event_ids'], row)
            counts[role].append(median(p['vort_counters']['instructions'] / iters for p in report['pairs']))
        ratio = median(counts['C']) / median(counts['B'])
        require(math.isclose(ratio, row_result['instructions_ratio'], rel_tol=1e-12), row)
        ratios[row] = ratio
    require(math.isclose(geometric_mean(ratios.values()), summary['instructions_geomean_c_over_b'],
                         rel_tol=1e-12), prefix + ' instruction geomean')
    return ratios


def check_screen(data, prefix, ids, ctx):
    base = prefix + '/screen/'
    plan = data[base + 'plan.json']
    q = plan['qualification']
    require((q['cpu_ratio_min'], q['pair_ratio_max'], q['sibling_busy_max']) == (.95, 1.20, .01), prefix)
    require(plan['args']['visits'] == 1, prefix)
    require(plan['identities'] == {'baseline': ids['B'], 'candidate': ids['C'],
                                   'reference': ctx['ref_sha256']}, prefix)
    reports = {k for k in data if k.startswith(base + 'reports/') and k.endswith('.json')}
    receipts = {k for k in reports if k.endswith('.receipt.json')}
    require({k.removesuffix('.receipt.json') + '.json' for k in receipts} == reports - receipts, prefix)
    failures = Counter()
    windows = defaultdict(dict)
    qualified = 0
    for k in sorted(receipts):
        r = data[k]
        path = PurePosixPath(r['report'])
        _, corpus, condition, cpu, epoch, child = path.parts
        row = corpus + '.' + condition
        index, role, _, suffix = child.split('.')
        require(row in plan['rows'] and suffix == 'json' and role == r['role'] == 'BCCB'[int(index)], k)
        require(k == base + str(path).removesuffix('.json') + '.receipt.json' and r['exit_code'] == 0, k)
        report = data[base + str(path)]
        require(report['provenance']['cpu_affinity'] == cpu == str(r['cpu']), k)
        require(r['command'] == ['taskset', '-c', cpu] + shlex.split(report['provenance']['command']), k)
        iters = {'65536': 100, '1048576': 12}[condition.split('.')[0]]
        check_sample(report, row, ids[role], ctx, (iters, 2, 6))
        spread = max(max(p[n] for p in report['pairs']) / min(p[n] for p in report['pairs'])
                     for n in ('vort_ns', 'reference_ns'))
        ticks = [a - b for a, b in zip(r['sibling_after'], r['sibling_before'])]
        busy = 1 - sum(ticks[3:5]) / sum(ticks) if sum(ticks) else 0
        require(math.isclose(busy, r['sibling_busy']) and math.isclose(spread, r['pair_ratio']), k)
        failed = {'cpu': r['cpu_ratio'] < .95, 'spread': spread > 1.2, 'sibling': busy > .01}
        good = not any(failed.values())
        require(good == r['qualified'], k)
        failures.update(name for name in failed if failed[name])
        if good:
            qualified += 1
            visits = windows[row, cpu, epoch]
            require(index not in visits, k)
            visits[index] = median(p['reference_ns'] / p['vort_ns'] for p in report['pairs'])
    complete = {}
    for (row, cpu, epoch), visits in windows.items():
        if len(visits) == 4:
            require(row not in complete, row)
            complete[row] = median((visits['1'], visits['2'])) / median((visits['0'], visits['3']))
    checkpoint = data[base + 'incomplete.json']
    require(checkpoint['missing_rows'] == [r for r in plan['rows'] if r not in complete], prefix)
    require({r['row'] for r in checkpoint['complete_rows']} == complete.keys(), prefix)
    for r in checkpoint['complete_rows']:
        require(math.isclose(r['speedup'], complete[r['row']], rel_tol=1e-12), r['row'])
    return {'children': len(receipts), 'qualified_children': qualified, 'guard_failures': dict(failures),
            'planned_rows': len(plan['rows']), 'qualified_speedups': complete}


def main():
    data = load_archive(Path(__file__).resolve().parent)
    identity = data['identities.json']
    receipt = data['fixtures/receipt.json']
    reference = receipt['generator']
    require(identity['reference_commit'] == reference['source_revision'], 'reference revision')
    for name in ('raw-fields', 'top-field'):
        patch = data[name + '/candidate.patch']
        require(hashlib.sha256(patch).hexdigest() == identity[name + '_patch_sha256'], name + ' patch')
    require(identity['reference_sha256'] == reference['library_sha256'], 'reference SHA-256')
    fixtures = {Path(f['path']).name: (f['sha256'], f['bytes']) for f in receipt['files']}
    rows = set()
    for filename in fixtures:
        if filename.endswith('.wire'):
            name, size, _, level, _ = filename.split('.')
            rows.update(f'{name}.{size}.{level}.{life}' for life in ('prepared', 'cold'))
    require(len(fixtures) == 108 and len(rows) == 144, 'fixture coverage')
    ctx = {'fixtures': fixtures, 'rows': rows, 'build': identity['build'],
           'reference': reference['library'], 'ref_sha256': reference['library_sha256']}
    for prefix in ('raw-fields', 'top-field'):
        ids = {'B': identity['baseline_sha256'], 'C': identity[prefix + '_sha256']}
        count = check_bytes(data, prefix, ids['C'], ctx)
        ratios = check_pmu(data, prefix, ids, ctx)
        timing = check_screen(data, prefix, ids, ctx)
        print(json.dumps({'experiment': prefix, 'byte_rows': count, 'instructions_c_over_b': ratios,
                          'instruction_geomean': geometric_mean(ratios.values()), 'screen': timing}, indent=2))


if __name__ == '__main__':
    main()
