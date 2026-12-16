"""Replay the archived active-table correctness evidence without codecs."""

import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile


def main():
    package = Path(__file__).resolve().parent
    metadata = json.loads((package / "archive.json").read_bytes())
    archive_path = package / "raw.tar.xz"
    data = archive_path.read_bytes()
    assert len(data) == metadata["bytes"]
    assert hashlib.sha256(data).hexdigest() == metadata["archive_sha256"]
    assert metadata["no_performance_claim"]
    assert metadata["candidate_live_conditions"] == metadata["control_replayed_conditions"] == 144
    assert metadata["public_reports"] == 288
    with tempfile.TemporaryDirectory(prefix="vort-active-table-replay-") as directory:
        root = Path(directory)
        names = set()
        with tarfile.open(archive_path, "r:xz") as archive:
            for member in archive:
                name = Path(member.name)
                assert member.isfile() and member.name not in names
                assert not name.is_absolute() and ".." not in name.parts
                names.add(member.name)
                target = root / name
                target.parent.mkdir(parents=True, exist_ok=True)
                with archive.extractfile(member) as source, target.open("xb") as output:
                    output.write(source.read())
        assert names - {"MEMBER_SHA256SUMS"} == set(metadata["members"]) - {"MEMBER_SHA256SUMS"}
        for name, digest in metadata["members"].items():
            assert hashlib.sha256((root / name).read_bytes()).hexdigest() == digest, name
        assert hashlib.sha256((root / "MEMBER_SHA256SUMS").read_bytes()).hexdigest() == metadata["member_sha256s_sha256"]
        subprocess.run([sys.executable, "-B", str(root / "offline/replay.py")], cwd=root, check=True)
        captured = json.loads((root / "matched-evidence.json").read_bytes())
        assert captured == json.loads((package / "matched-evidence.json").read_bytes())
        print(f"Verified {len(names)} archive members and 288 public reports; no performance claim.")


if __name__ == "__main__":
    main()
