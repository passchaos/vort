"""Capture a real terminal for portable packing or offline Python verification."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parent
mode = sys.argv[1]
assert mode in ('pack', 'verify')
extra = sys.argv[2:]
assert not extra or (mode == 'verify' and extra == ['--base-only'])
os.sched_setaffinity(0, {0})
argv = ['taskset', '-c', '0', sys.executable, '-B', str(root / (mode + '.py'))] + extra
paths = [root / (mode + '.py'), root / 'pilot-dependency.py']
if mode == 'verify':
    (root / 'verify-input-SHA256SUMS').write_bytes((root / 'SHA256SUMS').read_bytes())
    paths += [root / name for name in ('producer_verify.py', 'public_verify.py', 'timing_verify.py', 'archive_io.py')]
    paths += [root / name for name in ('SHA256SUMS', 'archive.json', 'manifest.json')]
    paths += sorted(root.glob('raw.tar.xz.part???'))

def sha(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1 << 20), b''):
            digest.update(block)
    return digest.hexdigest()

before = {path.name: sha(path) for path in paths}
with (root / (mode + '.stdout')).open('xb') as stdout, (root / (mode + '.stderr')).open('xb') as stderr:
    child = subprocess.Popen(argv, cwd=root, stdout=stdout, stderr=stderr)
    print(json.dumps(dict(mode=mode, pid=child.pid, argv=argv)), flush=True)
    code = child.wait()
after = {path.name: sha(path) for path in paths}
record = dict(argv=argv, returncode=code, waited_terminal=True, input_files_before=before,
              input_files_after=after, input_files_equal=before == after,
              stdout_sha256=sha(root / (mode + '.stdout')), stderr_sha256=sha(root / (mode + '.stderr')),
              native_processes_launched=0, base_only=extra == ['--base-only'], scope='docs-only ' + mode + '; package and supplied canonical archive only')
(root / (mode + '-terminal.json')).write_text(json.dumps(record, sort_keys=True, indent=2) + '\n')
(root / (mode + '.exit')).write_text(str(code) + '\n')
if mode == 'verify' and code == 0:
    result = json.loads((root / 'verify.stdout').read_text())
    (root / 'verification.json').write_text(json.dumps(result, sort_keys=True, indent=2) + '\n')
print(json.dumps(record, indent=2), flush=True)
assert before == after
raise SystemExit(code)
