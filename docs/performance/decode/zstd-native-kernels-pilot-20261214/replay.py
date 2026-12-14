"""Replay all native pilot children without historical binaries or libraries.

The four exact tools/decode modules are included. validate_report runs with
verify_files=False; a lexical Path adapter prevents external path resolution.
No benchmark producer entry point, decoder, compiler or C oracle is executed.
"""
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
TARGETS = ['sao-full-cold', 'sao-full-prepared', 'dickens-1m-prepared', 'mozilla-full-prepared']
CONTROLS = ['nci-64k-cold', 'x-ray-64k-prepared', 'xml-64k-cold']
HELPERS = ('evidence.py', 'matrix.py', 'fixtures.py', 'pmu_evidence.py')


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def package_check():
    manifest = ROOT / 'SHA256SUMS'
    require(manifest.is_file(), 'Missing package SHA256SUMS')
    for line in manifest.read_text().splitlines():
        expected, relative = line.split('  ', 1)
        require(not PurePosixPath(relative).is_absolute() and '..' not in PurePosixPath(relative).parts, 'Invalid package checksum path')
        require(sha((ROOT / relative).read_bytes()) == expected, 'Package digest drift: ' + relative)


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
    expected = [workload + '-' + str(cpu) + '-throughput' for cpu in plan['cpu_choices'][:len(item['attempts'])]]
    require(item['attempts'] == expected, 'Recorded retry order changed')
    choices = [name for name in item['attempts'] if summaries[name]['sibling_busy'] <= plan['smt_sibling_limit']]
    require(choices and item['qualified'] == choices[0] and item['attempts'][-1] == choices[0], 'Rejected SMT window promoted or extra retry after qualification')
    return choices[0]


def variant(raw, name, plan, modules):
    evidence, matrix = modules
    prefix = 'pilot/' + name + '/'
    frozen, candidate = raw.json(prefix + 'native-frozen.json'), raw.json(prefix + 'candidate.json')
    evidence.validate_manifest(frozen)
    require(frozen['config']['rounds'] == 6 and frozen['config']['warmup'] == 2
            and frozen['config']['iterations'] == {'65536': 100, '1048576': 20, 'full': 1}, 'Frozen inner sampling changed')
    require(frozen['references']['zstd']['version'] == '1.6.0', 'Pinned reference version changed')
    require(candidate == raw.json('validation/' + name + '/candidate.json'), 'Validation and pilot executables differ')
    require(sha(raw.read('sources/' + name + '/source.patch')) == candidate['source_patch_sha256'], 'Variant source patch changed')
    require(sha(json.dumps(candidate['source']['sha256'], sort_keys=True).encode()) == candidate['source']['digest'], 'Candidate source registry invalid')
    source_freeze = raw.json('sources/' + name + '/freeze.json')
    for path, expected in source_freeze['source_files_sha256'].items():
        require(sha(raw.read('source-snapshots/' + name + '/' + path)) == expected, 'Frozen source snapshot changed')
    screen = raw.json(prefix + 'screen.json')
    require(set(screen) == set(TARGETS + CONTROLS), 'Seven-row workload set changed')
    mapping = key_mapping(raw, name)
    tasks = {workload: next(task for task in frozen['tasks'] if matrix.task_id(task) == mapping[workload]) for workload in screen}
    summaries, all_children, rejected, rows = {}, set(), [], {}
    for workload in TARGETS + CONTROLS:
        for label in screen[workload]['attempts']:
            require(raw.read(prefix + label + '.exit').decode().strip() == '0', 'Window producer exit was not successful')
            summary, children = window(raw, name, label, frozen, candidate, tasks[workload], plan, modules)
            summaries[label] = summary
            all_children.update(children)
            if summary['sibling_busy'] > plan['smt_sibling_limit']:
                rejected.append({'window': label, 'sibling_busy': summary['sibling_busy']})
        selected = select_window(screen, workload, summaries, plan)
        summary = summaries[selected]
        rows[workload] = {'attempt': selected, 'candidate_over_baseline': summary['geomean_median_ratio'],
                          'co_timed_reference_ratio': summary['reference_ratio'], 'paired_bootstrap': summary['bootstrap'],
                          'cpu': summary['cpu'], 'sibling': summary['sibling'], 'sibling_busy': summary['sibling_busy']}
    original = raw.json(prefix + 'aggregate.json')
    rebuilt = {'complete': True, 'adopted': False, 'scope': 'seven-row pilot; full 144-row acceptance still required',
               'target_geomean': geom(rows[workload]['candidate_over_baseline'] for workload in TARGETS),
               'control_geomean': geom(rows[workload]['candidate_over_baseline'] for workload in CONTROLS), 'rows': rows}
    require(rebuilt == original, 'Variant aggregate differs')
    all_windows = {path.removeprefix(prefix).removesuffix('/summary.json') for path in raw.files
                   if path.startswith(prefix) and path.endswith('/summary.json')}
    require(set(summaries) == all_windows, 'Unreplayed raw window')
    for phase in ('contracts', 'probe-build'):
        require(raw.read('validation/' + name + '/' + phase + '.exit').decode().strip() == '0', 'Positive focused gate missing')
    require('15/15 tests passed' in raw.read('validation/' + name + '/contracts.log').decode(), 'Focused 15-test gate summary missing')
    require('11/11 steps succeeded' in raw.read('validation/' + name + '/probe-build.log').decode(), 'Public probe build summary missing')
    return rebuilt, {'windows': len(summaries), 'raw_children': len(all_children), 'qualified_windows': len(screen),
                      'rejected_windows': rejected, 'outer_strata_replayed': len(summaries) * plan['outer_pairs']}, all_children


