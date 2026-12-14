"""Replay dense32 diagnostic evidence, including exact eight-field SMT ticks."""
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
PATCH = '48b7e2e231e518bf71ff62346ccc9ceb95586549564312447f07ef0f13ae8b82'
PROBE = '04f12721eb894e165df59ba82a2377e1e630d5cd01fd33942282fa08303665ae'
BASE = '8e9f46beab8d882ebae7aa49990653bcabe65f70'
SOURCE_BASE = 'e3675c84be80c47b160daaff8cefd9b56c00abd8'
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


def source_and_proof(raw):
    freeze = raw.json('source/freeze.json')
    candidate = raw.json('pilot/dense32/candidate.json')
    require(freeze['patch_sha256'] == candidate['source_patch_sha256'] == PATCH and sha(raw.read('source/source.patch')) == PATCH, 'Frozen measured source patch differs')
    require(candidate['source']['revision'] == SOURCE_BASE and len(candidate['source']['sha256']) == 2469, 'Dense32 source epoch differs')
    require(sha(json.dumps(candidate['source']['sha256'], sort_keys=True).encode()) == candidate['source']['digest'], 'Complete measured source registry differs')
    for name, expected in freeze['source_files_sha256'].items():
        require(candidate['source']['sha256'].get(name) == expected and sha(raw.read('source-snapshots/' + name)) == expected, 'Untracked or production source snapshot differs')
    delta = freeze['production_delta']
    require(delta['new_constants'] == 1 and delta['capacity_reference_changes'] == 4 and delta['core_otherwise_byte_identical'] is True, 'Capacity-only production scope differs')
    require(delta['compact_capacity_bytes'] == 16384 and delta['dense_capacity_bytes'] == 32768 and delta['wide_capacity_bytes'] == 131072 and delta['declared_dense_scratch_increase_bytes'] == 16384, 'Source scratch capacities differ')
    patch = raw.read('source/source.patch').decode()
    production = patch.split('@@ -51309', 1)[0]
    require(production.count('+const split_dense_huffman_literal_capacity = 32 * 1024;') == 1 and production.count('+') >= 5, 'New dense capacity declaration differs')
    revision1 = raw.json('source/revision-1/freeze.json')
    require(revision1['source_files_sha256']['src/zstd.zig'] == freeze['source_files_sha256']['src/zstd.zig'], 'Golden correction changed production source')
    previous = raw.read('source/revision-1/dense_32k_tests.zig')
    current = raw.read('source-snapshots/src/zstd/sequence/dense_32k_tests.zig')
    old = b'        try std.testing.expectEqual([3]usize{ 16, 256, 128 }, dense_state.repeated_offsets);'
    new = (b'        // Pinned libzstd 1.6.0 ZSTD_decompressDCtx -> entropy.rep oracle.\n'
           b'        // Encoded repeat selectors can retain duplicate cache entries.\n'
           b'        try std.testing.expectEqual([3]usize{ 16, 16, 256 }, dense_state.repeated_offsets);')
    require(previous.count(old) == 1 and previous.replace(old, new) == current, 'Revision-two golden correction scope differs')
    require(raw.read('source/revision-1/validation-failure/contracts.exit').strip() == b'1' and b'13/14 tests passed' in raw.read('source/revision-1/validation-failure/contracts.log'), 'Initial golden failure missing')
    proof = raw.json('source/proof/proof.json')
    require(proof['independent_from_vort'] is True and proof['library_sha256'] == REF and proof['header_version'] == proof['library_version'] == 10600, 'Pinned independent oracle identity differs')
    require(proof['compile_exit_code'] == proof['run_exit_code'] == 0 and raw.read('source/proof/oracle.exit').strip() == b'0', 'Previous C oracle terminal differs')
    records = [json.loads(line) for line in raw.read('source/proof/oracle.stdout.jsonl').splitlines()]
    require(records == proof['rows'] and len(records) == 3 and proof['final_reps'] == [16, 16, 256], 'Independent oracle records or golden repcodes differ')
    require(all(row['full_output_equal'] is True and row['final_reps'] == [16, 16, 256] and row['initial_reps'] == [1, 4, 8] and row['context_abi_size'] == 95976 and row['entropy_rep_offset'] == 26684 for row in records), 'Independent full-output/ABI proof differs')
    require(sha(raw.read('source/proof/pinned_repcodes.c')) == proof['oracle_source_sha256'], 'Original oracle C source differs')
    return {'scope': 'Prior corrected focused source/oracle validation; no new execution or throughput rows',
            'revision': 2, 'initial_tests_passed': 13, 'initial_tests_total': 14, 'initial_exit': 1,
            'oracle_rows': len(records), 'oracle_exit': 0, 'final_reps': proof['final_reps'], 'oracle_rerun': False}


