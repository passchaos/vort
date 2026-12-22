"""Replay per-read retry ordering and compare the public observation sets across both kernels."""
import gzip
from archive import check_sums, load, sha

def check(native, old):
    guarded, previous = (load(d/'observed.json') for d in (native, old))
    assert set(guarded) == set(previous) and len(guarded) == 87
    ordinary, controls, removed = 0, 0, 0
    for key, cur in guarded.items():
        prev = previous[key]
        before, after = set(prev['selected_offsets']), set(cur['selected_offsets'])
        assert after <= before
        for field in ('exit','plain_sha256','encoded_sha256','callbacks','retained','output_verified'):
            assert prev[field] == cur[field]
        if cur['controls']:
            controls += 1
            assert not before and not after
        else:
            ordinary += 1
            removed += len(before-after)
    assert (ordinary, controls, removed) == (78,9,57)
    results = load(native/'retry-results/results.json')
    total = 0
    for key, entry in results.items():
        f = native/'retry-results'/(key+'.stderr.gz')
        assert sha(f.read_bytes()) == entry['compressed_sha256']
        inputs = entry['command']
        assert '--input' in inputs
        expected = load(native/'frozen-fixtures.json')['cases']
        lengths = {v['fixture']['input_bytes'] for v in expected.values()
                   if v['fixture']['input_path'] == inputs[inputs.index('--input')+1]}
        n, = lengths
        step, trial = 0, 0
        with gzip.open(f,'rb') as stream:
            for line in stream:
                if not line.startswith((b'inject ',b'resume ',b'retried ')):
                    continue
                fields = line.split()
                assert int(fields[1]) == trial
                if step == 0:
                    assert fields == [b'inject', str(trial).encode()]
                elif step == 1:
                    assert fields[0] == b'resume' and fields[2] == b'SourceReadFailed'
                    assert 0 <= int(fields[3]) <= n
                else:
                    assert fields[0] == b'retried' and int(fields[2]) == n
                    trial += 1
                step = (step+1)%3
        assert step == 0 and trial == entry['reachable_reads']
        total += trial
    assert total == 3324
    geometry = load(native/'geometry.json')
    assert sha(gzip.decompress((native/'parent-geometry-driver.gz').read_bytes())) == geometry['driver']
    check_sums(native)
