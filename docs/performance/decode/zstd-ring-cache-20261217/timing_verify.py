"""Replay only the retained interrupted Ring12 windows and source bindings."""
import ast
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
import tarfile
import io

ARCHIVE = 'd7712a34eb7dda410e54272fc3e6be565dadf76011f71da13e45a7df068a4b96'
PLAN = 'd0837c20f0d614087bd0ce61fe913207b7b1166ab4a52b6309f1eb4e3163d922'
RUN = 'runs/20261216T173207.226379Z-1928469'
SUMMARY = '2b480836a6e508aa1dff7c98d6040e21ed28739e426bbd094932cba66c797143'
REPLAY = '6c8f6e1df48d878896406f5978e93149c03285492ce8b3709d7f6111c4815304'


def verify_timing(manifest, root, data, doc, sha, require, states, images, metadata_path):
    prefix = 'timing/'
    archive_index = doc('timing-origin/archive-manifest.json')
    require(sha('timing-origin/managed-raw.tar.gz') == ARCHIVE and len(archive_index['files']) == 2307 and
            archive_index['total_files'] == 2307 and len(manifest['timing_files']) == 2308 and manifest['timing_run'] == RUN, 'Managed archive identity/count')
    observed, aliases = {}, {}
    with tarfile.open(fileobj=io.BytesIO(data('timing-origin/managed-raw.tar.gz')), mode='r:gz') as bundle:
        for member in bundle:
            require((member.isfile() or member.islnk()) and not member.issparse() and not member.name.startswith('/') and
                    all(p not in ('', '.', '..') for p in member.name.split('/')) and member.name not in observed, 'Managed archive safe member')
            if member.islnk():
                require(member.linkname in observed, 'Confined backward hardlink target')
                aliases[member.name] = member.linkname
            raw = bundle.extractfile(member).read()
            observed[member.name] = dict(bytes=len(raw), sha256=hashlib.sha256(raw).hexdigest())
    require(aliases == manifest['timing_aliases'] and len(aliases) == 370 and
            all(observed[a] == observed[b] for a, b in aliases.items()), 'Exact370 sealed hardlink aliases')
    require(observed == manifest['timing_files'] and set(observed) == set(archive_index['files']) | {'archive-manifest.json'}, 'Exact managed archive payload map')
    for name, descriptor in observed.items():
        require(sha(prefix + name) == descriptor['sha256'], 'Managed indexed member SHA')
        if name != 'archive-manifest.json':
            require(descriptor == archive_index['files'][name], 'Managed internal index binding')
    plan, frozen = doc(prefix + 'plan.json'), doc(prefix + 'native-frozen.json')
    require(sha(prefix + 'plan.json') == PLAN and plan['source_states'] ==
            {r: states[s] for r, s in (('main', 'base'), ('compact', 'compact'), ('ring', 'ring'))}, 'Timing exact source maps')
    require(plan['public_sha256'] == sha('public-pilot/public.json') and plan['public_plan_sha256'] == sha('public-pilot/plan.json') and
            sha(prefix + 'input/public.json') == sha('public-pilot/public.json') and
            sha(prefix + 'input/public-plan.json') == sha('public-pilot/plan.json'), 'Timing fresh144 binding')
    for role, base in (('main', 'base'), ('compact', 'compact'), ('ring', 'ring')):
        require(plan['probes'][role]['sha256'] == images[base], 'Timing exact images')
    require(len(plan['scope']['cases']) == 12 and plan['scope']['roles'] == ['main', 'compact', 'ring'] and
            plan['scope']['children_per_window'] == 9 and plan['scope']['direct_adoption'] is False and
            plan['scope']['leadership_claim'] is False, 'Ring12 scope')
    for name, digest in plan['scripts'].items():
        require(sha(prefix + name) == digest, 'Timing original script pin')
    source = doc(prefix + RUN + '/source-before.json')
    require(source == doc(prefix + RUN + '/source-after.json') == doc(prefix + 'post/source-before.json') ==
            doc(prefix + 'post/source-after.json') and source['source_states'] == plan['source_states'], 'Timing source before/after')
    require(source['public_sha256'] == sha('public-pilot/public.json') and source['public_plan_sha256'] == sha('public-pilot/plan.json'), 'Timing public source snapshot')
    for original, descriptor in source['fixture_reference'].items():
        preserved = manifest['immutable_files'][original]
        require(descriptor['sha256'] == preserved['sha256'] and descriptor['bytes'] == preserved['bytes'], 'Timing fixture/reference snapshot')
    pins = doc(prefix + RUN + '/immutable-pins.json')
    require(len(pins) == 532 and set(pins) == set(manifest['timing_pins']), 'All532 immutable pin paths')
    for original, digest in pins.items():
        descriptor = manifest['timing_pins'][original]
        require(descriptor['sha256'] == digest == sha(descriptor['logical']), 'All532 pin content identities')
    terminal = doc(prefix + RUN + '/supervisor-terminal.json')
    controller = doc(prefix + RUN + '/controller-result.json')
    require(terminal['returncode'] == controller['returncode'] == 1 and terminal['waited_terminal'] is True and
            terminal['actual_os_argv'] == terminal['argv'] and data(prefix + RUN + '/controller.exit') == b'1\n' and
            data(prefix + 'timing.exit') == b'1\n' and doc(prefix + 'timing-terminal.json') == terminal, 'True interrupted timing terminal')
    require(controller['native_attempts'] == 334 and controller['last_verified_native'] == 333 and
            controller['source_before_after_equal'] is True and len(controller['immutable_unchanged']) == 532 and
            all(controller['immutable_unchanged'].values()) and controller['cleanup_ok'] is True, 'Timing controller334/333/source/pins')
    require(terminal['mode'] == controller['mode'] == 'no-owned' and terminal['owned_processes'] == controller['owned_processes'] == [] and
            terminal['external_signals_sent'] == controller['external_signals_sent'] == 0 and terminal['native_restarted'] is False and
            controller['native_restarted'] is False and terminal['recovery_ok'] is True and terminal['result_sha256'] is None, 'No borrowed tree/signals/restart/result')
    require(terminal['plan_sha256'] == PLAN and terminal['public_sha256'] == sha('public-pilot/public.json') and
            terminal['manager_sha256'] == sha(prefix + 'post/dependencies/managed_sampling.py') and
            terminal['wrapper_sha256'] == sha(prefix + 'managed_ring.py'), 'Exact external manager/wrapper bindings')
    for suffix in ('stdout', 'stderr'):
        require(terminal[suffix + '_sha256'] == sha(prefix + RUN + '/controller.' + suffix) == sha(prefix + 'timing.' + suffix), 'Timing actual stdout/stderr')
    require(not any(name in manifest['timing_files'] for name in ('result.json', 'timing/result.json')), 'No full result artifact')
    summary = doc(prefix + 'post/summary.json')
    require(sha(prefix + 'post/summary.json') == SUMMARY and summary['actual_returncode'] == 1 and summary['complete'] is False and
            summary['native_attempts'] == 334 and summary['last_verified_native'] == 333 and summary['complete_windows'] == 37 and
            summary['qualified_windows'] == 7 and summary['replayed_children'] == 334 and summary['replayed_complete_window_children'] == 333 and
            summary['performance_pass'] is None and summary['production_adoption'] is False and summary['leadership_claim'] is False, 'Readonly interrupted summary')
    require(summary['missing_aggregate_rows'] == plan['scope']['cases'] and
            all(summary[r]['target_gm'] is None and summary[r]['target_ci95'] is None and summary[r]['gate_evaluable'] is False
                for r in ('primary', 'structural')), 'All12 incomplete aggregates/noGM/noCI')
    replay = doc(prefix + 'post/replay-terminal.json')
    require(sha(prefix + 'post/replay-terminal.json') == REPLAY and replay['returncode'] == 0 and replay['waited_terminal'] is True and
            replay['native_execution'] is False and replay['native_restarted'] is False and replay['summary_sha256'] == SUMMARY and
            data(prefix + 'post/replay.exit') == b'0\n', 'Once-only readonly replay terminal')
    for suffix in ('stdout', 'stderr'):
        require(replay[suffix + '_sha256'] == sha(prefix + 'post/replay.' + suffix), 'Readonly replay stdio SHA')

    events = [json.loads(row) for row in data(prefix + RUN + '/events.jsonl').decode().splitlines()]
    overlap = [event for event in events if event['event'] == 'native-overlap-abort']
    require(len(overlap) == 1 and overlap[0] == summary['overlap_event'] and overlap[0]['native_attempts'] == 334 and
            overlap[0]['last_verified_native'] == 333 and any(f['pid'] == 1936161 and f['starttime'] == 323369140 for f in overlap[0]['foreign']), 'Exact foreign overlap abort identity')
    snapshots = [name for name in manifest['timing_files'] if name.startswith(RUN + '/snapshots/')]
    require(len(snapshots) == 1487, 'All1487 guards retained')
    overlapping_after = []
    for name in snapshots:
        value = doc(prefix + name)
        require(value.get('signals_sent', 0) == 0 and value.get('owned_processes', []) == [], 'Guard no foreign signals/owned tree')
        if value.get('label') in ('child-before', 'child-after'):
            if any(f.get('pid') == 1936161 and f.get('starttime') == 323369140 for f in value['foreign']):
                overlapping_after.append(value)
            else:
                require(not value['foreign'], 'Unexpected executed-child foreign guard')
    require(len(overlapping_after) == 1 and overlapping_after[0]['label'] == 'child-after' and
            overlapping_after[0]['native_attempts'] == 334 and overlapping_after[0]['last_verified_native'] == 333, 'Only partial child has failed after guard')

    # Reuse the exact original window function AST and original pure child schema.
    # All non-replay primitives are replaced with refusals; no native path runs.
    materialized = root.parent / 'managed-replay'
    materialized.mkdir()
    for name in manifest['timing_files']:
        path = materialized / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data(prefix + name))
    module_names = ('fixtures', 'pmu_evidence', 'evidence', 'matrix')
    previous = {name: sys.modules.pop(name, None) for name in module_names}
    sys.path.insert(0, str(materialized / 'helpers'))
    try:
        import evidence
        import matrix
        evidence.Path = metadata_path
        def refuse(*args, **kwargs):
            raise RuntimeError('Offline Ring timing verifier refuses a non-replay primitive')
        def file_sha(path):
            return hashlib.sha256(Path(path).read_bytes()).hexdigest()
        namespace = dict(ROOT=materialized, Path=Path, ROLES=tuple(plan['scope']['roles']), SCOPE=plan['scope'],
                         CONTRASTS={'ring/main': ('ring', 'main'), 'ring/compact': ('ring', 'compact')},
                         least_delayed_child=matrix.least_delayed_child, child_total_ns=matrix.child_total_ns,
                         arguments=matrix.arguments, task_id=matrix.task_id, validate_report=evidence.validate_report,
                         hashlib=hashlib, json=json, read=lambda p: json.loads(Path(p).read_bytes()), sha_file=file_sha,
                         activity=refuse, environment=refuse, sibling=refuse, ensure_compilers_inactive=refuse, write=refuse)
        def load_functions(name, wanted):
            tree = ast.parse(data(prefix + name).decode())
            selected = [node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name in wanted]
            require({n.name for n in selected} == set(wanted), 'Original function AST membership')
            exec(compile(ast.Module(body=selected, type_ignores=[]), name, 'exec'), namespace)
            return selected
        load_functions('scope.py', ['rotations'])
        load_functions('screen.py', ['configuration', 'verified_child'])
        window_ast = load_functions('sampling.py', ['window'])[0]
        original = next(n for n in ast.parse(data(prefix + 'original/sampling.py').decode()).body
                        if isinstance(n, ast.FunctionDef) and n.name == 'window')
        require(ast.dump(window_ast, include_attributes=False) == ast.dump(original, include_attributes=False), 'Original window AST unchanged')
        tasks = {matrix.task_id(t): t for t in frozen['tasks']}
        replayed, complete, qualified = set(), [], []
        for capture in sorted((materialized / 'timing').rglob('window.json')):
            path = capture.parent
            case, pass_text, epoch, cpu_text = path.relative_to(materialized / 'timing').parts
            value, _ = namespace['window'](path, plan, frozen, tasks[case], int(cpu_text), int(pass_text), True)
            complete.append(path)
            if value['qualifies']:
                qualified.append(path)
            for role in plan['scope']['roles']:
                for draw in range(3):
                    replayed.add(path / f'{role}-{draw}.json')
            for file in path.iterdir():
                twin = materialized / 'sealed-windows' / file.relative_to(materialized / 'timing')
                require(file_sha(file) == file_sha(twin), 'Sealed complete-window byte identity')
        raw = {p for p in (materialized / 'timing').rglob('*.json') if p.name != 'window.json'}
        partial = sorted(raw - replayed)
        require(len(complete) == 37 and len(qualified) == 7 and len(replayed) == 333 and len(raw) == 334 and len(partial) == 1, 'Replay37/7/333/334/partial1')
        partial_name = str(partial[0].relative_to(materialized))
        require(summary['partial_window_children'] == summary['potentially_overlapped_children'] == [partial_name] and
                partial_name == 'timing/zstd_reymont_1048576_19_prepared/0/0/2/main-0.json', 'Exact incomplete/overlapped child')
        case, pass_text, epoch, cpu_text = partial[0].parent.relative_to(materialized / 'timing').parts
        role = partial[0].stem.rsplit('-', 1)[0]
        image = plan['probes'][role]
        namespace['verified_child'](partial[0], image['path'], image['sha256'], tasks[case],
                                    namespace['configuration'](frozen, int(cpu_text)), frozen, True)
        require(summary['raw_sha256'] == {str(p.relative_to(materialized)): file_sha(p) for p in sorted(raw)}, 'All334 exact raw child hashes')
        for path in raw:
            child = json.loads(path.read_bytes())
            require(hashlib.sha256(child['stderr'].encode()).hexdigest() == child['stderr_sha256'], 'Native raw stderr SHA')
    finally:
        sys.path.pop(0)
        for name in module_names:
            sys.modules.pop(name, None)
            if previous[name] is not None:
                sys.modules[name] = previous[name]
    return dict(timing_actual_returncode=1, timing_complete_windows=37, timing_qualified_first_pass_windows=7,
                timing_native_attempts=334, timing_after_guard_verified=333, timing_partial_windows=1,
                timing_partial_child=partial_name, timing_guard_snapshots=1487, timing_immutable_pins=532,
                timing_full_result_present=False, timing_target_gm=None, timing_target_ci95=None,
                timing_performance_pass=None, timing_native_reexecution=False, timing_restarted=False,
                timing_external_signals_sent=0, timing_foreign_abort_identity=dict(pid=1936161, starttime=323369140),
                timing_original_window_ast_equal=True, timing_readonly_replay_returncode=0)
