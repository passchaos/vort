"""Archive the first terminal epoch and completed resumed count-low evidence."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile
import time

HERE = Path(__file__).resolve().parent
ALLOWED = {'.json', '.log', '.exit', '.py', '.txt', '.md', '.patch', '.zig', '.hex', '.stdout', '.stderr'}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def read(path):
    return json.loads(Path(path).read_bytes())


def file_hash(path):
    value = hashlib.sha256()
    with Path(path).open('rb') as source:
        for block in iter(lambda: source.read(1048576), b''):
            value.update(block)
    return value.hexdigest()


def json_bytes(value):
    return (json.dumps(value, indent=2, sort_keys=True) + '\n').encode()


def collect(files, root, prefix):
    for path in sorted(root.rglob('*')):
        if not path.is_file() or '__pycache__' in path.parts or path.name.endswith(('.pyc', '.lock', '.part', '.tmp')):
            continue
        assert not path.is_symlink() and (path.suffix in ALLOWED or path.name == 'SHA256SUMS'), path
        name = prefix + '/' + str(path.relative_to(root))
        assert name not in files
        files[name] = path.read_bytes()


def current_identity(root):
    candidate = read(root / 'candidate.json')
    frozen = read(root / 'frozen.json')
    source = read(root / 'complete-source.json')
    checkout = Path(source['path'])
    actual = subprocess.check_output(['git', 'ls-files', '--cached', '--others', '--exclude-standard', '-z', '--',
                                      'src', 'tools', 'build', 'build.zig', 'build.zig.zon'], cwd=checkout).decode().rstrip('\0').split('\0')
    assert set(actual) == set(source['sha256'])
    hashes = {name: file_hash(checkout / name) for name in sorted(actual)}
    assert hashes == source['sha256']
    assert digest(json.dumps(hashes, sort_keys=True).encode()) == source['digest']
    revision = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=checkout, text=True).strip()
    assert revision == candidate['source']['revision']
    probes = {'baseline': {'path': frozen['probe'], 'expected': frozen['probe_sha256']},
              'candidate': {'path': candidate['executable'], 'expected': candidate['executable_sha256']}}
    for identity in probes.values():
        identity['actual'] = file_hash(identity['path'])
        assert identity['actual'] == identity['expected']
    library = frozen['references']['zstd']
    lib_hash = file_hash(library['path'])
    assert lib_hash == library['file_sha256'][library['path']]
    fixtures = {}
    for task in frozen['tasks']:
        if task['fixture']['codec'] != 'zstd':
            continue
        f = task['fixture']
        for pkey, hkey in [('input_path', 'input_sha256'), ('encoded_input_path', 'encoded_sha256')]:
            path = f[pkey]
            if path not in fixtures:
                fixtures[path] = file_hash(path)
            assert fixtures[path] == f[hkey]
    equivalent = ['git', 'diff', '--exit-code', frozen['source']['revision'], revision, '--',
                  'src', 'tools', 'build', 'build.zig', 'build.zig.zon']
    check = subprocess.run(equivalent, cwd=checkout, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    assert check.returncode == 0
    producer = read(root / 'producer-manifest.json')
    for name, expected in producer['sha256'].items():
        assert file_hash(root / name) == expected, name
    identity = {'schema': 'vort.zstd.count-low-archive-current-identity.v1', 'checked_ns': time.time_ns(),
                'source_revision': revision, 'source_digest': source['digest'], 'source_files': len(hashes),
                'source_sha256': hashes, 'probes': probes, 'reference': library,
                'reference_actual_sha256': lib_hash, 'frozen_fixture_sha256': fixtures,
                'baseline_equivalence_argv': equivalent, 'baseline_equivalence_exit': check.returncode,
                'baseline_equivalence_stdout': check.stdout.decode(), 'baseline_equivalence_stderr': check.stderr.decode(),
                'producer_manifest_sha256': file_hash(root / 'producer-manifest.json'),
                'producer_digest': producer['digest'], 'signal_actions': [], 'probe_executions': 0,
                'source_status': subprocess.check_output(['git', 'status', '--porcelain=v1', '-uall'], cwd=checkout, text=True)}
    originals = {}
    for name in source['tracked_changed']:
        originals[name] = subprocess.check_output(['git', 'show', revision + ':' + name], cwd=checkout)
    tracked_patch = subprocess.check_output(['git', 'diff', '--binary', 'HEAD', '--', 'src', 'tools', 'build', 'build.zig', 'build.zig.zon'], cwd=checkout)
    return identity, originals, tracked_patch


def pack(root, destination, first):
    assert not destination.exists(), 'Destination already exists'
    summary = read(root / 'summary.json')
    assert summary['complete'] and summary['rows'] == 144 and (root / 'run.exit').read_text().strip() == '0', 'Final retimes remain incomplete'
    assert read(first / 'summary.json')['complete'] is False and (first / 'run.exit').read_text().strip() == '2'
    final_progress, old_progress = read(root / 'progress.json'), read(first / 'progress.json')
    assert final_progress['initial'] == old_progress['initial'], 'Initial observations changed on resume'
    assert all(final_progress['retests'][k] == v for k, v in old_progress['retests'].items()), 'Qualified old retimes changed'
    identity, originals, tracked_patch = current_identity(root)
    files = {}
    collect(files, root, 'producer')
    collect(files, first, 'first-run')
    collect(files, HERE / 'capture/pilot', 'pilot')
    for name, data in originals.items():
        files['baseline-snapshots/' + name] = data
    files['current-tracked-diff.patch'] = tracked_patch
    files['current-identity.json'] = json_bytes(identity)
    for name in ('wrapper-pidfd.json', 'capture.json', 'preterminal-verification.json',
                 'verification.command.json', 'verification.log', 'verification.exit',
                 'final-wrapper-pidfd.json', 'final-verification.command.json', 'final-verification.log', 'final-verification.exit'):
        path = HERE / name
        if path.is_file():
            files['archive-supervision/' + name] = path.read_bytes()
    for name in ('pack.py', 'replay.py'):
        files['archive-tools/' + name] = (HERE / name).read_bytes()
    origin = {'schema': 'vort.zstd.count-low-archive-provenance.v1', 'producer_root': str(root),
              'first_capture': str(first), 'first_run_exit': 2, 'final_run_exit': 0,
              'python_executable': next(iter(final_progress['attempts'].values()))['argv'][0],
              'source_digest': identity['source_digest'], 'producer_digest': identity['producer_digest'],
              'scope': 'Complete final 144-row matrix and every saved failed/rejected prior epoch, with separate seven-row pilot',
              'excluded': 'ELF, libraries, objects, caches, plaintext and compressed wire bytes; identities retained',
              'adopted': False, 'industry_leadership': False}
    files['archive-provenance.json'] = json_bytes(origin)
    inventory = {name: {'bytes': len(data), 'sha256': digest(data)} for name, data in sorted(files.items())}
    files['inventory.json'] = json_bytes(inventory)
    with tarfile.open(destination, 'w:xz', preset=1) as archive:
        for name, data in sorted(files.items()):
            member = tarfile.TarInfo(name)
            member.size, member.mode, member.mtime, member.uid, member.gid = len(data), 0o644, 0, 0, 0
            archive.addfile(member, io.BytesIO(data))
    return {'files': len(files), 'uncompressed_bytes': sum(len(data) for data in files.values()),
            'archive_bytes': destination.stat().st_size, 'sha256': file_hash(destination)}


if __name__ == '__main__':
    os.sched_setaffinity(0, {0})
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path)
    parser.add_argument('destination', type=Path)
    parser.add_argument('--first', type=Path, default=HERE / 'capture/producer')
    args = parser.parse_args()
    print(json.dumps(pack(args.root, args.destination, args.first), indent=2))