def setup_check(raw):
    setup = raw.json('pilot/setup.json')
    for name, path in [('run', 'run.py'), ('measure', 'dense32/measure.py')]:
        require(sha(raw.read('pilot/' + path)) == setup['new_' + name + '_sha256'], 'Measured producer changed')
        require(sha(raw.read('original-template/' + name + '.py')) == setup['original_' + name + '_sha256'], 'Original producer template identity differs')
    measure = raw.read('pilot/dense32/measure.py').decode()
    normalized = measure.replace('return sum(ticks[:3]+ticks[5:]),sum(ticks),ticks', 'return sum(ticks[:3]+ticks[5:]),sum(ticks)', 1)
    normalized = normalized.replace('         "sibling_ticks_before":before[2],"sibling_ticks_after":after[2],\n', '', 1)
    require(normalized.encode() == raw.read('original-template/measure.py'), 'Original measure changed beyond saved tick fields')
    require(setup['fixed_targets_controls'] is True and setup['cpu_choices'] == [11, 2, 13, 4, 6] and setup['source_registry_verified'] == 2469, 'Setup protocol/source scope differs')


def verify(raw):
    integrity(raw)
    require(raw.index['schema'] == 'vort.zstd.native-dense32-raw.v1' and raw.index['original_sibling_ticks_preserved'] is True, 'Wrong new dense32 scope')
    setup_check(raw)
    prior = source_and_proof(raw)
    evidence, matrix = helpers()
    modules = evidence, matrix
    plan = raw.json('pilot/plan.json')
    plan_check(plan)
    require(plan['pilot_advance'] == {'target_geomean_min': 1.03, 'sao_two_rows_min': 1.2, 'controls_min': .98,
                                    'scope': 'filter for full144 campaign; not acceptance or product completion'}, 'Predeclared advancement gate differs')
    require(raw.read('pilot/run.exit').strip() == b'0' and raw.json('pilot/state.json') == {'pid': 367127, 'phase': 'complete', 'terminal': True}, 'Original runner terminal differs')
    frozen = evidence.validate_manifest(raw.json('pilot/dense32/native-frozen.json'))
    candidate = raw.json('pilot/dense32/candidate.json')
    require(frozen['source']['revision'] == BASE and frozen['probe_sha256'] == BASE_PROBE and candidate['executable_sha256'] == PROBE, 'Native baseline/candidate identity differs')
    require(candidate == raw.json('validation/candidate.json'), 'Final validation candidate differs from measured candidate')
    require(frozen['references']['zstd']['version'] == '1.6.0' and frozen['references']['zstd']['file_sha256'][frozen['references']['zstd']['path']] == REF, 'Pinned timing reference differs')
    for stage in ('contracts', 'probe-build'):
        require(raw.read('validation/' + stage + '.exit').strip() == b'0', 'Final focused gate failed')
    require(b'14/14 tests passed' in raw.read('validation/contracts.log') and b'11/11 steps succeeded' in raw.read('validation/probe-build.log'), 'Final focused gate count differs')
    screen = raw.json('pilot/dense32/screen.json')
    require(set(screen) == set(TARGETS + CONTROLS), 'Seven declared workloads differ')
    mapping = key_mapping(raw, 'dense32')
    tasks = {n: next(t for t in frozen['tasks'] if matrix.task_id(t) == mapping[n]) for n in screen}
    summaries, visited, rejected, rows = {}, set(), [], {}
    for workload in TARGETS + CONTROLS:
        for label in screen[workload]['attempts']:
            require(raw.read('pilot/dense32/' + label + '.exit').strip() == b'0', 'A measured window did not terminate successfully')
            summary, children = window(raw, 'dense32', label, frozen, candidate, tasks[workload], plan, modules)
            require(not visited & children, 'Child visited twice')
            visited.update(children)
            summaries[label] = summary
            if summary['sibling_busy'] > plan['smt_sibling_limit']:
                rejected.append({'window': label, 'workload': workload, 'cpu': summary['cpu'], 'sibling': summary['sibling'],
                                 'sibling_busy': summary['sibling_busy'], 'candidate_over_baseline': summary['geomean_median_ratio']})
        selected = select_window(screen, workload, summaries, plan)
        require(selected is not None, 'Seven-row pilot is incomplete')
        s = summaries[selected]
        rows[workload] = {'attempt': selected, 'candidate_over_baseline': s['geomean_median_ratio'],
                          'co_timed_reference_ratio': s['reference_ratio'], 'paired_bootstrap': s['bootstrap'],
                          'cpu': s['cpu'], 'sibling': s['sibling'], 'sibling_busy': s['sibling_busy']}
    aggregate = {'complete': True, 'adopted': False,
                 'scope': 'dense32 seven-row diagnostic screen; fixed full144/3percent/SAO20percent/floors still required',
                 'target_geomean': geom(rows[n]['candidate_over_baseline'] for n in TARGETS),
                 'control_geomean': geom(rows[n]['candidate_over_baseline'] for n in CONTROLS), 'rows': rows}
    aggregate['screen_can_advance'] = (aggregate['target_geomean'] >= 1.03 and
        all(rows[n]['candidate_over_baseline'] >= .98 for n in CONTROLS) and
        all(rows[n]['candidate_over_baseline'] >= 1.20 for n in ('sao-full-cold', 'sao-full-prepared')))
    aggregate['screen_gate'] = plan['pilot_advance']
    require(aggregate == raw.json('pilot/dense32/aggregate.json') and aggregate['screen_can_advance'] is False, 'Original diagnostic result or rejection changed')
    expected_children = {n for n in raw.files if n.startswith('pilot/dense32/') and re.search(r'/pair\d+-(base|trial)-\d+\.json$', n)}
    expected_windows = {n for n in raw.files if n.startswith('pilot/dense32/') and n.endswith('/summary.json')}
    require(visited == expected_children and expected_windows == {'pilot/dense32/' + label + '/summary.json' for label in summaries}, 'Raw traversal incomplete')
    identities = json.loads((ROOT / 'identities.json').read_bytes())
    require(identities['all_before_after_equal'] is True and identities['before_sha256'] == identities['after_sha256'] and
            identities['candidate_source'] == candidate['source'], 'Before/after identity audit differs')
    require(identities['baseline_equivalence_exit'] == 0 and raw.read('baseline-equivalence.diff') == b'', 'Baseline source equivalence failed')
    for name, wanted in identities['helpers_sha256'].items():
        require(sha(raw.read('helpers/' + name)) == wanted, 'Exact helper identity differs')
    return {'schema': 'vort.zstd.native-dense32-replay.v1', 'complete_replay': True, 'aggregate': aggregate,
            'counts': {'raw_children': len(visited), 'windows': len(summaries), 'qualified_windows': len(rows),
                       'rejected_windows': len(rejected), 'measured_inner_pairs': sum(len(raw.json(n)['probe']['pairs']) for n in visited),
                       'warmup_pairs': sum(len(raw.json(n)['probe']['warmup_pairs']) for n in visited)},
            'all_windows': summaries, 'rejected_windows': rejected, 'prior_correctness_scope': prior,
            'source_patch_sha256': PATCH, 'measured_probe_sha256': PROBE, 'baseline_probe_sha256': BASE_PROBE,
            'full_144_completed': False, 'leader': False, 'adopted': False, 'screen_can_advance': False,
            'source_or_probe_executions': 0, 'oracle_rerun': False,
            'scope': 'New seven-row timing diagnostic and separately preserved prior source/golden/oracle evidence'}


