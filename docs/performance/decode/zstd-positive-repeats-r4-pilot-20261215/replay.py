"""Replay positive-repeats R4 seven-row diagnostics and separated revision stages."""
import argparse
import ast
import hashlib
import json
import math
import os
from pathlib import Path, PurePosixPath
import posixpath
import re
import statistics
import sys
import tarfile

ROOT = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
TARGETS = ['sao-full-cold', 'sao-full-prepared', 'dickens-1m-prepared', 'mozilla-full-prepared']
CONTROLS = ['nci-64k-cold', 'x-ray-64k-prepared', 'xml-64k-cold']
HELPERS = ('evidence.py', 'matrix.py', 'fixtures.py', 'pmu_evidence.py')
PATCHES = ['d7f3cdd65b680eee1e91152f433143f1971e4fe0bfa558c86caba6ae51a81d6f','269d044e05667839bc7c8327edda69e2e595c20eec7a40b174f1abd5a92db4c5','25091c7183e770f069c6ca887ae5f1374dc46a71dd0caaef7f13dfd860d9e3ab','ad0f2bd2ed190cb80d490bfa722bc3d83e0c142d3524914d07a6defbd81f3519']
PROBE = '54b2efc2ca0c908a632a420e4674d5afb9d1666e05b8058748337621da1b43ca'
BASE_PROBE = 'f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c'


def require(condition, message):
    if not condition:
        raise ValueError(message)

def sha(data):
    return hashlib.sha256(data).hexdigest()

class MetadataPath:
    """Canonical archived absolute paths; never inspect the live filesystem."""
    def __init__(self, path):
        self.path = posixpath.normpath(str(path))

    def __str__(self):
        return self.path

    def resolve(self, *args, **kwargs):
        return self

    @property
    def name(self):
        return PurePosixPath(self.path).name

class Raw:
    def __init__(self, files, index):
        self.files, self.index = files, index

    def read(self, name):
        if name not in self.files:
            raise FileNotFoundError(name)
        return self.files[name]

    def json(self, name):
        return json.loads(self.read(name))

def integrity(raw):
    require(set(raw.files) == set(raw.index['files']), 'Missing or extra raw member')
    for name, identity in raw.index['files'].items():
        content = raw.read(name)
        require(len(content) == identity['bytes'] and sha(content) == identity['sha256'], 'Raw digest drift: ' + name)
    for name in HELPERS:
        require(sha((ROOT / 'helpers' / name).read_bytes()) == sha(raw.read('helpers/' + name)), 'Replay helper differs: ' + name)

def load():
    index = json.loads((ROOT / 'archive-index.json').read_bytes())
    files = {}
    with tarfile.open(ROOT / 'raw.tar.xz', 'r:xz') as archive:
        for member in archive:
            require(member.isfile() and not PurePosixPath(member.name).is_absolute()
                    and '..' not in PurePosixPath(member.name).parts and member.name not in files, 'Invalid tar member')
            files[member.name] = archive.extractfile(member).read()
    raw = Raw(files, index)
    integrity(raw)
    return raw

def helpers():
    sys.path.insert(0, str(ROOT / 'helpers'))
    import evidence
    import matrix
    import fixtures
    import pmu_evidence
    evidence.Path = MetadataPath
    return evidence, matrix

def plan_check(plan):
    require(plan['targets'] == TARGETS and plan['controls'] == CONTROLS, 'Frozen targets/control classification changed')
    require(plan['outer_pairs'] == 8 and plan['children_per_side'] == 3 and plan['smt_sibling_limit'] == .01, 'Sampling plan changed')
    require(plan['cpu_choices'] == [11, 2, 13, 4, 6], 'CPU retry order changed')
    require(plan['full_acceptance'] == {'required_zstd_rows': 144, 'minimum_whole_matrix_geomean': 1.03,
                                      'confidence_interval_excludes_parity': True, 'known_sao_cliff_minimum': 1.2,
                                      'all_row_floor': .98}, 'Full acceptance bar changed')

def geom(values):
    return math.exp(statistics.mean(map(math.log, values)))

