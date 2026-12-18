#!/usr/bin/env python3
"""Recompute the saved paired matrix and PMU evidence without native execution."""
import argparse
import copy
import hashlib
import json
import math
import pathlib
import random
import statistics
import tarfile
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
CORPORA = ('dickens', 'mozilla', 'mr', 'nci', 'ooffice', 'osdb', 'reymont', 'samba', 'sao', 'webster', 'x-ray', 'xml')
ROWS = [f'{c}.{s}.{l}.{life}' for c in CORPORA for s in ('65536', '1048576', 'full') for l in (3, 19) for life in ('cold', 'prepared')]
GM = lambda xs: math.exp(statistics.mean(math.log(x) for x in xs))

def load(path):
    return json.loads(path.read_text())

def close(a, b):
    assert math.isclose(a, b, rel_tol=1e-12, abs_tol=1e-12), (a, b)

def local(root, path):
    p = pathlib.PurePosixPath(path)
    assert not p.is_absolute() and '..' not in p.parts
    return root.joinpath(*p.parts)

def check_report(d, row, role, identities, cpu=None, pmu=False):
    name, size, level, life = row.split('.')
    assert d['schema'] == 'vort.decode-compare.v1' and d['codec'] == 'zstd'
    assert d['lifecycle'] == life and d['rounds'] == 6 and d['warmup'] == 2
    assert d['lifecycle_match'] == f'matched-{life}'
    assert d['vort_api'] == ('NativeFrameDecoder.decodeIntoSlice' if life == 'prepared' else 'decodeFrameInto')
    assert d['reference_api'] == ('ZSTD_decompressDCtx;retained-DCtx' if life == 'prepared' else 'ZSTD_decompress')
    assert d['sampling_mode'] == ('pmu-diagnostic-with-batch-control-overhead' if pmu else 'paired-wall-time')
    assert d['reference_abi'] == 'ZSTD-public-C-ABI' and d['reference_version_origin'] == 'queried-ZSTD_versionString'
    assert d['reference_version'] == '1.6.0'
    assert d['provenance']['executable_sha256'] == identities['baseline' if role == 'B' else 'candidate']
    assert d['provenance']['optimize'] == 'ReleaseFast' and d['provenance']['zig_version'] == '0.16.0'
    assert d['provenance']['target_arch'] == 'x86_64'
    assert d['provenance']['target_cpu'] == 'skylake+pku+sgx'
    assert d['provenance']['benchmark_threads'] == 1
    assert d['provenance']['target_os'] == 'linux' and d['provenance']['target_abi'] == 'gnu'
    assert d['alignment']['guard_bytes'] == 64
    assert all(d['alignment'][k] == 0 for k in ('input_mod64', 'encoded_mod64', 'vort_output_mod64', 'reference_output_mod64'))
    fixtures = load(HERE / 'raw/fixture-identities.json')
    for field, count_field in (('input_path', 'input_bytes'), ('encoded_input_path', 'encoded_bytes')):
        expected = fixtures[pathlib.PurePosixPath(d[field]).name]
        assert d[count_field] == expected['bytes']
        assert d['input_sha256' if field == 'input_path' else 'encoded_sha256'] == expected['sha256']
    if cpu is not None:
        assert d['provenance']['cpu_affinity'] == str(cpu)
    assert pathlib.PurePosixPath(d['input_path']).name == f'{name}.{size}.plain'
    assert pathlib.PurePosixPath(d['encoded_input_path']).name == f'{name}.{size}.zstd.{level}.wire'
    for field in ('every_iteration_count', 'full_output_per_batch', 'guards_per_batch', 'input_unchanged_per_batch'):
        assert d['validation'][field]
    assert d['validation']['prepared_priming'] == (life == 'prepared')
    pairs = d['pairs']
    assert len(pairs) == 6 and [p['pair_id'] for p in pairs] == list(range(d['warmup'], d['warmup'] + 6))
    for index, pair in enumerate(pairs):
        assert pair['first'] == ('vort' if index % 2 == 0 else 'reference')
        assert pair['vort_ns'] > 0 and pair['reference_ns'] > 0
        assert pair['vort_mix'] == pair['reference_mix']
        if pmu:
            counter = pair['vort_counters']
            assert counter['instructions'] > 0 and counter['cycles'] > 0
            assert counter['time_enabled'] == counter['time_running'] > 0
            ids, words = counter['event_ids'], counter['raw_words']
            assert len(set(ids)) == 3 and all(i > 0 for i in ids)
            assert words[0] == 3 and words[1:3] == [counter['time_enabled'], counter['time_running']]
            values = dict(zip(words[4::2], words[3::2]))
            assert [values[i] for i in ids] == [counter['cycles'], counter['instructions'], counter['third_event']]
        else:
            assert pair['vort_counters'] is None
    return statistics.median(p['reference_ns'] / p['vort_ns'] for p in pairs)

