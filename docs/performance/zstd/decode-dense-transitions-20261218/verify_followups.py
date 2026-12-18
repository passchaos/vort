#!/usr/bin/env python3
"""Replay rejected follow-up screens using the primary report contract checks."""
import hashlib
import json
import pathlib
import tarfile
import tempfile

import verify as primary

HERE = pathlib.Path(__file__).resolve().parent
VARIANTS = {
    'raw-opaque': 5,
    'wide-late': 8,
    'raw-borrowed': 6,
    'raw-offset-branchless': 6,
    'raw-zero-pair': 6,
}
BASE = '69063aac4f19e7b9cb2ae6c7b3a4dfe9c756e850193304de6d5617dc0398e6cb'
REFERENCE = '8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b'


def identity(name):
    variants = primary.load(HERE / 'raw/followup-identities.json')['variants']
    assert variants[name]['base_commit'] == '03ac1c514b063d62d444cb4e65739cf88fa9cf19'
    return {'baseline': BASE, 'candidate': variants[name]['binary_sha256'], 'reference': REFERENCE}


def throughput(root, name):
    plan = primary.load(root / 'plan.json')
    summary = primary.load(root / 'summary.json')
    assert plan['identities'] == summary['identities'] == identity(name)
    assert plan['args']['visits'] == 2
    primary.ROWS = plan['rows']
    return primary.check_throughput(root, summary)


def partial(root, name):
    plan = primary.load(root / 'plan.json')
    data = primary.load(root / 'incomplete.json')
    rows = data['complete_rows']
    assert [r['row'] for r in rows] == plan['rows'][:len(rows)]
    assert data['failed_row'] == plan['rows'][len(rows)]
    assert plan['identities'] == identity(name)
    result = []
    for row in rows:
        # A complete qualified window can be replayed independently even when
        # the planned multi-row acquisition failed. Do not synthesize a pass
        # for the missing conditions or pool partial subsets into acceptance.
        primary.ROWS = [row['row']]
        summary = dict(complete=True, rows=[row], identities=plan['identities'],
                       geomean=row['speedup'], min=row['speedup'],
                       ci95_conditional_child_bootstrap=None,
                       below_0_98=[row['row']] if row['speedup'] < .98 else [],
                       b_over_ref=row['b_over_ref'], c_over_ref=row['c_over_ref'])
        primary.check_throughput(root, summary, ci=False)
        result.append({'row': row['row'], 'speedup': row['speedup'], 'cpu': row['cpu']})
    return {'status': 'partial; acquisition exited 1', 'qualified_rows': result,
            'planned_rows': len(plan['rows']), 'failed_row': data['failed_row']}


def replay(root):
    for item in primary.load(HERE / 'raw/followups-manifest.json'):
        p = primary.local(root, item['path'])
        assert p.stat().st_size == item['bytes']
        assert hashlib.sha256(p.read_bytes()).hexdigest() == item['sha256']
    saved = primary.load(HERE / 'raw/followup-identities.json')['variants']
    instructions = {}
    for name, count in VARIANTS.items():
        assert hashlib.sha256((root / saved[name]['patch']).read_bytes()).hexdigest() == saved[name]['patch_sha256']
        summary = primary.load(root / f'{name}-instructions/summary.json')
        primary.ROWS = summary['args']['rows']
        assert len(primary.ROWS) == count and summary['args']['visits'] == 1
        instructions[name] = primary.check_instructions(root / f'{name}-instructions', summary, identity(name))
    wide = saved['wide-late']
    assert hashlib.sha256((root / wide['module']).read_bytes()).hexdigest() == wide['module_sha256']
    census = primary.load(root / 'route-fields72/summary.json')
    fixtures = primary.load(HERE / 'raw/fixture-identities.json')
    assert census['complete'] and len(census['rows']) == 72
    expected = [f'{c}.{s}.{l}' for c in primary.CORPORA for s in ('65536', '1048576', 'full') for l in (3, 19)]
    assert [r['row'] for r in census['rows']] == expected
    for row in census['rows']:
        assert row['exit_code'] == 0
        name, size, level = row['row'].split('.')
        assert row['encoded_sha256'] == fixtures[f'{name}.{size}.zstd.{level}.wire']['sha256']
        assert row['plain_sha256'] == fixtures[f'{name}.{size}.plain']['sha256']
        assert primary.load(root / f'route-fields72/{row["row"]}.stderr') == row['stats']
        assert row['stats']['raw_offset_zero'] + row['stats']['raw_offset_one'] + row['stats']['raw_offset_direct'] == row['stats']['raw_sequence_count']
    for key, value in census['totals'].items():
        assert sum(row['stats'][key] for row in census['rows']) == value
    return {'instructions': instructions,
            'wide_control_screen': throughput(root / 'wide-late-screen', 'wide-late'),
            'raw_borrowed_screen': throughput(root / 'raw-borrowed-screen', 'raw-borrowed'),
            'wide_route_initial': partial(root / 'wide-late-route-screen', 'wide-late'),
            'wide_route_tail': partial(root / 'wide-late-route-tail', 'wide-late'),
            'census_totals': census['totals']}


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(prefix='vort-dense-followups-') as tmp:
        root = pathlib.Path(tmp)
        with tarfile.open(HERE / 'raw/followups.tar.xz') as archive:
            for member in archive:
                dest = primary.local(root, member.name)
                assert member.isfile()
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_bytes(archive.extractfile(member).read())
        print(json.dumps(replay(root), indent=2))
