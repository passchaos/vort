"""Replay every archived window using pure functions of the exact producers.

Python standard library only. All evidence reads use an in-memory archive path;
historical executable/library/corpus strings are compared, never opened. No
producer main, live verification, capture branch, build, or sampling runs here.
"""
import argparse
import ast
import csv
import fnmatch
import hashlib
import io
import json
import math
import os
from pathlib import Path, PurePosixPath
import random
import statistics
import sys
import tarfile
import types
from urllib.parse import quote_from_bytes

ROOT = Path(__file__).resolve().parent


def verify_package():
    manifest = ROOT / 'SHA256SUMS'
    require(manifest.is_file(), 'Missing package SHA256SUMS')
    for line in manifest.read_text().splitlines():
        expected, name = line.split('  ', 1)
        relative = PurePosixPath(name)
        require(not relative.is_absolute() and '..' not in relative.parts, 'Invalid package checksum path')
        require(digest((ROOT / name).read_bytes()) == expected, 'Package digest mismatch: ' + name)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


class Evidence:
    def __init__(self, files, index):
        self.files, self.index = files, index
        self.links = index['virtual_links']

    def canonical(self, name):
        for _ in range(8):
            changed = False
            for source in sorted(self.links, key=len, reverse=True):
                if name == source or name.startswith(source + '/'):
                    name = self.links[source] + name[len(source):]
                    changed = True
                    break
            if not changed:
                return name
        raise ValueError('Archive link cycle')

    def path(self, name):
        return BlobPath(self, str(name))


class BlobPath:
    def __init__(self, evidence, name):
        self.evidence, self.key = evidence, str(PurePosixPath(name))

    def __truediv__(self, name):
        return BlobPath(self.evidence, str(PurePosixPath(self.key) / str(name)))

    def __str__(self):
        return self.key

    def __hash__(self):
        return hash(self.key)

    def __eq__(self, other):
        return isinstance(other, BlobPath) and self.key == other.key

    def __lt__(self, other):
        return self.key < other.key

    @property
    def parent(self):
        return BlobPath(self.evidence, str(PurePosixPath(self.key).parent))

    @property
    def name(self):
        return PurePosixPath(self.key).name

    def with_suffix(self, suffix):
        return BlobPath(self.evidence, str(PurePosixPath(self.key).with_suffix(suffix)))

    def relative_to(self, other):
        return PurePosixPath(self.key).relative_to(str(other))

    def read_bytes(self):
        name = self.evidence.canonical(self.key)
        if name not in self.evidence.files:
            raise FileNotFoundError(self.key)
        return self.evidence.files[name]

    def read_text(self):
        return self.read_bytes().decode()

    def open(self, mode='r', newline=None):
        require(mode == 'r', 'Replay forbids archive mutation')
        return io.StringIO(self.read_text(), newline=newline)

    def is_file(self):
        return self.evidence.canonical(self.key) in self.evidence.files

    def exists(self):
        name = self.evidence.canonical(self.key)
        return name in self.evidence.files or name in self.evidence.index['directories'] or any(
            path.startswith(name + '/') for path in self.evidence.files)

    def glob(self, pattern):
        prefix = self.evidence.canonical(self.key) + '/'
        depth = len(PurePosixPath(pattern).parts)
        for name in self.evidence.files:
            relative = name.removeprefix(prefix)
            if name.startswith(prefix) and len(PurePosixPath(relative).parts) == depth and fnmatch.fnmatchcase(relative, pattern):
                yield self / relative


def jread(path):
    return json.loads(path.read_bytes())


def functions(evidence, path, names, scope):
    tree = ast.parse(evidence.path(path).read_text(), filename=path)
    nodes = [node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name in names]
    require({node.name for node in nodes} == set(names), 'Missing pure producer functions')
    exec(compile(ast.Module(body=nodes, type_ignores=[]), path, 'exec'), scope)


