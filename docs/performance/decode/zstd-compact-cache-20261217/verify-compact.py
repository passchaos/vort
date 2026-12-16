"""Recompute preserved Compact windows from selected original function ASTs."""
import ast
from collections import Counter
import hashlib
import json
import math
import os
from pathlib import Path, PosixPath
import random
import statistics


def require(ok, message):
    if not ok:
        raise ValueError(message)


def read(path):
    return json.loads(Path(path).read_bytes())


def sha(path):
    checksum = hashlib.sha256()
    with Path(path).open('rb') as stream:
        for block in iter(lambda: stream.read(1 << 20), b''):
            checksum.update(block)
    return checksum.hexdigest()


class MetadataPath(PosixPath):
    """Resolve original absolute metadata lexically, without filesystem access."""
    def resolve(self, strict=False):
        require(self.is_absolute(), 'Original metadata path must be absolute')
        return type(self)(os.path.normpath(str(self)))


def function(path, name):
    matches = [node for node in ast.parse(Path(path).read_text()).body
               if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name == name]
    require(len(matches) == 1, 'Original function missing/duplicate: ' + name)
    return matches[0]


def install(namespace, path, names):
    nodes = [function(path, name) for name in names]
    tree = ast.Module(body=nodes, type_ignores=[])
    exec(compile(ast.fix_missing_locations(tree), str(path), 'exec'), namespace)


