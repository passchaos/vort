#!/usr/bin/env python3
"""Repeat every below-floor control and measure same-binary variation."""

import argparse
import json
import math
from pathlib import Path
import statistics
import subprocess

import pair


def screen(directory):
    manifest = json.loads((directory / "manifest.json").read_text())
    raw = map(json.loads, (directory / "raw.jsonl").read_text().splitlines())
    controls = []
    for record in raw:
        ratios = {mode: speed(record, mode) for mode in pair.IO_MODES}
        modes = {mode: ratio for mode, ratio in ratios.items() if ratio < 0.98}
        if modes:
            controls.append((dict(record["spec"], warmup=2), modes,
                             record["runs"][0]["result"]["wire_sha256"]))
    return manifest, controls


def speed(record, mode):
    return math.exp(statistics.mean(pair.row_samples(record, mode)))


def variant_manifest(manifest, kind):
    if kind == "AB":
        return manifest
    digest = manifest["probe_sha256"]["base"]
    return dict(manifest, probe_sha256={"base": digest, "candidate": digest})


def capture(directory, manifest, controls, corpus):
    cpu = manifest["cpu"]
    initial = pair.cpu_state(cpu)
    with (directory / "confirm.jsonl").open("x") as raw:
        for index, (row, _, _) in enumerate(controls):
            order = ("base", "candidate") if index % 2 == 0 else ("candidate", "base")
            kind_order = ("AB", "AA") if index % 2 == 0 else ("AA", "AB")
            records = {kind: {"spec": row, "runs": []} for kind in kind_order}
            for pair_index, kinds in enumerate((kind_order, tuple(reversed(kind_order)))):
                for kind in kinds:
                    for variant in order if pair_index == 0 else reversed(order):
                        binary = directory / (variant if kind == "AB" else "base")
                        args = dict(row, cpu=cpu, probe=binary, input=corpus / row["corpus_file"],
                                    pairs=pair.PROBE_PAIRS)
                        argv = [item.format_map(args) for item in pair.probe.COMMAND]
                        result = json.loads(subprocess.check_output(argv, text=True))
                        result["corpus_file"] = row["corpus_file"]
                        records[kind]["runs"].append({"variant": variant, "result": result})
            raw.write(json.dumps(records) + "\n")
            raw.flush()
    cpu_state = {"initial": initial, "final": pair.cpu_state(cpu)}
    (directory / "confirm-cpu-state.json").write_text(pair.probe.json_text(cpu_state))


def replay(directory, manifest, controls):
    rows = map(json.loads, (directory / "confirm.jsonl").read_text().splitlines())
    summary = []
    for index, (records, (row, modes, digest)) in enumerate(zip(rows, controls, strict=True)):
        for kind in ("AB", "AA"):
            pair.validate(records[kind], row, variant_manifest(manifest, kind), index)
            if any(run["result"]["wire_sha256"] != digest for run in records[kind]["runs"]):
                raise ValueError("confirmation differs from the first capture")
        for mode, original in modes.items():
            summary.append({"row": pair.probe.row_label(row), "mode": mode, "original_ab": original,
                            "repeat_ab": speed(records["AB"], mode), "repeat_aa": speed(records["AA"], mode)})
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--corpus", type=Path)
    args = parser.parse_args()
    pair.PROBE_PAIRS = pair.probe.PAIRS = 8
    manifest, controls = screen(args.directory)
    if args.corpus is not None:
        capture(args.directory, manifest, controls, args.corpus)
    print(pair.probe.json_text(replay(args.directory, manifest, controls)), end="")
