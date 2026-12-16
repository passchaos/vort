"""Record actual terminal exits of Python-only pack and fresh offline verifier."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parent


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['pack', 'verify'])
    args = parser.parse_args()
    os.sched_setaffinity(0, {0})
    name = args.action
    script = ROOT / (name + '.py')
    argv = [sys.executable, '-B', str(script)]
    if name == 'verify':
        argv += ['--package', str(ROOT), '--scratch', '/tmp']
    marker, terminal = ROOT / (name + '.exit'), ROOT / (name + '-terminal.json')
    marker.unlink(missing_ok=True)
    terminal.unlink(missing_ok=True)
    print(json.dumps(dict(event='offline-' + name + '-launch', argv=argv)), flush=True)
    with (ROOT / (name + '.stdout')).open('wb') as out, (ROOT / (name + '.stderr')).open('wb') as err:
        child = subprocess.run(argv, cwd=ROOT, stdout=out, stderr=err)
    data = dict(schema='vort.compact-cache-offline-terminal.v1', action=name, argv=argv,
                returncode=child.returncode, waited_terminal=True, native_processes_launched=0,
                codec_samples_launched=0, external_signals_sent=0,
                stdout_sha256=sha(ROOT / (name + '.stdout')), stderr_sha256=sha(ROOT / (name + '.stderr')),
                script_sha256=sha(script), recorder_sha256=sha(ROOT / 'verify-launch.py'), cpu_affinity=[0])
    terminal.write_text(json.dumps(data, indent=2, sort_keys=True) + '\n')
    marker.write_text(str(child.returncode) + '\n')
    print(json.dumps(dict(event='offline-' + name + '-actual-terminal', returncode=child.returncode)), flush=True)
    return child.returncode if child.returncode >= 0 else 128 - child.returncode


if __name__ == '__main__':
    raise SystemExit(main())
