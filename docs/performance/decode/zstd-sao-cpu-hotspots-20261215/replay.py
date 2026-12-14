"""Strict offline replay of six SAO raw-IP profiles, inline mappings and source groups."""
import argparse
import collections
import json
import os
from pathlib import Path, PurePosixPath
import posixpath
import re
import sys
import tarfile
import types

from common import ORDER, PROBE_SHA, parse_raw, plan_check, recorded_samples, require, sha, write
from analyze import summarize
from mapping import parse_addr2line


class MetadataPath:
    def __init__(self, value):self.value = posixpath.normpath(str(value))
    def resolve(self, *args, **kwargs):return self
    def __str__(self):return self.value
    @property
    def name(self):return PurePosixPath(self.value).name


def helpers(files):
    loaded = {}
    for name in ('pmu_evidence', 'fixtures', 'evidence', 'matrix'):
        module = types.ModuleType(name); module.__file__ = '/archive/helpers/' + name + '.py'; sys.modules[name] = module
        exec(compile(files['helpers/' + name + '.py'], module.__file__, 'exec'), module.__dict__); loaded[name] = module
    loaded['evidence'].Path = MetadataPath
    return loaded['evidence'], loaded['matrix']


def retention_cg(files, frozen):
    prefix = 'retention-cg/'; meta = json.loads(files[prefix + 'instructions.json'])
    require(meta['probe_sha256'] == PROBE_SHA and meta['probe'] == frozen['probe'], 'Static CG native identity differs')
    asm = files[prefix + 'generic-split-asm.stdout'].decode()
    rows = [{'ip': hex(int(m[1], 16)), 'asm': m[2]} for line in asm.splitlines()
            if (m := re.match(r'^\s*([0-9a-f]+):\s+(.*)$', line))]
    require(rows == meta['instructions'] and files[prefix + 'generic-split-asm.exit'].strip() == b'0', 'Static CG instruction facts differ')
    command = json.loads(files[prefix + 'generic-split-source.command.json'])
    require(command == ['addr2line', '-a', '-f', '-i', '-e', frozen['probe'], *[x['ip'] for x in rows]] and
            files[prefix + 'generic-split-source.exit'].strip() == b'0', 'Static CG source command differs')
    frames = parse_addr2line(files[prefix + 'generic-split-source.stdout'].decode())
    rebuilt = []
    for row in rows:
        mapped = frames[row['ip']]
        lines = sorted({x['line'] for x in mapped if x['path'] and x['path'].endswith('/src/zstd.zig') and x['line']})
        rebuilt.append(row | {'inline_frames': mapped, 'root_source_lines': lines,
                              'retention_source_context': any(18263 <= n <= 18265 for n in lines)})
    stored = json.loads(files[prefix + 'annotated.json']); source = files['source-snapshots/src/zstd.zig'].decode().splitlines()
    require(stored['instructions'] == rebuilt and stored['source_excerpt'] ==
            [{'line': n, 'text': source[n - 1]} for n in range(18259, 18268)] and
            stored['static_only'] is True and stored['callee_self_periods_transferred'] is False, 'Static source annotation differs')
    return {'memcpy_static_calls_in_retention_source_context': [x for x in rebuilt if
            x['retention_source_context'] and 'call' in x['asm'] and 'memcpy' in x['asm']],
            'dynamic_call_count_or_callee_periods_inferred': False}


