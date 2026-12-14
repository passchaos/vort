"""Recompute fixed raw sample-IP period summaries without perf, ELF or libraries."""
import argparse
import collections
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import posixpath
import re
import sys
import tarfile
import types

ROOT = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
VORT = '/tmp/vort-zstd-native-generic-grouped.EokMTQ/baseline/bin/vort-decode-compare'


def require(value, message):
    if not value:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def load():
    index = json.loads((ROOT / 'archive-index.json').read_bytes())
    files = {}
    with tarfile.open(ROOT / 'raw.tar.xz', 'r:xz') as archive:
        for m in archive:
            require(m.isfile() and not PurePosixPath(m.name).is_absolute() and '..' not in PurePosixPath(m.name).parts and m.name not in files, 'Invalid archive member')
            files[m.name] = archive.extractfile(m).read()
    require(set(files) == set(index['files']), 'Raw scope differs')
    for name, expected in index['files'].items():
        require(expected == {'bytes': len(files[name]), 'sha256': sha(files[name])}, 'Raw checksum differs')
    return files


class MetadataPath:
    def __init__(self, value):
        self.value = posixpath.normpath(str(value))
    def resolve(self, *args, **kwargs):
        return self
    def __str__(self):
        return self.value
    @property
    def name(self):
        return PurePosixPath(self.value).name


def helpers(files):
    loaded = {}
    for name in ('pmu_evidence', 'fixtures', 'evidence', 'matrix'):
        module = types.ModuleType(name)
        module.__file__ = '/archive/helpers/' + name + '.py'
        sys.modules[name] = module
        exec(compile(files['helpers/' + name + '.py'], module.__file__, 'exec'), module.__dict__)
        loaded[name] = module
    loaded['evidence'].Path = MetadataPath
    return loaded['evidence'], loaded['matrix']


def decode(text):
    rows, bad = [], []
    pattern = re.compile(r'^\s*(\d+)\s+([0-9a-fA-F]+)\s+(.*?)\s+\((.*)\)\s*$')
    for line in text.splitlines():
        if not line.strip():
            continue
        m = pattern.match(line)
        if m is None:
            bad.append(line)
        else:
            rows.append({'period': int(m[1]), 'ip': '0x' + format(int(m[2], 16), 'x'), 'symbol': m[3], 'dso': m[4]})
    return rows, bad


def summarize(text, draw, supplied, rules):
    rows, bad = decode(text)
    dso = collections.defaultdict(lambda: [0, 0])
    symbols = collections.defaultdict(lambda: [0, 0])
    pcs = collections.defaultdict(lambda: [0, 0])
    for row in rows:
        dso[row['dso']][0] += row['period']
        dso[row['dso']][1] += 1
        if row['dso'] == VORT:
            symbols[row['symbol']][0] += row['period']
            symbols[row['symbol']][1] += 1
            pcs[(row['ip'], row['symbol'])][0] += row['period']
            pcs[(row['ip'], row['symbol'])][1] += 1
    denominator, samples = dso[VORT]
    symbol_rows = [{'symbol': name, 'periods': p, 'samples': c, 'pct_vort_binary': 100 * p / denominator}
                   for name, (p, c) in sorted(symbols.items(), key=lambda x: -x[1][0])]
    groups = []
    for group, members in rules.items():
        matched = [s for s in symbol_rows if s['symbol'] in members]
        periods = sum(s['periods'] for s in matched)
        groups.append({'group': group, 'periods': periods, 'samples': sum(s['samples'] for s in matched),
                       'pct_vort_binary': 100 * periods / denominator, 'members': [s['symbol'] for s in matched]})
    ip_rows = [{'ip': ip, 'symbol': symbol, 'periods': p, 'samples': c}
               for (ip, symbol), (p, c) in sorted(pcs.items(), key=lambda x: -x[1][0])]
    return {'draw': draw, 'exit': 0, 'stderr': '', 'bad_rows': bad, 'samples': len(rows),
            'periods_all_dsos': sum(s['period'] for s in rows), 'vort_binary_periods': denominator,
            'vort_binary_samples': samples,
            'dso_totals': [{'dso': name, 'periods': p, 'samples': c} for name, (p, c) in sorted(dso.items(), key=lambda x: -x[1][0])],
            'groups': groups, 'all_vort_symbols': symbol_rows,
            'top_actual_sample_IPs': ip_rows[:len(supplied['top_actual_sample_IPs'])],
            'first_raw_lines': text.splitlines()[:len(supplied['first_raw_lines'])]}, ip_rows


