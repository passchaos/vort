"""Pure replay of the exact eight-row default-alignment direct Source A/B."""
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
OLD = '442c22c9168ecd8d354f2d68fbc9fd1a334547f1b0b95b4bbba65e1eb30a6f3a'
NEW = '8eeeb3ddd7bc21905b240784df31334ad899831b6a38e221f28690115c1a05e6'
COMPACT = 'a7202419a624ca3981a3bba85aefca37902e4ced1f417ba9ea28c0d6911e2556'
SOURCE_BASE = '7193fe94d6d587cf6091f2d736da702b445c4c7d'
OLD_PATCH = '82bbed0176d3c8bffd7e71482399f7f81d39395f1266a86131bc04acfafc21d7'
NEW_PATCH = '7645b364db6f14cee671ee38a127131d32e97437c67186e2eeee87a0467feca0'
OLD_SOURCE = '673cea5343060de8a84e5475452df6c8f27c884ca8ee2e8317645a9658091826'
NEW_SOURCE = 'bc94a261623870a445fb19e9f42879fe9b8a9e30c81c8974d534d6868ace6b12'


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

def verify_index(evidence):
    require(set(evidence.files) == set(evidence.index['files']), 'Missing or extra raw archive member')
    for name, expected in evidence.index['files'].items():
        data = evidence.files[name]
        require(len(data) == expected['bytes'] and digest(data) == expected['sha256'], 'Raw digest mismatch: ' + name)


def assignments(evidence, path, names, scope):
    tree = ast.parse(evidence.path(path).read_text(), filename=path)
    selected = [node for node in tree.body if isinstance(node, ast.Assign) and
                any(isinstance(target, ast.Name) and target.id in names for target in node.targets)]
    exec(compile(ast.Module(body=selected, type_ignores=[]), path, 'exec'), scope)
    require(set(names) <= set(scope), 'Missing exact producer constants')


class Framework:
    def __init__(self, scope):
        object.__setattr__(self, 'scope', scope)
    def __getattr__(self, name):
        return self.scope[name]
    def __setattr__(self, name, value):
        self.scope[name] = value


def make_scope(evidence):
    scope = {'math': math, 'random': random, 'statistics': statistics, 'Path': Path, 'hashlib': hashlib,
             'os': os, 'json': json, 'quote_from_bytes': quote_from_bytes, 'require': require,
             'sha256': lambda path: digest(path.read_bytes())}
    assignments(evidence, 'helpers/fixtures.py', ['LEVELS', 'SILESIA'], scope)
    functions(evidence, 'helpers/evidence.py', ['bootstrap_log_mean', 'positive_integer', 'validate_manifest'], scope)
    functions(evidence, 'helpers/matrix.py', ['child_total_ns', 'least_delayed_child'], scope)
    assignments(evidence, 'original/resident_matrix.py', ['SCHEDULE', 'RETAINED_FIELDS', 'PROBE_SCHEMA'], scope)
    functions(evidence, 'original/resident_matrix.py',
              ['digest', 'verify_source', 'frozen_fixtures', 'probe_argv', 'validate_probe', 'read_child'], scope)
    assignments(evidence, 'original/framework.py',
                ['ORDERS', 'GROUPS', 'MAX_IO', 'ROUNDS', 'WARMUP', 'RESAMPLES', 'SEED', 'TIMEOUT',
                 'BATCH_ROWS', 'MAX_ATTEMPTS', 'SIBLING_BUSY_MAX'], scope)
    functions(evidence, 'original/framework.py',
              ['schedule', 'select_rows', 'block_input', 'page_pair', 'child_spec', 'check_workspace',
               'paired_samples', 'geomean_ratio', 'statistics_for', 'summarize_row', 'row_path',
               'evaluate_attempt', 'read_attempt', 'collect_batches'], scope)
    framework = Framework(scope)
    binder = {'json': json, 'Path': Path}
    functions(evidence, 'original/sample3.py', ['bind'], binder)
    module = types.ModuleType('matrix')
    module.child_total_ns = scope['child_total_ns']
    module.least_delayed_child = scope['least_delayed_child']
    previous = sys.modules.get('matrix')
    sys.modules['matrix'] = module
    try:
        binder['bind'](framework)
    finally:
        if previous is None:
            del sys.modules['matrix']
        else:
            sys.modules['matrix'] = previous
    return framework


