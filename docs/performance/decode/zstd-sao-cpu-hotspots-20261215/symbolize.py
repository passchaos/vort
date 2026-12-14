"""Read all unique sampled native PCs through addr2line with the exact f49 binary."""
import argparse
import os
from pathlib import Path
import struct

from common import ORDER, PROBE_SHA, capture, origin_path, parse_raw, plan_check, read, require, sha, terminal, write


def main(args):
    os.sched_setaffinity(0, {0}); origin = origin_path(args.origin); terminal(origin)
    plan, frozen = read(origin / 'plan.json'), read(origin / 'frozen.json'); plan_check(plan, frozen)
    probe = Path(frozen['probe']); binary = probe.read_bytes()
    require(sha(binary) == PROBE_SHA and binary[:4] == b'\x7fELF' and struct.unpack_from('<H', binary, 16)[0] == 2,
            'Native binary identity or raw-PC ET_EXEC contract differs')
    require((origin / 'source-equivalence.exit').read_text().strip() == '0' and
            (origin / 'source-equivalence.diff').read_bytes() == b'', 'Main source is not f49-equivalent')
    ips = set()
    for life, draw in ORDER:
        label = life + '-draw' + str(draw)
        rows = parse_raw((args.decoded / (label + '.stdout')).read_text())
        ips.update(row['ip'] for row in rows if row['dso'] == frozen['probe'])
    ordered = sorted(ips, key=lambda value: int(value, 16)); require(bool(ordered), 'No sampled native PCs')
    args.out.mkdir(parents=True, exist_ok=True)
    chunks = []
    for index in range(0, len(ordered), 256):
        selected = ordered[index:index + 256]; prefix = args.out / ('addr2line-' + str(index // 256))
        capture(['addr2line', '-a', '-f', '-i', '-e', str(probe), *selected], prefix)
        chunks.append({'prefix': prefix.name, 'ips': selected})
        print(prefix.name, len(selected), 'native PCs', flush=True)
    require(sha(probe.read_bytes()) == PROBE_SHA, 'Native binary changed during address mapping')
    write(args.out / 'mapping-plan.json', {'schema': 'vort.zstd.sao-address-mapping-plan.v1',
        'probe': str(probe), 'probe_sha256': PROBE_SHA, 'elf_type': 'ET_EXEC', 'all_unique_native_sample_ips': ordered,
        'chunks': chunks, 'source_equivalence_exit': 0, 'raw_IP_no_load_bias_required': True})


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--origin', type=Path)
    parser.add_argument('--decoded', type=Path, required=True)
    parser.add_argument('--out', type=Path, required=True)
    main(parser.parse_args())