def verify(files):
    read = lambda name: json.loads(files[name])
    plan, frozen, state = read('origin/plan.json'), read('origin/frozen.json'), read('origin/state.json')
    plan_check(plan, frozen)
    require(state['terminal'] is True and state['phase'] == 'complete' and len(state['draws']) == 6 and files['origin/run.exit'].strip() == b'0',
            'Original six-draw capture is not terminal zero')
    require(files['origin/identity-before.json'] == files['origin/identity-after.json'] and
            files['origin/source-equivalence.exit'].strip() == b'0' and files['origin/source-equivalence.diff'] == b'',
            'Original binary/fixture/library/source equivalence drift')
    identity = read('origin/identity-before.json'); fixture = plan['task_templates']['cold']['fixture']
    require(identity == {'probe': PROBE_SHA, 'library': frozen['references']['zstd']['file_sha256'][frozen['references']['zstd']['path']],
            'input': fixture['input_sha256'], 'wire': fixture['encoded_sha256']}, 'Original identity mismatch')
    supplied = read('analysis-v2.json'); rules = read('tools/source-group-rules.json')
    require(len(supplied['draws']) == 6 and supplied['all_six_draws_preserved'] is True and
            supplied['retry_or_draw_selection'] is False and supplied['startup_validation_harness_included'] is True and
            supplied['throughput_adoption_claim'] is False and supplied['source_or_probe_executions'] == 0, 'Profile analysis scope changed')
    require(supplied['source_rules'] == rules and rules['source_basis']['probe_sha256'] == PROBE_SHA,
            'Source rules or binary binding differ')
    map_plan = read('symbolized/mapping-plan.json'); mapping = {}
    require(map_plan['probe_sha256'] == PROBE_SHA and map_plan['elf_type'] == 'ET_EXEC', 'Inline mapping binary identity differs')
    for chunk in map_plan['chunks']:
        prefix = 'symbolized/' + chunk['prefix']; command = read(prefix + '.command.json')
        require(command == ['addr2line', '-a', '-f', '-i', '-e', frozen['probe'], *chunk['ips']] and
                files[prefix + '.exit'].strip() == b'0', 'All-native-PC addr2line command/exit differs')
        mapped = parse_addr2line(files[prefix + '.stdout'].decode())
        require(set(mapped) == set(chunk['ips']) and not set(mapped) & set(mapping), 'Addr2line coverage differs')
        mapping.update(mapped)
    require(set(mapping) == set(map_plan['all_unique_native_sample_ips']) and mapping == supplied['inline_mapping'] and
            map_plan == supplied['mapping_plan'], 'Actual sampled PC mapping differs')
    for binding in supplied['source_bindings'].values():
        if binding['mode'] == 'frozen_git_source_match':
            require(binding['frozen_revision'] == frozen['source']['revision'] and binding['git_exit'] == 0 and
                    sha(files['source-snapshots/' + binding['relative_path']]) == binding['sha256'], 'Mapped source snapshot identity differs')
    evidence, matrix = helpers(files); results, seen, siblings = [], set(), []
    for index, (life, draw) in enumerate(ORDER):
        label = life + '-draw' + str(draw); receipt = read('origin/' + label + '-receipt.json')
        require(receipt == state['draws'][index] and receipt['validated'] is True and receipt['exit'] == 0 and
                receipt['label'] == label and receipt['draw'] == draw and receipt['lifecycle'] == life and
                sha(files['origin/' + label + '.data']) == receipt['perf_data_sha256'] and
                files['origin/' + label + '.exit'].strip() == b'0', 'Original draw/perf data binding differs')
        task = plan['task_templates'][life] | {'iterations': 100}; config = frozen['config'] | {'cpu': 11, 'rounds': 6, 'warmup': 2}
        report = read('origin/' + label + '.json'); evidence.validate_report(report, task, frozen | {'config': config}, verify_files=False)
        require(read('origin/' + label + '.command.json') == ['taskset', '-c', '11', 'perf', 'record', '-F', '997', '-e',
            'cycles:u', '--call-graph', 'lbr', '-o', receipt['perf_data'], '--', *matrix.arguments(frozen['probe'], task, frozen['references'], config)],
            'Original fixed profiling command differs')
        prefix = 'decoded/' + label
        require(read(prefix + '.command.json') == ['perf', 'script', '-G', '-i', receipt['perf_data'], '-F', 'period,ip,sym,dso'] and
                files[prefix + '.exit'].strip() == b'0', 'Raw-IP decode command or terminal exit differs')
        rows = parse_raw(files[prefix + '.stdout'].decode())
        require(len(rows) == recorded_samples(files['origin/' + label + '.log'].decode()), 'Raw sample count disagrees with perf stderr')
        result = summarize(rows, label, frozen, mapping, rules)
        require(result == supplied['draws'][index], 'Independent self-period/source-group summary differs: ' + label)
        results.append(result); seen.update(x['ip'] for x in rows if x['dso'] == frozen['probe'])
        before, after = receipt['sibling_ticks_before'], receipt['sibling_ticks_after']
        require(len(before) == len(after) == 8 and all(type(x) is int and x >= 0 for x in before + after), 'Wrong SMT tick vectors')
        delta = [b - a for a, b in zip(before, after, strict=True)]
        require(all(x >= 0 for x in delta) and sum(delta) > 0, 'Invalid SMT tick delta')
        siblings.append({'label': label, 'delta': delta, 'busy_fraction': sum(delta[:3] + delta[5:]) / sum(delta),
                         'acceptance_qualification': False})
    require(seen == set(mapping) and len(results) == 6, 'Six-draw/full-PC traversal differs')
    wire = read('wire-header.json'); header = bytes.fromhex(wire['first_five_bytes'])
    require(wire['encoded_sha256'] == fixture['encoded_sha256'] and header[:4] == bytes.fromhex('28b52ffd') and
            len(header) == 5 and not header[4] & 4 and wire['checksum_present'] is False, 'Current wire checksum provenance differs')
    cg = retention_cg(files, frozen)
    source_only = None
    if 'source-only-audit/inventory.json' in files:
        inventory = read('source-only-audit/inventory.json')
        for item in inventory['inputs']:
            require(sha(files[item['member']]) == item['sha256'] and len(files[item['member']]) == item['bytes'],
                    'Source-only audit inventory identity differs')
        quantitative = read('source-only-audit/quantitative-eligibility.json')
        require(quantitative['fixture']['wire_sha256'] == fixture['encoded_sha256'] and
                quantitative['actual_executor_hits_observed'] is False and quantitative['throughput_measured'] is False,
                'Source-only eligibility scope differs')
        source_only = {'counts': quantitative['counts'], 'decisions': quantitative['decisions'],
                       'scope': inventory['scope'], 'profile_or_runtime_hit_attribution': False}
    return {'schema': 'vort.zstd.sao-self-profile-replay.v1', 'complete_replay': True, 'draws': results, 'retention_static_CG': cg,
            'source_only_eligibility': source_only,
            'source_rules': rules, 'unique_native_sample_IPs': len(mapping), 'siblings_all_preserved': siblings,
            'all_six_draws_preserved': True, 'startup_validation_harness_included': True,
            'retry_or_best_draw_selection': False, 'throughput_adoption_claim': False,
            'LBR_ancestor_or_inclusive_cost_attribution': False, 'memcpy_caller_cost_inferred': False,
            'static_eligible_blocks_are_runtime_hits': False, 'source_or_probe_executions': 0}


