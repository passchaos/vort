"""Archive the terminal campaign; never build, sample, or change its inputs."""
from datetime import datetime
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile
from zoneinfo import ZoneInfo

OUT = Path(__file__).resolve().parent
SOURCE = Path('/tmp/vort-zstd-combined-aligned-current.Xv6BPt')
V2 = SOURCE / 'repair-controls-v2'
CHECKOUT = Path((SOURCE / 'worktree.txt').read_text().strip())
SOURCE_GATE = Path('/tmp/vort-zstd-dual-page-current.Kb6pe0')
NOALIAS = Path('/tmp/vort-zstd-medium-noalias-release.lqnwlcb2')


def digest(data):
    return hashlib.sha256(data).hexdigest()


def main():
    os.sched_setaffinity(0, {0})
    assert not (OUT / 'raw.tar.gz').exists(), 'Refuse to replace an archive'
    checkpoint = json.loads((V2 / 'checkpoint.json').read_bytes())
    state = json.loads((V2 / 'queue-state.json').read_bytes())
    assert state['terminal'] and state['phase'] == 'complete' and not state['acceptance_complete']
    assert all((V2 / (phase + '.exit')).read_text().strip() == '0' for phase in ('controls', 'retime'))
    before = {}
    files, dirs, links, omitted = {}, set(), {}, []

    def add(path, name):
        content = path.read_bytes()
        assert name not in files
        files[name] = content
        before[str(path)] = digest(content)

    def tree(path, name):
        dirs.add(name)
        for entry in sorted(path.iterdir()):
            target = name + '/' + entry.name
            if entry.is_symlink():
                omitted.append({'path': target, 'target': os.readlink(entry),
                                'reason': 'Historical symlink; no executable or external payload copied'})
            elif entry.is_dir():
                if entry.name != '__pycache__':
                    tree(entry, target)
            elif entry.is_file():
                add(entry, target)

    for entry in sorted(SOURCE.iterdir()):
        if entry.is_file() and not entry.is_symlink():
            add(entry, 'original/' + entry.name)
    for name in ('ordinary-staged', 'ordinary-staged-resume-1', 'buffered-history', 'baseline-build'):
        tree(SOURCE / name, 'original/' + name)
    tree(SOURCE / 'repair-controls', 'v1')
    tree(V2, 'v2')
    build = SOURCE / 'candidate-build'
    for entry in sorted(build.iterdir()):
        if entry.is_file() and not entry.is_symlink():
            add(entry, 'build-candidate/' + entry.name)
    for name in ('evidence.py', 'fixtures.py', 'matrix.py', 'zstd_source_sink_matrix.py', 'pmu_evidence.py'):
        add(CHECKOUT / 'tools/decode' / name, 'helpers/' + name)
    for name in ('whole-repository.command.json', 'whole-repository.exit', 'whole-repository.log',
                 'full-release-queue.py', 'full-release-queue.log', 'full-release-queue.exit',
                 'release-revision.txt', 'post-gate-rebased-revision.txt', 'candidate.patch', 'worktree.txt'):
        if (SOURCE_GATE / name).is_file():
            add(SOURCE_GATE / name, 'gates/source-release/' + name)
    for name in ('debug-cancel.json', 'full.command.json', 'full.exit', 'full.log',
                 'performance-hold.py', 'performance-hold.json'):
        if (NOALIAS / name).is_file():
            add(NOALIAS / name, 'gates/noalias-debug/' + name)
    baseline = json.loads(files['original/baseline-build/candidate-build.json'])
    candidate = json.loads(files['build-candidate/candidate-build.json'])
    changed = sorted(name for name in set(baseline['source']['sha256']) | set(candidate['source']['sha256'])
                     if name.startswith('src/') and baseline['source']['sha256'].get(name) != candidate['source']['sha256'].get(name))
    source_audit = []
    for name in changed:
        source = CHECKOUT / name
        if source.is_file():
            assert digest(source.read_bytes()) == candidate['source']['sha256'][name]
            add(source, 'source-audit/candidate/' + name)
        command = ['git', 'show', baseline['source']['revision'] + ':' + name]
        run = subprocess.run(command, cwd=CHECKOUT, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if run.returncode == 0:
            files['source-audit/baseline/' + name] = run.stdout
            assert digest(run.stdout) == baseline['source']['sha256'][name]
        source_audit.append({'path': name, 'candidate_sha256': candidate['source']['sha256'].get(name),
                             'baseline_sha256': baseline['source']['sha256'].get(name),
                             'baseline_snapshot_present': run.returncode == 0})
    links['original/candidate-build'] = 'build-candidate'
    for prefix in ('v1', 'v2'):
        links[prefix + '/candidate-build'] = 'build-candidate'
        links[prefix + '/baseline-build'] = 'original/baseline-build'
        links[prefix + '/frozen.json'] = 'original/frozen.json'
        links[prefix + '/ordinary-staged-prefix.json'] = 'original/ordinary-staged-prefix.json'
        for name in ('ordinary-staged', 'ordinary-staged-resume-1', 'buffered-history'):
            links[prefix + '/' + name] = 'original/' + name
    protected = []
    for name, expected in checkpoint['protected_sha256'].items():
        archived = 'original/' + name
        live = digest((SOURCE / name).read_bytes())
        assert live == expected == digest(files[archived])
        protected.append({'path': name, 'sha256': expected, 'archive_path': archived, 'unchanged': True})
    v1_protected = []
    for name, identity in checkpoint['v1_protected'].items():
        source = SOURCE / name
        archived = 'v1' + name.removeprefix('repair-controls') if name.startswith('repair-controls/') else 'original/' + name
        if 'symlink' in identity:
            assert source.is_symlink() and os.readlink(source) == identity['symlink']
        else:
            assert digest(source.read_bytes()) == identity['sha256'] == digest(files[archived])
        v1_protected.append({'path': name, 'archive_path': archived, **identity, 'unchanged': True})
    original_ledger = json.loads(files['original/campaigns.json'])
    final_ledger = json.loads(files['v2/campaigns.json'])
    assert all(final_ledger[name] == lane for name, lane in original_ledger.items())
    protection = {'original_protected': protected, 'v1_protected': v1_protected,
                  'target_ledger_unchanged': True, 'target_rows': 48,
                  'proof_scope': 'Initial checkpoint hashes, exact ledger entries, raw row child hashes, and unchanged published target estimates',
                  'target_samples_rerun': False, 'archive_does_not_modify_inputs': True}
    (OUT / 'protection.json').write_text(json.dumps(protection, indent=2, sort_keys=True) + '\n')
    (OUT / 'aggregate.json').write_bytes(files['v2/aggregate.json'])
    (OUT / 'source-audit.json').write_text(json.dumps(source_audit, indent=2) + '\n')
    index = {'schema': 'vort.aligned-source-archive.v1',
             'generated_at': datetime.now(ZoneInfo('Asia/Shanghai')).isoformat(),
             'source_root': str(SOURCE), 'files': {name: {'sha256': digest(data), 'bytes': len(data)} for name, data in sorted(files.items())},
             'directories': sorted(dirs), 'virtual_links': links, 'omitted_symlinks': omitted,
             'binary_executables_and_corpus_payloads_required_for_replay': False}
    (OUT / 'archive-index.json').write_text(json.dumps(index, indent=2, sort_keys=True) + '\n')
    with (OUT / 'raw.tar.gz').open('wb') as destination:
        with gzip.GzipFile(filename='', mode='wb', fileobj=destination, mtime=0) as compressed:
            with tarfile.open(fileobj=compressed, mode='w') as archive:
                for name, data in sorted(files.items()):
                    header = tarfile.TarInfo(name)
                    header.size = len(data)
                    header.mode, header.mtime, header.uid, header.gid = 0o644, 0, 0, 0
                    archive.addfile(header, io.BytesIO(data))
    assert all(digest(Path(path).read_bytes()) == expected for path, expected in before.items())
    print(json.dumps({'archived_files': len(files), 'raw_bytes': sum(map(len, files.values())),
                      'compressed_bytes': (OUT / 'raw.tar.gz').stat().st_size,
                      'original_protected': len(protected), 'v1_protected': len(v1_protected)}))


if __name__ == '__main__':
    main()