def dense_proof(raw):
    prefix = 'separate-dense32/proof/'
    proof = raw.json(prefix + 'proof.json')
    records = [json.loads(line) for line in raw.read(prefix + 'oracle.stdout.jsonl').splitlines()]
    require(records == proof['rows'] and len(records) == 3, 'Independent oracle rows changed')
    require(proof['independent_from_vort'] is True and proof['compile_exit_code'] == proof['run_exit_code'] == 0,
            'Independent C proof did not complete')
    require(sha(raw.read(prefix + 'pinned_repcodes.c')) == proof['oracle_source_sha256'], 'C oracle source changed')
    require(raw.read(prefix + 'oracle.exit').decode().strip() == '0', 'C oracle exit changed')
    require(proof['final_reps'] == [16, 16, 256], 'Independent final repcodes changed')
    for record in records:
        require(record['full_output_equal'] is True and record['initial_reps'] == [1, 4, 8]
                and record['final_reps'] == [16, 16, 256] and record['context_abi_size'] == 95976
                and record['entropy_rep_offset'] == 26684 and record['header_version'] == record['library_version'] == 10600,
                'Independent oracle ABI/output/repcodes mismatch')
        wire = PurePosixPath(record['wire']).name
        require(sha(raw.read('separate-dense32/' + wire)) == proof['fixtures_sha256'][wire], 'Oracle wire identity changed')
        require(len(raw.read('separate-dense32/' + wire)) == record['wire_bytes'], 'Oracle wire size changed')
        require(len(raw.read('separate-dense32/' + wire.removesuffix('.wire') + '.plain')) == record['decoded_bytes'], 'Oracle plain size changed')
    revised = 'validation/dense32/revision-2/'
    for phase in ('contracts', 'probe-build'):
        require(raw.read(revised + phase + '.exit').decode().strip() == '0', 'Revised Dense32 gate failed')
    require('14/14 tests passed' in raw.read(revised + 'contracts.log').decode()
            and '11/11 steps succeeded' in raw.read(revised + 'probe-build.log').decode(), 'Revised Dense32 gate summary missing')
    require(raw.read('validation/dense32/contracts.exit').decode().strip() == '1'
            and '13/14 tests passed (1 failed)' in raw.read('validation/dense32/contracts.log').decode(), 'Initial Dense32 failure missing')
    require(raw.json('validation/attempt-1/state.json')['phase'] == 'failed', 'Initial orchestration failure missing')
    return {'scope': 'Separate corrected contracts and independent C proof; no timing',
            'initial_contracts_exit': 1, 'revised_contracts_tests': 14, 'revised_contracts_exit': 0,
            'revised_public_probe_steps': 11, 'revised_public_probe_exit': 0,
            'independent_C_rows': len(records), 'final_reps': proof['final_reps'], 'oracle_rerun': False}


