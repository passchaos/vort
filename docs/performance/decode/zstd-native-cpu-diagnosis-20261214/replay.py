"""Verify saved diagnostic reports and recompute decoded CPU/load summaries."""
import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import sys
import tarfile
import tempfile


def read(path):
    return json.loads(path.read_bytes())


def cycle_summary(text):
    pattern = re.compile(r"^\s*(\d+)\s+([0-9a-f]+)\s+(.*?)\s+\((.*)\)$")
    symbols, dsos = Counter(), Counter()
    samples = 0
    for line in text.splitlines():
        if not line.strip():
            continue
        match = pattern.fullmatch(line)
        assert match, line
        period, symbol, dso = int(match[1]), match[3], match[4]
        symbols[(dso, symbol)] += period
        dsos[dso] += period
        samples += 1
    total = sum(dsos.values())
    assert total > 0
    native = next(dso for dso in dsos if dso.endswith("/vort-decode-compare"))
    top = [{"dso": Path(dso).name, "symbol": symbol, "period": period,
            "all_sample_percent": 100 * period / total,
            "within_vort_binary_percent": 100 * period / dsos[native] if dso == native else None}
           for (dso, symbol), period in symbols.most_common(16)]
    return {"samples": samples, "total_period": total, "vort_binary_period": dsos[native],
            "dsos": dict(dsos), "top": top}


def load_summary(text):
    pattern = re.compile(r"^\s*([0-9a-f]+)\s+(\|.*?)\s+(\d+)\s+([0-9a-f]+)\s+(.*?)\s+\((.*)\)$")
    pcs = {"12b804c", "12b8051", "12b8f25", "12b8f2a", "12b8aa6", "12b7bf2"}
    levels, native_levels = Counter(), Counter()
    native_weights, hot = defaultdict(list), defaultdict(list)
    samples = 0
    for line in text.splitlines():
        if not line.strip():
            continue
        match = pattern.fullmatch(line)
        assert match, line
        level = re.search(r"\|LVL ([^|]*)", match[2]).group(1)
        weight, pc, symbol, dso = int(match[3]), match[4], match[5], match[6]
        samples += 1
        levels[level] += 1
        if dso.endswith("/vort-decode-compare"):
            native_levels[level] += 1
            native_weights[symbol].append((weight, level, pc))
            if pc in pcs:
                hot[pc].append((weight, level))
    return {"scope": "one draw; observed retired loads filtered at 30-cycle latency, includes warmup and validation",
            "samples": samples, "all_levels": dict(levels), "vort_binary_levels": dict(native_levels),
            "vort_symbols": {symbol: {"samples": len(values),
                "mean_weight": sum(weight for weight, _, _ in values) / len(values),
                "levels": dict(Counter(level for _, level, _ in values))}
                for symbol, values in native_weights.items()},
            "instruction_samples": {pc: {"samples": len(values),
                "mean_weight": sum(weight for weight, _ in values) / len(values),
                "levels": dict(Counter(level for _, level in values))}
                for pc, values in hot.items()}}


def replay(root):
    inventory = read(root / "inventory.json")
    assert {str(p.relative_to(root)) for p in root.rglob("*") if p.is_file()} == set(inventory) | {"inventory.json"}
    for name, expected in inventory.items():
        assert hashlib.sha256((root / name).read_bytes()).hexdigest() == expected, name
    metadata = read(root / "metadata.json")
    frozen = read(root / "native-frozen.json")
    assert metadata["probe_sha256"] == frozen["probe_sha256"]
    assert metadata["reference"] == frozen["references"]["zstd"]
    source = metadata["current_source"]
    assert hashlib.sha256(json.dumps(source["sha256"], sort_keys=True).encode()).hexdigest() == source["digest"]
    assert metadata["source_equivalence"]["exit_code"] == 0
    sys.path.insert(0, str(root / "tools/decode"))
    from evidence import validate_report
    from matrix import arguments, task_id
    tasks = {task_id(task): task for task in metadata["tasks"]}
    config = metadata["config"]
    result = {"cycles": {}, "filtered_loads": {}}
    for lane, children, key in [("cycles", 3, "cycles"), ("loads", 1, "filtered_loads")]:
        state = read(root / lane / "state.json")
        assert state["terminal"] and state["phase"] == "complete"
        expected_labels = {name + "-child" + str(child) for name in tasks for child in range(children)}
        assert {p.stem for p in (root / lane).glob("*.data")} == expected_labels
        assert {event["label"] for event in state["events"] if event["event"] == "diagnostic-complete"} == expected_labels
        for event in state["events"]:
            if event["event"] == "launch":
                assert event["gate_test_affinities"]
                assert all(not {7, 15} & set(cpus) for cpus in event["gate_test_affinities"].values())
        for label in sorted(expected_labels):
            prefix = root / lane / label
            assert Path(str(prefix) + ".exit").read_text().strip() == "0"
            task = tasks[label.rsplit("-child", 1)[0]]
            report = read(Path(str(prefix) + ".json"))
            validate_report(report, task, frozen | {"config": config}, verify_files=False)
            command = read(Path(str(prefix) + ".command.json"))
            suffix = ["taskset", "-c", "7"] + arguments(frozen["probe"], task, frozen["references"], config)
            assert command[-len(suffix):] == suffix
            assert command[:5] == ["perf", "record", "-q", "-F", "499"]
            if lane == "loads":
                assert "cpu/mem-loads,ldlat=30/P" in command and "-d" in command and "-W" in command
            decoded = Path(str(prefix) + "-samples.txt").read_text()
            result[key][label] = cycle_summary(decoded) if lane == "cycles" else load_summary(decoded)
        assert result[key] == read(root / lane / "sample-summary.json")
    cancel = read(root / "cancellation/debug-cancel.json")
    assert cancel["candidate_adopted"] is False and cancel["candidate_over_baseline"] < 1.03
    assert cancel["leaf_terminal_observed"] and cancel["helper_terminal_observed"]
    assert cancel["full_validation_success"] is False
    assert (root / "cancellation/full.exit").read_text().strip() == "1"
    assert "terminated with signal KILL" in (root / "cancellation/full.log").read_text()
    assert hashlib.sha256((root / "cancellation/source.patch").read_bytes()).hexdigest() == cancel["source_patch_sha256"]
    assert result == read(root / "summary.json")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--check", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="vort-cpu-diagnosis-replay-") as directory:
        root = Path(directory)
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
    print(json.dumps({"cycle_profiles": len(result["cycles"]), "filtered_load_profiles": len(result["filtered_loads"]),
                      "cycle_samples": sum(row["samples"] for row in result["cycles"].values()),
                      "filtered_load_samples": sum(row["samples"] for row in result["filtered_loads"].values()),
                      "performance_acceptance": False}, indent=2))


if __name__ == "__main__":
    main()
