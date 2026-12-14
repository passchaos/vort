"""Pack v3 source projection as a self-contained child of the unchanged v2 archive."""
import argparse
import io
import json
import os
from pathlib import Path
import shutil
import tarfile

from lineage import require, sha

HERE = Path(__file__).resolve().parent
TOOLS = ('pack.py', 'replay.py', 'lineage.py', 'pipeline.py', 'projection.py', 'projection-policy.json', 'negative.py')


def main(args):
    os.sched_setaffinity(0, {0}); parent = args.parent.resolve(strict=True)
    require((parent / 'replay.exit').read_text().strip() == '0' and (parent / 'negative-tests.exit').read_text().strip() == '0',
            'Parent v2 verification not terminal zero')
    data = (parent / 'raw.tar.xz').read_bytes(); index = (parent / 'archive-index.json').read_bytes()
    lineage = {'schema': 'vort.zstd.sao-v3-parent-lineage.v1', 'parent_archive_sha256': sha(data),
               'parent_index_sha256': sha(index), 'parent_archive_bytes': len(data), 'parent_generation': 'immutable v2',
               'parent_replay_exit': 0, 'parent_negative_exit': 0, 'new_capture_or_binary_or_source_edits': False}
    files = {'parent-v2/raw.tar.xz': data, 'parent-v2/archive-index.json': index,
             'lineage.json': json.dumps(lineage, indent=2).encode(), 'analysis-v3.json': (HERE / 'analysis-v3.json').read_bytes()}
    for name in TOOLS:files['tools/' + name] = (HERE / name).read_bytes()
    for path in HERE.iterdir():
        if path.is_file() and path.suffix in ('.log', '.exit', '.json') and path.name not in TOOLS and path.name != 'analysis-v3.json':
            files['tool-receipts/' + path.name] = path.read_bytes()
    bundle = args.bundle.resolve(); bundle.mkdir(parents=True, exist_ok=True)
    require(not (bundle / 'raw.tar.xz').exists() and not (bundle / 'archive-index.json').exists(), 'V3 bundle exists')
    for name in TOOLS:
        if HERE / name != bundle / name:shutil.copyfile(HERE / name, bundle / name)
    with (bundle / 'archive-index.json').open('x') as output:
        json.dump({'schema': 'vort.zstd.sao-v3-projection-raw.v1', 'files': {name: {'bytes': len(value), 'sha256': sha(value)}
                   for name, value in files.items()}, 'parent_lineage': lineage}, output, indent=2); output.write('\n')
    with tarfile.open(bundle / 'raw.tar.xz', 'w:xz', preset=1) as archive:
        for name, value in sorted(files.items()):
            member = tarfile.TarInfo(name); member.size = len(value); member.mode = 0o644; member.mtime = 0
            archive.addfile(member, io.BytesIO(value))
    require((parent / 'raw.tar.xz').read_bytes() == data and (parent / 'archive-index.json').read_bytes() == index,
            'Immutable parent archive/index changed')
    print(json.dumps({'child_archive_sha256': sha((bundle / 'raw.tar.xz').read_bytes()), 'child_archive_bytes': (bundle / 'raw.tar.xz').stat().st_size,
                      'parent_archive_sha256': lineage['parent_archive_sha256']}))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--parent', type=Path, required=True)
    parser.add_argument('--bundle', type=Path, required=True)
    main(parser.parse_args())
