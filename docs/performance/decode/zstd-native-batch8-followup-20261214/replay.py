"""Replay two independent batch8 followups without codecs or historical files."""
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
PATCHES = {'batch8-inline': '641695f36340d8aff9c879402d751fa24918dde5112e3a6a9f4906a0d7ebb225', 'batch8-compact': '96b10339cdefac3bd914f10e33841dc8fba7f896984b814ae0c57cb01e8d6a28'}
PROBES = {'batch8-inline': '1a0978a3b780d3017f3dbd8f0e8b382f58b30c78157fdd92944267e61992c13a', 'batch8-compact': 'a7202419a624ca3981a3bba85aefca37902e4ced1f417ba9ea28c0d6911e2556'}
BASE = '8e9f46beab8d882ebae7aa49990653bcabe65f70'
BASE_PROBE = 'f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c'
REF = 'ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8'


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
    result = {'paired': paired, 'geomean_median_ratio': geom(record['candidate_over_baseline'] for record in paired),
              'reference_ratio': geom(record['co_timed_libzstd'] for record in paired), 'bootstrap': bootstrap,
              'cpu': cpu, 'sibling': stored['sibling'], 'sibling_busy': stored['sibling_busy'],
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


def source_checks(raw, name, candidate):
    freeze = raw.json('sources/' + name + '/freeze.json')
    require(freeze['patch_sha256'] == candidate['source_patch_sha256'] == PATCHES[name], 'Independent source patch binding changed')
    require(sha(raw.read('sources/' + name + '/source.patch')) == PATCHES[name], 'Exact source patch changed')
    require(sha(json.dumps(candidate['source']['sha256'], sort_keys=True).encode()) == candidate['source']['digest'], 'Candidate source registry invalid')
    for relative, wanted in freeze['source_files_sha256'].items():
        require(candidate['source']['sha256'].get(relative) == wanted, 'Source/build fingerprint disagreement')
        require(sha(raw.read('source-snapshots/' + name + '/' + relative)) == wanted, 'Source snapshot changed')
    module = raw.read('source-snapshots/' + name + '/src/zstd/sequence/native_batch.zig')
    if name == 'batch8-inline':
        require(module.count(b'inline fn execute(') == 1, 'Inline keyword transition changed')
        require(module.replace(b'inline fn execute(', b'fn execute(', 1) == raw.read('sources/' + name + '/original_native_batch.zig'), 'Inline is no longer the single-keyword source variant')
    else:
        require(raw.read('sources/' + name + '/original_native_batch.zig') == raw.read('source-snapshots/batch8-inline/src/zstd/sequence/native_batch.zig'), 'Compact parent module changed')
        revision1 = raw.json('sources/' + name + '/revision-1/freeze.json')
        for relative in ('src/zstd.zig', 'src/zstd/sequence/native_batch.zig'):
            require(revision1['source_files_sha256'][relative] == freeze['source_files_sha256'][relative], 'Revision two changed production source')
        original = raw.read('sources/' + name + '/revision-1/native_batch_tests.zig')
        before, after = b'expectEqualSlices(u8, original, actual)', b'expectEqualSlices(u8, &original, &actual)'
        require(original.count(before) == 2, 'Initial test-only syntax fix sites changed')
        require(original.replace(before, after) == raw.read('source-snapshots/' + name + '/src/zstd/sequence/native_batch_tests.zig'), 'Revision two has changes beyond two array address-of fixes')
        require(raw.read('validation/' + name + '/contracts.exit').strip() == b'1' and b'array literal requires address-of operator' in raw.read('validation/' + name + '/contracts.log'), 'Original compilation failure lost')
        require(raw.json('validation/' + name + '/state.json')['phase'] == 'failed', 'Original failed compilation state changed')
        proof = raw.json('sources/' + name + '/literal-mapping-proof.json')
        maximum = max(base + (1 << extra) - 1 for base, extra in zip(proof['ll_base'], proof['ll_bits'], strict=True))
        require(maximum == proof['standard_max_literal_len'] == 131071 and proof['packing_max_literal_len'] == 262143, 'Literal mapping proof changed')
        for relative, wanted in proof['sources_sha256'].items():
            require(sha(raw.read('source-snapshots/' + name + '/' + relative)) == wanted, 'Mapping source binding changed')
    return freeze


def completion_check(raw, name, rows, missing, rebuilt):
    state = raw.json('supervision/' + name + '/state.json')
    require(state['terminal'] is True, 'Pilot still live')
    aggregate_name = 'pilot/' + name + '/aggregate.json'
    if name == 'batch8-inline':
        require(state['phase'] == 'failed' and state['error'] == "AssertionError('Some rows remain SMT-unqualified')", 'Inline failure terminal changed')
        require(missing == ['sao-full-prepared'] and len(rows) == 6, 'Inline partial qualification changed')
        require(aggregate_name not in raw.files, 'A complete inline aggregate was fabricated')
        return None
    require(state['phase'] == 'complete' and not missing and len(rows) == 7, 'Compact completion changed')
    require(raw.json(aggregate_name) == rebuilt, 'Compact original aggregate changed')
    return rebuilt


def variant(raw, name, identities, modules):
    evidence, matrix = modules
    prefix = 'pilot/' + name + '/'
    plan = raw.json('supervision/' + name + '/plan.json')
    plan_check(plan)
    frozen, candidate = raw.json(prefix + 'native-frozen.json'), raw.json(prefix + 'candidate.json')
    evidence.validate_manifest(frozen)
    require(frozen['source']['revision'] == BASE and frozen['probe_sha256'] == BASE_PROBE, 'Wrong native baseline; Source comparator is outside this scope')
    ref = frozen['references']['zstd']
    require(ref['version'] == '1.6.0' and ref['file_sha256'][ref['path']] == REF, 'Pinned reference changed')
    require(candidate['executable_sha256'] == PROBES[name], 'Independent measured executable changed')
    require(frozen['config']['rounds'] == 6 and frozen['config']['warmup'] == 2 and frozen['config']['iterations'] == {'65536': 100, '1048576': 20, 'full': 1}, 'Inner sampling changed')
    validation = 'validation/' + name + ('/' if name == 'batch8-inline' else '/revision-2/')
    require(candidate == raw.json(validation + 'candidate.json'), 'Validation/pilot candidate differs')
    freeze = source_checks(raw, name, candidate)
    gate_state = raw.json(validation + 'state.json')
    require(gate_state['terminal'] is True and gate_state['phase'] == 'complete', 'Final focused gates incomplete')
    require(gate_state['variant']['patch_sha256'] == PATCHES[name], 'Focused gate/source patch differs')
    expected_tests = 15 if name == 'batch8-inline' else 16
    for stage in ('contracts', 'probe-build'):
        require(raw.read(validation + stage + '.exit').strip() == b'0', 'Focused gate failed')
    require(f'{expected_tests}/{expected_tests} tests passed'.encode() in raw.read(validation + 'contracts.log'), 'Focused test count changed')
    require(b'11/11 steps succeeded' in raw.read(validation + 'probe-build.log'), 'Probe build summary changed')
    ready = raw.json('supervision/' + name + '/ready.json')
    identity = identities['variants'][name]
    require(identity['executable_sha256'] == PROBES[name] and identity['source_patch_sha256'] == PATCHES[name], 'Identity scope mixed across variants')
    require(sha(raw.read('supervision/' + name + '/ready.json')) == identity['ready_codegen_metadata_sha256'], 'Original codegen association metadata changed')
    require(ready['validation_root'] == plan['variants'][0]['validation_root'], 'Codegen/validation scope changed')
    require(identity['baseline_equivalence_exit'] == 0 and raw.read('identities/' + name + '-baseline-equivalence.diff') == b'', 'Clean source equivalence failed')
    screen = raw.json(prefix + 'screen.json')
    require(set(screen) == set(TARGETS + CONTROLS), 'Seven workloads changed')
    mapping = key_mapping(raw, name)
    expected_mapping = {'sao-full-cold': 'zstd_sao_full_3_cold', 'sao-full-prepared': 'zstd_sao_full_3_prepared',
                        'dickens-1m-prepared': 'zstd_dickens_1048576_3_prepared', 'mozilla-full-prepared': 'zstd_mozilla_full_3_prepared',
                        'nci-64k-cold': 'zstd_nci_65536_19_cold', 'x-ray-64k-prepared': 'zstd_x-ray_65536_3_prepared', 'xml-64k-cold': 'zstd_xml_65536_19_cold'}
    require(all(mapping.get(k) == v for k, v in expected_mapping.items()), 'Original workload quality/lifecycle mapping changed')
    tasks = {n: next(t for t in frozen['tasks'] if matrix.task_id(t) == mapping[n]) for n in screen}
    summaries, children, rows, rejected, missing = {}, set(), {}, [], []
    for workload in TARGETS + CONTROLS:
        for label in screen[workload]['attempts']:
            require(raw.read(prefix + label + '.exit').strip() == b'0', 'Window producer exit changed')
            stored = raw.json(prefix + label + '/summary.json')
            expected_command = [raw.json(prefix + label + '.command.json')[0], '-B',
                                plan['variants'][0]['root'] + '/measure.py', str(stored['cpu']), workload, 'throughput']
            require(raw.json(prefix + label + '.command.json') == expected_command, 'Historical window command changed')
            result, visited = window(raw, name, label, frozen, candidate, tasks[workload], plan, modules)
            summaries[label] = result
            require(not children & visited, 'Raw child visited twice')
            children.update(visited)
            if result['sibling_busy'] > plan['smt_sibling_limit']:
                rejected.append({'workload': workload, 'window': label, 'cpu': result['cpu'],
                                 'sibling': result['sibling'], 'sibling_busy': result['sibling_busy'],
                                 'candidate_over_baseline': result['geomean_median_ratio'], 'paired_bootstrap': result['bootstrap']})
        selected = select_window(screen, workload, summaries, plan)
        if selected is None:
            missing.append(workload)
            continue
        s = summaries[selected]
        rows[workload] = {'attempt': selected, 'candidate_over_baseline': s['geomean_median_ratio'],
                          'co_timed_reference_ratio': s['reference_ratio'], 'paired_bootstrap': s['bootstrap'],
                          'cpu': s['cpu'], 'sibling': s['sibling'], 'sibling_busy': s['sibling_busy']}
    expected_children = {p for p in raw.files if p.startswith(prefix) and re.search(r'/pair\d+-(base|trial)-\d+\.json$', p)}
    expected_windows = {p for p in raw.files if p.startswith(prefix) and p.endswith('/summary.json')}
    require(children == expected_children and expected_windows == {prefix + label + '/summary.json' for label in summaries}, 'Saved child/window traversal incomplete')
    rebuilt = None
    if not missing:
        rebuilt = {'complete': True, 'adopted': False, 'scope': 'seven-row pilot; full 144-row acceptance still required',
                   'target_geomean': geom(rows[n]['candidate_over_baseline'] for n in TARGETS),
                   'control_geomean': geom(rows[n]['candidate_over_baseline'] for n in CONTROLS), 'rows': rows}
    aggregate = completion_check(raw, name, rows, missing, rebuilt)
    return {'pilot_complete': not missing, 'original_aggregate_present': aggregate is not None,
            'original_aggregate': aggregate, 'qualified_rows': rows, 'missing_qualified_workloads': missing,
            'counts': {'windows': len(summaries), 'raw_children': len(children), 'qualified_windows': len(rows),
                       'rejected_windows': len(rejected), 'measured_inner_pairs': sum(len(raw.json(p)['probe']['pairs']) for p in children),
                       'warmup_pairs': sum(len(raw.json(p)['probe']['warmup_pairs']) for p in children)},
            'all_windows': summaries, 'rejected_windows': rejected, 'terminal': raw.json('supervision/' + name + '/state.json'),
            'focused_tests': expected_tests, 'focused_contracts_exit': 0, 'probe_build_steps': 11, 'probe_build_exit': 0,
            'source_patch_sha256': PATCHES[name], 'executable_sha256': PROBES[name],
            'ready_codegen_association': ready, 'causal_performance_attribution': False,
            'full_144_row_acceptance_completed': False, 'adopted': False}, children


def verify(raw):
    integrity(raw)
    require(raw.index['schema'] == 'vort.zstd.batch8-followup-raw.v1', 'Wrong followup archive schema')
    require(raw.index['sm_timing_ticks_persisted_by_original_measure'] is False, 'Missing SMT ticks were invented')
    identities = json.loads((ROOT / 'identities.json').read_bytes())
    require(identities['causal_codegen_attribution'] is False and identities['builds_tests_or_samples_run'] is False, 'Archive scope changed')
    modules = helpers()
    variants, visited = {}, set()
    for name in ('batch8-inline', 'batch8-compact'):
        variants[name], children = variant(raw, name, identities, modules)
        require(not visited & children, 'Variant child scopes overlap')
        visited.update(children)
        print('replayed', name, variants[name]['counts']['windows'], 'windows', len(children), 'children', file=sys.stderr, flush=True)
    actual = {p for p in raw.files if p.startswith('pilot/') and re.search(r'/pair\d+-(base|trial)-\d+\.json$', p)}
    require(visited == actual, 'Archive child traversal incomplete')
    return {'schema': 'vort.zstd.batch8-followup-replay-report.v1', 'complete_replay': True,
            'variants': variants, 'raw_children_verified': len(visited),
            'windows_verified': sum(v['counts']['windows'] for v in variants.values()),
            'qualified_windows': sum(v['counts']['qualified_windows'] for v in variants.values()),
            'rejected_windows': sum(v['counts']['rejected_windows'] for v in variants.values()),
            'full_144_row_acceptance_completed': False, 'adopted': False, 'leadership_claim': False,
            'missing_evidence': raw.index['missing_evidence'], 'source_or_probe_executions': 0,
            'scope': 'Every saved partial/complete child, source identity, selection and bootstrap; no live codec/library/corpus/build'}


def negative_tests(raw):
    evidence, matrix = helpers()
    cases = []
    def rejected(name, action):
        try:
            action()
        except (AssertionError, FileNotFoundError, KeyError, ValueError) as error:
            cases.append({'name': name, 'rejected': True, 'reason': str(error)})
        else:
            raise ValueError('Mutation accepted: ' + name)
    child = 'pilot/batch8-inline/sao-full-cold-11-throughput/pair0-base-0.json'
    damaged = dict(raw.files)
    damaged[child] += b' '
    rejected('raw child digest drift', lambda: integrity(Raw(damaged, raw.index)))
    damaged = dict(raw.files)
    del damaged[child]
    rejected('missing raw child', lambda: integrity(Raw(damaged, raw.index)))
    damaged = dict(raw.files)
    del damaged['helpers/pmu_evidence.py']
    rejected('missing PMU validator dependency', lambda: integrity(Raw(damaged, raw.index)))
    frozen = raw.json('pilot/batch8-inline/native-frozen.json')
    task = next(t for t in frozen['tasks'] if matrix.task_id(t) == 'zstd_sao_full_3_cold')
    report = raw.json(child)['probe']
    config = frozen['config'] | {'cpu': 11}
    def altered(path, value):
        item = json.loads(json.dumps(report))
        target = item
        for k in path[:-1]:
            target = target[k]
        target[path[-1]] = value
        evidence.validate_report(item, task, frozen | {'config': config}, verify_files=False)
    for field in ('full_output_per_batch', 'guards_per_batch', 'every_iteration_count', 'input_unchanged_per_batch'):
        rejected('disabled ' + field, lambda field=field: altered(('validation', field), False))
    rejected('observer CPU promoted to benchmark', lambda: altered(('provenance', 'cpu_affinity'), '0'))
    rejected('executable identity replaced', lambda: altered(('provenance', 'executable_sha256'), '0' * 64))
    rejected('inner pair dropped', lambda: altered(('pairs',), report['pairs'][:-1]))
    rejected('foreign reference mapping added', lambda: altered(('loaded_shared_library_paths',), report['loaded_shared_library_paths'] + ['/unexpected/libzstd.so.1']))
    plan = raw.json('supervision/batch8-inline/plan.json')
    label = 'sao-full-cold-11-throughput'
    key = 'pilot/batch8-inline/' + label + '/summary.json'
    candidate = raw.json('pilot/batch8-inline/candidate.json')
    for mutation in ('winner', 'bootstrap'):
        damaged = dict(raw.files)
        summary = raw.json(key)
        if mutation == 'winner':
            s = summary['paired'][0]['child_times']['base']
            s['selected'] = (s['selected'] + 1) % 3
        else:
            summary['bootstrap']['ci95'][0] += .01
        damaged[key] = json.dumps(summary).encode()
        rejected('changed ' + mutation, lambda damaged=damaged: window(Raw(damaged, raw.index), 'batch8-inline', label, frozen, candidate, task, plan, (evidence, matrix)))
    screen = raw.json('pilot/batch8-inline/screen.json')
    summaries = {label: raw.json('pilot/batch8-inline/' + label + '/summary.json') for item in screen.values() for label in item['attempts']}
    screen['sao-full-prepared']['qualified'] = screen['sao-full-prepared']['attempts'][0]
    rejected('SMT-rejected inline row promoted', lambda: select_window(screen, 'sao-full-prepared', summaries, plan))
    damaged = dict(raw.files)
    damaged['pilot/batch8-inline/aggregate.json'] = b'{"complete":true}'
    rejected('fabricated complete inline aggregate', lambda: completion_check(Raw(damaged, raw.index), 'batch8-inline', {str(i): {} for i in range(6)}, ['sao-full-prepared'], None))
    changed = json.loads(json.dumps(plan))
    changed['targets'].append(changed['controls'].pop(1))
    rejected('X-ray control reclassified as target', lambda: plan_check(changed))
    compact_candidate = raw.json('pilot/batch8-compact/candidate.json')
    compact_candidate['executable_sha256'] = PROBES['batch8-inline']
    identities = json.loads((ROOT / 'identities.json').read_bytes())
    damaged = dict(raw.files)
    damaged['pilot/batch8-compact/candidate.json'] = json.dumps(compact_candidate).encode()
    rejected('inline/compact executable scopes mixed', lambda: variant(Raw(damaged, raw.index), 'batch8-compact', identities, (evidence, matrix)))
    damaged = dict(raw.files)
    test_key = 'source-snapshots/batch8-compact/src/zstd/sequence/native_batch_tests.zig'
    damaged[test_key] += b'\n'
    rejected('revision-two test fix expanded', lambda: source_checks(Raw(damaged, raw.index), 'batch8-compact', raw.json('pilot/batch8-compact/candidate.json')))
    return {'passed': len(cases), 'unexpected_acceptances': 0, 'cases': cases,
            'semantic_checks_bypass_outer_digest_gate': True, 'source_or_probe_executions': 0}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--negative-tests', action='store_true')
    parser.add_argument('--out', type=Path)
    parser.add_argument('--check', type=Path)
    args = parser.parse_args()
    os.sched_setaffinity(0, {0})
    raw = load()
    result = negative_tests(raw) if args.negative_tests else verify(raw)
    if args.check:
        require(result == json.loads(args.check.read_bytes()), 'Published replay report changed')
    if args.out:
        require(not args.out.exists(), 'Output already exists')
        args.out.write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
        print(json.dumps({'written': str(args.out), 'negative_tests': result.get('passed'),
                          'raw_children': result.get('raw_children_verified'), 'windows': result.get('windows_verified')}))
    else:
        print(json.dumps(result, indent=2, sort_keys=True))
