"""Bundle the three sealed diagnostics. BSDIFF40 encoding is needed only for packing."""
import argparse
import gzip
import io
import json
from pathlib import Path
import subprocess
import tarfile
from tempfile import TemporaryDirectory

from assets import Published, checked, members, sha, zstd_delta

GROUPS = {
    'capacity': 'zstd-step-sequence-capacity-20261223',
    'history': 'zstd-push-block-history-coverage-20261223',
    'fallthrough': 'zstd-push-sequence-fallthrough-20261223',
}


def archive(target, blobs):
    with target.open('xb') as out, tarfile.open(fileobj=out, mode='w:xz', preset=5) as stream:
        for name, blob in sorted(blobs.items()):
            header = tarfile.TarInfo(name)
            header.size = len(blob)
            stream.addfile(header, io.BytesIO(blob))


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--data', type=Path, required=True)
    p.add_argument('--siblings', type=Path, required=True)
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--bsdiff', default='bsdiff')
    args = p.parse_args()
    records = {}
    originals = {}
    seals = {}
    for group, dirname in GROUPS.items():
        folder = args.data/dirname
        manifest = (folder/'SHA256SUMS').read_bytes()
        records[group+'/SHA256SUMS'] = manifest
        seals[group] = {'directory': dirname, 'manifest_sha256': sha(manifest)}
        for line in manifest.decode().splitlines():
            digest, filename = line.split(maxsplit=1)
            originals[group+'/'+filename] = checked((folder/filename).read_bytes(), digest)
    records.update(originals)
    with TemporaryDirectory() as scratch:
        tmp = Path(scratch)
        public, _, _ = Published(args.siblings).recover(tmp)
        raw = members(records.pop('capacity/observer.tar.xz'))
        images = {'capacity': raw.pop('study.so'), 'counter_runner': raw.pop('runner.so')}
        assert set(raw) == {'bridge.zig', 'count-only.c'}
        records.update({'capacity/archive/'+name: blob for name, blob in raw.items()})
        assert gzip.decompress(records.pop('capacity/huffman-object.o.gz')) == public['capacity_huf']
        images['history'] = gzip.decompress(records.pop('history/observer.so.gz'))
        images['pmu_runner'] = gzip.decompress(records.pop('fallthrough/runner.so.gz'))
        images['fallthrough'] = zstd_delta(public['base'], records.pop('fallthrough/candidate-image.zst'), tmp)
        index = {'studies': seals, 'public': {n: sha(b) for n,b in public.items()}, 'images': {}}
        payload = {}
        basis_name = {'capacity': 'base', 'history': 'capacity', 'fallthrough': 'base'}
        for name, data in images.items():
            node = {'bytes': len(data), 'sha256': sha(data)}
            if name in basis_name:
                anchor = basis_name[name]
                (tmp/'anchor').write_bytes((images | public)[anchor])
                (tmp/'image').write_bytes(data)
                subprocess.run([args.bsdiff, tmp/'anchor', tmp/'image', tmp/'patch'], check=True)
                node.update(basis=anchor, member=name+'.bsdiff')
                payload[node['member']] = (tmp/'patch').read_bytes()
            else:
                node['member'] = name+'.so'
                payload[node['member']] = data
            index['images'][name] = node
        archive(args.out/'images.tar.xz', payload)
        archive(args.out/'records.tar.xz', records)
        with (args.out/'identity.json').open('x') as meta:
            json.dump(index, meta, indent=2)
            meta.write('\n')


if __name__ == '__main__':
    main()
