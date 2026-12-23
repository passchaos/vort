"""Recompute original tables and development screen from primary observations."""
from collections import Counter
import csv
import io
import json
from statistics import geometric_mean, median


def csv_rows(records, path):
    return list(csv.DictReader(io.StringIO(records[path].decode())))


def check_csv_row(record, expected):
    assert list(record.values()) == list(map(str, expected)), (record, expected)


def counters(records, ops, fixtures):
    raw = json.loads(records['capacity/observations.json'])['rows']
    blocks = json.loads(records['history/blocks.json'])
    capacities = csv_rows(records, 'capacity/rows.csv')
    histories = csv_rows(records, 'history/rows.csv')
    assert len(raw) == len(capacities) == len(blocks) == len(histories) == len(ops) == 22
    target, history = Counter(), Counter()
    by_case = {}
    for index, (row, rec, op) in enumerate(zip(raw, blocks, ops)):
        c, ledger = row['counts'], rec['blocks']
        assert row['condition'] == rec['condition'] == op and row['index'] == rec['index'] == index
        fx = fixtures[op['case']]
        assert row['wire_sha'] == rec['wire_sha'] == fx['wire_sha256']
        assert row['plain_sha'] == rec['plain_sha'] == fx['plain_sha256']
        public = row['public_result']
        assert public == rec['result'] == rec['observer_result']
        assert public['read'] == fx['wire_bytes'] and public['written'] == fx['plain_bytes']
        assert public['ns'] == public['cpu_ns'] == public['result'] == 0
        first, n, fit = c['fits_current_output'], c['sequences'], c['fits_sequences']
        represented = c['literal_bytes'] + c['match_bytes']
        assert n == fit + c['clipped_nonempty'] + c['zero_space_at_read']
        assert fit == first + c['matches_fully_in_prior_history'] + c['matches_cross_history_output']
        assert c['fits_wildcopy16_bytes'] <= c['current_output_bytes'] <= c['fits_bytes'] <= represented <= public['written']
        case, mode, life, ic, oc = (op[k] for k in ('case','mode','life','ic','oc'))
        check_csv_row(capacities[index], (case,mode,life,ic,oc,n,fit,f'{fit/n:.8f}',c['fits_bytes'],
            f"{c['fits_bytes']/represented:.8f}",first,f'{first/n:.8f}',c['fits_wildcopy16'],
            c['fits_raw_all_fse_current'],c['fits_four_huf_all_fse_current']))
        assert all(b['seen'] == b['sequence_count'] and b['max_prior_prefix'] <= b['actual_history'] <= b['window'] for b in ledger)
        assert sum(b['seen'] for b in ledger) == n
        assert sum(b['match_bytes'] for b in ledger) == c['match_bytes']
        assert sum(b['literal_bytes'] for b in ledger) == c['literal_bytes']
        reach, prior_bytes, matched = (sum(b[k] for b in ledger) for k in ('sequences_reaching_prior','prior_match_prefix_bytes','match_bytes'))
        independent_blocks = sum(b['max_prior_prefix'] == 0 for b in ledger)
        suffix = max(b['max_prior_prefix'] for b in ledger)
        staged = max(b['max_prior_prefix']+b['decoded_len'] for b in ledger)
        check_csv_row(histories[index], (case,mode,ic,oc,len(ledger),n,independent_blocks,f'{1-reach/n:.6f}',prior_bytes,matched,
            suffix,staged,sum(b['max_prior_prefix'] for b in ledger),sum(b['max_prior_prefix']+b['decoded_len'] <= b['spare_capacity'] for b in ledger)))
        if index < 8:
            assert row['counts'] == raw[index+8]['counts'] and ledger == blocks[index+8]['blocks']
            by_case[case] = dict(sequence_blocks=len(ledger), without_prior_matches=independent_blocks,
                                 maximum_preceding_suffix=suffix, maximum_suffix_plus_block=staged)
        if index < 4:
            assert ic == oc == 4096 and case.startswith('on-') and mode == 'owned' and life == 'warm'
            target.update(c)
            history.update(sequences_reaching_prior_block=reach, matched_bytes_from_prior_block=prior_bytes)
    return raw, blocks, dict(schedules=len(ops), block_records=sum(len(r['blocks']) for r in blocks),
        first_four=dict(sequences=target['sequences'], fits_sequences=target['fits_sequences'],
            fits_current_output=target['fits_current_output'], fits_bytes=target['fits_bytes'],
            sequence_bytes=target['literal_bytes']+target['match_bytes'], match_bytes=target['match_bytes'], **history),
        history_by_checked_owned_case=by_case)


