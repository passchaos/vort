"""Pack the separate terminal copy8 census, excluding corpus, binaries and caches."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import tarfile

from replay import require, sha, verify

HERE = Path(__file__).resolve().parent


def main(args):
    os.sched_setaffinity(0, {0}); validation = args.validation.resolve(strict=True)
    require((validation / (args.build_label + '.exit')).read_text().strip() == (validation / (args.run_label + '.exit')).read_text().strip() == '0',
            'Census/build not terminal zero')
    command = json.loads((validation / (args.run_label + '.command.json')).read_bytes())
    manifest_path = args.manifest or Path(command[command.index('--manifest') + 1])
    report_path = args.report or Path(command[command.index('--json') + 1])
    manifest = json.loads(manifest_path.read_bytes()); executable = json.loads((validation / args.executable_name).read_bytes())
    plan = json.loads((validation / 'plan.json').read_bytes())
    receipt = json.loads((validation / args.source_prefix / 'static-receipt.json').read_bytes())
    expected = {executable['path']: executable['sha256'], str(manifest_path): sha(manifest_path.read_bytes())}
    first = json.loads((validation / 'first-binary-preservation.json').read_bytes())
    expected[first['preserved_binary']] = first['sha256']
    for name, identity in receipt['source_files'].items():
        expected[str(Path(plan['source']) / name)] = identity['sha256']
    for fixture in manifest['fixtures']:
        if fixture['codec'] == 'zstd':
            expected[fixture['input_path']] = fixture['input_sha256']; expected[fixture['encoded_input_path']] = fixture['encoded_sha256']
    before = {path: sha(Path(path).read_bytes()) for path in expected}; require(before == expected, 'Census live identity differs')
    files, original = {}, {}

    def add(path, name):
        require(not path.is_symlink() and name not in files, 'Invalid diagnostic input')
        data = path.read_bytes(); require(len(data) <= 16 * 1024**2 and data[:4] not in (b'\x7fELF', b'\0asm'), 'Binary/oversized diagnostic input')
        files[name] = data; original[str(path)] = sha(data)

    def tree(folder, prefix):
        for path in sorted(folder.iterdir()):
            if path.is_symlink() or path.name in ('cache', 'install', 'bin', '__pycache__', '.zig-cache', '.git'):
                continue
            if path.is_dir():tree(path, prefix + '/' + path.name)
            elif path.suffix not in ('.o', '.so', '.a', '.bin', '.wire', '.plain', '.data', '.pyc'):
                with path.open('rb') as stream:header = stream.read(4)
                if header not in (b'\x7fELF', b'\0asm'):add(path, prefix + '/' + path.name)

    tree(validation, 'validation'); add(manifest_path, 'manifest.json'); add(report_path, 'report.json')
    for name in ('pack.py', 'replay.py', 'source_proof.py'):add(HERE / name, 'tools/' + name)
    after = {path: sha(Path(path).read_bytes()) for path in expected}; require(after == before, 'Census identity drift during packing')
    files['identities.json'] = json.dumps({'before': before, 'after': after, 'expected': expected,
        'run_label': args.run_label, 'build_label': args.build_label,
        'executable_name': args.executable_name, 'source_prefix': args.source_prefix}, indent=2).encode()
    verify(files)
    bundle = args.bundle.resolve(); bundle.mkdir(parents=True, exist_ok=True)
    require(not (bundle / 'raw.tar.xz').exists(), 'Diagnostic archive exists')
    for name in ('pack.py', 'replay.py', 'source_proof.py'):
        if HERE / name != bundle / name:shutil.copyfile(HERE / name, bundle / name)
    with (bundle / 'archive-index.json').open('x') as output:
        json.dump({'schema': 'vort.zstd.short-distance-census-raw.v1',
                   'files': {name: {'bytes': len(data), 'sha256': sha(data)} for name, data in files.items()},
                   'timing_eligible': False, 'scope': 'Separate copy8 diagnostic source and sequence-shape census'}, output, indent=2)
        output.write('\n')
    with tarfile.open(bundle / 'raw.tar.xz', 'w:xz', preset=1) as archive:
        for name, data in sorted(files.items()):
            member = tarfile.TarInfo(name); member.size = len(data); member.mode = 0o644; member.mtime = 0
            archive.addfile(member, io.BytesIO(data))
    require(all(sha(Path(path).read_bytes()) == digest for path, digest in expected.items()) and
            all(sha(Path(path).read_bytes()) == digest for path, digest in original.items()), 'Diagnostic inputs changed during archive emission')
    print(json.dumps({'archive_files': len(files), 'archive_sha256': sha((bundle / 'raw.tar.xz').read_bytes()), 'timing_eligible': False}))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--validation', type=Path, required=True)
    parser.add_argument('--bundle', type=Path, default=HERE)
    parser.add_argument('--manifest', type=Path)
    parser.add_argument('--report', type=Path)
    parser.add_argument('--run-label', default='census', help='successful run receipt label; failed receipts remain preserved')
    parser.add_argument('--build-label', default='build')
    parser.add_argument('--executable-name', default='corrected-executable.json')
    parser.add_argument('--source-prefix', default='corrected-source')
    main(parser.parse_args())