def make_scope(evidence, driver):
    scope = {'math': math, 'random': random, 'statistics': statistics, 'Path': Path, 'hashlib': hashlib,
             'os': os, 'json': json, 'quote_from_bytes': quote_from_bytes,
             'require': require, 'sha256': lambda path: digest(path.read_bytes()),
             'positive_integer': lambda value: type(value) is int and 0 < value <= (1 << 64) - 1,
             'validate_manifest': lambda value: require(value['schema'] == 'vort.decode-matrix.v1', 'Wrong frozen schema'),
             'SCHEDULE': {'65536': 32, '1048576': 8, 'full': 1},
             'RETAINED_FIELDS': {'vort': ('decoder', 'history', 'staging', 'literal_page', 'sequence_page'),
                                 'reference': ('context', 'input_page', 'output_page')},
             'PROBE_SCHEMA': 'vort.zstd.source-sink-compare.v1',
             'LEVELS': {'zstd': (3, 19)}, 'SILESIA': range(12)}
    functions(evidence, 'helpers/evidence.py', ['bootstrap_log_mean'], scope)
    functions(evidence, 'helpers/matrix.py', ['child_total_ns'], scope)
    functions(evidence, 'original/resident_matrix.py',
              ['digest', 'verify_source', 'frozen_fixtures', 'probe_argv', 'validate_probe', 'read_child'], scope)
    tree = ast.parse(evidence.path('original/' + driver).read_text())
    wanted = {'ORDERS', 'GROUPS', 'MAX_IO', 'ROUNDS', 'WARMUP', 'RESAMPLES', 'SEED',
              'TIMEOUT', 'BATCH_ROWS', 'MAX_ATTEMPTS', 'SIBLING_BUSY_MAX'}
    assignments = [node for node in tree.body if isinstance(node, ast.Assign)
                   and any(isinstance(target, ast.Name) and target.id in wanted for target in node.targets)]
    exec(compile(ast.Module(body=assignments, type_ignores=[]), driver, 'exec'), scope)
    functions(evidence, 'original/' + driver,
              ['schedule', 'select_rows', 'block_input', 'page_pair', 'child_spec', 'check_workspace',
               'capture_or_read_row', 'paired_samples', 'geomean_ratio', 'statistics_for', 'summarize_row',
               'row_path', 'evaluate_attempt', 'read_attempt', 'collect_batches'], scope)
    return scope


def verify_index(evidence):
    require(set(evidence.files) == set(evidence.index['files']), 'Missing or extra raw archive member')
    for name, expected in evidence.index['files'].items():
        data = evidence.files[name]
        require(len(data) == expected['bytes'] and digest(data) == expected['sha256'], 'Raw digest mismatch: ' + name)


def load():
    index = json.loads((ROOT / 'archive-index.json').read_bytes())
    files = {}
    with tarfile.open(ROOT / 'raw.tar.gz', 'r:gz') as archive:
        for member in archive:
            require(member.isfile() and not PurePosixPath(member.name).is_absolute()
                    and '..' not in PurePosixPath(member.name).parts and member.name not in files,
                    'Unsafe or repeated raw archive member')
            files[member.name] = archive.extractfile(member).read()
    evidence = Evidence(files, index)
    verify_index(evidence)
    return evidence


