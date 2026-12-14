"""Replay independent state-noalias Medium diagnostic; never divide prior pilots."""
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
TARGETS = ['nci-64k-cold', 'nci-64k-prepared']
CONTROLS = ['sao-full-cold', 'sao-full-prepared', 'dickens-1m-prepared', 'mozilla-full-prepared', 'x-ray-64k-prepared', 'xml-64k-cold']
HELPERS = ('evidence.py', 'matrix.py', 'fixtures.py', 'pmu_evidence.py')
PATCH = 'de95a50ce9a1c2db1dcc29f5739cbc291ad7a560650f56971f96e6e4e072e778'
DELTA = '8c0a1e7afd66b9f4434d0ec75104af9674bed25b0afb676fd37935e519c621b2'
SOURCE = '52bb089e532deb51c4dc6286f0a13d9130add1b8ec5b152503b23484c15718c1'
PROBE = '29325d7d1f3611aeb69c80705861749e95ab18cf5979783484cd0f2aec972e4b'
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


def source_check(raw):
    registry = raw.json('source/registry.json')
    candidate = raw.json('pilot/medium-state-noalias/candidate.json')
    mature = raw.json('mature-candidate.json')
    require(registry['patch_sha256'] == candidate['source_patch_sha256'] == sha(raw.read('source/source.patch')) == PATCH and registry['patch_bytes'] == 51326,
            'Exact state-noalias source patch differs')
    require(sha(raw.read('source/state-noalias-delta.patch')) == registry['delta_sha256'] == DELTA, 'Keyword delta identity differs')
    require(mature['source_patch_sha256'] == registry['origin_patch_sha256'] == sha(raw.read('source/origin-source.patch')) ==
            'dda136e8646f13383299258f51360533c97a40526266c8a80ab7e2f6efa064e5', 'Original Medium source patch differs')
    require(candidate == raw.json('validation/candidate.json') and candidate['executable_sha256'] == PROBE, 'Actual noalias candidate differs')
    fingerprint = candidate['source']
    require(len(fingerprint['sha256']) == 3316 and sha(json.dumps(fingerprint['sha256'], sort_keys=True).encode()) == fingerprint['digest'] == SOURCE,
            'Full noalias source fingerprint differs')
    changed = [n for n, h in mature['source']['sha256'].items() if fingerprint['sha256'].get(n) != h]
    require(changed == ['src/zstd.zig'], 'Module/tests or other mature source changed')
    for entry in registry['source_files']:
        name = entry['path']
        data = raw.read('source/snapshot/' + name)
        require(len(data) == entry['bytes'] and sha(data) == entry['sha256'] == fingerprint['sha256'][name], 'Frozen snapshot differs')
        if name != 'src/zstd.zig':
            require(data == raw.read('mature-snapshots/' + name), 'Shared module/tests differ from original Medium')
    old_root = raw.read('mature-snapshots/src/zstd.zig')
    new_root = raw.read('source/snapshot/src/zstd.zig')
    original, replacement = b'    state: *SequenceDecodeState,', b'    noalias state: *SequenceDecodeState,'
    positions = [m.start() for m in re.finditer(re.escape(original), old_root)]
    require(sum(old_root[:p] + replacement + old_root[p + len(original):] == new_root for p in positions) == 1,
            'Mature root changed beyond one state keyword')
    require(raw.read('validation/source.patch') == raw.read('source/source.patch'), 'Validation source epoch differs')
    domain = registry['domain_audit']
    require('local compact_state' in domain['production'] and 'distinct state/old_state' in domain['tests'] and
            'no explicit spec' in domain['no_new_pointee_promise'], 'Noalias local object/pointee promise scope changed')
    cold = raw.json('mature-source/freeze.json')['cold_contract']
    require(cold['strict_whole_output_buffers'] and cold['unpublished_suffix_not_normalized'] and cold['prior_cold_counterexample_covered'], 'Original exact cold domain relaxed')
    require(raw.read('validation/contracts.exit').strip() == raw.read('validation/probe-build.exit').strip() == b'0' and
            b'15/15 tests passed' in raw.read('validation/contracts.log') and b'11/11 steps succeeded' in raw.read('validation/probe-build.log'), 'Current focused gates differ')
    code = raw.json('validation/code-bytes.json')
    base, trial = raw.read('validation/base-medium.code'), raw.read('validation/trial-medium.code')
    require(len(base) == len(trial) == code['bytes'] == 3298 and sha(base) == code['base_sha256'] ==
            '82e429f2c93749781b5996281af61335eb4b12d1ac5dc6cb2fd2589934b60126' and
            sha(trial) == code['trial_sha256'] == '0e330e7658e250b06c95203dea32626a6749de34be2dcb57f0851008f6e57cf1' and
            base != trial and code['equal'] is False, 'Actual function-byte identities differ')
    text = raw.json('validation/instruction-identity.json')
    require(text['whole_instruction_text_equal'] is False and text['counts'] == [739, 739] and text['diff_lines'] == 18, 'Whole instruction text identity differs')
    diff = raw.read('validation/instruction-diff.txt')
    require(b'@@ -710,11 +710,11 @@' in diff and b'__anon_110638' in diff and b'__anon_110640' in diff, 'Publication reorder/anon-comment diff absent')
    return {'scope': 'Mature Medium source plus one local state-noalias keyword; no new spec/pointee/frame/thread promise',
            'source_patch_sha256': PATCH, 'source_digest': SOURCE, 'source_files': 3316, 'changed_snapshot_files': 3,
            'contracts_tests': 15, 'probe_build_steps': 11, 'strict_cold_suffix_preserved': True,
            'mature_and_trial_function_bytes_equal': False, 'dynamic_incremental_AB_conclusion': False}


