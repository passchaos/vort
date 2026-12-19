"""Verify the copy census, wire validation and timing qualification receipts."""
import hashlib
import io
import json
import lzma
from pathlib import Path
import tarfile

root = Path(__file__).resolve().parent
archive = root / 'raw.tar.xz'
with tarfile.open(fileobj=io.BytesIO(lzma.decompress(archive.read_bytes())), mode='r:') as tar:
    def read(path):
        return tar.extractfile(path).read()

    def data(path):
        return json.loads(read(path))

    census = data('caller-borrow-direct-census-rows/summary.json')
    assert census['instrumentation_sha256'] == hashlib.sha256(read('caller-borrow-direct-census.patch')).hexdigest()
    totals = [0, 0, 0, 0]
    for row in census['rows']:
        name = 'caller-borrow-direct-census-rows/' + row['wire']
        log = read(name + '.log').decode().splitlines()
        observed = []
        for line in log:
            prefix, mode, *numbers = line.split()
            assert prefix == 'ring-block' and mode in ('borrowed', 'buffered')
            observed.append([mode] + list(map(int, numbers)))
        assert observed == row['blocks'] * 9
        report = data(name + '.json')
        assert all(report['validation'].values()) and report['encoded_sha256'] == row['wire_sha256']
        chosen = [b for b in row['blocks'] if b[0] == 'borrowed']
        values = [len(chosen), len(row['blocks']), sum(b[3] for b in chosen), sum(b[4] for b in chosen)]
        for index, key in enumerate(('borrowed_blocks', 'wrapped_blocks', 'encoded_copy_bytes_avoided', 'decoded_copy_bytes_avoided')):
            assert row[key] == values[index]
            totals[index] += values[index]
    assert len(census['rows']) == 8 and totals == [112, 133, 1600915, 4339986]
    for mode in (0, 1):
        prefix = f'caller-borrow-direct-validate-{mode}/'
        validation = data(prefix + 'summary.json')
        assert len(validation['rows']) == 72
        for row in validation['rows']:
            report = data(prefix + row['wire'].removesuffix('.wire') + '.json')
            assert row['exit'] == 0 and all(report['validation'].values())
            assert report['provenance']['executable_sha256'] == validation['executable_sha256']
            assert report['options']['caller_workspaces'] == bool(mode)
            if mode:
                assert report['retained']['vort_peak_owned'] == 0
        stack = data(f'caller-borrow-direct-stack-{mode}/summary.json')
        assert stack['stack_bytes'] == 262144 and len(stack['rows']) == 8
        assert all(row['exit'] == 0 for row in stack['rows'])
    print('Eight census wires, 144 upstream byte checks and 16 limited-stack checks passed.')
    for scope in ('wrap', 'owned', 'nonwrap'):
        prefix = f'caller-borrow-direct-{scope}/'
        plan = data(prefix + 'plan.json')
        assert len(plan['rows']) == 8
        checked = 0
        for name in tar.getnames():
            if not name.startswith(prefix) or not name.endswith('.receipt.json'):
                continue
            receipt = data(name)
            report = data(prefix + receipt['report'])
            assert all(report['validation'].values())
            role = 'baseline' if receipt['role'] == 'B' else 'candidate'
            assert report['provenance']['executable_sha256'] == plan['identities'][role]
            assert receipt['qualified'] == (receipt['cpu_ratio'] >= 0.95 and receipt['pair_ratio'] <= 1.2 and receipt['sibling_busy'] <= 0.01)
            checked += 1
        completed = data(prefix + 'incomplete.json')['complete_rows']
        for row in completed:
            samples = row['samples']
            assert len(samples) == 4 * plan['args']['visits']
            for sample in samples:
                name = prefix + sample['report'].removesuffix('.json') + '.receipt.json'
                assert data(name)['qualified']
        print(f'{scope} qualified {len(completed)}/8 rows across {checked} executed children.')