def key_mapping(raw, variant):
    tree = ast.parse(raw.read('pilot/' + variant + '/measure.py'))
    matches = [node.value for node in tree.body if isinstance(node, ast.Assign)
               and any(isinstance(target, ast.Name) and target.id == 'keys' for target in node.targets)]
    require(len(matches) == 1, 'Original workload mapping missing')
    return ast.literal_eval(matches[0])

def window(raw, variant, label, frozen, candidate, task, plan, modules):
    evidence, matrix = modules
    prefix = 'pilot/' + variant + '/' + label + '/'
    stored = raw.json(prefix + 'summary.json')
    cpu = stored['cpu']
    topology = json.loads((ROOT / 'identities.json').read_bytes())['topology']
    require(cpu in plan['cpu_choices'] and sorted(topology[str(cpu)]) == sorted([cpu, stored['sibling']]), 'Recorded SMT topology mismatch')
    require(type(stored['sibling_busy']) in (int, float) and 0 <= stored['sibling_busy'] <= 1, 'Invalid recorded SMT fraction')
    roles = {'base': {'path': frozen['probe'], 'sha256': frozen['probe_sha256']},
             'trial': {'path': candidate['executable'], 'sha256': candidate['executable_sha256']}}
    config = frozen['config'] | {'cpu': cpu}
    strata, paired, visited = [], [], set()
    for index in range(plan['outer_pairs']):
        order = ('base', 'trial') if index % 2 == 0 else ('trial', 'base')
        controls = {}
        record = {'order': list(order), 'child_times': {}}
        for role in order:
            children = []
            for child in range(plan['children_per_side']):
                name = prefix + f'pair{index}-{role}-{child}.json'
                item = raw.json(name)
                expected = ['taskset', '-c', str(cpu)] + matrix.arguments(roles[role]['path'], task, frozen['references'], config)
                require(item['argv'] == expected and isinstance(item['stderr'], str), 'Raw command binding changed')
                report = item['probe']
                evidence.validate_report(report, task, frozen | {'config': config, 'probe_sha256': roles[role]['sha256']}, verify_files=False)
                children.append(report)
                visited.add(name)
            selected = matrix.least_delayed_child(children)
            controls[role] = children[selected]
            record['child_times'][role] = {'selected': selected,
                'vort_median_ns': [item['summary']['vort_median_ns'] for item in children]}
        before, after = controls['base'], controls['trial']
        pairs = []
        for base_pair, trial_pair in zip(before['pairs'], after['pairs'], strict=True):
            require(base_pair['pair_id'] == trial_pair['pair_id'] and base_pair['first'] == trial_pair['first'], 'Inner pair identity changed')
            pairs.append({'first': base_pair['first'], 'vort_ns': trial_pair['vort_ns'], 'reference_ns': base_pair['vort_ns']})
        strata.append({'pairs': pairs})
        record['candidate_over_baseline'] = before['summary']['vort_median_ns'] / after['summary']['vort_median_ns']
        record['co_timed_libzstd'] = before['summary']['reference_median_ns'] / after['summary']['reference_median_ns']
        paired.append(record)
    bootstrap = evidence.bootstrap_log_mean(strata, seed=0x20261214, resamples=2000)
    tick_check(stored)
    result = {'paired': paired, 'geomean_median_ratio': geom(record['candidate_over_baseline'] for record in paired),
              'reference_ratio': geom(record['co_timed_libzstd'] for record in paired), 'bootstrap': bootstrap,
              'cpu': cpu, 'sibling': stored['sibling'], 'sibling_busy': stored['sibling_busy'],
              'sibling_ticks_before': stored['sibling_ticks_before'], 'sibling_ticks_after': stored['sibling_ticks_after'],
              'probes': roles, 'fixture': task['fixture']['key']}
    require(result == stored, 'Window summary / least-delayed selection / bootstrap changed: ' + label)
    expected_names = {name for name in raw.files if name.startswith(prefix) and re.fullmatch(r'pair\d+-(base|trial)-\d+\.json', name.removeprefix(prefix))}
    require(visited == expected_names, 'Extra or missing raw child in window')
    return result, visited

