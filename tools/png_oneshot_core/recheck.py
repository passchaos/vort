#!/usr/bin/env python3
"""Recompute frozen complete-PNG A/A and source A/B acceptance from raw rows.

Usage: python3 -B tools/png_oneshot_core/recheck.py EVIDENCE_DIRECTORY
No native binaries, input corpus or benchmark reruns are required.
"""
import argparse
import json
import math
from pathlib import Path
import statistics


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    args = parser.parse_args()
    root = args.directory
    manifest = json.loads((root / 'manifest.json').read_text())
    expected = {(row['fixture'], row['filter']) for row in manifest['rows']}
    for filename, rounds in [('aa.json', 5), ('rows.json', 11)]:
        rows = json.loads((root / filename).read_text())
        assert len(rows) == 30 and len(expected) == 30
        assert {(row['fixture'], row['filter']) for row in rows} == expected
        for row in rows:
            base, candidate = row['samples']['before'], row['samples']['after']
            assert len(base) == len(candidate) == rounds
            assert row['pixels_exact'] and row['encoded_exact']
            assert row['memory']['before'] == row['memory']['after']
            assert row['memory']['after']['heap_live_after_destroy'] == 0
            for samples in (base, candidate):
                for sample in samples:
                    assert sample['iterations'] == row['iterations']
                    assert sample['elapsed_ns'] > 0 and sample['rss_bytes'] > 0
                    assert sample['output_bytes_total'] == row['encoded_bytes'] * row['iterations']
            ratios = [b['elapsed_ns'] / a['elapsed_ns'] for b, a in zip(base, candidate)]
            speed = statistics.median(ratios)
            rss = statistics.median(s['rss_bytes'] for s in candidate) / statistics.median(s['rss_bytes'] for s in base)
            assert speed == row['median_paired_speedup']
            assert rss == row['median_rss_ratio']
            assert speed >= 1 / 1.02 and rss <= 1.05
            if filename == 'aa.json':
                assert speed <= 1.02
        print(filename, 'PASS', len(rows), 'rows, geomean', math.exp(statistics.mean(math.log(r['median_paired_speedup']) for r in rows)))
    target = [r for r in rows if r['fixture'].startswith('tango-icon-')]
    assert len(target) == 6
    target_gain = math.exp(statistics.mean(math.log(r['median_paired_speedup']) for r in target))
    weak = next(r for r in target if '128-rsvg' in r['fixture'] and r['filter'] == 'up')
    assert target_gain >= 1.03 and weak['median_paired_speedup'] >= 1.20
    summary = json.loads((root / 'summary.json').read_text())
    assert target_gain == summary['target_buffered_geomean']
    assert math.isclose(weak['median_paired_speedup'], summary['weak_128_up'], rel_tol=1e-12)
    assert summary['target_buffered_bootstrap95'][0] > 1
    print('buffered target PASS', target_gain, 'weak 128px Up', weak['median_paired_speedup'])


if __name__ == '__main__':
    main()
