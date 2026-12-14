"""Mutate partial-window qualification, frozen gates, raw ticks and guard source evidence."""
import copy
import json

from checks import Raw, TARGETS, integrity, plan_check, require, select_window, tick_check
from replay import row_gate
from proofs import verify_source


def negative_tests(raw):
    cases = []
    def rejected(name, action):
        try:action()
        except (ValueError, KeyError, FileNotFoundError) as error:cases.append({'name': name, 'rejected': True, 'reason': str(error)})
        else:raise ValueError('Partial guard mutation accepted: ' + name)
    prefix = 'pilot/generic-retain/'; screen = raw.json(prefix + 'screen.json'); plan = raw.json('pilot/plan.json')
    summaries = {label: raw.json(prefix + label + '/summary.json') for item in screen.values() for label in item['attempts']}
    label = screen['ooffice-full-prepared']['attempts'][0]
    changed = copy.deepcopy(screen); changed['ooffice-full-prepared']['qualified'] = label
    rejected('SMT-unqualified Office promoted', lambda: select_window(changed, 'ooffice-full-prepared', summaries, plan))
    changed = copy.deepcopy(screen); changed['ooffice-full-prepared']['attempts'].pop()
    rejected('Office final required CPU retry dropped', lambda: select_window(changed, 'ooffice-full-prepared', summaries, plan))
    for name, mutate in [('planned target dropped', lambda p: p['targets'].pop()),
                         ('Office changed to control', lambda p: p['controls'].append(p['targets'].pop())),
                         ('CPU retry order changed', lambda p: p['cpu_choices'].reverse()),
                         ('SMT threshold relaxed', lambda p: p.__setitem__('smt_sibling_limit', .1)),
                         ('Sao row gate relaxed', lambda p: p['pilot_advance'].__setitem__('sao_two_rows_min', 1.03)),
                         ('Full144 gate relaxed', lambda p: p['full_acceptance'].__setitem__('required_zstd_rows', 7))]:
        changed = copy.deepcopy(plan); mutate(changed); rejected(name, lambda p=changed: plan_check(p))
    for name, mutate in [('raw tick vector dropped', lambda s: s['sibling_ticks_after'].pop()),
                         ('raw busy fraction forged', lambda s: s.__setitem__('sibling_busy', 0))]:
        changed = copy.deepcopy(summaries[label]); mutate(changed); rejected(name, lambda s=changed: tick_check(s))
    child = prefix + label + '/pair0-base-0.json'; files = dict(raw.files); files[child] += b' '
    rejected('raw report digest drift', lambda: integrity(Raw(files, raw.index)))
    files = dict(raw.files); del files[child]
    rejected('raw Office child dropped', lambda: integrity(Raw(files, raw.index)))
    gate = row_gate('sao-full-cold', 1.0041047942468027); changed = copy.deepcopy(gate); changed['required_minimum'] = 1.03
    rejected('partial Sao row minimum forged', lambda: require(changed == gate, 'Frozen partial row gate differs'))
    candidate = raw.json('validation/candidate.json'); frozen = raw.json(prefix + 'native-frozen.json'); identity = raw.json('meta/identities.json')
    files = dict(raw.files); path = 'validation/contract-evidence/after-generic.zig'
    files[path] = files[path].replace(b'if (frame_state.retain_sequence_tables) ', b'', 1)
    rejected('source retention guard removed', lambda: verify_source(Raw(files, raw.index), candidate, frozen, identity))
    files = dict(raw.files); path = 'validation/contract-evidence/green/generic_retention_tests.zig'; files[path] += b'\n'
    rejected('green test source hash changed', lambda: verify_source(Raw(files, raw.index), candidate, frozen, identity))
    return {'passed': len(cases), 'unexpected_acceptances': 0, 'cases': cases,
            'Office_promotion_or_gate_shrink_accepted': False, 'source_or_probe_executions': 0}