def verify(raw):
    integrity(raw)
    modules = helpers()
    plan = raw.json('pilot/plan.json')
    plan_check(plan)
    require(raw.json('pilot/ready.json')['active_builds'] == [], 'Pilot started with recorded active builds')
    aggregate = json.loads((ROOT / 'aggregate.json').read_bytes())
    require(aggregate['targets'] == TARGETS and aggregate['controls'] == CONTROLS, 'Archive target/control labels changed')
    result, counts, visited = {}, {}, set()
    for name in ('batch8', 'count-low'):
        result[name], counts[name], children = variant(raw, name, plan, modules)
        require(result[name] == aggregate['variants'][name], 'Top-level aggregate changed')
        visited.update(children)
        print('replayed', name, counts[name]['windows'], 'windows', counts[name]['raw_children'], 'children', file=sys.stderr, flush=True)
    raw_children = {name for name in raw.files if name.startswith('pilot/') and re.search(r'/pair\d+-(base|trial)-\d+\.json$', name)}
    require(raw_children == visited, 'Missing raw child coverage')
    dense = dense_proof(raw)
    identities = json.loads((ROOT / 'identities.json').read_bytes())
    require(raw.read('pilot/batch8/native-frozen.json') == raw.read('pilot/count-low/native-frozen.json'), 'Two frozen baselines differ')
    for name, identity in identities['variants'].items():
        frozen = raw.json('pilot/' + name + '/native-frozen.json')
        candidate = raw.json('pilot/' + name + '/candidate.json')
        require(frozen['source']['revision'] == identities['baseline_revision']
                and frozen['probe_sha256'] == identities['baseline_probe_sha256']
                and candidate['source']['revision'] == identity['base_revision']
                and candidate['executable_sha256'] == identity['executable_sha256']
                and candidate['source_patch_sha256'] == identity['source_patch_sha256'], 'Frozen source/build identity changed')
        require(identity['baseline_equivalence_exit'] == 0
                and sha(raw.read('identities/' + name + '-baseline-equivalence.diff')) == identity['baseline_equivalence_diff_sha256']
                and not raw.read('identities/' + name + '-baseline-equivalence.diff'), 'Clean baseline equivalence failed')
    codegen = raw.json('pilot/codegen.json')
    require(all(codegen[name]['executable_sha256'] == raw.json('pilot/' + name + '/candidate.json')['executable_sha256']
                for name in ('batch8', 'count-low')), 'Codegen executable identity mismatch')
    require('out-of-line' in codegen['batch8']['limitation'], 'Per-record call limitation missing')
    require(all(result[name]['adopted'] is False for name in result), 'Pilot adoption changed')
    return {'complete_replay': True, 'variants': counts, 'raw_children_verified': len(visited),
            'windows_verified': sum(item['windows'] for item in counts.values()),
            'qualified_windows': sum(item['qualified_windows'] for item in counts.values()),
            'rejected_windows': sum(len(item['rejected_windows']) for item in counts.values()),
            'measured_inner_pairs_verified': len(visited) * 6, 'warmup_pairs_verified': len(visited) * 2,
            'aggregation_exact': True, 'batch8_adopted': False, 'count_low_adopted': False,
            'full_144_row_acceptance_completed': False, 'leadership_claim': False, 'dense32': dense,
            'missing_evidence': raw.index['missing_evidence'],
            'scope': 'Raw metadata/validation/selection/bootstrap replay only; no live decoder/library/corpus/build/oracle execution'}


