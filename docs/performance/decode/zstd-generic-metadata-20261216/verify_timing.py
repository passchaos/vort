"""Verify and replay the complete Generic metadata timing capture."""

import ast
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile


def main():
    package = Path(__file__).resolve().parent
    with tempfile.TemporaryDirectory(prefix="vort-generic-timing-replay-") as directory:
        root = Path(directory)
        names = set()
        with tarfile.open(package / "timing.tar.xz", "r:xz") as archive:
            for member in archive:
                path = Path(member.name)
                assert member.isfile() and not path.is_absolute() and ".." not in path.parts
                assert member.name not in names
                names.add(member.name)
                target = root / path
                target.parent.mkdir(parents=True, exist_ok=True)
                with archive.extractfile(member) as source:
                    target.write_bytes(source.read())
        index = json.loads((root / "artifact-index.json").read_bytes())
        assert names == set(index) | {"artifact-index.json"}
        for name, identity in index.items():
            data = (root / name).read_bytes()
            assert len(data) == identity["bytes"]
            assert hashlib.sha256(data).hexdigest() == identity["sha256"], name
        assert (root / "timing.exit").read_text().strip() == "0"
        assert (root / "timing.stderr").stat().st_size == 0
        result = json.loads((root / "result.json").read_bytes())
        assert result == json.loads((package / "timing-result.json").read_bytes())
        assert ast.literal_eval((root / "timing.stdout").read_text().splitlines()[-1]) == {
            key: value for key, value in result.items() if key != "rows"
        }
        subprocess.run([sys.executable, "-B", str(root / "generic.py"), "replay"], check=True)
        print(f"Verified {len(index)} files, 144 public conditions and every timing receipt.")


if __name__ == "__main__":
    main()