def negative_tests(raw):
    cases = []
    def rejected(name, action, expected=None):
        try:
            action()
        except (AssertionError, FileNotFoundError, KeyError, ValueError) as error:
            require(expected is None or expected in str(error), 'Wrong mutation rejection: ' + str(error))
            cases.append({'name': name, 'rejected': True, 'reason': str(error)})
        else:
            raise ValueError('Mutation accepted: ' + name)
    child = 'pilot/dense32/sao-full-cold-4-throughput/pair0-base-0.json'
    changed = dict(raw.files)
    changed[child] += b' '
    rejected('raw digest drift', lambda: integrity(Raw(changed, raw.index)))
    changed = dict(raw.files)
    del changed[child]
    rejected('missing child', lambda: integrity(Raw(changed, raw.index)))
    summary = raw.json('pilot/dense32/sao-full-cold-4-throughput/summary.json')
    changed_summary = json.loads(json.dumps(summary))
    changed_summary['sibling_ticks_after'][0] += 1
    rejected('changed raw SMT tick', lambda: tick_check(changed_summary))
    changed_summary = json.loads(json.dumps(summary))
    changed_summary['sibling_busy'] = 0
    rejected('forged scalar SMT qualification', lambda: tick_check(changed_summary))
    changed_summary = json.loads(json.dumps(summary))
    changed_summary['sibling_ticks_before'] = changed_summary['sibling_ticks_before'][:-1]
    rejected('dropped eighth raw tick', lambda: tick_check(changed_summary))
    plan = raw.json('pilot/plan.json')
    screen = raw.json('pilot/dense32/screen.json')
    summaries = {label: raw.json('pilot/dense32/' + label + '/summary.json') for v in screen.values() for label in v['attempts']}
    screen['sao-full-cold']['qualified'] = screen['sao-full-cold']['attempts'][0]
    rejected('SMT-rejected window promoted', lambda: select_window(screen, 'sao-full-cold', summaries, plan))
    altered = json.loads(json.dumps(plan))
    altered['targets'].append(altered['controls'].pop(1))
    rejected('control promoted to target', lambda: plan_check(altered))
    changed = dict(raw.files)
    proof = raw.json('source/proof/proof.json')
    proof['final_reps'] = [16, 256, 128]
    changed['source/proof/proof.json'] = json.dumps(proof).encode()
    rejected('old wrong golden repcodes restored', lambda: source_and_proof(Raw(changed, raw.index)))
    evidence, matrix = helpers()
    frozen = raw.json('pilot/dense32/native-frozen.json')
    task = next(t for t in frozen['tasks'] if matrix.task_id(t) == 'zstd_sao_full_3_cold')
    report = raw.json(child)['probe']
    def altered_report(path, value):
        item = json.loads(json.dumps(report))
        target = item
        for name in path[:-1]:
            target = target[name]
        target[path[-1]] = value
        evidence.validate_report(item, task, frozen | {'config': frozen['config'] | {'cpu': 4}}, verify_files=False)
    rejected('full-output validation disabled', lambda: altered_report(('validation', 'full_output_per_batch'), False))
    rejected('guard validation disabled', lambda: altered_report(('validation', 'guards_per_batch'), False))
    rejected('observer CPU used for benchmark', lambda: altered_report(('provenance', 'cpu_affinity'), '0'))
    rejected('wrong measured executable', lambda: altered_report(('provenance', 'executable_sha256'), '0' * 64))
    for mutation in ('winner', 'bootstrap'):
        changed = dict(raw.files)
        s = json.loads(json.dumps(summary))
        if mutation == 'winner':
            c = s['paired'][0]['child_times']['base']
            c['selected'] = (c['selected'] + 1) % 3
        else:
            s['bootstrap']['ci95'][0] += .01
        changed['pilot/dense32/sao-full-cold-4-throughput/summary.json'] = json.dumps(s).encode()
        rejected('changed ' + mutation, lambda changed=changed: window(Raw(changed, raw.index), 'dense32',
                 'sao-full-cold-4-throughput', frozen, raw.json('pilot/dense32/candidate.json'), task, plan, (evidence, matrix)),
                 'Window summary / least-delayed selection / bootstrap changed')
    return {'passed': len(cases), 'unexpected_acceptances': 0, 'cases': cases,
            'semantic_checks_bypass_outer_digest_gate': True, 'source_or_probe_executions': 0}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--negative-tests', action='store_true')
    parser.add_argument('--out', type=Path)
    parser.add_argument('--check', type=Path)
    args = parser.parse_args()
    os.sched_setaffinity(0, {0})
    evidence = load()
    result = negative_tests(evidence) if args.negative_tests else verify(evidence)
    if not args.negative_tests and (ROOT / 'aggregate.json').is_file():
        require(result['aggregate'] == json.loads((ROOT / 'aggregate.json').read_bytes()), 'Published aggregate differs')
    if args.check:
        require(result == json.loads(args.check.read_bytes()), 'Published replay report differs')
    if args.out:
        require(not args.out.exists(), 'Output already exists')
        args.out.write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
        print(json.dumps({'written': str(args.out), 'counts': result.get('counts'), 'negative_tests': result.get('passed')}))
    else:
        print(json.dumps(result, indent=2, sort_keys=True))
