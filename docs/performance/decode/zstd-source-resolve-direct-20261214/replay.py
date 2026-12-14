"""Replay qualified and rejected Source direct-table measurements."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import subprocess
import sys
import tarfile
import tempfile


def read(path):
    return json.loads(path.read_bytes())


def replay(root):
    env = os.environ | {"PYTHONDONTWRITEBYTECODE": "1"}
    for stage in ("stability-direct-resolve-2", "stability-direct-resolve-3"):
        output = subprocess.check_output([sys.executable, str(root / "timing-prefix.py"),
                                          stage, "stability-ab.py"], cwd=root, env=env)
        assert json.loads(output) == read(root / (stage + "-prefix.json"))
    subprocess.run([sys.executable, str(root / "stability-ab.py"), "--out-dir",
                    str(root / "stability-direct-resolve-4"), "--replay"],
                   cwd=root, env=env, check=True, stdout=subprocess.DEVNULL)
    output = subprocess.check_output([sys.executable, str(root / "campaign-report.py")],
                                     cwd=root, env=env)
    result = json.loads(output)
    assert result == read(root / "aggregate.json")
    lane = result["ordinary-staged-pilot"]
    assert lane["complete"] and lane["rows"] == 6
    assert not lane["low"] and lane["decoder_deltas"] == [0]
    assert set(lane["wire_results"]) == {
        f"default-full/65536/zstd/{name}/full/{level}"
        for name, level in (("sao", 3), ("x-ray", 3), ("ooffice", 3),
                            ("mozilla", 3), ("xml", 19), ("nci", 19))}
    assert all(value == 0 for value in lane["callback_delta_total"].values())
    patch_sha = hashlib.sha256((root / "source.patch").read_bytes()).hexdigest()
    build = read(root / "candidate-build/candidate-build.json")
    assert build["source_patch_sha256"] == patch_sha
    assert hashlib.sha256((root / "candidate-build/candidate-source.patch").read_bytes()).hexdigest() == patch_sha
    assert hashlib.sha256((root / "candidate-build/candidate-build.log").read_bytes()).hexdigest() == build["log_sha256"]
    source = build["source"]
    assert hashlib.sha256(json.dumps(source["sha256"], sort_keys=True).encode()).hexdigest() == source["digest"]
    assert (root / "source.exit").read_text().strip() == "0"
    assert "126/126 tests passed" in (root / "source.log").read_text()
    assert (root / "build.exit").read_text().strip() == "0"
    assert (root / "pilot-4.exit").read_text().strip() == "0"
    for receipt in ("pilot-affinity-rejected", "pilot-2", "pilot-3"):
        assert (root / (receipt + ".exit")).read_text().strip() == "1"
    assert "Benchmark CPU is outside available affinity" in (root / "pilot-affinity-rejected.log").read_text()
    for stage in ("stability-direct-resolve", "stability-direct-resolve-2",
                  "stability-direct-resolve-3", "stability-direct-resolve-4"):
        isolation = read(root / (stage + "-isolation.json"))
        assert set(isolation["initial"]) == set(isolation["paused"]) == set(isolation["resumed"])
        assert all(value[0] in "TtZ" for value in isolation["paused"].values())
        assert all(value[0] not in "Tt" for value in isolation["resumed"].values())
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--check", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="vort-source-direct-replay-") as name:
        root = Path(name)
        with tarfile.open(args.archive) as archive:
            for member in archive:
                path = PurePosixPath(member.name)
                assert member.isfile() and not path.is_absolute() and ".." not in path.parts
                target = root.joinpath(*path.parts)
                assert not target.exists()
                target.parent.mkdir(parents=True, exist_ok=True)
                with archive.extractfile(member) as source:
                    target.write_bytes(source.read())
        result = replay(root)
    if args.check:
        assert result == read(args.check)
    lane = result["ordinary-staged-pilot"]
    print(json.dumps({"rows": lane["rows"], "geomean_ratio": lane["geomean_ratio"],
                      "conditional_ci95": lane["conditional_ci95"], "adopted": False}, indent=2))


if __name__ == "__main__":
    main()
