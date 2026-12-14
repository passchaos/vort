"""Pack completed SAO self-profile evidence; retain raw perf data, omit executable/corpus."""
import argparse
import io
import json
import os
from pathlib import Path
import shutil
import tarfile

from common import ORDER, PROBE_SHA, WIRE_SHA, origin_path, plan_check, read, require, sha, terminal, write

HERE = Path(__file__).resolve().parent
TOOLS = ('common.py', 'decode.py', 'symbolize.py', 'mapping.py', 'analyze.py', 'replay.py', 'pack.py', 'negative.py', 'source-group-rules.json')


def main(args):
    os.sched_setaffinity(0, {0}); origin = origin_path(args.origin); terminal(origin)
    plan, frozen = read(origin / 'plan.json'), read(origin / 'frozen.json'); plan_check(plan, frozen)
    require((HERE / 'analysis-v2.json').is_file(), 'Complete versioned six-draw analysis missing')
    files, originals, omissions = {}, {}, []

    def add(path, name):
        require(path.is_file() and not path.is_symlink() and name not in files, 'Invalid/duplicate profile member')
        data = path.read_bytes(); require(len(data) <= 128 * 1024**2 and data[:4] not in (b'\x7fELF', b'\0asm'), 'Binary/oversized profile member')
        files[name] = data; originals[str(path)] = sha(data)

    def tree(folder, prefix):
        for path in sorted(folder.iterdir()):
            name = prefix + '/' + path.name
            if path.is_symlink() or path.name in ('__pycache__', 'cache', '.zig-cache', '.git', 'bin', 'install'):
                omissions.append(name)
            elif path.is_dir():tree(path, name)
            elif path.suffix not in ('.o', '.wasm', '.wire', '.plain', '.pyc'):
                with path.open('rb') as source:header = source.read(4)
                if header not in (b'\x7fELF', b'\0asm'):add(path, name)

    tree(origin, 'origin')
    for life, draw in ORDER:
        label = life + '-draw' + str(draw); receipt = read(origin / (label + '-receipt.json'))
        add(Path(receipt['perf_data']), 'origin/' + label + '.data')
        require(sha(files['origin/' + label + '.data']) == receipt['perf_data_sha256'], 'Raw perf data identity differs')
    for folder in ('decoded', 'symbolized', 'source-snapshots', 'retention-cg', 'failed-analysis-01', 'failed-replay-01', 'rules-version1-provenance'):
        if (HERE / folder).is_dir():tree(HERE / folder, folder)
    for name in ('analysis.json', 'analysis-v2.json'):
        if (HERE / name).is_file():add(HERE / name, name)
    for path in sorted(HERE.iterdir()):
        if path.is_file() and path.name not in TOOLS and path.suffix in ('.log', '.exit', '.json') and path.name not in files:
            add(path, 'tool-receipts/' + path.name)
    for name in TOOLS:add(HERE / name, 'tools/' + name)
    if args.source_audit:
        tree(args.source_audit, 'source-only-audit')
        inventory, paths = [], {}
        for document in ('quantitative-eligibility.json', 'huf-priority.json'):
            audit = read(args.source_audit / document)
            fixture = audit.get('fixture', audit.get('sao', {}))
            require(fixture.get('wire_sha256') == WIRE_SHA, 'Source-only audit refers to a different SAO wire')
            for item in audit.get('inputs', audit.get('identities', [])):
                path = item['path']
                if path in paths:continue
                data = Path(path).read_bytes(); require(sha(data) == item['sha256'], 'Source-only audit input drift: ' + path)
                member = 'source-only-inputs/' + str(len(paths)) + '/' + Path(path).name
                add(Path(path), member); paths[path] = member
                inventory.append({'original_path': path, 'member': member, 'sha256': sha(data), 'bytes': len(data)})
        files['source-only-audit/inventory.json'] = json.dumps({'inputs': inventory,
            'scope': 'Source and census metadata only; no actual executor hits, dynamic copies, timings or profile attribution'}, indent=2).encode()
    source_root = args.source_root.resolve(strict=True)
    for name in ('evidence.py', 'matrix.py', 'fixtures.py', 'pmu_evidence.py'):
        add(source_root / 'tools/decode' / name, 'helpers/' + name)
    fixture = plan['task_templates']['cold']['fixture']; wire_path = Path(fixture['encoded_input_path'])
    require(sha(wire_path.read_bytes()) == fixture['encoded_sha256'] and sha(Path(frozen['probe']).read_bytes()) == PROBE_SHA,
            'Current native/wire identities changed')
    with wire_path.open('rb') as source:header = source.read(5)
    files['wire-header.json'] = json.dumps({'first_five_bytes': header.hex(), 'encoded_sha256': fixture['encoded_sha256'],
        'encoded_bytes': fixture['encoded_bytes'], 'input_bytes': fixture['input_bytes'], 'checksum_present': bool(header[4] & 4)}, indent=2).encode()
    require(sum(map(len, files.values())) <= 512 * 1024**2, 'Profile archive exceeds bounded replay memory')
    bundle = args.bundle.resolve(); bundle.mkdir(parents=True, exist_ok=True)
    require(not (bundle / 'raw.tar.xz').exists(), 'Profile archive exists')
    for name in TOOLS:
        if HERE / name != bundle / name:shutil.copyfile(HERE / name, bundle / name)
    write(bundle / 'archive-index.json', {'schema': 'vort.zstd.sao-self-profile-raw.v1',
        'files': {name: {'bytes': len(data), 'sha256': sha(data)} for name, data in files.items()},
        'omissions': omissions, 'scope': 'six whole-process raw-IP self-period profiles; no throughput adoption'})
    with tarfile.open(bundle / 'raw.tar.xz', 'w:xz', preset=1) as archive:
        for name, data in sorted(files.items()):
            member = tarfile.TarInfo(name); member.size = len(data); member.mode = 0o644; member.mtime = 0
            archive.addfile(member, io.BytesIO(data))
    require(all(sha(Path(path).read_bytes()) == digest for path, digest in originals.items()), 'Original profile artifacts changed during packing')
    print(json.dumps({'raw_members': len(files), 'raw_bytes': sum(map(len, files.values())),
        'archive_bytes': (bundle / 'raw.tar.xz').stat().st_size, 'archive_sha256': sha((bundle / 'raw.tar.xz').read_bytes())}))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--origin', type=Path)
    parser.add_argument('--source-root', type=Path, required=True)
    parser.add_argument('--bundle', type=Path, default=HERE / 'bundle')
    parser.add_argument('--source-audit', type=Path)
    main(parser.parse_args())