def verify_payload(root, manifest, shared):
    compact, managed, worker = root / 'compact', root / 'managed', root / 'worker/experiment'
    plan, frozen = read(compact / 'plan.json'), read(compact / 'native-frozen.json')
    summary = read(managed / 'execution-summary.json')
    original_map = manifest['originals']

    def original(path):
        require(path in original_map, 'Missing original content descriptor: ' + path)
        digest = original_map[path]['sha256']
        local = root / 'blobs' / digest
        return local if local.is_file() else Path(shared[digest]['path'])

    for path, item in original_map.items():
        content = original(path)
        require(content.stat().st_size == item['bytes'] and sha(content) == item['sha256'],
                'Original content binding mismatch: ' + path)
    dependencies = read(compact / 'dependencies.json')
    for name, digest in dependencies['files'].items():
        require(sha(compact / name) == digest, 'Frozen dependency changed: ' + name)
    for name in ('run_window', 'ci'):
        require(ast.dump(function(compact / 'matrix_confirm.py', name)) ==
                ast.dump(function(compact / 'original/matrix_confirm.py', name)),
                'Original matrix AST differs: ' + name)
    require(plan['scope'] == manifest['scope'] and plan['source_states'] == manifest['sources'],
            'Archived plan/source scope mismatch')
    require(plan['scope']['rows'] == 12 and plan['scope']['targets'] == ['zstd_nci_1048576_19_prepared']
            and len(plan['scope']['controls']) == 11 and plan['scope']['cpus'] == [11, 2, 13, 4, 6]
            and plan['scope']['windows_per_row'] == 2 and plan['scope']['max_sibling'] == 0.01,
            'Original Compact12 sampling scope changed')
    require(len(frozen['fixtures']) == 72 and len(frozen['tasks']) == 144, 'Compact public fixture/task scope')
    source_counts = {}
    for role, state in plan['source_states'].items():
        inventory = {key: value for key, value in state.items() if key != 'digest'}
        require(hashlib.sha256(json.dumps(inventory, sort_keys=True).encode()).hexdigest()
                == state['digest'], 'Source inventory digest mismatch')
        source_counts[role] = len(state['sha256'])
        require(len(state['dependency']['sha256']) == 18, 'Vail scope changed')
        for snapshot in (state, state['dependency']):
            for name, digest in snapshot['sha256'].items():
                require(original_map[snapshot['root'].rstrip('/') + '/' + name]['sha256'] == digest,
                        'Source snapshot lacks content: ' + role + '/' + name)
    require(source_counts == dict(current=3319, combined=3325), 'Source inventory counts changed')
    delta = sorted(name for name in set(plan['source_states']['current']['sha256']) |
                   set(plan['source_states']['combined']['sha256'])
                   if plan['source_states']['current']['sha256'].get(name) !=
                   plan['source_states']['combined']['sha256'].get(name))
    require(delta == sorted(plan['allowed_delta']) and len(delta) == 7, 'Independent Compact seven-file scope')
    for image in plan['probes'].values():
        require(sha(original(image['path'])) == image['sha256'], 'Original ELF pin')
        require(original(image['path']).read_bytes()[:4] == b'\x7fELF', 'Archived probe is not ELF')
    for fixture in frozen['fixtures']:
        for path_key, digest_key, size_key in (
                ('input_path', 'input_sha256', 'input_bytes'),
                ('encoded_input_path', 'encoded_sha256', 'encoded_bytes')):
            require(original_map[fixture[path_key]] == dict(bytes=fixture[size_key], sha256=fixture[digest_key]),
                    'Original fixture content descriptor')
        require(original(fixture['input_path']).read_bytes()[:1] == bytes([fixture['input_first_byte']]),
                'Original fixture first byte')
    fixture_paths = {fixture[key] for fixture in frozen['fixtures'] for key in ('input_path', 'encoded_input_path')}
    require(len(fixture_paths) == 108 and all(original_map[path]['sha256'] in shared for path in fixture_paths),
            'All108 original plain/wire paths must be shared from canonical Medium')
    for reference in frozen['references'].values():
        for path, digest in reference['file_sha256'].items():
            require(sha(original(path)) == digest, 'Original reference content pin')

    def no_live(*args, **kwargs):
        raise RuntimeError('Offline Compact replay forbids live/native call')

    namespace = dict(Path=MetadataPath, hashlib=hashlib, json=json, math=math, random=random,
                     statistics=statistics, require=require, read=read, ROLES=('current', 'combined'),
                     SCOPE=plan['scope'], sha256=lambda path: sha(original(str(path))),
                     write=no_live, ensure_compilers_inactive=no_live, sibling=no_live,
                     environment=no_live, activity=no_live)
    install(namespace, compact / 'helpers/pmu_evidence.py', ['u64', 'validate_pmu'])
    install(namespace, compact / 'helpers/evidence.py',
            ['positive_integer', 'median', 'reference_files', 'validate_report', 'bootstrap_log_mean'])
    install(namespace, compact / 'helpers/matrix.py',
            ['arguments', 'task_id', 'child_total_ns', 'least_delayed_child'])
    install(namespace, compact / 'screen.py', ['configuration', 'verified_child'])
    install(namespace, compact / 'matrix_confirm.py', ['run_window'])
    # Every native branch is disabled by replay=True and blocked by the process audit.
    tasks = {namespace['task_id'](task): task for task in frozen['tasks']}
    public = read(compact / 'public.json')
    require(public['complete'] is True and public['count'] == 144 and public['report_count'] == 288
            and public['fresh_candidate_count'] == 144 and public['timing_eligible'] is False,
            'Original correctness receipt scope changed')
    for path, digest in public['reports'].items():
        require(sha(compact / path) == digest, 'Fresh Compact public receipt changed')
        label = Path(path).stem
        task = tasks[label] | dict(iterations=1)
        namespace['verified_child'](compact / path, plan['probes']['combined']['path'],
                                    plan['probes']['combined']['sha256'], task,
                                    public['configuration'], frozen, True)
    require(len(public['reports']) == len(public['baseline']['reports']) == 144, 'Public report counts')
    for path, digest in public['baseline']['reports'].items():
        receipt = original(path)
        require(sha(receipt) == digest, 'Readonly original public pin changed')
        task = tasks[Path(path).stem] | dict(iterations=1)
        namespace['verified_child'](receipt, plan['probes']['current']['path'],
                                    plan['probes']['current']['sha256'], task,
                                    public['configuration'], frozen, True)
    public_terminal = read(compact / 'public-terminal.json')
    require(public_terminal['returncode'] == 0 and (compact / 'public.exit').read_bytes() == b'0\n',
            'Original candidate correctness actual terminal')
    for suffix in ('stdout', 'stderr'):
        require(public_terminal[suffix + '_sha256'] == sha(compact / ('public.' + suffix)),
                'Original public terminal stdio')
    review = read(compact / 'runner-review.json')
    require(review['complete'] is True and review['actual_returncode'] == 0
            and review['timing_authorized'] is False and review['timing_executed'] is False,
            'Pre-authorization review record changed')
    scope = read(compact / 'scope.json')
    for path, digest in scope['frozen_worker_metadata'].items():
        require(sha(original(path)) == digest, 'Original frozen functionality metadata changed')
    static = read(managed / 'static-check.json')
    require(static['actual_returncode'] == 0 and static['complete'] is True
            and all(static['checks'].values()) and static['foreign_signals_sent'] == 0
            and static['owned_processes'] == [] and static['native_executed'] is False
            and static['timing_executed'] is False, 'Original managed static check receipt')

    for folder in ('baseline-final-v2', 'skylake-final'):
        base = worker / folder
        discovery, terminal = read(base / 'discovery.json'), read(base / 'terminal.json')
        require(discovery['exit_code'] == terminal['exit_code'] == 0 and discovery['count'] == 22
                and len(discovery['names']) == 22 and len(discovery['expected_contract_names']) == 8,
                'Original functionality gate/discovery scope')
        for name in discovery['expected_contract_names']:
            require(sum(value.endswith(name) for value in discovery['names']) == 1, 'Original contract name')
        require(sha(base / 'test.elf') == discovery['test_elf']['sha256'], 'Functionality ELF pin')
        require((base / 'source-before.json').read_bytes() == (base / 'source-after.json').read_bytes(),
                'Original functionality source equality')
        require(terminal['source_equal'] is True and terminal['dependency_files'] == 18, 'Gate source/Vail')
        for suffix in ('stdout', 'stderr'):
            require(sha(base / suffix) == terminal[suffix + '_sha256'], 'Functionality raw terminal')
            require(sha(base / ('discovery.' + suffix)) == discovery[suffix + '_sha256'], 'Discovery raw pin')
    seal = read(worker / 'seal.json')
    require(seal['release_builds'] == 1 and seal['build_exit_code'] == 0 and seal['full_gate_executed'] is False
            and seal['adopted'] is False, 'Original worker lifecycle')
    release = read(worker / 'release/terminal.json')
    require(release['exit_code'] == 0 and release['source_equal'] is True
            and release['immutable_inputs_equal'] is True, 'Original single ReleaseFast terminal')
    for suffix in ('stdout', 'stderr'):
        require(sha(worker / ('release/' + suffix)) == release[suffix + '_sha256'], 'Release raw stdio')

    complete = []
    windows = sorted((compact / 'timing').rglob('window.json'))
    require(len(windows) == 10, 'Complete Compact window count')
    for path in windows:
        relative = str(path.parent.relative_to(compact / 'timing'))
        label, pass_index, epoch, cpu = relative.split('/')
        require(pass_index == epoch == '0', 'Preserved window is not original first pass')
        value, draw = namespace['run_window'](path.parent, plan, frozen, tasks[label], int(cpu), int(pass_index), replay=True)
        require(len(draw['pairs']) == 6, 'Replayed selected pair count')
        complete.append(dict(window=relative, raw_count=6, ratio=value['ratio'], busy=value['busy'], qualifies=value['qualifies']))
    require(complete == summary['complete_windows'], 'Recomputed full windows differ from original execution summary')
    raws = [path for path in (compact / 'timing').rglob('*.json') if path.name != 'window.json']
    require(len(raws) == 65, 'Native raw receipt count')
    partial = sorted({path.parent for path in raws if not (path.parent / 'window.json').exists()})
    require(len(partial) == 1, 'Partial window count')
    path, = partial
    label, pass_index, epoch, cpu = str(path.relative_to(compact / 'timing')).split('/')
    require(label == 'zstd_nci_1048576_19_cold' and pass_index == epoch == '0' and cpu == '11',
            'Original partial-window identity changed')
    names = sorted(file.name for file in path.iterdir())
    require(names == ['combined-0.json', 'combined-1.json', 'current-0.json', 'current-1.json', 'current-2.json'],
            'Original five raw partial receipts changed')
    for file in path.iterdir():
        role = file.name.split('-')[0]
        image = plan['probes'][role]
        namespace['verified_child'](file, image['path'], image['sha256'], tasks[label],
                                    namespace['configuration'](frozen, int(cpu)), frozen, True)
    observed_raw = {'timing/' + str(file.relative_to(compact / 'timing')): sha(file)
                    for file in (compact / 'timing').rglob('*.json')}
    require(observed_raw == summary['raw_receipts'], 'All original raw/window hashes changed')
    require(not any(label in str(file) for file in raws for label in plan['scope']['targets']), 'Target was started')
    require(sum(value['qualifies'] for value in complete) == 4, 'First-pass qualifying window count')
    require(not (compact / 'timing/result.json').exists() and not (compact / 'result.json').exists(),
            'Interrupted pilot gained an official result')
    run, = (managed / 'runs').iterdir()
    pins = read(run / 'immutable-pins.json')
    require(len(pins) == 212, 'Immutable pin count')
    for path, digest in pins.items():
        require(sha(original(path)) == digest, 'Original immutable pin changed: ' + path)
    result = read(run / 'controller-result.json')
    require(set(result['immutable_unchanged']) == set(pins) and all(result['immutable_unchanged'].values()),
            'Original immutable before/after assertions')
    require((run / 'source-before.json').read_bytes() == (run / 'source-after.json').read_bytes(), 'Source equality')
    before = read(run / 'source-before.json')
    require(before['source_states'] == plan['source_states'], 'Managed source inventories differ from original plan')
    for path, digest in before['fixture_reference_sha256'].items():
        require(sha(original(path)) == digest, 'Managed fixture/reference pin changed')
    snapshots = sorted((run / 'snapshots').glob('*.json'))
    require([file.name for file in snapshots] == [f'{index:06d}.json' for index in range(1, 174)], 'Guard numbering')
    guards = [read(file) for file in snapshots]
    require(Counter(guard['label'] for guard in guards) == Counter({'child-before': 65, 'child-after': 65,
            'original-matrix-ps-guard': 22, 'window-before': 11, 'window-after': 10}), 'Guard checkpoint counts')
    for guard in guards:
        require(guard['owned_processes'] == [] and guard['owned_mode'] == 'none' and guard['signals_sent'] == 0,
                'Owned process/signal guard record changed')
    final = guards[-1]
    require(final['native_attempts'] == 65 and final['last_verified_native'] == 64 and final['foreign']
            and final['original_ps_error'] and final['label'] == 'child-after', 'Original native-overlap boundary')
    events = [json.loads(line) for line in (run / 'events.jsonl').read_text().splitlines()]
    require([event['event'] for event in events] == ['foreign-preflight', 'native-overlap-abort'], 'Original managed events')
    for event in events:
        require(event.get('signals_sent', event.get('foreign_signals_sent')) == 0
                and event['owned_mode'] == 'none', 'Original event signal invariant')
    terminal = read(compact / 'timing-terminal.json')
    require(terminal == read(run / 'supervisor-terminal.json') and terminal['returncode'] == 1
            and terminal['argv'] == terminal['actual_os_argv'] and terminal['waited_terminal'] is True
            and terminal['owned_processes'] == [] and terminal['external_signals_sent'] == 0
            and terminal['received_signals'] == [] and terminal['native_restarted'] is False
            and terminal['result_sha256'] is None and terminal['recovery_ok'] is True
            and terminal['restoration_required'] is False and terminal['mode'] == 'no-owned', 'Original actual terminal')
    require((compact / 'timing.exit').read_bytes() == (run / 'controller.exit').read_bytes() == b'1\n',
            'Original actual exit markers')
    for suffix in ('stdout', 'stderr'):
        require((compact / ('timing.' + suffix)).read_bytes() == (run / ('controller.' + suffix)).read_bytes(),
                'Original duplicate raw stdio differs')
        require(sha(compact / ('timing.' + suffix)) == terminal[suffix + '_sha256'], 'Timing terminal raw hash')
    for item in (summary, result, read(run / 'supplement.json'), read(run / 'supervisor-recovery.json')):
        require(item.get('external_signals_sent', item.get('any_process_signals_sent', 0)) == 0,
                'Original zero signals contract')
        require(item.get('owned_processes', []) == [], 'Original no-owned contract')
    require(summary['actual_returncode'] == 1 and summary['complete'] is False
            and summary['target_started'] is False and summary['target_gm'] is None and summary['target_ci95'] is None
            and summary['two_window_complete_rows'] == 0 and summary['performance_claim_eligible'] is False
            and summary['original_result_exists'] is False and summary['native_restarted'] is False
            and summary['last_verified_native'] == 64 and summary['native_attempts'] == 65,
            'Original interrupted/non-adoption state')
    return dict(schema='vort.compact-cache-offline-verification.v1', verified=True, offline_only=True,
                actual_original_timing_returncode=1, raw_receipts=65, complete_windows_recomputed=10,
                complete_window_files=70, partial_windows=1, partial_raw_receipts_validated=5,
                qualifying_first_pass_windows=4, selected_two_window_rows=0, target_started=False,
                target_gm=None, target_ci95=None, official_result_present=False, adopted=False,
                performance_pass=False, guard_snapshots=173, immutable_pins_verified=212,
                native_attempts=65, last_verified_native=64, external_signals_sent=0, owned_processes=[],
                codec_processes_launched=0, source_files=source_counts, vail_files=18,
                compact_fixture_records=72, shared_original_fixture_paths_verified=108,
                public_fresh_candidate=144, public_readonly_original=144,
                original_function_ast_equal=True, original_run_window_replay=True,
                full_gate_executed=False, original_sources_read_live=False, recomputed_windows=complete)