def load():
    index = json.loads((ROOT / 'archive-index.json').read_bytes())
    files = {}
    with tarfile.open(ROOT / 'raw.tar.xz', 'r:xz') as archive:
        for member in archive:
            require(member.isfile() and not PurePosixPath(member.name).is_absolute() and
                    '..' not in PurePosixPath(member.name).parts and member.name not in files, 'Unsafe or duplicate archive member')
            files[member.name] = archive.extractfile(member).read()
    evidence = Evidence(files, index)
    verify_index(evidence)
    return evidence


def identities(evidence):
    root = evidence.path('original')
    old, new = jread(root / 'baseline-build.json'), jread(root / 'candidate-build.json')
    require(old['executable_sha256'] == OLD and new['executable_sha256'] == NEW, 'Measured Source roles changed')
    require(old['source']['revision'] == new['source']['revision'] == SOURCE_BASE, 'Source clean base epoch changed')
    require(old['source_patch_sha256'] == OLD_PATCH and new['source_patch_sha256'] == NEW_PATCH, 'Measured dirty patches confused with root anchor')
    require(old['source']['digest'] == OLD_SOURCE and new['source']['digest'] == NEW_SOURCE, 'Source registry identity changed')
    for source in (old['source'], new['source']):
        require(len(source['sha256']) == 2504 and digest(json.dumps(source['sha256'], sort_keys=True).encode()) == source['digest'], 'Source registry digest differs')
    changed = [name for name, value in old['source']['sha256'].items() if new['source']['sha256'].get(name) != value]
    require(changed == ['src/zstd/source/compressed_block/fused_wrap.zig'], 'More than the declared alignment source variable changed')
    before = (root / 'identities/original-fused_wrap.zig').read_bytes()
    after = evidence.path('source-snapshots/default-align') / changed[0]
    require(digest(before) == old['source']['sha256'][changed[0]] and digest(after.read_bytes()) == new['source']['sha256'][changed[0]], 'Fused wrapper source snapshot differs')
    require(before.count(b' align(32)') == 1 and before.replace(b' align(32)', b'', 1) == after.read_bytes(), 'Sole ten-byte alignment deletion differs')
    require(digest((root / 'identities/source.patch').read_bytes()) == NEW_PATCH and
            digest((root / 'identities/original-measured-source.patch').read_bytes()) == OLD_PATCH, 'Exact source patch bytes differ')
    producer = jread(root / 'producer-identity.json')
    for registry in ('direct_producer_sha256', 'original_producer_sha256'):
        for name, expected in producer[registry].items():
            require(digest((root / name).read_bytes()) == expected, 'Exact producer code changed: ' + name)
    require(digest((root / 'framework.patch').read_bytes()) == producer['framework_patch_sha256'], 'Framework shim patch differs')
    require(digest((root / 'plan.json').read_bytes()) == producer['plan_sha256'], 'Predeclared direct plan changed')
    for name in ('focused-contracts', 'focused-probe-build'):
        require((root / 'identities' / (name + '.exit')).read_text().strip() == '0', 'Focused gate failed')
    require(b'101/101 tests passed' in (root / 'identities/focused-contracts.log').read_bytes(), 'Source101 focused gate differs')
    require(b'11/11 steps succeeded' in (root / 'identities/focused-probe-build.log').read_bytes(), 'Focused probe build differs')
    require(jread(root / 'identities/focused-candidate.json') == new, 'Fresh focused candidate metadata was not used')
    freeze = jread(root / 'identities/freeze.json')
    require(freeze['root_patch_earlier_anchor'] == 'b7e31df877e1fe5e33239e8b93bd3ef1c1ad6ab6', 'Earlier large-root anchor differs')
    require(freeze['original_root_patch_sha256'] == 'ccfc3d4812d77b5a549df0057ce3e07b75e63a1312a478dc90281389542ecf2f', 'Earlier large-root patch identity differs')
    return old, new


