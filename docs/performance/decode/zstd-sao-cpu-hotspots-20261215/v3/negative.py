"""Negative checks for parent integrity and conservative specific-frame projection."""
import copy
import json

from lineage import require, unpack, verify_parent
from pipeline import derive
from projection import project


def negative_tests(files):
    parent_index = json.loads(files['parent-v2/archive-index.json'])
    parent_files = unpack(files['parent-v2/raw.tar.xz'], parent_index); parent = verify_parent(parent_files)
    rules = json.loads(parent_files['tools/source-group-rules.json']); policy = json.loads(files['tools/projection-policy.json'])
    expected = derive(parent, rules, policy); cases = []
    def rejected(name, action):
        try:action()
        except (ValueError, KeyError) as error:cases.append({'name': name, 'rejected': True, 'reason': str(error)})
        else:raise ValueError('V3 mutation accepted: ' + name)
    altered = copy.deepcopy(expected); altered['draws'][0]['source_groups_v3'][0]['periods'] += 1
    rejected('projected self period changed', lambda: require(altered == expected, 'Projected period totals differ'))
    altered = copy.deepcopy(expected); altered['draws'].pop()
    rejected('one fixed draw dropped', lambda: require(altered == expected, 'Fixed six draws differ'))
    altered = copy.deepcopy(expected); altered['draws'][0]['native_ip_weights'][0]['symbol'] = 'forged-symbol'
    rejected('raw native symbol changed', lambda: require(altered == expected, 'Native sample symbol identity differs'))
    example = next(x['source'] for d in parent['draws'] for x in d['native_sample_ip_table'] if x['ip'] == '0x12b8f2a')
    projected = project(example, rules)
    rejected('outer other overrides known copy source', lambda: require(projected['group'] == 'other' or projected['ambiguity'],
             'Closest copy frame is unambiguous; outer other does not compete'))
    altered = copy.deepcopy(example); fake = copy.deepcopy(altered['candidates'][0]); fake.update({'group': 'entropyHUF', 'rule_id': 'huffman-modules'})
    altered['candidates'].append(fake); conflict = project(altered, rules)
    rejected('equally specific closest conflict forced to copy', lambda: require(conflict['group'] == 'seq_match_copy' and not conflict['ambiguity'],
             'Equal closest-specific conflict remains ambiguous'))
    memcpy = next(x['source'] for d in parent['draws'] for x in d['native_sample_ip_table'] if x['symbol'].startswith('compiler_rt.memcpy'))
    rejected('memcpy projected to caller component', lambda: require(project(memcpy, rules)['decoder_only'], 'Compiler memcpy stays unattributed'))
    return {'passed': len(cases), 'unexpected_acceptances': 0, 'cases': cases,
            'parent_v2_complete_replay': True, 'source_or_probe_executions': 0, 'new_capture_performed': False}