def load(bundle):
    index = json.loads((bundle / 'archive-index.json').read_bytes()); files = {}; total = 0
    with tarfile.open(bundle / 'raw.tar.xz', 'r:xz') as archive:
        for member in archive:
            require(member.isfile() and not PurePosixPath(member.name).is_absolute() and '..' not in PurePosixPath(member.name).parts and
                    member.name not in files and 0 <= member.size <= 128 * 1024**2, 'Invalid profile archive member')
            total += member.size; require(total <= 512 * 1024**2, 'Profile archive exceeds replay bound')
            files[member.name] = archive.extractfile(member).read()
    require(set(files) == set(index['files']), 'Profile raw scope differs')
    for name, item in index['files'].items():require(item == {'bytes': len(files[name]), 'sha256': sha(files[name])}, 'Raw profile digest differs: ' + name)
    for name in ('common.py', 'decode.py', 'symbolize.py', 'mapping.py', 'analyze.py', 'replay.py', 'pack.py', 'negative.py', 'source-group-rules.json'):
        require((bundle / name).read_bytes() == files['tools/' + name], 'Profile replay tool/rule drift: ' + name)
    return files


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bundle', type=Path, default=Path(__file__).resolve().parent)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--negative-tests', action='store_true')
    args = parser.parse_args(); os.sched_setaffinity(0, {0}); files = load(args.bundle)
    if args.negative_tests:
        from negative import negative_tests
        result = negative_tests(files)
    else:result = verify(files)
    if args.out:write(args.out, result)
    print(json.dumps({'complete_replay': result.get('complete_replay'), 'draws': result.get('draws') and len(result['draws']),
                      'unique_native_sample_IPs': result.get('unique_native_sample_IPs'), 'negative_tests': result.get('passed')}))