def select_window(screen, workload, summaries, plan):
    item = screen[workload]
    attempts = item['attempts']
    expected = [workload + '-' + str(cpu) + '-throughput' for cpu in plan['cpu_choices'][:len(attempts)]]
    require(attempts == expected and bool(attempts), 'Retry order changed')
    choices = [label for label in attempts if summaries[label]['sibling_busy'] <= plan['smt_sibling_limit']]
    if not choices:
        require('qualified' not in item and len(attempts) == len(plan['cpu_choices']), 'Unqualified row was promoted or retries omitted')
        return None
    require(item.get('qualified') == choices[0] and attempts[-1] == choices[0], 'SMT-rejected window promoted or extra retry after qualification')
    return choices[0]

def tick_check(stored):
    before, after = stored['sibling_ticks_before'], stored['sibling_ticks_after']
    require(len(before) == len(after) == 8 and all(type(x) is int and x >= 0 for x in before + after), 'Wrong raw SMT tick vector')
    delta = [b - a for a, b in zip(before, after, strict=True)]
    require(all(x >= 0 for x in delta) and sum(delta) > 0, 'Invalid raw SMT tick delta')
    ratio = sum(delta[:3] + delta[5:]) / sum(delta)
    require(stored['sibling_busy'] == ratio, 'SMT fraction does not match original eight fields')
    return ratio


def stages_check(raw):
    stages = []
    names = ['src/zstd.zig', 'src/zstd/sequence/positive_repeats.zig', 'src/zstd/sequence/positive_repeats_tests.zig']
    for index, expected in enumerate(PATCHES, 1):
        prefix = f'stages/r{index}'
        registry = raw.json(prefix + '/origin/registry.json')
        require(registry['patch_sha256'] == sha(raw.read(prefix + '/origin/source.patch')) == expected, 'Revision source patch differs')
        require(registry['baseline'] == '959be7de389f0d0507ef92d2cd6541c902f8b7f7', 'Revision clean epoch differs')
        require([x['path'] for x in registry['source_files']] == names, 'Revision snapshot set differs')
        for entry in registry['source_files']:
            data = raw.read(prefix + '/snapshot/' + entry['path'])
            require(sha(data) == entry['sha256'] and len(data) == entry['bytes'], 'Revision snapshot differs')
        validation = prefix + '/validation/'
        for stage in ('contracts', 'probe-build'):
            require(raw.read(validation + stage + '.exit').strip() == b'0', 'Revision positive gate failed')
        require(b'14/14 tests passed' in raw.read(validation + 'contracts.log') and b'11/11 steps succeeded' in raw.read(validation + 'probe-build.log'), 'Revision positive gate count differs')
        stages.append({'revision': index, 'patch_sha256': expected, 'patch_bytes': registry['patch_bytes'],
                       'source_files': registry['source_files'], 'contracts_tests': 14, 'contracts_exit': 0,
                       'probe_build_steps': 11, 'probe_build_exit': 0, 'CG_is_not_timing': True})
    r1 = raw.read('stages/r1/snapshot/' + names[1])
    r2 = raw.read('stages/r2/snapshot/' + names[1])
    require(r1.count(b'std.mem.swap(') == 4 and r2.count(b'@call(.always_inline, std.mem.swap,') == 4, 'R2 swap-inline sites differ')
    for name in (names[0], names[2]):
        require(raw.read('stages/r1/snapshot/' + name) == raw.read('stages/r2/snapshot/' + name), 'R2 changed root or tests')
    for name in names[1:]:
        require(raw.read('stages/r2/snapshot/' + name) == raw.read('stages/r3/snapshot/' + name) == raw.read('stages/r4/snapshot/' + name), 'R3/R4 changed module or tests')
    old_root = raw.read('stages/r3/snapshot/' + names[0])
    new_root = raw.read('stages/r4/snapshot/' + names[0])
    before = b'break :blk try large_offset.positiveLiteralRep0(&state.repeated_offsets);'
    after = b'break :blk if (comptime positive_repeats) state.repeated_offsets[0] else try large_offset.positiveLiteralRep0(&state.repeated_offsets);'
    replacements = [m.start() for m in re.finditer(re.escape(before), old_root)]
    require(sum(old_root[:p] + after + old_root[p + len(before):] == new_root for p in replacements) == 1,
            'R4 changed more than one Wide OF0 positive-literal expression')
    require(b'return mode == 0xA8 and reps[0] > 0 and reps[1] > 0 and reps[2] > 0;' in r2, 'Proof admission domain differs')
    tests = raw.read('stages/r4/snapshot/' + names[2])
    require(b'fake' in tests and b'prepared' in tests.lower(), 'Known fake Prepared domain counterexample missing')
    repair = raw.json('stages/r1/validation/sparse-repair.json')
    require(repair['source_hashes_before'] == repair['source_hashes_after'] and repair['exit'] == 0 and repair['build_inputs_exact_base'] is True, 'Sparse repair changed source')
    require(raw.read('stages/r1/validation/attempt-1/contracts.exit').strip() != b'0' and
            b'no build.zig file found' in raw.read('stages/r1/validation/attempt-1/contracts.log'), 'R1 no-build orchestration failure missing')
    launch = raw.json('stages/r3/validation/launch-attempt-1.json')
    require(launch['exit'] == 2 and launch['source_changed'] is False and 'no build started' in launch['error'], 'R3 incorrect path no-build record differs')
    return stages


