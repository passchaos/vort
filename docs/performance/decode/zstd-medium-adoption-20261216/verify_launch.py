"""Externally record the real archive verifier/packer terminal result."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys


def sha(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for data in iter(lambda: stream.read(1 << 20), b""):
            digest.update(data)
    return digest.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("verify", "pack", "replay"))
    parser.add_argument("--capture", type=Path)
    parser.add_argument("--scratch", type=Path, default=Path("/tmp"))
    args = parser.parse_args()
    package = Path(__file__).resolve().parent
    argv = [sys.executable, "-B", str(package / "archive.py"), args.mode]
    if args.mode in ("verify", "pack"):
        if args.capture is None:
            raise ValueError("verify/pack require --capture")
        argv.append(str(args.capture.resolve()))
        if args.mode == "pack":
            argv.append(str(package))
    else:
        argv.extend((str(package), "--scratch", str(args.scratch.resolve())))
    prefix = package / ("archive-" + args.mode)
    marker, terminal = Path(str(prefix) + ".exit"), Path(str(prefix) + "-terminal.json")
    marker.unlink(missing_ok=True)
    terminal.unlink(missing_ok=True)
    stdout_path, stderr_path = [Path(str(prefix) + suffix) for suffix in (".stdout", ".stderr")]
    os.sched_setaffinity(0, {0})
    print(json.dumps(dict(event="archive-process-launch", argv=argv, stdout=str(stdout_path),
                          stderr=str(stderr_path))), flush=True)
    with stdout_path.open("wb") as stdout, stderr_path.open("wb") as stderr:
        process = subprocess.Popen(argv, cwd=package, stdout=stdout, stderr=stderr)
        returncode = process.wait()
    # These fields are written only after the actual child wait returned.
    data = dict(schema="vort.medium-archive-verifier-terminal.v1", argv=argv,
                pid=process.pid, returncode=returncode, waited_terminal=True,
                original_matrix_returncode=2, codec_samples_launched=0,
                verifier_sha256=sha(package / "archive.py"),
                stdout_sha256=sha(stdout_path), stderr_sha256=sha(stderr_path))
    terminal.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n")
    marker.write_text(str(returncode) + "\n")
    print(json.dumps(dict(event="archive-process-terminal", returncode=returncode,
                          terminal=str(terminal))), flush=True)
    return returncode if returncode >= 0 else 128 - returncode


if __name__ == "__main__":
    raise SystemExit(main())