def plan_capacity(records, ledger, observer_id):
    rows = csv_rows(records, 'capacity/plan-storage-upper-bound.csv')
    selected = [r for r in ledger if r['mode'] == 'owned' and r['life'] == 'warm']
    assert len(ledger) == 16 and len(selected) == 10 and len(rows) == 30
    sequence_coverage = {}
    position = 0
    for item in selected:
        blocks = [b for b in item['blocks'] if b['seq']]
        assert item['image'] == observer_id
        assert all(b['spare'] == b['cap']-b['used'] for b in blocks)
        total = sum(b['seq'] for b in blocks)
        by_width = {}
        for width in (8,12,16):
            fit = [b for b in blocks if b['seq']*width <= b['spare']]
            seq = sum(b['seq'] for b in fit)
            prefix = sum(min(b['spare']//width, b['seq']) for b in blocks)
            check_csv_row(rows[position], (item['case'],item['ic'],item['oc'],width,len(blocks),total,len(fit),seq,f'{seq/total:.8f}',prefix))
            position += 1
            by_width[str(width)] = dict(whole_blocks=len(fit), sequences_in_whole_blocks=seq, prefix_records_possible=prefix)
        sequence_coverage[f"{item['case']}/{item['ic']}/{item['oc']}"] = dict(sequence_blocks=len(blocks), sequences=total, widths=by_width)
    return sequence_coverage


def pmu(records, raw):
    plan = json.loads(records['fallthrough/plan.json'])
    visits = [json.loads(l) for l in records['fallthrough/visits.jsonl'].splitlines()]
    original = json.loads(records['fallthrough/results.json'])
    report = json.loads(records['fallthrough/summary.json'])
    assert plan['cpu'] == 5 and len(visits) == len(plan['visits']) == 88
    assert plan['screen'] == 'consider only a >=3% reduction in group instructions without a >2% control increase, on top of the accepted checksum source'
    expected = [[epoch, row, role] for epoch, roles in enumerate((('base','candidate'),('candidate','base')))
                for row in (range(22) if epoch == 0 else reversed(range(22))) for role in roles]
    assert plan['visits'] == expected
    for visit, triplet in zip(visits, expected):
        assert [visit[k] for k in ('epoch','row','role')] == triplet
        r = raw[visit['row']]
        assert visit['wire_sha'] == r['wire_sha'] and visit['plain_sha'] == r['plain_sha']
        assert visit['full_bytes_and_guards'] is True and len(visit['samples']) == 3
        for s in visit['samples']:
            assert s['enabled'] == s['running'] > 0 and min(s['instructions'],s['cycles']) > 0
            assert all(s[k] == v for k,v in r['public_result'].items())
    metrics = ('instructions','cycles')
    per_row = []
    for index, row in enumerate(raw):
        med = {role: {m: median(s[m] for v in visits if v['row'] == index and v['role'] == role for s in v['samples'])
                      for m in metrics} for role in ('base','candidate')}
        per_row.append(dict(row=index, condition=row['condition'], medians=med,
                            **{m: med['candidate'][m]/med['base'][m] for m in metrics}))
    assert per_row == original
    groups = {label: {m: geometric_mean(r[m] for r in per_row[slice(start,end)]) for m in metrics}
              for label,start,end in [('on',0,8),('off',8,16),('controls',16,22)]}
    assert groups == report['groups']
    assert report['visits'] == len(visits) and report['frames'] == sum(len(v['samples']) for v in visits)
    assert all(groups[g]['instructions'] > 0.97 for g in ('on','off','controls'))
    return dict(visits=len(visits), frames=report['frames'], cpu=plan['cpu'], ratios=groups, passed_instruction_screen=False)