def replay(files):
    read = lambda name: json.loads(files[name])
    supplied = read('supplied-exact-self.json')
    plan, frozen, state = read('origin/plan.json'), read('origin/frozen.json'), read('origin/state.json')
    require(state['terminal'] and state['phase'] == 'complete' and files['origin/run.exit'].strip() == b'0', 'Original profile not terminal')
    require(plan['draws'] == 3 and plan['iterations'] == 5000 and plan['rounds'] == 6 and plan['warmup'] == 2 and
            plan['codec_cpu'] == 11 and plan['observer_cpu'] == 0 and plan['no_retries_or_best_draw_selection'], 'Fixed profile plan differs')
    require(files['origin/identity-before.json'] == files['origin/identity-after.json'], 'Original identity drift')
    evidence, matrix = helpers(files)
    task = plan['task'] | {'iterations': 5000}
    config = frozen['config'] | {'cpu': 11, 'rounds': 6, 'warmup': 2}
    rules = {}
    for group in supplied['draws'][0]['groups']:
        rules[group['group']] = sorted({s for draw in supplied['draws'] for g in draw['groups'] if g['group'] == group['group'] for s in g['members']})
    results, all_ip_weights, sibling = [], {}, []
    for draw in range(3):
        require(sha(files[f'origin/draw{draw}.data']) == supplied['data_sha256'][draw] and files[f'origin/draw{draw}.exit'].strip() == b'0', 'Original perf data/exit differs')
        report = read(f'origin/draw{draw}.json')
        evidence.validate_report(report, task, frozen | {'config': config}, verify_files=False)
        expected = ['taskset', '-c', '11', 'perf', 'record', '-F', '997', '-e', 'cycles:u', '--call-graph', 'lbr', '-o',
                    '/tmp/vort-zstd-nci-cpu-diagnosis.0rzfrti5/draw' + str(draw) + '.data', '--',
                    *matrix.arguments(frozen['probe'], task, frozen['references'], config)]
        require(read(f'origin/draw{draw}.command.json') == expected, 'Original fixed draw command differs')
        require(files[f'decoded/draw{draw}.exit'].strip() == b'0' and files[f'decoded/draw{draw}.stderr'] == b'', 'Read-only perf script failed')
        result, ip_weights = summarize(files[f'decoded/draw{draw}.txt'].decode(), draw, supplied['draws'][draw], rules)
        require(result == supplied['draws'][draw], 'Exact raw-IP self-period summary differs: draw' + str(draw))
        results.append(result)
        all_ip_weights[str(draw)] = ip_weights
        d = state['draws'][draw]
        delta = [b - a for a, b in zip(d['sibling_ticks_before'], d['sibling_ticks_after'], strict=True)]
        require(len(delta) == 8 and delta == supplied['sibling8_tick_deltas'][draw] and d['exit'] == 0 and d['validated'], 'Original sibling/draw receipt differs')
        sibling.append({'draw': draw, 'delta': delta, 'busy_fraction': sum(delta[:3] + delta[5:]) / sum(delta),
                        'acceptance_qualification': False})
    census = read('origin/metadata-census.json')
    block = census['blocks'][0]
    require(census['block_count'] == 1 and block['literals_bytes'] == 2200 and block['literals_encoded_bytes'] == 1221 and
            block['huffman_width'] == 9 and block['huffman_stream_count'] == 4 and block['sequence_count'] == 1342 and
            block['sequence_mode_byte'] == 0xa8 and block['fse_logs'] == [8, 8, 8] and block['predicted_route'] == 'medium', 'Profile census differs')
    require(all(g['samples'] == 0 for d in results for g in d['groups'] if g['group'] == 'DW'), 'Unexpected dense/wide self samples')
    commands = read('decoded/commands.json')
    require(len(commands) == 3 and all(x['argv'][:3] == ['perf', 'script', '-G'] and x['argv'][-2:] == ['-F', 'period,ip,sym,dso'] and x['exit'] == 0 for x in commands), 'Authoritative raw sample-IP decode command differs')
    return {'schema': 'vort.zstd.nci-exact-ip-replay.v1', 'complete_replay': True, 'fixed_draws': 3,
            'draws': results, 'all_actual_sample_ip_weights': all_ip_weights, 'group_rules': rules,
            'sibling_ticks': sibling, 'census': census, 'identity_before_after_equal': True,
            'denominator': 'all self periods in Vort binary, including harness; foreign DSOs separately reported',
            'LBR_ancestor_inclusive_attribution': False, 'unknown_high_addresses_are_kernel': False,
            'retry_or_best_draw_selection': False, 'throughput_rank_or_IPC_claim': False,
            'causal_or_memory_claim': False, 'source_or_probe_executions': 0}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--check', type=Path)
    args = parser.parse_args()
    os.sched_setaffinity(0, {0})
    result = replay(load())
    if args.check:
        require(result == json.loads(args.check.read_bytes()), 'Published summary differs')
    if args.out:
        require(not args.out.exists(), 'Output exists')
        args.out.write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
    print(json.dumps({'complete_replay': True, 'draws': 3, 'vort_samples': [x['vort_binary_samples'] for x in result['draws']]}))
