"""Recompute the fixed dense-wide-words eight-row screen using archived bytes only."""
import argparse
import json
import os
from pathlib import Path
import re

import checks
from checks import CONTROLS, GATE, TARGETS, VARIANT, geom, require
from proofs import codegen_check, source_check, terminal


def verify(raw):
    checks.integrity(raw)
    require(raw.index['schema'] == 'vort.zstd.dense-wide-words-raw.v1' and
            raw.index['original_eight_sibling_ticks_preserved'] is True and raw.index['adopted'] is False,
            'Wrong prepared execution archive')
    plan = raw.json('pilot/plan.json'); checks.plan_check(plan)
    declaration = raw.json('predeclared/plan.json'); checks.predeclared_check(declaration, plan)
    require(declaration == raw.json('pilot/predeclared-plan.json') == raw.json('validation/predeclared-plan.json'),
            'Copied predeclarations differ')
    terminal(raw, 'pilot')
    evidence, matrix = checks.helpers()
    frozen = evidence.validate_manifest(raw.json('pilot/' + VARIANT + '/native-frozen.json'))
    require(frozen['probe_sha256'] == checks.BASELINE_PROBE, 'Primary native baseline denominator changed')
    candidate = raw.json('pilot/' + VARIANT + '/candidate.json')
    identity = raw.json('meta/identities.json')
    environment = raw.json('pilot/current-environment.json')
    require(all(environment[key] == frozen['environment'][key] for key in
            ('zig_version', 'cpu_model', 'machine_id_sha256', 'platform')), 'Current source measurement host/compiler identity differs')
    source = source_check(raw, candidate, frozen, identity)
    cg = codegen_check(raw, candidate, identity)
    screen = raw.json('pilot/' + VARIANT + '/screen.json')
    require(set(screen) == set(TARGETS + CONTROLS), 'Frozen workload rows changed')
    mapping = checks.key_mapping(raw, VARIANT)
    expected = {'sao-full-cold': 'zstd_sao_full_3_cold', 'sao-full-prepared': 'zstd_sao_full_3_prepared',
                'mozilla-full-prepared': 'zstd_mozilla_full_3_prepared', 'ooffice-full-prepared': 'zstd_ooffice_full_3_prepared',
                'nci-64k-cold': 'zstd_nci_65536_19_cold', 'nci-64k-prepared': 'zstd_nci_65536_19_prepared',
                'x-ray-64k-prepared': 'zstd_x-ray_65536_3_prepared', 'xml-64k-cold': 'zstd_xml_65536_19_cold'}
    require(all(mapping[name] == key for name, key in expected.items()), 'Frozen workload quality/lifecycle changed')
    tasks = {name: next(t for t in frozen['tasks'] if matrix.task_id(t) == mapping[name]) for name in screen}
    rows, summaries, children, rejected = {}, {}, set(), []
    reference_rows = {}
    for workload in TARGETS + CONTROLS:
        for label in screen[workload]['attempts']:
            prefix = 'pilot/' + VARIANT + '/'
            require(raw.read(prefix + label + '.exit').strip() == b'0' and bool(raw.read(prefix + label + '.log')),
                    'Window lacks successful terminal/log: ' + label)
            command = raw.json(prefix + label + '.command.json')
            cpu = int(label.rsplit('-', 2)[1])
            require(len(command) == 6 and command[1:] == ['-B', plan['variants'][0]['root'] + '/measure.py',
                    str(cpu), workload, 'throughput'] and Path(command[0]).name.startswith('python'),
                    'Window measurement command changed')
            summary, visited = checks.window(raw, VARIANT, label, frozen, candidate, tasks[workload], plan, (evidence, matrix))
            require(label not in summaries and not children & visited, 'Raw window/child visited twice')
            children.update(visited); summaries[label] = summary
            if summary['sibling_busy'] > plan['smt_sibling_limit']:
                rejected.append({'workload': workload, 'window': label, 'cpu': summary['cpu'], 'sibling': summary['sibling'],
                                 'sibling_busy': summary['sibling_busy'], 'candidate_over_baseline': summary['geomean_median_ratio']})
        selected = checks.select_window(screen, workload, summaries, plan)
        require(selected is not None, 'Fixed eight-row plan incomplete')
        row = summaries[selected]
        rows[workload] = {'attempt': selected, 'candidate_over_baseline': row['geomean_median_ratio'],
                         'co_timed_reference_ratio': row['reference_ratio'], 'paired_bootstrap': row['bootstrap'],
                         'cpu': row['cpu'], 'sibling': row['sibling'], 'sibling_busy': row['sibling_busy']}
        trial = [raw.json(prefix + selected + f'/pair{i}-trial-{p["child_times"]["trial"]["selected"]}.json')['probe']
                 for i, p in enumerate(row['paired'])]
        factor = tasks[workload]['fixture']['input_bytes'] * tasks[workload]['iterations'] * 1e9 / 2**20
        reference_rows[workload] = {'attempt': selected, 'outer_draws': len(trial),
            'trial_over_libzstd': geom(p['summary']['reference_median_ns'] / p['summary']['vort_median_ns'] for p in trial),
            'trial_MiB_s': geom(factor / p['summary']['vort_median_ns'] for p in trial),
            'libzstd_MiB_s': geom(factor / p['summary']['reference_median_ns'] for p in trial)}
    aggregate = {'complete': True, 'adopted': False,
                 'scope': 'Dense/Wide word field diagnostic screen; fixed full144/3percent/SAO20percent/floors still required',
                 'target_geomean': geom(rows[n]['candidate_over_baseline'] for n in TARGETS),
                 'control_geomean': geom(rows[n]['candidate_over_baseline'] for n in CONTROLS), 'rows': rows}
    strata = []
    for workload in TARGETS:
        for index, outer in enumerate(summaries[rows[workload]['attempt']]['paired']):
            chosen = {role: raw.json('pilot/' + VARIANT + '/' + rows[workload]['attempt'] +
                      f'/pair{index}-{role}-{outer["child_times"][role]["selected"]}.json')['probe'] for role in ('base', 'trial')}
            strata.append({'pairs': [{'first': b['first'], 'vort_ns': t['vort_ns'], 'reference_ns': b['vort_ns']}
                                    for b, t in zip(chosen['base']['pairs'], chosen['trial']['pairs'], strict=True)]})
    aggregate['target_bootstrap'] = evidence.bootstrap_log_mean(strata, **{k: plan['target_bootstrap'][k] for k in ('seed', 'resamples')})
    aggregate['target_paired_ci_excludes_parity'] = aggregate['target_bootstrap']['ci95'][1] < 1
    aggregate['screen_can_advance'] = (aggregate['target_geomean'] >= GATE['target_geomean_min'] and aggregate['target_paired_ci_excludes_parity'] and
        all(rows[n]['candidate_over_baseline'] >= GATE['controls_min'] for n in CONTROLS) and
        all(rows[n]['candidate_over_baseline'] >= GATE['sao_two_rows_min'] for n in ('sao-full-cold', 'sao-full-prepared')))
    aggregate['screen_gate'] = GATE
    require(aggregate == raw.json('pilot/' + VARIANT + '/aggregate.json'), 'Independent eight-row aggregate/gate differs')
    expected_children = {n for n in raw.files if n.startswith('pilot/' + VARIANT + '/') and
                         re.search(r'/pair\d+-(base|trial)-\d+\.json$', n)}
    expected_windows = {n for n in raw.files if n.startswith('pilot/' + VARIANT + '/') and n.endswith('/summary.json')}
    require(expected_children == children and
            expected_windows == {'pilot/' + VARIANT + '/' + n + '/summary.json' for n in summaries},
            'Full raw window traversal differs')
    require(len(children) == len(summaries) * plan['outer_pairs'] * 2 * plan['children_per_side'] and len(rows) == 8,
            'Raw children per window / qualified row extent differs')
    target_ci = {n: {'time_ratio_ci95': rows[n]['paired_bootstrap']['ci95'],
                    'throughput_ci95': [1 / rows[n]['paired_bootstrap']['ci95'][1], 1 / rows[n]['paired_bootstrap']['ci95'][0]]}
                 for n in TARGETS}
    return {'schema': 'vort.zstd.dense-wide-words-replay.v1', 'complete_replay': True, 'aggregate': aggregate,
            'targets': TARGETS, 'controls': CONTROLS, 'target_conditional_CIs': target_ci,
            'matched_reference': {'rows': reference_rows, 'reference_version': frozen['references']['zstd']['version'],
                'scope': 'Eight conditional selected trial outer draws per qualified window; least-delay/ASLR selection applies; no full144/global inference'},
            'counts': {'windows': len(summaries), 'raw_children': len(children), 'qualified_windows': len(rows),
                       'rejected_windows': len(rejected),
                       'measured_inner_pairs': sum(len(raw.json(n)['probe']['pairs']) for n in children),
                       'warmup_pairs': sum(len(raw.json(n)['probe']['warmup_pairs']) for n in children)},
            'all_windows': summaries, 'rejected_windows': rejected, 'current_source_and_controls': source, 'static_CG': cg,
            'static_CG_performance_inference': False, 'target_gain_is_global_gain': False,
            'full_acceptance': plan['full_acceptance'], 'full_144_completed': False, 'cross_platform_gate_completed': False,
            'adopted': False, 'screen_can_advance': aggregate['screen_can_advance'], 'source_or_probe_executions': 0}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bundle', type=Path, default=Path(__file__).resolve().parent)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--check', type=Path)
    parser.add_argument('--negative-tests', action='store_true')
    args = parser.parse_args(); os.sched_setaffinity(0, {0})
    checks.ROOT = args.bundle.resolve(strict=True)
    raw = checks.load()
    if args.negative_tests:
        from negative import negative_tests
        result = negative_tests(raw)
    else:
        result = verify(raw)
        published = checks.ROOT / 'aggregate.json'
        if published.is_file():
            require(result['aggregate'] == json.loads(published.read_bytes()), 'Published aggregate differs')
    if args.check:
        require(result == json.loads(args.check.read_bytes()), 'Published replay report differs')
    if args.out:
        require(not args.out.exists(), 'Output exists')
        args.out.write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
    print(json.dumps({'complete_replay': result.get('complete_replay'), 'counts': result.get('counts'),
                      'negative_tests': result.get('passed'), 'screen_can_advance': result.get('screen_can_advance')}))
