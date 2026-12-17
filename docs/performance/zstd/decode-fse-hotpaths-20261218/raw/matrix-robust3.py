"""Paired, single-core whole-frame diagnostic on the frozen Silesia wires."""
import argparse
import hashlib
import json
import pathlib
import subprocess
import time
import resource

ROWS = [
    ("nci", "65536", 19, "cold", 200),
    ("xml", "65536", 19, "cold", 200),
    ("sao", "full", 3, "cold", 2),
    ("sao", "full", 3, "prepared", 2),
    ("mozilla", "1048576", 3, "prepared", 12),
    ("dickens", "1048576", 3, "prepared", 12),
    ("x-ray", "65536", 19, "cold", 200),
    ("nci", "65536", 19, "prepared", 200),
]

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def ticks(cpu):
    for line in pathlib.Path("/proc/stat").read_text().splitlines():
        fields = line.split()
        if fields[0] == f"cpu{cpu}":
            return [int(value) for value in fields[1:9]]
    raise ValueError(cpu)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", type=pathlib.Path)
    parser.add_argument("candidate", type=pathlib.Path)
    parser.add_argument("fixtures", type=pathlib.Path)
    parser.add_argument("reference", type=pathlib.Path)
    parser.add_argument("out", type=pathlib.Path)
    parser.add_argument("--full", action="store_true", help="Compare all 144 fixed cold and prepared conditions")
    parser.add_argument("--medium", action="store_true", help="Include the earlier MR and OSDB regression controls")
    parser.add_argument("--cpu", type=int, default=15)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=False)
    topology = pathlib.Path(f"/sys/devices/system/cpu/cpu{args.cpu}/topology/thread_siblings_list")
    sibling, = set(map(int, topology.read_text().strip().split(","))) - {args.cpu}
    paths = {"B": args.base.resolve(), "C": args.candidate.resolve()}
    identities = {str(p): digest(p) for p in [*paths.values(), args.reference]}
    samples = []
    conditions = ROWS + ([("mr", "65536", 19, "cold", 200), ("osdb", "full", 19, "cold", 2)] if args.medium else [])
    if args.full:
        corpora = ("dickens", "mozilla", "mr", "nci", "ooffice", "osdb", "reymont", "samba", "sao", "webster", "x-ray", "xml")
        conditions = [(name, size, level, life, count)
                      for name in corpora for size, count in (("65536", 100), ("1048576", 12), ("full", 1))
                      for level in (3, 19) for life in ("cold", "prepared")]
        assert all((args.fixtures / f"{name}.{size}.zstd.{level}.wire").is_file() for name, size, level, _, _ in conditions)
    for visit in range(2):
        rows = conditions if visit == 0 else list(reversed(conditions))
        for name, size, level, lifecycle, iterations in rows:
            key = f"{name}.{size}.{level}.{lifecycle}"
            plain = args.fixtures / f"{name}.{size}.plain"
            wire = args.fixtures / f"{name}.{size}.zstd.{level}.wire"
            order = ("BCBC" if visit == 0 else "CBCB") if args.full else ("BCCB" if visit == 0 else "CBBC")
            for i, role in enumerate(order):
                out = args.out / f"{key}-{visit}-{i}-{role}.json"
                command = ["taskset", "-c", str(args.cpu), str(paths[role]), "--codec", "zstd",
                           "--input", str(plain), "--encoded-input", str(wire),
                           "--reference", str(args.reference), "--lifecycle", lifecycle,
                           "--iterations", str(iterations), "--warmup", "2", "--rounds", "6",
                           "--output", str(out)]
                for attempt in range(120):
                    before = ticks(sibling)
                    usage_before = resource.getrusage(resource.RUSAGE_CHILDREN)
                    start = time.time_ns()
                    run = subprocess.run(command, stdout=subprocess.DEVNULL, check=True)
                    end = time.time_ns()
                    usage_after = resource.getrusage(resource.RUSAGE_CHILDREN)
                    after = ticks(sibling)
                    report = json.loads(out.read_text())
                    vort_pairs = [p['vort_ns'] for p in report['pairs']]
                    ref_pairs = [p['reference_ns'] for p in report['pairs']]
                    cpu_ns = ((usage_after.ru_utime - usage_before.ru_utime) +
                              (usage_after.ru_stime - usage_before.ru_stime)) * 1e9
                    wall_ns = end - start
                    cpu_ratio = cpu_ns / wall_ns if wall_ns > 0 else 0.0
                    pair_ratio = max(max(vort_pairs) / min(vort_pairs),
                                     max(ref_pairs) / min(ref_pairs))
                    busy_before = sum(before[:8]) - before[3] - before[4]
                    busy_after = sum(after[:8]) - after[3] - after[4]
                    sibling_busy = busy_after - busy_before
                    if cpu_ratio >= 0.97 and pair_ratio <= 1.45 and sibling_busy <= 5:
                        break
                    out.unlink()
                    time.sleep(0.02)
                else:
                    raise RuntimeError(f"could not get clean sample for {out.name}")
                report = json.loads(out.read_text())
                assert report["input_sha256"] == digest(plain) and report["encoded_sha256"] == digest(wire)
                assert report["reference_version"] == "1.6.0"
                assert str(args.reference) in report["loaded_shared_library_paths"]
                assert all(report["validation"][k] for k in ("every_iteration_count","full_output_per_batch","guards_per_batch","input_unchanged_per_batch"))
                assert len(report["pairs"]) == 6
                samples.append(dict(row=key, visit=visit, position=i, role=role, report=out.name,
                                    command=command, returncode=run.returncode, start_ns=start,
                                    sibling_before=before, sibling_after=after))
            print(visit, key, flush=True)
    assert all(digest(pathlib.Path(path)) == value for path, value in identities.items())
    (args.out / "runs.json").write_text(json.dumps(dict(cpu=args.cpu, sibling=sibling, identities=identities, runs=samples), indent=2) + "\n")

if __name__ == "__main__":
    main()