def negative_tests(raw):
    modules = helpers()
    evidence, matrix = modules
    cases = []

    def rejected(name, action):
        try:
            action()
        except (AssertionError, FileNotFoundError, KeyError, ValueError) as error:
            cases.append({'name': name, 'rejected': True, 'reason': str(error)})
        else:
            raise ValueError('Mutation accepted: ' + name)

    name = 'pilot/count-low/x-ray-64k-prepared-11-throughput/pair0-base-0.json'
    damaged = dict(raw.files)
    damaged[name] += b' '
    rejected('raw child digest drift', lambda: integrity(Raw(damaged, raw.index)))
    missing = dict(raw.files)
    del missing[name]
    rejected('missing raw child', lambda: integrity(Raw(missing, raw.index)))
    missing = dict(raw.files)
    del missing['helpers/pmu_evidence.py']
    rejected('missing PMU dependency', lambda: integrity(Raw(missing, raw.index)))
    frozen = raw.json('pilot/count-low/native-frozen.json')
    candidate = raw.json('pilot/count-low/candidate.json')
    task = next(task for task in frozen['tasks'] if matrix.task_id(task) == 'zstd_x-ray_65536_3_prepared')
    report = raw.json(name)['probe']
    config = frozen['config'] | {'cpu': 11}

    def altered(path, value):
        item = json.loads(json.dumps(report))
        target = item
        for key in path[:-1]:
            target = target[key]
        target[path[-1]] = value
        evidence.validate_report(item, task, frozen | {'config': config}, verify_files=False)

    rejected('full-output validation disabled', lambda: altered(('validation', 'full_output_per_batch'), False))
    rejected('guard validation disabled', lambda: altered(('validation', 'guards_per_batch'), False))
    rejected('benchmark CPU moved to observer', lambda: altered(('provenance', 'cpu_affinity'), '0'))
    rejected('executable identity changed', lambda: altered(('provenance', 'executable_sha256'), '0' * 64))
    rejected('inner pair dropped', lambda: altered(('pairs',), report['pairs'][:-1]))
    rejected('mixed reference library mapping', lambda: altered(('loaded_shared_library_paths',), report['loaded_shared_library_paths'] + ['/unexpected/libzstd.so.1']))
    label = 'x-ray-64k-prepared-11-throughput'
    summary_key = 'pilot/count-low/' + label + '/summary.json'
    plan = raw.json('pilot/plan.json')
    damaged = dict(raw.files)
    summary = raw.json(summary_key)
    child = summary['paired'][0]['child_times']['base']
    child['selected'] = (child['selected'] + 1) % 3
    damaged[summary_key] = json.dumps(summary).encode()
    rejected('least-delayed winner changed', lambda: window(Raw(damaged, raw.index), 'count-low', label, frozen, candidate, task, plan, modules))
    damaged = dict(raw.files)
    summary = raw.json(summary_key)
    summary['bootstrap']['ci95'][0] += .01
    damaged[summary_key] = json.dumps(summary).encode()
    rejected('paired bootstrap interval changed', lambda: window(Raw(damaged, raw.index), 'count-low', label, frozen, candidate, task, plan, modules))
    screen = raw.json('pilot/batch8/screen.json')
    summaries = {label: raw.json('pilot/batch8/' + label + '/summary.json')
                 for item in screen.values() for label in item['attempts']}
    screen['sao-full-cold']['qualified'] = screen['sao-full-cold']['attempts'][0]
    rejected('SMT-rejected window promoted', lambda: select_window(screen, 'sao-full-cold', summaries, plan))
    changed = json.loads(json.dumps(plan))
    changed['targets'].append(changed['controls'].pop(1))
    rejected('X-ray control promoted to target', lambda: plan_check(changed))
    damaged = dict(raw.files)
    proof = raw.json('separate-dense32/proof/proof.json')
    proof['final_reps'] = [16, 256, 128]
    damaged['separate-dense32/proof/proof.json'] = json.dumps(proof).encode()
    rejected('independent oracle repcodes changed', lambda: dense_proof(Raw(damaged, raw.index)))
    return {'passed': len(cases), 'unexpected_acceptances': 0, 'cases': cases,
            'semantic_checks_bypass_outer_digest_gate': True}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--negative-tests', action='store_true')
    args = parser.parse_args()
    if hasattr(os, 'sched_setaffinity'):
        os.sched_setaffinity(0, {0})
    package_check()
    raw = load()
    print(json.dumps(negative_tests(raw) if args.negative_tests else verify(raw), indent=2, sort_keys=True))