def audit_attempt(evidence, folder, info, scopes, visited):
    root = evidence.path('v2') / folder
    epoch_bytes = (root / 'manifest.json').read_bytes()
    epoch, epoch_sha = json.loads(epoch_bytes), digest(epoch_bytes)
    driver = 'stability-ab.py' if folder.startswith('stability-') else 'control-ab.py'
    scope = scopes[driver]
    require(epoch['driver_sha256'] == digest(evidence.path('original/' + driver).read_bytes()), 'Producer hash mismatch')
    require(epoch['source_helper_sha256'] == digest(evidence.path('original/wrap_source.py').read_bytes()), 'Source helper mismatch')
    for name, expected in epoch['helper_sha256'].items():
        path = 'original/' + name if name == 'resident_matrix.py' else 'helpers/' + name
        require(digest(evidence.path(path).read_bytes()) == expected, 'Producer helper mismatch: ' + name)
    frozen_bytes = (root / 'frozen-manifest.json').read_bytes()
    require(digest(frozen_bytes) == epoch['frozen_manifest_sha256'] == digest(evidence.path('original/frozen.json').read_bytes()), 'Frozen metadata mismatch')
    fixtures, reference = scope['frozen_fixtures'](json.loads(frozen_bytes))
    require(reference == epoch['reference'], 'Reference identity drift')
    require(epoch['config']['cpu'] == info['cpu'] and epoch['config']['sibling_cpu'] == info['sibling'], 'Ledger CPU mismatch')
    require(epoch['config']['observer_cpu'] == 0 and epoch['config']['cpu'] not in (0, 8), 'Observer/benchmark core overlap')
    require(epoch['config']['outer_orders'] == list(scope['ORDERS']), 'Outer orders changed')
    if folder not in ('ordinary-staged', 'ordinary-staged-resume-1', 'buffered-history'):
        affinity = jread(evidence.path('v2') / (folder + '-affinity.json'))
        require(affinity['initial_affinity'] == [0] and affinity['final_affinity'] == [0]
                and affinity['granted_init_affinity'] == sorted({0, info['cpu']})
                and affinity['selected_cpu'] == info['cpu'] and affinity['probe_binding_changed'] is False,
                'Affinity shim receipt mismatch')
        if info['exit'] == 0:
            require(affinity['producer_return_affinity'] == [0] and affinity['phase'] == 'completed',
                    'Successful worker did not return on observer 0')
    scope['verify_source'](epoch['candidate_source_at_measurement'])
    for role in ('baseline', 'candidate'):
        record = jread(evidence.path('v2') / (role + '-build') / 'candidate-build.json')
        require(epoch['probes'][role]['sha256'] == record['executable_sha256'], 'Executable identity drift')
    rows = scope['select_rows'](scope['schedule'](fixtures, epoch['config']['groups'], epoch['config']['primary_history_extra_blocks']), epoch['config']['selected_rows'])
    require([row['key'] for row in rows] == epoch['rows'], 'Frozen schedule mismatch')
    original_child = scope['read_child']

    def tracked_child(directory, index, *args):
        name = evidence.canonical(str(directory / ('child' + str(index) + '.stdout.json')))
        visited.add(name)
        return original_child(directory, index, *args)

    scope['read_child'] = tracked_child
    try:
        completed, rebuilt = scope['collect_batches'](root, rows, epoch, epoch_sha, limit=0, capture=False)
    finally:
        scope['read_child'] = original_child
    recorded = jread(root / 'batches.json')
    require(rebuilt == recorded, 'Raw batch selection or isolation changed: ' + folder)
    require(len(completed) == info['rows'], 'Qualified row count mismatch')
    estimates = (jread(evidence.path('v2') / (folder + '-prefix.json'))['completed'] if info['exit']
                 else {row['key']: row for row in csv.DictReader((root / 'matrix.csv').open(newline=''))})
    require(len(estimates) == len(completed), 'Published rows differ from qualified rows')
    # Recompute every selected row from raw timings, including its paired CI.
    for index, (row, reports, trials) in enumerate(completed):
        estimate, _ = scope['summarize_row'](row, reports, trials, scope['SEED'] + index)
        stored = estimates[row['key']]
        for key, value in estimate.items():
            actual = stored[key]
            if isinstance(value, list):
                actual = json.loads(actual) if isinstance(actual, str) else actual
                require(actual == value, 'Row CI mismatch: ' + row['key'])
            elif isinstance(value, bool):
                require(actual == value or actual == str(value), 'Row boolean mismatch')
            elif isinstance(value, (int, float)):
                require(math.isclose(float(actual), value, rel_tol=1e-12, abs_tol=1e-12), 'Row estimate mismatch: ' + key)
            else:
                require(actual == value, 'Row metadata mismatch: ' + key)
    attempts = [attempt for batch in rebuilt['batches'] for attempt in batch['attempts']]
    rejected = [attempt for attempt in attempts if not attempt['qualified']]
    return {'name': folder, 'qualified_rows': len(completed), 'raw_windows': len(attempts),
            'rejected_windows': len(rejected), 'rejected_reasons': [attempt['redo_reasons'] for attempt in rejected],
            'all_recorded_windows_replayed': True}


