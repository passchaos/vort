"""Bounded semantic mutations of actual first-draw IP data and static source CG."""
import copy
import json

from analyze import summarize
from common import PROBE_SHA, parse_raw, plan_check, require
from mapping import attribute
from replay import retention_cg


def negative_tests(files):
    read = lambda name: json.loads(files[name])
    cases = []
    def rejected(name, action):
        try:action()
        except (ValueError, KeyError) as error:cases.append({'name': name, 'rejected': True, 'reason': str(error)})
        else:raise ValueError('Profile mutation accepted: ' + name)
    frozen, plan = read('origin/frozen.json'), read('origin/plan.json')
    analysis = read('analysis-v2.json'); mapping = analysis['inline_mapping']; rules = read('tools/source-group-rules.json')
    rows = parse_raw(files['decoded/cold-draw0.stdout'].decode()); expected = analysis['draws'][0]
    rejected('raw IP row malformed', lambda: parse_raw('invalid row'))
    rejected('one actual raw sample dropped', lambda: require(len(rows[:-1]) == expected['samples_all_dsos'], 'Dropped raw sample'))
    altered = copy.deepcopy(rows); altered[0]['period'] += 1
    rejected('raw self period changed', lambda: require(summarize(altered, 'cold-draw0', frozen, mapping, rules) == expected,
             'Actual self-period summary changed'))
    ip = next(x['ip'] for x in rows if x['dso'] == frozen['probe'])
    changed = dict(mapping); del changed[ip]
    rejected('sampled native PC mapping dropped', lambda: summarize(rows, 'cold-draw0', frozen, changed, rules))
    changed = copy.deepcopy(mapping); changed[ip][0]['path'] = '/forged/source.zig'
    rejected('sampled inline source path changed', lambda: require(summarize(rows, 'cold-draw0', frozen, changed, rules) == expected,
             'Inline source summary changed'))
    altered_rules = copy.deepcopy(rules); altered_rules['version'] = 999
    rejected('source rule version changed', lambda: attribute(ip, 'zstd.tryDecodeGenericSplitHuffmanSequences', mapping[ip], altered_rules))
    altered_frozen = copy.deepcopy(frozen); altered_frozen['probe_sha256'] = '0' * 64
    rejected('actual native binary identity changed', lambda: plan_check(plan, altered_frozen))
    symbol = next(x['symbol'] for x in rows if x['dso'] == frozen['probe'] and x['symbol'].startswith('compiler_rt.memcpy'))
    injected = [{'function': 'copy', 'path': '/repo/src/zstd/sequence/match_copy.zig', 'line': 12}]
    rejected('memcpy source context promoted to caller cost', lambda: require(attribute(ip, symbol, injected, rules)['decoder_only'],
             'Compiler memcpy self remains unattributed'))
    changed_files = dict(files); annotated = read('retention-cg/annotated.json')
    annotated['instructions'][0]['root_source_lines'].append(999999)
    changed_files['retention-cg/annotated.json'] = json.dumps(annotated).encode()
    rejected('retention static source annotation changed', lambda: retention_cg(changed_files, frozen))
    return {'passed': len(cases), 'unexpected_acceptances': 0, 'cases': cases,
            'semantic_checks_bypass_outer_digest_gate': True, 'source_or_probe_executions': 0,
            'LBR_ancestor_or_memcpy_caller_cost_inferred': False}
