"""Decode terminal perf containers as raw sample IPs; never capture or run a probe."""
import argparse
import collections
import os
from pathlib import Path

from common import ORDER, PROBE_SHA, capture, origin_path, parse_raw, plan_check, read, recorded_samples, require, sha, terminal, write


def main(args):
    os.sched_setaffinity(0, {0}); origin = origin_path(args.origin); terminal(origin)
    plan, frozen = read(origin / 'plan.json'), read(origin / 'frozen.json'); plan_check(plan, frozen)
    require(sha(Path(frozen['probe']).read_bytes()) == PROBE_SHA, 'Actual native binary changed')
    output = args.out.resolve(); output.mkdir(parents=True, exist_ok=True)
    for life, draw in ORDER[args.start:args.limit]:
        label = life + '-draw' + str(draw); receipt = read(origin / (label + '-receipt.json'))
        data = Path(receipt['perf_data']); digest = sha(data.read_bytes())
        require(digest == receipt['perf_data_sha256'] and receipt['exit'] == 0 and receipt['validated'] is True,
                'Original perf container identity or validation differs')
        prefix = output / label
        text = capture(['perf', 'script', '-G', '-i', str(data), '-F', 'period,ip,sym,dso'], prefix)
        rows = parse_raw(text); expected = recorded_samples((origin / (label + '.log')).read_text())
        require(len(rows) == expected, 'Raw sample count disagrees with perf record stderr')
        require(sha(data.read_bytes()) == digest, 'Perf container changed during read-only decoding')
        dsos = collections.Counter(); symbols = collections.Counter()
        for row in rows:
            dsos[row['dso']] += row['period']
            if row['dso'] == frozen['probe']:symbols[row['symbol']] += row['period']
        summary = {'label': label, 'samples': len(rows), 'periods_all_dsos': sum(dsos.values()),
                   'dso_periods': dict(dsos), 'native_symbols': dict(symbols.most_common()),
                   'raw_perf_data_sha256': digest, 'raw_text_sha256': sha(text.encode()), 'raw_sample_IP_only': True}
        write(str(prefix) + '.summary.json', summary)
        print(label, summary['samples'], 'samples', 'allDSOperiods', summary['periods_all_dsos'], flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--origin', type=Path)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--limit', type=int, default=6, choices=(2, 6))
    parser.add_argument('--start', type=int, default=0, choices=(0, 2))
    main(parser.parse_args())
