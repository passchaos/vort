"""Replay the correctness and entry evidence for the unmeasured prototype."""

import hashlib
import importlib
import json
from pathlib import Path
import re
import sys
import tarfile
import tempfile


def read(path):
    return json.loads(path.read_bytes())


def sha(data):
    return hashlib.sha256(data).hexdigest()


def replay(root):
    handoff = read(root / "build-public-handoff-manifest.json")
    assert handoff["complete"] and not handoff["performance_claims"] and not handoff["timing_eligible"]
    assert all(code == 0 for code in handoff["build_terminal_returncodes"].values())
    for name, metadata in handoff["artifacts"].items():
        data = (root / name).read_bytes()
        assert len(data) == metadata["file_bytes"] and sha(data) == metadata["sha256"], name
    candidate = read(root / "candidate-manifest.json")
    assert not candidate["performance_measured"]
    for name, digest in candidate["candidate_sha256"].items():
        assert sha((root / "source-candidate" / name).read_bytes()) == digest
    for name, digest in read(root / "source-manifest.json")["sha256"].items():
        assert sha((root / "source-control" / name).read_bytes()) == digest

    public = root / "public-matrix"
    sys.path.insert(0, str(public))
    sys.path.insert(0, str(public / "helpers"))
    screen = importlib.import_module("screen")
    plan, frozen = read(public / "plan.json"), read(public / "native-frozen.json")
    assert sha((public / "native-frozen.json").read_bytes()) == plan["manifest_sha256"]
    tasks = {screen.task_id(task): task for task in frozen["tasks"]}
    assert len(tasks) == 144 and len(frozen["fixtures"]) == 72
    reports = {}
    for role in ("control", "candidate"):
        probe = plan["probes"][role]
        assert sha((root / role / "bin/vort-decode-compare").read_bytes()) == probe["sha256"]
        directory = public / "public" / role
        assert {path.name for path in directory.iterdir()} == {key + ".json" for key in tasks}
        for key, task in tasks.items():
            path = directory / (key + ".json")
            screen.verified_child(path, probe["path"], probe["sha256"], task,
                                  frozen["config"], frozen, True)
            reports[str(path.relative_to(public))] = sha(path.read_bytes())
    receipt = read(public / "public.json")
    assert receipt["complete"] and receipt["report_count"] == len(reports) == 288
    assert receipt["reports"] == reports and not receipt["timing_eligible"]
    terminal = read(public / "public-terminal.json")
    assert terminal["returncode"] == 0
    assert terminal["plan_sha256"] == sha((public / "plan.json").read_bytes())
    assert terminal["public_receipt_sha256"] == sha((public / "public.json").read_bytes())
    for suffix in ("stdout", "stderr"):
        assert terminal[suffix + "_sha256"] == sha((public / ("public." + suffix)).read_bytes())

    traces = read(root / "linked/index.json")
    counts = {}
    for key, metadata in traces["receipts"].items():
        data = (root / "linked" / metadata["file"]).read_bytes()
        assert len(data) == metadata["bytes"] and sha(data) == metadata["sha256"]
        saved = json.loads(data)
        assert saved["returncode"] == 0 and saved["stderr"] == ""
        assert "exited normally" in saved["stdout"]
        lines = re.findall(r"^(?:\(gdb\)\s*)*FINAL_COUNTS[^\n]*$", saved["stdout"], re.M)
        assert len(lines) == 1
        values = list(map(int, re.findall(r"=(\d+)", lines[0])))
        expected = 456 if key.endswith("_cold") else 684
        assert values and all(value == expected for value in values), (key, lines)
        witness = re.findall(r"FIRST_BODY[^\n]*bits=(\d+),(\d+),(\d+),(\d+) fourth_space=(\d+)", saved["stdout"])
        assert len(witness) == 1
        bits = list(map(int, witness[0]))
        assert min(bits[:4]) >= 241 and bits[4] >= 12
        role = "candidate" if key.startswith("candidate") else "control"
        assert saved["probe_sha256"] == plan["probes"][role]["sha256"]
        counts[key] = dict(entries=expected, entries_per_decode=228)
    assert len(counts) == 4
    print(json.dumps(dict(public_reports=len(reports), linked_traces=counts,
                          timing_eligible=False, adopted=False), sort_keys=True))


def main():
    package = Path(__file__).resolve().parent
    archive = package / "raw.tar.xz"
    metadata = read(package / "archive.json")
    assert archive.stat().st_size == metadata["archive_bytes"]
    assert sha(archive.read_bytes()) == metadata["archive_sha256"]
    assert not metadata["timing_eligible"] and not metadata["adopted"]
    with tempfile.TemporaryDirectory(prefix="vort-huf-window-registers-replay-") as directory:
        root = Path(directory)
        names = set()
        with tarfile.open(archive, "r:xz") as bundle:
            for member in bundle:
                name = Path(member.name)
                assert member.isfile() and member.name not in names
                assert not name.is_absolute() and ".." not in name.parts
                names.add(member.name)
                target = root / name
                target.parent.mkdir(parents=True, exist_ok=True)
                with bundle.extractfile(member) as source, target.open("xb") as output:
                    output.write(source.read())
        index = read(root / "artifact-index.json")
        assert names == set(index) | {"artifact-index.json"}
        assert len(index) == metadata["files"]
        for name, item in index.items():
            data = (root / name).read_bytes()
            assert len(data) == item["bytes"] and sha(data) == item["sha256"], name
        replay(root)
        print(f"Verified {len(index)} prototype archive members.")


if __name__ == "__main__":
    main()
