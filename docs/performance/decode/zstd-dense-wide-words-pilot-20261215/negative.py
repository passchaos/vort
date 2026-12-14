"""Focused archived mutation checks; no sampling or source/probe execution."""
import copy
import json

from checks import BASELINE_PROBE, Raw, TARGETS, VARIANT, helpers, integrity, key_mapping, plan_check, require, select_window, tick_check, window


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

    prefix = 'pilot/' + VARIANT + '/'
    plan = raw.json('pilot/plan.json'); screen = raw.json(prefix + 'screen.json')
    label = screen[TARGETS[0]]['attempts'][0]
    child = prefix + label + '/pair0-base-0.json'
    changed = dict(raw.files); changed[child] += b' '
    rejected('raw digest drift', lambda: integrity(Raw(changed, raw.index)), 'Raw digest drift')
    changed = dict(raw.files); del changed[child]
    rejected('missing child', lambda: integrity(Raw(changed, raw.index)), 'Missing or extra raw member')
    summary = raw.json(prefix + label + '/summary.json')
    for name, mutate in (
        ('raw tick changed', lambda s: s['sibling_ticks_after'].__setitem__(3 if s['sibling_busy'] == 1 else 0,
                                         s['sibling_ticks_after'][3 if s['sibling_busy'] == 1 else 0] + 1)),
        ('scalar qualification forged', lambda s: s.__setitem__('sibling_busy', 0 if s['sibling_busy'] else 1)),
        ('eighth tick dropped', lambda s: s['sibling_ticks_after'].pop())):
        modified = copy.deepcopy(summary); mutate(modified)
        rejected(name, lambda s=modified: tick_check(s))
    mutations = [('targets changed', lambda p: p['targets'].reverse()),
                 ('outer count changed', lambda p: p.__setitem__('outer_pairs', 7)),
                 ('child count changed', lambda p: p.__setitem__('children_per_side', 2)),
                 ('CPU retry order changed', lambda p: p['cpu_choices'].reverse()),
                 ('SMT limit changed', lambda p: p.__setitem__('smt_sibling_limit', .02)),
                 ('target gate relaxed', lambda p: p['pilot_advance'].__setitem__('sao_two_rows_min', 1.03)),
                 ('target conditional CI gate relaxed', lambda p: p['pilot_advance'].__setitem__('target_paired_CI_excludes_parity', False)),
                 ('target bootstrap changed', lambda p: p['target_bootstrap'].__setitem__('resamples', 100)),
                 ('full144 gate relaxed', lambda p: p['full_acceptance'].__setitem__('required_zstd_rows', 8))]
    for name, mutate in mutations:
        modified = copy.deepcopy(plan); mutate(modified)
        rejected(name, lambda p=modified: plan_check(p))
    summaries = {n: raw.json(prefix + n + '/summary.json') for row in screen.values() for n in row['attempts']}
    rejected_windows = [(workload, n) for workload, row in screen.items() for n in row['attempts']
                        if summaries[n]['sibling_busy'] > plan['smt_sibling_limit']]
    if rejected_windows:
        workload, rejected_label = rejected_windows[0]
        modified = copy.deepcopy(screen); modified[workload]['qualified'] = rejected_label
        rejected('SMT-rejected window promoted', lambda: select_window(modified, workload, summaries, plan))
    modified = copy.deepcopy(screen); modified[TARGETS[0]]['attempts'] = list(reversed(plan['cpu_choices']))
    rejected('retry order changed', lambda: select_window(modified, TARGETS[0], summaries, plan), 'Retry order changed')
    evidence, matrix = helpers()
    frozen = raw.json(prefix + 'native-frozen.json'); candidate = raw.json(prefix + 'candidate.json')
    mapping = key_mapping(raw, VARIANT)
    task = next(t for t in frozen['tasks'] if matrix.task_id(t) == mapping[TARGETS[0]])
    report = raw.json(child)['probe']

    def altered_report(path, value):
        item = copy.deepcopy(report); destination = item
        for key in path[:-1]:
            destination = destination[key]
        destination[path[-1]] = value
        evidence.validate_report(item, task, frozen | {'config': frozen['config'] | {'cpu': summary['cpu']}}, verify_files=False)

    for name, path, value in (
        ('full output disabled', ('validation', 'full_output_per_batch'), False),
        ('guards disabled', ('validation', 'guards_per_batch'), False),
        ('observer moved into benchmark', ('provenance', 'cpu_affinity'), '0'),
        ('wrong executable identity', ('provenance', 'executable_sha256'), '0' * 64),
        ('wrong fixture identity', ('encoded_sha256',), '0' * 64),
        ('wrong reference identity', ('reference_version',), 'mutated-reference')):
        rejected(name, lambda p=path, v=value: altered_report(p, v))
    for mutation in ('winner', 'bootstrap'):
        changed = dict(raw.files); modified = copy.deepcopy(summary)
        if mutation == 'winner':
            choice = modified['paired'][0]['child_times']['base']
            choice['selected'] = (choice['selected'] + 1) % plan['children_per_side']
        else:
            modified['bootstrap']['ci95'][0] += .01
        changed[prefix + label + '/summary.json'] = json.dumps(modified).encode()
        rejected('changed ' + mutation, lambda f=changed: window(Raw(f, raw.index), VARIANT, label,
                 frozen, candidate, task, plan, (evidence, matrix)),
                 'Window summary / least-delayed selection / bootstrap changed')
    from proofs import codegen_check, word_check, assets_check, source_audits
    cg = raw.json('validation/codegen.json')
    changed = dict(raw.files); altered = copy.deepcopy(cg); altered['baseline']['probe_sha256'] = '0' * 64
    for name in ('validation/codegen.json', prefix + 'codegen.json'):
        changed[name] = json.dumps(altered).encode()
    rejected('independent baseline CG identity changed', lambda: codegen_check(Raw(changed, raw.index), candidate,
             raw.json('meta/identities.json')))
    audit_name = 'validation/word-cg-audit.json'; audit = raw.json(audit_name)
    mutations = [('kernel IR identity changed', lambda a: a['kernels'][0].__setitem__('ir_sha256', '0' * 64)),
                 ('kernel source identity changed', lambda a: a['kernels'][0].__setitem__('source_sha256', '0' * 64)),
                 ('metadata identity changed', lambda a: a['kernels'][0].__setitem__('metadata_sha256', '0' * 64))]
    nonempty = next((i for i, k in enumerate(audit['kernels']) if k['typed_loads_by_source_word']), None)
    if nonempty is not None:
        mutations.append(('actual typed load omitted', lambda a: a['kernels'][nonempty]['typed_loads_by_source_word'].pop()))
    for name, mutate in mutations:
        changed = dict(raw.files); modified = copy.deepcopy(audit); mutate(modified)
        changed[audit_name] = json.dumps(modified).encode()
        rejected(name, lambda f=changed: word_check(Raw(f, raw.index)))
    freeze = raw.json('source/freeze.json'); path = freeze['bounded_test_prefix_assets'][0]
    changed = dict(raw.files); provenance_name = 'source/snapshots/' + path.removesuffix('.prefix') + '.provenance.json'
    provenance = raw.json(provenance_name); provenance['meaning'] = 'complete frame'
    changed[provenance_name] = json.dumps(provenance).encode()
    rejected('first-block source asset promoted to complete wire', lambda: assets_check(Raw(changed, raw.index), freeze, candidate['source']))
    from binary_patch import MAX_ASSET_BYTES, binary_check, literal, sections
    section = sections(raw.read('source/source.patch'))[path]
    lines = section.splitlines(keepends=True); start = lines.index('GIT binary patch\n') + 2
    lines[start] = lines[start][0] + '/' + lines[start][2:]
    rejected('Git base85 literal digit changed', lambda: binary_check(''.join(lines),
             raw.read('source/preimages/' + path), raw.read('source/snapshots/' + path)))
    rejected('Git literal memory bound changed', lambda: literal(MAX_ASSET_BYTES + 1, []))
    changed = dict(raw.files); audit = raw.json('source/implementation/static-audit.json')
    name = next(iter(audit['function_identities'])); audit['function_identities'][name]['after_sha256'] = '0' * 64
    changed['source/implementation/static-audit.json'] = json.dumps(audit).encode()
    rejected('exact source function identity changed', lambda: source_audits(Raw(changed, raw.index)))
    from checks import sha
    from replay import verify
    for name, mutate in [('conditional target bootstrap changed', lambda a: a['target_bootstrap']['ci95'].__setitem__(1, a['target_bootstrap']['ci95'][1] + .01)),
                         ('conditional target gate forged', lambda a: a.__setitem__('target_paired_ci_excludes_parity', not a['target_paired_ci_excludes_parity']))]:
        changed = dict(raw.files); index = copy.deepcopy(raw.index); aggregate_name = prefix + 'aggregate.json'
        aggregate = raw.json(aggregate_name); mutate(aggregate); changed[aggregate_name] = json.dumps(aggregate).encode()
        index['files'][aggregate_name] = {'bytes': len(changed[aggregate_name]), 'sha256': sha(changed[aggregate_name])}
        rejected(name, lambda f=changed, i=index: verify(Raw(f, i)), 'Independent eight-row aggregate/gate differs')
    return {'passed': len(cases), 'unexpected_acceptances': 0, 'cases': cases,
            'rejected_window_promotion_available': bool(rejected_windows),
            'semantic_checks_bypass_outer_digest_gate': True, 'source_or_probe_executions': 0}