def aggregate(evidence, bootstrap):
    original = evidence.path('original/campaign-report.py').read_text()
    prefix = original.split('\nif len(combined_strata)==48:', 1)[0]
    prefix = prefix.replace('root = Path(__file__).resolve().parent', 'root = ARCHIVE_ROOT', 1)
    prefix = prefix.replace('sys.path.insert(0, str(Path.cwd() / "tools/decode"))', 'pass', 1)
    module = types.ModuleType('evidence')
    module.bootstrap_log_mean = bootstrap
    previous = sys.modules.get('evidence')
    sys.modules['evidence'] = module
    scope = {'__file__': 'original/campaign-report.py', 'ARCHIVE_ROOT': evidence.path('v2')}
    try:
        exec(compile(prefix, 'original/campaign-report.py', 'exec'), scope)
    finally:
        if previous is None:
            del sys.modules['evidence']
        else:
            sys.modules['evidence'] = previous
    result = scope['result']
    recorded = json.loads((ROOT / 'aggregate.json').read_bytes())
    for name, lane in result.items():
        require(lane == recorded[name], 'Recomputed lane aggregate differs: ' + name)
    targets = ('ordinary-staged', 'buffered-history')
    require(sum(result[name]['rows'] for name in targets) == 48 and len(scope['combined_strata']) == 96, 'Joint target row/stratum count mismatch')
    joint = bootstrap(scope['combined_strata'], seed=0x20261214, resamples=2000)
    interval = [1 / end for end in reversed(joint['ci95'])]
    row_geomean = scope['geomean'](row['ratio'] for name in targets for row in result[name]['wire_results'].values())
    require(math.isclose(joint['throughput_ratio_geomean'], row_geomean)
            and row_geomean == recorded['joint-target']['geomean_ratio']
            and interval == recorded['joint-target']['conditional_ci95'], 'Joint target estimate differs')
    old = jread(evidence.path('original/target-result.json'))
    retime_fields = {'low_pending', 'low_after_retime', 'retimed_low'}
    for name in targets:
        require({k: v for k, v in result[name].items() if k not in retime_fields}
                == {k: v for k, v in old[name].items() if k not in retime_fields}, 'Original target estimates changed')
    failures = {name: lane['low_after_retime'] for name, lane in result.items()
                if not name.startswith('stability-') and lane.get('low_after_retime')}
    require(failures == recorded['controls-eligibility']['control_failures_after_retime'], 'Control floor failures changed')
    require(failures == {'resident-history': ['wrapped-full/65536/zstd/osdb/full/19']}
            and recorded['controls-eligibility']['acceptance_complete'] is False, 'Candidate rejection changed')
    return recorded


def verify_protection(evidence):
    protection = json.loads((ROOT / 'protection.json').read_bytes())
    require(len(protection['original_protected']) == 30, 'Original protection count changed')
    for item in protection['original_protected']:
        require(digest(evidence.path(item['archive_path']).read_bytes()) == item['sha256'], 'Original protected digest changed')
    for item in protection['v1_protected']:
        if 'sha256' in item:
            require(digest(evidence.path(item['archive_path']).read_bytes()) == item['sha256'], 'V1 protected digest changed')
        else:
            omissions = evidence.index['omitted_symlinks']
            require(any(row['path'] == item['archive_path'] and row['target'] == item['symlink'] for row in omissions), 'V1 link receipt missing')
    original, final = jread(evidence.path('original/campaigns.json')), jread(evidence.path('v2/campaigns.json'))
    require(all(final[name] == lane for name, lane in original.items()), 'Completed target ledger changed')
    shims = jread(evidence.path('v2/shim-sha256.json'))
    for name, expected in shims['producer_copies_sha256'].items():
        require(digest(evidence.path('original/' + name).read_bytes()) == expected
                == digest(evidence.path('v2/' + name).read_bytes()), 'Producer copy changed')
    for name, expected in shims['shim_sha256'].items():
        require(digest(evidence.path('v2/' + name).read_bytes()) == expected, 'Shim identity changed')
    require(digest(evidence.path('v2/shim.patch').read_bytes()) == shims['shim_patch_sha256'], 'Shim patch changed')