def gate_check(plan, result):
    gate = plan['direct_recovery_gate']
    require(gate['primary'] == 'wrapped-full/65536/zstd/osdb/full/19' and
            gate['minimum_candidate_over_aligned'] == 1.02 and gate['ci95_lower_exclusive'] == 1.0 and
            gate['other_row_floor'] == 0.98 and gate['adoption'] is False, 'Direct primary/control thresholds changed')
    fresh = plan['fresh_acceptance_required']
    require(fresh['baseline_sha256'] == 'fb7f6fd34aada80b773736223c5fd9df906da08a640dc2f4cdb50e929e5ebf58' and
            fresh['targets'] == 48 and fresh['controls'] == 168 and fresh['new_root'] is True and
            fresh['direct_results_do_not_replace_acceptance'] is True, 'Fresh product acceptance was conflated with direct screening')
    require(result['adopted'] is False and result['full_root_gate_completed'] is False and
            result['eligible_to_prepare_fresh_acceptance'] is False, 'Failed screen promoted to fresh acceptance/adoption')


def replay(evidence):
    verify_index(evidence)
    old, new = identities(evidence)
    framework = make_scope(evidence)
    root = evidence.path('original')
    plan = jread(root / 'plan.json')
    require(plan['baseline'] == OLD and plan['candidate'] == NEW and plan['observer_cpu'] == 0 and
            plan['selected_cpu'] == 11 and plan['outer_orders'] == list(framework.ORDERS) and
            plan['children_per_role_per_order'] == 3 and plan['rounds'] == 6 and plan['warmup'] == 2, 'Sampling plan changed')
    visited = set()
    original_reader = framework.read_child
    def tracked_child(directory, index, *args):
        path = evidence.canonical(str(directory / f'child{index}.stdout.json'))
        require(path not in visited, 'Child traversed twice')
        visited.add(path)
        return original_reader(directory, index, *args)
    framework.read_child = tracked_child
    aggregate_scope = {'ROOT': root, 'read': jread, 'hashlib': hashlib, 'json': json}
    functions(evidence, 'original/run.py', ['aggregate'], aggregate_scope)
    try:
        result = aggregate_scope['aggregate'](framework, plan)
    finally:
        framework.read_child = original_reader
    require(result == jread(root / 'aggregate.json'), 'Exact direct aggregation differs')
    actual_children = {name for name in evidence.files if name.startswith('original/data/') and name.endswith('.stdout.json')}
    require(visited == actual_children and len(visited) == 384 and len(result['rows']) == 8, 'Raw child/row traversal differs')
    statuses = []
    for lane in plan['lanes']:
        folder = root / 'data' / lane['name']
        epoch = jread(folder / 'manifest.json')
        require(epoch['driver_sha256'] == digest((root / 'framework.py').read_bytes()) and
                epoch['runtime_adapter_sha256'] == digest((root / 'sample3.py').read_bytes()) and
                epoch['source_helper_sha256'] == digest((root / 'wrap_source.py').read_bytes()) and
                epoch['plan_sha256'] == digest((root / 'plan.json').read_bytes()), 'Lane producer binding differs')
        require(epoch['probes']['baseline']['sha256'] == OLD and epoch['probes']['candidate']['sha256'] == NEW, 'Third qualification-only binary entered timing')
        require(epoch['candidate_source_at_measurement'] == new['source'], 'Measured Source registry differs')
        for name, expected in epoch['helper_sha256'].items():
            path = root / name if name == 'resident_matrix.py' else evidence.path('helpers') / name
            require(digest(path.read_bytes()) == expected, 'Lane helper identity differs')
        require(epoch['config']['cpu'] == 11 and epoch['config']['observer_cpu'] == 0 and epoch['config']['sibling_cpu'] == 3, 'Observer/probe CPU isolation differs')
        statuses.extend(a for batch in jread(folder / 'batches.json')['batches'] for a in batch['attempts'])
    require(len(statuses) == 8 and all(s['qualified'] and not s['redo_reasons'] and s['failure'] is None for s in statuses), 'Qualified/rejected window counts differ')
    gate_check(plan, result)
    queue = jread(root / 'queue-state.json')
    require(queue['terminal'] and queue['phase'] == 'complete' and queue['direct_exit'] == 0 and
            queue['signals_sent'] == [] and queue['compact_success_inferred'] is False and
            queue['fresh_acceptance_started'] is False, 'Original queue terminal/scope changed')
    require((root / 'direct.exit').read_text().strip() == (root / 'queue.exit').read_text().strip() == '0', 'Original terminal exit differs')
    require(queue['verified_three_sources_and_bins']['compact-dependency']['executable_sha256'] == COMPACT, 'Third qualification-only identity differs')
    cg = jread(root / 'cg.json')
    for role, expected in [('old-aligned', OLD), ('default-align', NEW)]:
        info = cg['roles'][role]
        require(info['executable_sha256'] == expected, 'Codegen executable role changed')
        for field, expected_hash in info['raw_sha256'].items():
            require(digest((root / 'cg' / (role + '-' + field + '.txt')).read_bytes()) == expected_hash, 'Codegen raw receipt changed')
        for symbol in info['shared_fused_wrap_symbols']:
            require(digest((root / 'cg' / symbol['asm']).read_bytes()) == symbol['asm_sha256'], 'Exact disassembly receipt changed')
    old_symbols, new_symbols = (cg['roles'][r]['shared_fused_wrap_symbols'] for r in ('old-aligned', 'default-align'))
    require(len(old_symbols) == len(new_symbols) == 2 and
            all(a['bytes'] == b['bytes'] and a['instructions'] == b['instructions'] and
                b['address'] == a['address'] - 16 for a, b in zip(old_symbols, new_symbols, strict=True)), 'Static address/size facts changed')
    inventory = jread(root / 'raw-inventory.json')
    require(inventory['raw_child_reports'] == 384 and inventory['completed_rows'] == 8 and
            inventory['qualified_windows'] == 8 and inventory['rejected_windows'] == 0, 'Original raw inventory differs')
    return {'schema': 'vort.zstd.source-default-align-pure-replay.v1', 'complete_replay': True,
            'aggregate': result, 'rows': 8, 'raw_children': len(visited), 'qualified_windows': len(statuses),
            'rejected_windows': 0, 'measured_inner_pairs': sum(len(json.loads(evidence.files[n])['pairs']) for n in visited),
            'warmup_pairs': sum(len(json.loads(evidence.files[n])['warmup_pairs']) for n in visited),
            'old_probe_sha256': OLD, 'new_probe_sha256': NEW, 'qualification_only_compact_sha256': COMPACT,
            'source_base': SOURCE_BASE, 'old_source_digest': OLD_SOURCE, 'new_source_digest': NEW_SOURCE,
            'old_patch_sha256': OLD_PATCH, 'new_patch_sha256': NEW_PATCH,
            'fresh_acceptance_started': False, 'full_root_gate_completed': False, 'adopted': False,
            'source_or_probe_executions': 0, 'causal_codegen_attribution': False,
            'scope': 'Exact original pure functions, all raw outputs/RSS/callback/retained/pidfd schemas; no historical external files'}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--check', type=Path)
    args = parser.parse_args()
    os.sched_setaffinity(0, {0})
    result = replay(load())
    published = ROOT / 'aggregate.json'
    if published.is_file():
        require(result['aggregate'] == json.loads(published.read_bytes()), 'Published direct aggregate differs')
    if args.check:
        require(result == json.loads(args.check.read_bytes()), 'Published pure replay report differs')
    if args.out:
        require(not args.out.exists(), 'Output already exists')
        args.out.write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
        print(json.dumps({'written': str(args.out), 'rows': result['rows'], 'children': result['raw_children'],
                          'eligible': result['aggregate']['eligible_to_prepare_fresh_acceptance']}))
    else:
        print(json.dumps(result, indent=2, sort_keys=True))