def verify(raw):
    integrity(raw)
    require(raw.index['schema'] == 'vort.zstd.medium-state-noalias-raw.v1' and raw.index['original_eight_sibling_ticks_preserved'], 'Wrong independent Medium archive')
    source = source_check(raw)
    evidence, matrix = helpers()
    modules = evidence, matrix
    plan = raw.json('pilot/plan.json')
    plan_check(plan)
    gate = {'target_geomean_min': 1.03, 'nci_two_rows_min': 1.2, 'controls_min': .98,
            'scope': 'filter for full144 campaign, no adoption; full144/3percent/Sao20percent/allfloors remain'}
    require(plan['pilot_advance'] == gate, 'NCI two-row 20% gate changed')
    require(raw.read('pilot/run.exit').strip() == b'0' and raw.json('pilot/state.json') == {'pid': 623444, 'phase': 'complete', 'terminal': True}, 'Original runner terminal differs')
    frozen = evidence.validate_manifest(raw.json('pilot/medium-state-noalias/native-frozen.json'))
    candidate = raw.json('pilot/medium-state-noalias/candidate.json')
    require(frozen['probe_sha256'] == BASE_PROBE and frozen['source']['revision'] == '8e9f46beab8d882ebae7aa49990653bcabe65f70', 'Native matched baseline differs')
    require(raw.read('pilot/medium-state-noalias/measure.py') == raw.read('original-template/measure.py'), 'Measure changed beyond validated eight-tick template')
    screen = raw.json('pilot/medium-state-noalias/screen.json')
    require(set(screen) == set(TARGETS + CONTROLS), 'Two NCI targets/six controls changed')
    mapping = key_mapping(raw, 'medium-state-noalias')
    require(mapping['nci-64k-cold'] == 'zstd_nci_65536_19_cold' and mapping['nci-64k-prepared'] == 'zstd_nci_65536_19_prepared', 'Target quality/lifecycle differs')
    tasks = {name: next(t for t in frozen['tasks'] if matrix.task_id(t) == mapping[name]) for name in screen}
    rows, summaries, children, rejected = {}, {}, set(), []
    for workload in TARGETS + CONTROLS:
        for label in screen[workload]['attempts']:
            require(raw.read('pilot/medium-state-noalias/' + label + '.exit').strip() == b'0', 'Window exited unsuccessfully')
            summary, visited = window(raw, 'medium-state-noalias', label, frozen, candidate, tasks[workload], plan, modules)
            require(not children & visited, 'Raw child visited twice')
            children.update(visited)
            summaries[label] = summary
            if summary['sibling_busy'] > .01:
                rejected.append({'workload': workload, 'window': label, 'cpu': summary['cpu'], 'sibling': summary['sibling'],
                                 'sibling_busy': summary['sibling_busy'], 'candidate_over_baseline': summary['geomean_median_ratio']})
        selected = select_window(screen, workload, summaries, plan)
        require(selected is not None, 'Independent eight-row plan incomplete')
        row = summaries[selected]
        rows[workload] = {'attempt': selected, 'candidate_over_baseline': row['geomean_median_ratio'],
                          'co_timed_reference_ratio': row['reference_ratio'], 'paired_bootstrap': row['bootstrap'],
                          'cpu': row['cpu'], 'sibling': row['sibling'], 'sibling_busy': row['sibling_busy']}
    aggregate = {'complete': True, 'adopted': False,
                 'scope': 'medium dense NCI repair diagnostic screen; fixed full144/3percent/SAO20percent/floors still required',
                 'target_geomean': geom(rows[n]['candidate_over_baseline'] for n in TARGETS),
                 'control_geomean': geom(rows[n]['candidate_over_baseline'] for n in CONTROLS), 'rows': rows}
    aggregate['screen_can_advance'] = (aggregate['target_geomean'] >= 1.03 and
        all(rows[n]['candidate_over_baseline'] >= .98 for n in CONTROLS) and
        all(rows[n]['candidate_over_baseline'] >= 1.20 for n in TARGETS))
    aggregate['screen_gate'] = gate
    require(aggregate == raw.json('pilot/medium-state-noalias/aggregate.json') and not aggregate['screen_can_advance'], 'Original eight-row gate/result differs')
    expected = {n for n in raw.files if n.startswith('pilot/medium-state-noalias/') and re.search(r'/pair\d+-(base|trial)-\d+\.json$', n)}
    expected_windows = {n for n in raw.files if n.startswith('pilot/medium-state-noalias/') and n.endswith('/summary.json')}
    require(expected == children and expected_windows == {'pilot/medium-state-noalias/' + n + '/summary.json' for n in summaries} and
            len(children) == 576 and len(summaries) == 12 and len(rejected) == 4, 'Full raw/rejected traversal differs')
    cg = raw.json('validation/codegen.json')
    require(cg['probe_sha256'] == PROBE and cg == raw.json('pilot/medium-state-noalias/codegen.json') and len(cg['entries']) == 1, 'Static CG tied to wrong candidate')
    entry = cg['entries'][0]
    require(sha(raw.read('validation/medium-state-noalias.asm')) == entry['asm_sha256'] and entry['bytes'] == 3298 and entry['instructions'] == 739 and
            entry['conditional_branches'] == 70 and entry['stack_references'] == 188, 'Whole static CG facts differ')
    identity = json.loads((ROOT / 'identities.json').read_bytes())
    require(identity['source'] == candidate['source'] and identity['before_sha256'] == identity['after_sha256'] and identity['all_before_after_equal'] and
            identity['baseline_equivalence_exit'] == 0 and raw.read('baseline-equivalence.diff') == b'', 'Before/after source/probe/fixture equivalence differs')
    target_ci = {n: {'time_ratio_ci95': rows[n]['paired_bootstrap']['ci95'],
                     'throughput_ci95': [1 / rows[n]['paired_bootstrap']['ci95'][1], 1 / rows[n]['paired_bootstrap']['ci95'][0]]} for n in TARGETS}
    return {'schema': 'vort.zstd.medium-state-noalias-replay.v1', 'complete_replay': True, 'aggregate': aggregate,
            'targets': TARGETS, 'controls': CONTROLS, 'target_conditional_CIs': target_ci,
            'counts': {'windows': len(summaries), 'raw_children': len(children), 'qualified_windows': len(rows), 'rejected_windows': len(rejected),
                       'measured_inner_pairs': sum(len(raw.json(n)['probe']['pairs']) for n in children),
                       'warmup_pairs': sum(len(raw.json(n)['probe']['warmup_pairs']) for n in children)},
            'all_windows': summaries, 'rejected_windows': rejected, 'current_source_and_controls': source,
            'static_CG_performance_inference': False, 'target_gain_is_global_gain': False,
            'full_144_completed': False, 'cross_platform_gate_completed': False, 'adopted': False, 'screen_can_advance': False,
            'source_or_probe_executions': 0}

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
    child = 'pilot/medium-state-noalias/nci-64k-cold-11-throughput/pair0-base-0.json'
    changed = dict(raw.files)
    changed[child] += b' '
    rejected('raw digest drift', lambda: integrity(Raw(changed, raw.index)))
    changed = dict(raw.files)
    del changed[child]
    rejected('missing child', lambda: integrity(Raw(changed, raw.index)))
    summary = raw.json('pilot/medium-state-noalias/nci-64k-cold-11-throughput/summary.json')
    modified = json.loads(json.dumps(summary))
    modified['sibling_ticks_after'][0] += 1
    rejected('raw tick changed', lambda: tick_check(modified))
    modified = json.loads(json.dumps(summary))
    modified['sibling_busy'] = 0
    rejected('scalar qualification forged', lambda: tick_check(modified))
    modified = json.loads(json.dumps(summary))
    modified['sibling_ticks_after'].pop()
    rejected('eighth tick dropped', lambda: tick_check(modified))
    plan = raw.json('pilot/plan.json')
    screen = raw.json('pilot/medium-state-noalias/screen.json')
    summaries = {n: raw.json('pilot/medium-state-noalias/' + n + '/summary.json') for row in screen.values() for n in row['attempts']}
    screen['nci-64k-prepared']['qualified'] = screen['nci-64k-prepared']['attempts'][0]
    rejected('SMT-rejected prepared target promoted', lambda: select_window(screen, 'nci-64k-prepared', summaries, plan))
    altered = json.loads(json.dumps(plan))
    altered['targets'] = ['sao-full-cold', 'sao-full-prepared', 'dickens-1m-prepared', 'mozilla-full-prepared']
    rejected('old seven-row target plan substituted', lambda: plan_check(altered))
    evidence, matrix = helpers()
    frozen = raw.json('pilot/medium-state-noalias/native-frozen.json')
    task = next(t for t in frozen['tasks'] if matrix.task_id(t) == 'zstd_nci_65536_19_cold')
    report = raw.json(child)['probe']
    def altered_report(path, value):
        item = json.loads(json.dumps(report))
        target = item
        for name in path[:-1]:
            target = target[name]
        target[path[-1]] = value
        evidence.validate_report(item, task, frozen | {'config': frozen['config'] | {'cpu': 11}}, verify_files=False)
    rejected('full output disabled', lambda: altered_report(('validation', 'full_output_per_batch'), False))
    rejected('guards disabled', lambda: altered_report(('validation', 'guards_per_batch'), False))
    rejected('observer moved to benchmark', lambda: altered_report(('provenance', 'cpu_affinity'), '0'))
    rejected('wrong actual executable', lambda: altered_report(('provenance', 'executable_sha256'), '0' * 64))
    for mutation in ('winner', 'bootstrap'):
        changed = dict(raw.files)
        s = json.loads(json.dumps(summary))
        if mutation == 'winner':
            choice = s['paired'][0]['child_times']['base']
            choice['selected'] = (choice['selected'] + 1) % 3
        else:
            s['bootstrap']['ci95'][0] += .01
        changed['pilot/medium-state-noalias/nci-64k-cold-11-throughput/summary.json'] = json.dumps(s).encode()
        rejected('changed ' + mutation, lambda changed=changed: window(Raw(changed, raw.index), 'medium-state-noalias', 'nci-64k-cold-11-throughput',
                 frozen, raw.json('pilot/medium-state-noalias/candidate.json'), task, plan, (evidence, matrix)), 'Window summary / least-delayed selection / bootstrap changed')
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
        require(result['aggregate'] == json.loads((ROOT / 'aggregate.json').read_bytes()), 'Published independent aggregate differs')
    if args.check:
        require(result == json.loads(args.check.read_bytes()), 'Published replay report differs')
    if args.out:
        require(not args.out.exists(), 'Output exists')
        args.out.write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
    print(json.dumps({'complete_replay': result.get('complete_replay'), 'counts': result.get('counts'), 'negative_tests': result.get('passed')}))