def verify(evidence):
    verify_index(evidence)
    verify_protection(evidence)
    scopes = {name: make_scope(evidence, name) for name in ('control-ab.py', 'stability-ab.py')}
    visited, campaigns = set(), []
    ledger = jread(evidence.path('v2/campaigns.json'))
    for name, lane in ledger.items():
        require(lane['complete'], 'Unfinished lane: ' + name)
        for info in lane['attempts']:
            campaigns.append(audit_attempt(evidence, info['name'], info, scopes, visited))
        print('replayed', name, sum(item['rows'] for item in lane['attempts']), file=sys.stderr, flush=True)
    raw_children = {name for name in evidence.files if name.startswith(('original/ordinary-staged/',
                    'original/ordinary-staged-resume-1/', 'original/buffered-history/', 'v2/'))
                    and PurePosixPath(name).name.startswith('child') and name.endswith('.stdout.json')}
    require(visited == raw_children, 'Raw child coverage incomplete: ' + str(sorted(raw_children - visited)[:5]))
    result = aggregate(evidence, scopes['control-ab.py']['bootstrap_log_mean'])
    require(jread(evidence.path('v2/queue-state.json'))['terminal'], 'Repair queue is not terminal')
    for phase in ('controls', 'retime', 'queue'):
        require(evidence.path('v2/' + phase + '.exit').read_text().strip() == '0', 'Repair exit mismatch')
    require('KeyError' in evidence.path('original/queue.log').read_text()
            and 'joint-target' in evidence.path('original/queue.log').read_text(), 'Original KeyError failure missing')
    require('Benchmark CPU is outside available affinity' in evidence.path('v1/ordinary-prefixes-launch.log').read_text(), 'V1 affinity failure missing')
    require(evidence.path('original/full.exit').read_text().strip() == '0', 'Target campaign full exit changed')
    cancel = jread(evidence.path('gates/noalias-debug/debug-cancel.json'))
    require(cancel['original_full_exit_observed'] == '1' and not cancel['original_full_success']
            and evidence.path('gates/noalias-debug/full.exit').read_text().strip() == '1', 'Canceled Debug gate scope changed')
    source_command = jread(evidence.path('gates/source-release/whole-repository.command.json'))
    require(all(item in source_command for item in ('test', 'check', 'check-wasm', '-Doptimize=ReleaseSafe'))
            and evidence.path('gates/source-release/whole-repository.exit').read_text().strip() == '0', 'Distinct Source gate receipt changed')
    require('Build Summary: 572/572 steps succeeded; 6541/6543 tests passed (2 skipped)'
            in evidence.path('gates/source-release/whole-repository.log').read_text(), 'Source gate terminal summary missing')
    key = 'wrapped-full/65536/zstd/osdb/full/19'
    return {'complete_evidence_replay': True, 'target_rows': 48, 'target_outer_order_strata': 96,
            'joint_target': result['joint-target'], 'candidate_adopted': False, 'leadership_claim': False,
            'acceptance_complete': False, 'osdb_retime': result['stability-resident-history']['wire_results'][key],
            'qualified_rows_including_controls_and_retimes': sum(item['qualified_rows'] for item in campaigns),
            'raw_child_reports_verified': len(visited), 'raw_windows': sum(item['raw_windows'] for item in campaigns),
            'rejected_windows': sum(item['rejected_windows'] for item in campaigns), 'campaign_attempts': campaigns,
            'missing_raw_children': [], 'original_protected_files_verified': 30,
            'gate_scope': {'original_full_exit_0': 'Target campaign.py full only',
                           'source_release_exit_0': 'Distinct dual-page Source ReleaseSafe gate; not the combined-aligned candidate',
                           'noalias_debug_exit_1': 'Canceled unadopted mediumNoAlias Debug gate'},
            'validation_scope': 'Replayed recorded full-byte/guard/count reports and raw sidecar identities; no decoder execution or payload reopening'}