def verify(raw):
    integrity(raw)
    require(raw.index['schema'] == 'vort.zstd.positive-r4-raw.v1' and raw.index['original_eight_sibling_ticks_preserved'], 'Wrong R4 archive scope')
    stages = stages_check(raw)
    evidence, matrix = helpers()
    modules = evidence, matrix
    plan = raw.json('pilot/plan.json')
    plan_check(plan)
    gate = {'target_geomean_min': 1.03, 'sao_two_rows_min': 1.2, 'controls_min': .98,
            'scope': 'filter for full144 campaign; not acceptance or product completion'}
    require(plan['pilot_advance'] == gate, 'Fixed advancement threshold differs')
    require(raw.read('pilot/run.exit').strip() == b'0' and raw.json('pilot/state.json') == {'pid': 542202, 'phase': 'complete', 'terminal': True}, 'Original runner not terminal')
    frozen = evidence.validate_manifest(raw.json('pilot/positive-r4/native-frozen.json'))
    candidate = raw.json('pilot/positive-r4/candidate.json')
    require(candidate == raw.json('stages/r4/validation/candidate.json') and candidate['executable_sha256'] == PROBE and
            candidate['source_patch_sha256'] == PATCHES[3], 'Actual measured R4 candidate identity differs')
    source = candidate['source']
    require(len(source['sha256']) == 3316 and sha(json.dumps(source['sha256'], sort_keys=True).encode()) == source['digest'] ==
            '26c36a63fdcc477e50ac1bd6ef31cae68384370ea3225e9cce570368d0435498', 'R4 full source fingerprint differs')
    require(frozen['source']['revision'] == '8e9f46beab8d882ebae7aa49990653bcabe65f70' and frozen['probe_sha256'] == BASE_PROBE, 'Native baseline differs')
    require(raw.read('pilot/positive-r4/measure.py') == raw.read('original-template/measure.py'), 'Measure changed beyond existing dense32 tick template')
    screen = raw.json('pilot/positive-r4/screen.json')
    require(set(screen) == set(TARGETS + CONTROLS), 'Fixed seven workloads differ')
    mapping = key_mapping(raw, 'positive-r4')
    tasks = {name: next(t for t in frozen['tasks'] if matrix.task_id(t) == mapping[name]) for name in screen}
    summaries, rows, children, rejected = {}, {}, set(), []
    for workload in TARGETS + CONTROLS:
        for label in screen[workload]['attempts']:
            require(raw.read('pilot/positive-r4/' + label + '.exit').strip() == b'0', 'Window producer failed')
            summary, visited = window(raw, 'positive-r4', label, frozen, candidate, tasks[workload], plan, modules)
            require(not children & visited, 'Raw child repeated')
            children.update(visited)
            summaries[label] = summary
            if summary['sibling_busy'] > .01:
                rejected.append({'workload': workload, 'window': label, 'cpu': summary['cpu'], 'sibling': summary['sibling'],
                                 'sibling_busy': summary['sibling_busy'], 'candidate_over_baseline': summary['geomean_median_ratio']})
        selected = select_window(screen, workload, summaries, plan)
        require(selected is not None, 'R4 missing qualified row')
        s = summaries[selected]
        rows[workload] = {'attempt': selected, 'candidate_over_baseline': s['geomean_median_ratio'],
                          'co_timed_reference_ratio': s['reference_ratio'], 'paired_bootstrap': s['bootstrap'],
                          'cpu': s['cpu'], 'sibling': s['sibling'], 'sibling_busy': s['sibling_busy']}
    aggregate = {'complete': True, 'adopted': False,
                 'scope': 'positive-repeats R4 seven-row diagnostic screen; fixed full144/3percent/SAO20percent/floors still required',
                 'target_geomean': geom(rows[n]['candidate_over_baseline'] for n in TARGETS),
                 'control_geomean': geom(rows[n]['candidate_over_baseline'] for n in CONTROLS), 'rows': rows}
    aggregate['screen_can_advance'] = (aggregate['target_geomean'] >= 1.03 and all(rows[n]['candidate_over_baseline'] >= .98 for n in CONTROLS)
        and all(rows[n]['candidate_over_baseline'] >= 1.20 for n in ('sao-full-cold', 'sao-full-prepared')))
    aggregate['screen_gate'] = gate
    require(aggregate == raw.json('pilot/positive-r4/aggregate.json') and not aggregate['screen_can_advance'], 'Measured aggregate or rejection differs')
    expected = {n for n in raw.files if n.startswith('pilot/positive-r4/') and re.search(r'/pair\d+-(base|trial)-\d+\.json$', n)}
    require(expected == children and len(children) == 384 and len(summaries) == 8 and len(rejected) == 1, 'Raw traversal/counts differ')
    cg = raw.json('stages/r4/validation/codegen.json')
    require(cg['probe_sha256'] == PROBE and cg == raw.json('pilot/positive-r4/codegen.json'), 'R4 CG tied to different binary')
    for entry in cg['entries']:
        require(sha(raw.read('stages/r4/validation/' + entry['asm'])) == entry['asm_sha256'] and entry['swap_calls'] == 0, 'R4 raw CG identity differs')
    identity = json.loads((ROOT / 'identities.json').read_bytes())
    require(identity['source'] == source and identity['before_sha256'] == identity['after_sha256'] and identity['all_before_after_equal'], 'Before/after identity differs')
    require(identity['baseline_equivalence_exit'] == 0 and raw.read('baseline-equivalence.diff') == b'', 'Baseline input equivalence differs')
    return {'schema': 'vort.zstd.positive-r4-replay.v1', 'complete_replay': True, 'aggregate': aggregate,
            'counts': {'windows': len(summaries), 'raw_children': len(children), 'qualified_windows': len(rows), 'rejected_windows': len(rejected),
                       'measured_inner_pairs': sum(len(raw.json(n)['probe']['pairs']) for n in children),
                       'warmup_pairs': sum(len(raw.json(n)['probe']['warmup_pairs']) for n in children)},
            'all_windows': summaries, 'rejected_windows': rejected, 'prior_revision_stages': stages,
            'R4_CG_dynamic_gain_claim': False, 'source_or_probe_executions': 0, 'cross_platform_gate_completed': False,
            'full_144_completed': False, 'adopted': False, 'screen_can_advance': False}


