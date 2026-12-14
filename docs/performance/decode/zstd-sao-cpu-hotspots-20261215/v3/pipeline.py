"""Derive an explicit secondary source-context projection from validated v2 records."""
import collections
import json
from pathlib import Path

from projection import project


def require(value, message):
    if not value:raise ValueError(message)


def derive(v2, rules, policy):
    require(policy['version'] == 3, 'Wrong secondary projection policy')
    projections, draws = {}, []
    for draw in v2['draws']:
        groups = collections.defaultdict(lambda: [0, 0]); ips, changed = [], 0
        decoder_periods = decoder_samples = 0
        for item in draw['native_sample_ip_table']:
            key = json.dumps([item['ip'], item['symbol']], separators=(',', ':'))
            if key not in projections:projections[key] = project(item['source'], rules)
            source = projections[key]; require(source['ip'] == item['ip'] and source['symbol'] == item['symbol'], 'Source projection changed native identity')
            group = source['group']; groups[group][0] += item['periods']; groups[group][1] += item['samples']
            if source['decoder_only']:decoder_periods += item['periods']; decoder_samples += item['samples']
            changed += int(source['projection_changed'])
            ips.append({'ip': item['ip'], 'symbol': item['symbol'], 'periods': item['periods'], 'samples': item['samples'], 'projection_key': key})
        denominator = draw['native_binary_periods']
        require(sum(x[0] for x in groups.values()) == denominator and sum(x[1] for x in groups.values()) == draw['native_binary_samples'],
                'Secondary projection dropped native self periods or samples')
        draws.append({'label': draw['label'], 'samples_all_dsos': draw['samples_all_dsos'],
            'native_binary_periods': denominator, 'native_binary_samples': draw['native_binary_samples'],
            'libzstd_periods': draw['libzstd_periods'], 'libzstd_samples': draw['libzstd_samples'],
            'source_groups_v3': [{'group': name, 'periods': p, 'samples': n, 'pct_native_binary': 100 * p / denominator}
                for name, (p, n) in sorted(groups.items(), key=lambda item: -item[1][0])],
            'source_groups_v2': draw['source_groups'], 'native_ip_weights': ips, 'changed_IP_projections': changed,
            'decoder_source_classified_periods': decoder_periods, 'decoder_source_classified_samples': decoder_samples})
    return {'schema': 'vort.zstd.sao-source-projection-v3.v1', 'policy': policy, 'source_rules_v2': rules,
            'draws': draws, 'projections': projections, 'all_six_draws_preserved': len(draws) == 6,
            'native_symbols_DSO_weights_and_sample_IPs_unchanged': True, 'memcpy_caller_cost_inferred': False,
            'inclusive_LBR_or_exact_component_cycles_inferred': False,
            'scope': 'Secondary closest specific inline source context; native all-binary self denominator includes harness'}


if __name__ == '__main__':
    import argparse
    import os
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--v2', type=Path, required=True)
    parser.add_argument('--rules', type=Path, required=True)
    parser.add_argument('--policy', type=Path, default=Path(__file__).resolve().parent / 'projection-policy.json')
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args(); os.sched_setaffinity(0, {0})
    read = lambda path: json.loads(path.read_bytes())
    result = derive(read(args.v2), read(args.rules), read(args.policy))
    with args.out.open('x') as output:json.dump(result, output, indent=2, sort_keys=True); output.write('\n')
    print(json.dumps({'draws': len(result['draws']), 'unique_ip_symbol_projections': len(result['projections'])}))