def check_throughput(data, summary, ci=True):
    assert summary['complete'] and [r['row'] for r in summary['rows']] == ROWS
    results = []
    for r in summary['rows']:
        samples = r['samples']
        assert len(samples) == 8 and ''.join(s['role'] for s in samples) == 'BCCBCBBC'
        assert r['cpu'] in (3, 13, 0)
        identity = None
        for index, sample in enumerate(samples):
            p = local(data, sample['report'])
            assert int(p.name.split('.')[0]) == index
            receipt = load(p.with_name(p.stem + '.receipt.json'))
            assert receipt['qualified'] and receipt['exit_code'] == 0
            assert receipt['cpu'] == r['cpu'] and receipt['role'] == sample['role']
            assert receipt['cpu_ratio'] >= .95 and receipt['pair_ratio'] <= 1.2
            before, after = receipt['sibling_before'], receipt['sibling_after']
            assert len(before) == len(after) == 8
            delta = [a - b for a, b in zip(after, before)]
            assert all(v >= 0 for v in delta)
            busy = 1 - (delta[3] + delta[4]) / sum(delta) if sum(delta) else 0.0
            close(busy, receipt['sibling_busy'])
            assert busy <= .01
            d = load(p)
            ratio = check_report(d, r['row'], sample['role'], summary['identities'], r['cpu'])
            close(ratio, sample['ratio'])
            assert d['iterations'] == {'65536':100, '1048576':12, 'full':1}[r['row'].split('.')[1]]
            image = (d['input_sha256'], d['encoded_sha256'], d['input_bytes'], d['encoded_bytes'])
            if identity is None:
                identity = image
            assert image == identity
        b = statistics.median(s['ratio'] for s in samples if s['role'] == 'B')
        c = statistics.median(s['ratio'] for s in samples if s['role'] == 'C')
        close(b, r['b_over_ref']); close(c, r['c_over_ref']); close(c / b, r['speedup'])
        results.append(c / b)
    close(GM(results), summary['geomean'])
    close(min(results), summary['min'])
    assert summary['below_0_98'] == [r['row'] for r in summary['rows'] if r['speedup'] < .98]
    close(GM(r['b_over_ref'] for r in summary['rows']), summary['b_over_ref'])
    close(GM(r['c_over_ref'] for r in summary['rows']), summary['c_over_ref'])
    if ci:
        rng = random.Random(20261218)
        draws = []
        for _ in range(4000):
            ratios = []
            for r in summary['rows']:
                b = [s['ratio'] for s in r['samples'] if s['role'] == 'B']
                c = [s['ratio'] for s in r['samples'] if s['role'] == 'C']
                ratios.append(statistics.median(rng.choices(c, k=4)) / statistics.median(rng.choices(b, k=4)))
            draws.append(GM(ratios))
        draws.sort()
        for a, b in zip([draws[100], draws[3899]], summary['ci95_conditional_child_bootstrap']): close(a, b)
    return {'rows':len(results), 'geomean':summary['geomean'], 'ci95_conditional':summary['ci95_conditional_child_bootstrap'],
            'min':summary['min'], 'below_0_98':summary['below_0_98'], 'candidate_over_reference':summary['c_over_ref']}

def check_instructions(data, summary, identities):
    assert [r['row'] for r in summary['rows']] == ROWS
    ratios = []
    for r in summary['rows']:
        vals = {'B': [], 'C': []}
        for index, role in enumerate('BCCB'):
            d = load(data / f'{r["row"]}.0.{index}.{role}.json')
            check_report(d, r['row'], role, identities, 3, pmu=True)
            vals[role].append(statistics.median(p['vort_counters']['instructions'] / d['iterations'] for p in d['pairs']))
        b, c = statistics.median(vals['B']), statistics.median(vals['C'])
        close(c / b, r['instructions_ratio'])
        ratios.append(c / b)
    close(GM(ratios), summary['instructions_geomean_c_over_b'])
    assert summary['below_instruction_floor'] == [r['row'] for r in summary['rows'] if r['instructions_ratio'] > 1 / .98]
    return {'rows':len(ratios), 'instructions_geomean_c_over_b':GM(ratios), 'instructions_floor_failures':summary['below_instruction_floor']}

def run(data, negative):
    for item in load(HERE / 'raw/measurements-manifest.json'):
        p = local(data, item['path'])
        assert p.stat().st_size == item['bytes']
        assert hashlib.sha256(p.read_bytes()).hexdigest() == item['sha256']
    throughput = load(HERE / 'raw/throughput-summary.json')
    instructions = load(HERE / 'raw/instruction-summary.json')
    result = {'throughput':check_throughput(data / 'full144', throughput),
              'instructions':check_instructions(data / 'instruction144', instructions, throughput['identities'])}
    if negative:
        rejected = []
        for kind in ('incomplete', 'missing_row', 'wrong_ratio', 'wrong_image', 'wrong_order', 'path_escape'):
            bad = copy.deepcopy(throughput)
            if kind == 'incomplete': bad['complete'] = False
            if kind == 'missing_row': bad['rows'].pop()
            if kind == 'wrong_ratio': bad['rows'][0]['speedup'] *= 1.05
            if kind == 'wrong_image': bad['identities']['candidate'] = '0' * 64
            if kind == 'wrong_order': bad['rows'][0]['samples'][0]['role'] = 'C'
            if kind == 'path_escape': bad['rows'][0]['samples'][0]['report'] = '../outside.json'
            try: check_throughput(data / 'full144', bad, ci=False)
            except AssertionError: rejected.append(kind)
            else: raise AssertionError(('mutation accepted', kind))
        result['negative_tests_rejected'] = rejected
    print(json.dumps(result, indent=2))

if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('--data-root', type=pathlib.Path)
    ap.add_argument('--negative-tests', action='store_true')
    args = ap.parse_args()
    if args.data_root:
        run(args.data_root, args.negative_tests)
    else:
        with tempfile.TemporaryDirectory(prefix='vort-dense-evidence-') as tmp:
            root = pathlib.Path(tmp)
            with tarfile.open(HERE / 'raw/measurements.tar.xz') as archive:
                for member in archive:
                    dest = local(root, member.name)
                    if member.isdir(): dest.mkdir(parents=True, exist_ok=True)
                    else:
                        assert member.isfile()
                        dest.parent.mkdir(parents=True, exist_ok=True)
                        dest.write_bytes(archive.extractfile(member).read())
            run(root, args.negative_tests)
