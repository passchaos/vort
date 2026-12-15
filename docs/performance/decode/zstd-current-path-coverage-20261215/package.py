"""Freeze completed diagnostics/profiles; build verification is archived separately."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import tarfile


def main(source, destination):
    files = sorted(p for p in source.rglob('*') if p.is_file() and 'verification' not in p.relative_to(source).parts
                   and '__pycache__' not in p.parts)
    values = {p.relative_to(source).as_posix(): p.read_bytes() for p in files}
    index = {name: dict(sha256=hashlib.sha256(data).hexdigest(), bytes=len(data)) for name, data in values.items()}
    values['internal-SHA256.json'] = (json.dumps(index, indent=2, sort_keys=True) + '\n').encode()
    with tarfile.open(destination, 'x:xz', preset=3) as archive:
        for name, data in sorted(values.items()):
            entry = tarfile.TarInfo('records/' + name)
            entry.size = len(data)
            entry.mode = 0o644
            archive.addfile(entry, io.BytesIO(data))
    result = dict(schema='vort.zstd-current-path-archive.v1', archive_sha256=hashlib.sha256(destination.read_bytes()).hexdigest(),
                  compressed_bytes=destination.stat().st_size, uncompressed_bytes=sum(map(len, values.values())),
                  members=len(values), indexed_files=len(index),
                  excludes='Build verification is captured separately after its terminal exit. Original corpus payloads and build caches are excluded.')
    destination.with_name('archive.json').write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps(result))


if __name__ == '__main__':
    os.sched_setaffinity(0, {0})
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('destination', type=Path)
    args = parser.parse_args()
    main(args.source, args.destination)
