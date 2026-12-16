"""Check coordinated fresh Ring144 and read-only control288 records, without execution."""
import importlib.util
import json
import os
from pathlib import Path, PurePosixPath
import sys

PLAN = 'dabd38ccdf9a91a836355346f0fbdc1fcccd0b7269655d304fe97bc85977b4d9'
PUBLIC = 'e3f0517c6de1b884c92ad186d4ff872f277fc2ff5007dbb7c43528cac076a2ad'
INPUT = 'fc8ffe6c2b57ba29fc7221be3bb20fd367c80b019b5f4db3f381a503efa335e4'


class MetadataPath(PurePosixPath):
    """Original report paths are absolute metadata; normalization needs no stat."""
    def resolve(self):
        return MetadataPath(os.path.normpath(str(self)))


def verify_public(manifest, root, data, doc, sha, require, states, images):
    prefix = 'public-pilot/'
    plan = doc(prefix + 'plan.json')
    frozen = doc(prefix + 'native-frozen.json')
    public = doc(prefix + 'public.json')
    require(sha(prefix + 'plan.json') == PLAN == manifest['public_plan_sha256'] and
            sha(prefix + 'public.json') == PUBLIC == manifest['public_receipt_sha256'], 'Fresh public plan/receipt pin')
    require(plan['source_states'] == {r: states[s] for r, s in (('main', 'base'), ('compact', 'compact'), ('ring', 'ring'))}, 'Fresh public full source maps')
    require(plan['timing_authorized'] is False and plan['timing_executed'] is False and
            plan['public'] == dict(conditions=144, cpu=0, durations_eligible=False, iterations=1, rounds=2, warmup=0), 'Fresh public lifecycle/eligibility')
    for name, digest in plan['dependencies'].items():
        require(sha(prefix + name) == digest, 'Public static driver/source binding ' + name)
    require(sha(prefix + 'native-frozen.json') == plan['manifest_sha256'] == public['manifest_sha256'], 'Fresh public fixture manifest')
    for role, original in (('main', 'base'), ('compact', 'compact'), ('ring', 'ring')):
        require(plan['probes'][role]['sha256'] == images[original], 'Fresh public exact image')
    require(public['schema'] == 'vort.zstd-ring-public.v1' and public['complete'] is True and
            public['count'] == public['fresh_ring_count'] == 144 and public['controls_readonly_count'] == 288 and
            public['timing_eligible'] is False and public['plan_sha256'] == PLAN and public['probes'] == plan['probes'] and
            public['source_digests'] == {r: s['digest'] for r, s in plan['source_states'].items()}, 'Fresh public receipt scope')
    config = frozen['config'] | dict(cpu=0, rounds=2, warmup=0)
    require(public['configuration'] == config and len(frozen['tasks']) == 144, 'Fresh public configuration/tasks')
    controls = doc(prefix + 'controls-replay.json')
    selection = doc(prefix + 'archive-selection.json')
    require(sha(prefix + 'archive-selection.json') == '064cd3fae5d80ae34eb20c77781bd27c6ef0eec33928189850df3dd60d73e0b2' and
            selection['timing_executed'] is False and selection['public_durations_eligible'] is False and
            len(selection['pilot_files']) == 214 and len(selection['external_readonly_files']) == 312, 'Public full archive selection')
    for name, item in selection['pilot_files'].items():
        require(sha(prefix + name) == item['sha256'], 'Selected pilot file SHA')
    require(set(manifest['public_selected_external']) == set(selection['external_readonly_files']), 'Selected external membership')
    for original, item in selection['external_readonly_files'].items():
        descriptor = manifest['public_selected_external'][original]
        require(descriptor['sha256'] == item['sha256'] == sha(descriptor['logical']), 'Selected external producer/control SHA')
    require(controls['schema'] == 'vort.zstd-ring-controls-readonly.v1' and controls['complete'] is True and
            controls['native_executed'] is False and controls['durations_eligible'] is False and
            controls['baseline_count'] == controls['compact_count'] == 144 and len(controls['reports']) == 288 and
            public['controls_receipt_sha256'] == sha(prefix + 'controls-replay.json'), 'Read-only controls receipt')
    require(set(manifest['public_controls']) == set(controls['reports']), 'Controls exact original-path map')

    def terminal(stage, strict_identity=True):
        value = doc(prefix + stage + '-terminal.json')
        require(value['returncode'] == 0 and value['waited_terminal'] is True and data(prefix + stage + '.exit') == b'0\n', 'Fresh public real stage terminal')
        require(value['foreign_signals_sent'] == 0 and value['timing_executed'] is False and value['timing_eligible'] is False, 'Public stage execution scope')
        require(value['argv'] == ['/usr/bin/python3', '-B', '/tmp/vort-zstd-ring-cache-pilot-20261217/ring_public.py', stage], 'Original actual public stage argv')
        for suffix in ('stdout', 'stderr'):
            require(value[suffix + '_sha256'] == sha(prefix + stage + '.' + suffix), 'Public stage raw stdio SHA')
        for side in ('before', 'after'):
            require(value['input_' + side + '_sha256'] == sha(prefix + stage + '-input-' + side + '.json'), 'Public stage snapshot SHA')
            snapshot = doc(prefix + stage + '-input-' + side + '.json')
            require(snapshot['source_states'] == plan['source_states'] and snapshot['static_dependencies'] == plan['dependencies'], 'Public snapshot source/driver binding')
            for role, image in snapshot['probes'].items():
                require(image['sha256'] == plan['probes'][role]['sha256'], 'Public snapshot ELF identity')
            for original, identity in snapshot['fixture_reference'].items():
                archived = manifest['immutable_files'][original]
                require(identity['sha256'] == archived['sha256'] and identity['bytes'] == archived['bytes'], 'Public snapshot fixture/reference identity')
            require(snapshot['control_plan_sha256'] == sha(prefix + 'original/compact-plan.json') and
                    snapshot['control_public_sha256'] == sha(prefix + 'original/compact-public.json') and
                    snapshot['ring_release_terminal_sha256'] == sha('ring-experiment/release/terminal.json'), 'Public original control/build bindings')
        if strict_identity:
            require(value['identity_after_verified'] is True and
                    doc(prefix + stage + '-input-before.json') == doc(prefix + stage + '-input-after.json'), 'Public stage unchanged snapshot')
        return value

    for stage in ('controls-replay', 'check', 'public', 'public-replay'):
        value = terminal(stage)
        if stage in ('public', 'public-replay'):
            require(value['plan_sha256'] == PLAN and value['input_before_sha256'] == value['input_after_sha256'] == INPUT, 'Fresh public exact plan/input snapshot')
    terminal('freeze', strict_identity=False)
    fresh_terminal = doc(prefix + 'public-terminal.json')
    require(fresh_terminal['public_receipt_sha256'] == PUBLIC, 'Fresh public waited terminal receipt SHA')
    require(doc(prefix + 'binding.json')['candidate_sha256'] == images['ring'] and
            doc(prefix + 'binding.json')['plan_sha256'] == PLAN and doc(prefix + 'binding.json')['status'] == 'bound', 'Ring binding identity')
    require(doc(prefix + 'binding-before.json') == doc(prefix + 'binding-after.json'), 'Frozen binding identity')
    child = doc(prefix + 'controls-child.json')
    require(child['returncode'] == 0 and child['argv'] == ['/usr/bin/python3', '-B', '/tmp/vort-zstd-compact-cache-pilot-20261216/matrix_confirm.py', 'public', '--replay'], 'Controls pure replay child')

    # Materialize only the four verified helper sources. Importing their pure
    # validators cannot execute children: the parent verifier's audit hook rejects
    # subprocess, exec and signals. No collector main function is invoked.
    helper_root = root.parent / 'public-helpers'
    helper_root.mkdir()
    for name in ('fixtures.py', 'pmu_evidence.py', 'evidence.py', 'matrix.py'):
        (helper_root / name).write_bytes(data(prefix + 'helpers/' + name))
    module_names = ('fixtures', 'pmu_evidence', 'evidence', 'matrix')
    previous = {name: sys.modules.pop(name, None) for name in module_names}
    sys.path.insert(0, str(helper_root))
    try:
        import evidence
        import matrix
        evidence.Path = MetadataPath
        tasks = {matrix.task_id(t): t for t in frozen['tasks']}
        require(len(tasks) == 144, 'Unique fresh task identity')
        expected = {'public/ring/' + name + '.json' for name in tasks}
        require(set(public['reports']) == expected, 'Exactly144 fresh Ring reports')

        def report_check(logical, task, role):
            raw = doc(logical)
            image = plan['probes'][role]
            expected_argv = ['taskset', '-c', '0', *matrix.arguments(image['path'], task | dict(iterations=1), frozen['references'], config)]
            require(raw['returncode'] == 0 and raw['argv'] == expected_argv, 'Public true raw argv/terminal')
            import hashlib
            require(hashlib.sha256(raw['stdout'].encode()).hexdigest() == raw['stdout_sha256'], 'Public raw stdout SHA')
            report = json.loads(raw['stdout'])
            evidence.validate_report(report, task | dict(iterations=1), frozen | dict(config=config, probe_sha256=image['sha256']), verify_files=False)
            require(report['provenance']['executable_sha256'] == image['sha256'], 'Public actual executable SHA')
            return report

        for name, digest in public['reports'].items():
            require(sha(prefix + name) == digest, 'Fresh Ring raw record SHA')
            label = Path(name).stem
            report_check(prefix + name, tasks[label], 'ring')
        counts = dict(main=0, compact=0)
        role_tasks = dict(main=set(), compact=set())
        for original, digest in controls['reports'].items():
            descriptor = manifest['public_controls'][original]
            require(descriptor['sha256'] == digest == sha(descriptor['logical']), 'Original controls raw SHA')
            raw = doc(descriptor['logical'])
            report = json.loads(raw['stdout'])
            executable = report['provenance']['executable_sha256']
            role = 'main' if executable == images['base'] else 'compact'
            require(executable == plan['probes'][role]['sha256'], 'Controls exact 826/305f role')
            label = Path(original).stem
            require(label in tasks and label not in role_tasks[role], 'Unique control task')
            role_tasks[role].add(label)
            report_check(descriptor['logical'], tasks[label], role)
            counts[role] += 1
        require(counts == dict(main=144, compact=144) and role_tasks['main'] == role_tasks['compact'] == set(tasks), 'Exactly288 controls by role')
    finally:
        sys.path.pop(0)
        for name in module_names:
            sys.modules.pop(name, None)
            if previous[name] is not None:
                sys.modules[name] = previous[name]
    return dict(public_records_verified=144, controls_records_verified=288, fresh_ring_records_only=True,
                public_plan_sha256=PLAN, public_receipt_sha256=PUBLIC, public_input_snapshot_sha256=INPUT,
                public_stage_actual_returncodes=dict(controls_replay=0, freeze=0, check=0, public=0, public_replay=0),
                public_durations_eligible=False, public_statistics_computed=False, public_native_reexecution=False)