def negative_tests(raw):
    cases = []
    def rejected(name, action, expected=None):
        try:
            action()
        except (AssertionError, FileNotFoundError, KeyError, ValueError) as error:
            require(expected is None or expected in str(error), 'Wrong rejection reason: ' + str(error))
            cases.append({'name': name, 'rejected': True, 'reason': str(error)})
        else:
            raise ValueError('Mutation accepted: ' + name)
    child = 'pilot/positive-r4/sao-full-cold-11-throughput/pair0-base-0.json'
    changed = dict(raw.files)
    changed[child] += b' '
    rejected('raw digest drift', lambda: integrity(Raw(changed, raw.index)))
    changed = dict(raw.files)
    del changed[child]
    rejected('missing raw child', lambda: integrity(Raw(changed, raw.index)))
    summary = raw.json('pilot/positive-r4/sao-full-cold-11-throughput/summary.json')
    changed_summary = json.loads(json.dumps(summary))
    changed_summary['sibling_ticks_after'][0] += 1
    rejected('raw tick changed', lambda: tick_check(changed_summary))
    changed_summary = json.loads(json.dumps(summary))
    changed_summary['sibling_busy'] = 0
    rejected('scalar qualification forged', lambda: tick_check(changed_summary))
    changed_summary = json.loads(json.dumps(summary))
    changed_summary['sibling_ticks_after'].pop()
    rejected('eighth tick dropped', lambda: tick_check(changed_summary))
    plan = raw.json('pilot/plan.json')
    screen = raw.json('pilot/positive-r4/screen.json')
    summaries = {label: raw.json('pilot/positive-r4/' + label + '/summary.json') for item in screen.values() for label in item['attempts']}
    screen['sao-full-prepared']['qualified'] = screen['sao-full-prepared']['attempts'][0]
    rejected('SMT-rejected prepared window promoted', lambda: select_window(screen, 'sao-full-prepared', summaries, plan))
    changed_plan = json.loads(json.dumps(plan))
    changed_plan['targets'].append(changed_plan['controls'].pop(1))
    rejected('control reclassified', lambda: plan_check(changed_plan))
    evidence, matrix = helpers()
    frozen = raw.json('pilot/positive-r4/native-frozen.json')
    task = next(t for t in frozen['tasks'] if matrix.task_id(t) == 'zstd_sao_full_3_cold')
    report = raw.json(child)['probe']
    def altered_report(path, value):
        data = json.loads(json.dumps(report))
        target = data
        for key in path[:-1]:
            target = target[key]
        target[path[-1]] = value
        evidence.validate_report(data, task, frozen | {'config': frozen['config'] | {'cpu': 11}}, verify_files=False)
    rejected('output validation disabled', lambda: altered_report(('validation', 'full_output_per_batch'), False))
    rejected('guards disabled', lambda: altered_report(('validation', 'guards_per_batch'), False))
    rejected('observer used for timing', lambda: altered_report(('provenance', 'cpu_affinity'), '0'))
    rejected('executable identity changed', lambda: altered_report(('provenance', 'executable_sha256'), '0' * 64))
    for mutation in ('winner', 'bootstrap'):
        changed = dict(raw.files)
        row = json.loads(json.dumps(summary))
        if mutation == 'winner':
            choice = row['paired'][0]['child_times']['base']
            choice['selected'] = (choice['selected'] + 1) % 3
        else:
            row['bootstrap']['ci95'][0] += .01
        changed['pilot/positive-r4/sao-full-cold-11-throughput/summary.json'] = json.dumps(row).encode()
        rejected('changed ' + mutation, lambda changed=changed: window(Raw(changed, raw.index), 'positive-r4', 'sao-full-cold-11-throughput',
                 frozen, raw.json('pilot/positive-r4/candidate.json'), task, plan, (evidence, matrix)), 'Window summary / least-delayed selection / bootstrap changed')
    return {'passed': len(cases), 'unexpected_acceptances': 0, 'cases': cases,
            'semantic_checks_bypass_outer_digest_gate': True, 'source_or_probe_executions': 0}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--check', type=Path)
    parser.add_argument('--negative-tests', action='store_true')
    args = parser.parse_args()
    os.sched_setaffinity(0, {0})
    raw = load()
    result = negative_tests(raw) if args.negative_tests else verify(raw)
    if not args.negative_tests and (ROOT / 'aggregate.json').is_file():
        require(result['aggregate'] == json.loads((ROOT / 'aggregate.json').read_bytes()), 'Published aggregate differs')
    if args.check:
        require(result == json.loads(args.check.read_bytes()), 'Published replay report differs')
    if args.out:
        require(not args.out.exists(), 'Output exists')
        args.out.write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
    print(json.dumps({'complete_replay': result.get('complete_replay'), 'counts': result.get('counts'), 'negative_tests': result.get('passed')}))
