"""Replay all raw guard windows while preserving the genuine incomplete eight-row plan."""
import argparse
import json
import os
from pathlib import Path
import re

import checks
from checks import BASELINE_PROBE, CONTROLS, TARGETS, VARIANT, require
from proofs import verify_source


def row_gate(name, ratio):
    minimum = 1.2 if name in ('sao-full-cold', 'sao-full-prepared') else .98 if name in CONTROLS else None
    return {'required_minimum': minimum, 'passed': ratio >= minimum if minimum is not None and ratio is not None else None,
            'partial_row_only': True, 'full_advance': False}


def verify(raw):
    checks.integrity(raw); require(raw.index['schema'] == 'vort.zstd.generic-retention-partial-raw.v1', 'Wrong partial guard archive')
    state = raw.json('pilot/state.json'); require(raw.read('pilot/run.exit').strip() == b'1' and state['terminal'] is True and
        state['phase'] == 'failed' and 'SMT-unqualified' in state['error'], 'Original partial stop state differs')
    plan = raw.json('pilot/plan.json'); checks.plan_check(plan)
    evidence, matrix = checks.helpers(); frozen = evidence.validate_manifest(raw.json('pilot/' + VARIANT + '/native-frozen.json'))
    candidate = raw.json('validation/candidate.json'); require(candidate == raw.json('pilot/' + VARIANT + '/candidate.json') and
        frozen['probe_sha256'] == BASELINE_PROBE, 'Current candidate or primary f49 baseline differs')
    identity = raw.json('meta/identities.json'); source = verify_source(raw, candidate, frozen, identity)
    prefix = 'pilot/' + VARIANT + '/'; screen = raw.json(prefix + 'screen.json')
    require(set(screen) == set(TARGETS + CONTROLS), 'Fixed eight planned rows changed')
    keys = checks.key_mapping(raw, VARIANT)
    tasks = {name: next(t for t in frozen['tasks'] if matrix.task_id(t) == keys[name]) for name in screen}
    rows, summaries, children, rejected, unqualified = {}, {}, set(), [], []
    for name in TARGETS + CONTROLS:
        for label in screen[name]['attempts']:
            require(raw.read(prefix + label + '.exit').strip() == b'0', 'Raw window producer failed')
            command = raw.json(prefix + label + '.command.json'); cpu = int(label.rsplit('-', 2)[1])
            require(command[1:] == ['-B', plan['variants'][0]['root'] + '/measure.py', str(cpu), name, 'throughput'], 'Window command differs')
            summary, visited = checks.window(raw, VARIANT, label, frozen, candidate, tasks[name], plan, (evidence, matrix))
            require(label not in summaries and not children & visited, 'Raw window/child visited twice')
            summaries[label] = summary; children.update(visited)
            if summary['sibling_busy'] > plan['smt_sibling_limit']:
                rejected.append({'workload': name, 'window': label, 'cpu': summary['cpu'], 'sibling_busy': summary['sibling_busy']})
        chosen = checks.select_window(screen, name, summaries, plan)
        if chosen is None:
            unqualified.append(name); rows[name] = {'qualified': False, 'attempt': None, 'candidate_over_baseline': None,
                'row_gate': row_gate(name, None)}
        else:
            result = summaries[chosen]; rows[name] = {'qualified': True, 'attempt': chosen,
                'candidate_over_baseline': result['geomean_median_ratio'], 'co_timed_reference_ratio': result['reference_ratio'],
                'paired_bootstrap': result['bootstrap'], 'cpu': result['cpu'], 'sibling': result['sibling'],
                'sibling_busy': result['sibling_busy'], 'row_gate': row_gate(name, result['geomean_median_ratio'])}
    require(unqualified == ['ooffice-full-prepared'] and sum(row['qualified'] for row in rows.values()) == 7,
            'Genuine eight planned/seven qualified/Office unqualified state differs')
    expected = {name for name in raw.files if name.startswith(prefix) and re.search(r'/pair\d+-(base|trial)-\d+\.json$', name)}
    expected_windows = {name for name in raw.files if name.startswith(prefix) and name.endswith('/summary.json')}
    require(expected == children and expected_windows == {prefix + label + '/summary.json' for label in summaries} and
            len(children) == len(summaries) * 8 * 2 * 3, 'Full raw partial traversal differs')
    aggregate = {'complete': False, 'adopted': False, 'planned_rows': 8, 'qualified_rows': 7, 'unqualified_rows': unqualified,
        'target_geomean': None, 'control_geomean': None, 'target_bootstrap': None, 'target_paired_ci_excludes_parity': False,
        'screen_can_advance': False, 'rows': rows, 'screen_gate': plan['pilot_advance'], 'full_acceptance': plan['full_acceptance'],
        'scope': 'Original Office five-CPU SMT failure; no complete target aggregate or relaxed acceptance'}
    return {'schema': 'vort.zstd.generic-retention-partial-replay.v1', 'complete_replay': True, 'campaign_complete': False,
        'original_runner_exit': 1, 'aggregate': aggregate, 'all_windows': summaries, 'rejected_windows': rejected,
        'counts': {'planned_rows': 8, 'qualified_rows': 7, 'unqualified_rows': 1, 'windows': len(summaries),
                   'raw_children': len(children), 'rejected_windows': len(rejected),
                   'measured_inner_pairs': sum(len(raw.json(name)['probe']['pairs']) for name in children),
                   'warmup_pairs': sum(len(raw.json(name)['probe']['warmup_pairs']) for name in children)},
        'source_and_contracts': source, 'full_144_completed': False, 'cross_platform_gate_completed': False,
        'source_or_probe_executions': 0, 'adopted': False}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bundle', type=Path, default=Path(__file__).resolve().parent)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--negative-tests', action='store_true')
    args = parser.parse_args(); os.sched_setaffinity(0, {0}); checks.ROOT = args.bundle; raw = checks.load()
    if args.negative_tests:
        from negative import negative_tests
        result = negative_tests(raw)
    else:result = verify(raw)
    if args.out:
        with args.out.open('x') as output:json.dump(result, output, indent=2, sort_keys=True); output.write('\n')
    print(json.dumps({'complete_replay': result.get('complete_replay'), 'campaign_complete': result.get('campaign_complete'),
                      'counts': result.get('counts'), 'negative_tests': result.get('passed')}))