def negative_tests(evidence):
    cases = []

    def rejected(name, action):
        try:
            action()
        except (AssertionError, KeyError, ValueError, FileNotFoundError) as error:
            cases.append({'name': name, 'rejected': True, 'reason': str(error)})
        else:
            raise ValueError('Mutation was accepted: ' + name)

    child = next(name for name in evidence.files if name.startswith('v2/stability-resident-history-resume-1/') and name.endswith('child0.stdout.json'))
    damaged = dict(evidence.files)
    damaged[child] += b' '
    rejected('raw child digest drift', lambda: verify_index(Evidence(damaged, evidence.index)))
    missing = dict(evidence.files)
    del missing[child]
    rejected('missing raw child', lambda: verify_index(Evidence(missing, evidence.index)))
    scope = make_scope(evidence, 'stability-ab.py')
    lane = evidence.path('v2/stability-resident-history-resume-1')
    epoch = jread(lane / 'manifest.json')
    frozen = jread(lane / 'frozen-manifest.json')
    fixtures, _ = scope['frozen_fixtures'](frozen)
    row = next(row for row in scope['schedule'](fixtures, epoch['config']['groups'], 2) if row['fixture']['key'] == 'zstd/mr/full/19')
    context, argv, _ = scope['child_spec'](epoch, row, 'baseline', 0)
    report = json.loads(evidence.files[child])
    scope['validate_probe'](report, row['fixture'], epoch['reference'], context, argv)

    def altered(field, value):
        copy = json.loads(json.dumps(report))
        target = copy
        for key in field[:-1]:
            target = target[key]
        target[field[-1]] = value
        scope['validate_probe'](copy, row['fixture'], epoch['reference'], context, argv)

    rejected('full-byte validation disabled', lambda: altered(('validation', 'output_per_batch'), False))
    rejected('guard validation disabled', lambda: altered(('validation', 'guards_per_batch'), False))
    rejected('probe affinity moved to observer', lambda: altered(('provenance', 'cpu_affinity'), '0'))
    rejected('executable identity changed', lambda: altered(('provenance', 'executable_sha256'), '0' * 64))
    rejected('inner pair dropped', lambda: altered(('pairs',), report['pairs'][:-1]))
    rejected('callback output count changed', lambda: altered(('callbacks', 'vort', 'write_bytes'), report['input_bytes'] - 1))
    batches = jread(lane / 'batches.json')
    rejected_batch = next(batch for batch in batches['batches'] if any(not attempt['qualified'] for attempt in batch['attempts']))
    damaged = dict(evidence.files)
    modified = json.loads(json.dumps(batches))
    selected = modified['batches'][batches['batches'].index(rejected_batch)]
    selected['selected'] = next(i for i, attempt in enumerate(selected['attempts'], 1) if not attempt['qualified'])
    damaged[evidence.canonical(str(lane / 'batches.json'))] = json.dumps(modified).encode()
    fake = Evidence(damaged, evidence.index)
    info = next(info for lane_info in jread(evidence.path('v2/campaigns.json')).values()
                for info in lane_info['attempts'] if info['name'] == 'stability-resident-history-resume-1')
    rejected('rejected SMT window promoted despite unchanged raw ticks',
             lambda: audit_attempt(fake, info['name'], info, {'stability-ab.py': make_scope(fake, 'stability-ab.py')}, set()))
    damaged = dict(evidence.files)
    ledger = jread(evidence.path('v2/campaigns.json'))
    ledger['ordinary-staged']['attempts'][0]['rows'] += 1
    damaged['v2/campaigns.json'] = json.dumps(ledger).encode()
    rejected('completed target ledger mutated', lambda: verify_protection(Evidence(damaged, evidence.index)))
    return {'cases': cases, 'passed': len(cases), 'unexpected_acceptances': 0,
            'semantic_checks_bypass_outer_digest_gate': True}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--negative-tests', action='store_true')
    args = parser.parse_args()
    if hasattr(os, 'sched_setaffinity'):
        os.sched_setaffinity(0, {0})
    verify_package()
    data = load()
    if args.negative_tests:
        print(json.dumps(negative_tests(data), indent=2, sort_keys=True))
    else:
        print(json.dumps(verify(data), indent=2, sort_keys=True))
