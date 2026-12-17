"""Verify identities, ordering, full-output checks and recompute each throughput ratio."""
import argparse
from collections import Counter, defaultdict
import io
import json
import lzma
from pathlib import Path
from statistics import geometric_mean, median
import re
import tarfile

PACKAGE = Path(__file__).resolve().parent
RUNS = {"screen": (8, 4), "medium": (10, 4), "full": (144, 2), "sao-full": (144, 2)}


def verify_scope(archive, epoch, count, roles_per_visit, fixtures, identities):
    def read(name):
        return json.load(archive.extractfile(f"{epoch}/{name}"))

    ledger = read("runs.json")
    variant = {"screen": "variant", "medium": "combined", "full": "combined", "sao-full": "sao", "short-screen": "short"}[epoch]
    probes = (identities["portable" if epoch == "short-screen" else "base"], identities[variant])
    assert set(ledger["identities"].values()) == {*probes, identities["reference"]}
    assert (ledger["cpu"], ledger["sibling"]) == (15, 7)
    rows = defaultdict(list)
    unique = set()
    for run in ledger["runs"]:
        name = run["report"]
        assert name not in unique and run["returncode"] == 0
        unique.add(name)
        data = read(name)
        corpus, size, level, lifecycle = run["row"].split(".")
        fixture = fixtures[(corpus, size, int(level))]
        assert data["codec"] == "zstd" and data["lifecycle"] == lifecycle
        assert data["lifecycle_match"] == f"matched-{lifecycle}"
        assert data["reference_version"] == "1.6.0"
        assert len(data["reference_paths"]) == 1
        ref, = data["reference_paths"]
        assert ref in data["loaded_shared_library_paths"] and ledger["identities"][ref] == identities["reference"]
        assert all(data[key] == fixture[key] for key in ("encoded_sha256", "input_sha256", "encoded_bytes", "input_bytes"))
        valid = data["validation"]
        assert all(valid[k] for k in ("every_iteration_count", "full_output_per_batch", "guards_per_batch", "input_unchanged_per_batch"))
        assert valid["prepared_priming"] == (lifecycle == "prepared")
        provenance = data["provenance"]
        assert provenance["executable_sha256"] == probes[run["role"] == "C"]
        assert provenance["cpu_affinity"] == "15" and provenance["benchmark_threads"] == 1
        assert data["sampling_mode"] == "paired-wall-time" and data["pmu"] is None
        visit, i = run["visit"], run["position"]
        order = ("BC", "CB") if roles_per_visit == 2 else ("BCCB", "CBBC")
        assert run["role"] == order[visit][i]
        assert data["rounds"] == 6 and data["warmup"] == 2
        if roles_per_visit == 2:
            iterations = {"65536": 100, "1048576": 12, "full": 1}[size]
        elif epoch == "short-screen":
            iterations = {"65536": 300, "1048576": 64, "full": 4}[size]
        else:
            iterations = {"65536": 200, "1048576": 12, "full": 2}[size]
        assert data["iterations"] == iterations
        pairs = data["warmup_pairs"] + data["pairs"]
        assert [v["pair_id"] for v in pairs] == list(range(8))
        assert [v["first"] for v in pairs] == ["vort", "reference"] * 4
        assert all(v[k] > 0 for v in pairs for k in ("reference_ns", "vort_ns"))
        times = [median(v[role + "_ns"] for v in data["pairs"]) for role in ("vort", "reference")]
        assert times == [data["summary"][role + "_median_ns"] for role in ("vort", "reference")]
        ticks = [b - a for a, b in zip(run["sibling_before"], run["sibling_after"])]
        total = sum(ticks)
        busy = (total - ticks[3] - ticks[4]) / total if total else None
        rows[run["row"]].append((visit, i, run["role"], *times, data["input_bytes"] * iterations, busy))

    assert len(rows) == count and len(unique) == count * 2 * roles_per_visit
    if roles_per_visit == 2:
        assert set(rows) == {f"{c}.{s}.{l}.{lc}" for c, s, l in fixtures for lc in ("cold", "prepared")}
    summary = {}
    for row, samples in sorted(rows.items()):
        assert {(r[0], r[1]) for r in samples} == {(v, i) for v in range(2) for i in range(roles_per_visit)}
        # Each balanced visit contributes the same number of child medians per role.
        rates = {}
        for role in ("B", "C"):
            runs = [r for r in samples if r[2] == role]
            rates[role] = {label: geometric_mean(r[5] * 1e9 / (2**20 * r[idx]) for r in runs)
                           for label, idx in (("vort", 3), ("reference", 4))}
        speedup = rates["C"]["vort"] / rates["B"]["vort"]
        busy = [r[6] for r in samples if r[6] is not None]
        summary[row] = dict(speedup=speedup, base_over_reference=rates["B"]["vort"] / rates["B"]["reference"],
                            candidate_over_reference=rates["C"]["vort"] / rates["C"]["reference"],
                            mib_s=rates, max_sibling_busy=max(busy, default=None),
                            over_one_percent=sum(b > .01 for b in busy), missing_sibling_ticks=len(samples)-len(busy))
    return dict(rows=summary, children=len(unique),
                geomean={k: geometric_mean(v[k] for v in summary.values())
                         for k in ("speedup", "base_over_reference", "candidate_over_reference")},
                below_098=[k for k, v in summary.items() if v["speedup"] < .98],
                over_one_percent=sum(v["over_one_percent"] for v in summary.values()))


def verify_counters(archive, fixtures, identities, epoch):
    scopes = defaultdict(lambda: defaultdict(list))
    roles, rows = {"pmu": ({"base", "variant", "combined"}, 6),
                   "sao-pmu": ({"base", "sao"}, 4),
                   "short-pmu": ({"portable", "short"}, 8)}[epoch]
    names = [n for n in archive.getnames() if n.startswith(epoch + "/") and n.endswith(".json")]
    assert len(set(names)) == len(names) == 2 * rows * len(roles)
    for name in names:
        report = json.load(archive.extractfile(name))
        row, visit, role = Path(name).stem.rsplit(".", 2)
        assert visit in ("0", "1") and report["provenance"]["executable_sha256"] == identities[role]
        corpus, size, level, lifecycle = row.split(".")
        f = fixtures[(corpus, size, int(level))]
        assert report["encoded_sha256"] == f["encoded_sha256"] and report["input_sha256"] == f["input_sha256"]
        assert report["lifecycle"] == lifecycle and report["provenance"]["cpu_affinity"] == "15"
        assert report["pmu"]["group"] == "branches" and not report["pmu"]["reference_counted"]
        assert report["rounds"] == 4 and report["warmup"] == 2
        for sample in report["pairs"]:
            raw = sample["vort_counters"]
            assert raw["instructions"] > 0 and raw["time_running"] == raw["time_enabled"]
            scopes[row][role].append(raw["instructions"] / (report["iterations"] * f["input_bytes"]))
    assert len(scopes) == rows
    for times in scopes.values():
        assert set(times) == roles and all(len(v) == 8 for v in times.values())
    return {row: {role: median(values) for role, values in roles.items()} for row, roles in scopes.items()}


def verify_confirmation(archive, fixtures, identities, epoch):
    windows = json.load(archive.extractfile(f"{epoch}/windows.json"))
    broad = epoch == "sao-confirmation"
    first = {}
    visits = defaultdict(list)
    used = set()
    variant = "sao" if broad else "combined"
    for win in windows:
        key, cpu = win["row"], win["cpu"]
        visit = win["visit"] if broad else int(cpu == 13)
        stage = win["attempt"]
        corpus, size, level, lifecycle = key.split(".")
        f = fixtures[(corpus, size, int(level))]
        if broad:
            candidates = [(15, 13, 11, 14, 10), (13, 11, 14, 10, 15)][visit]
            eligible = [c for c in candidates if visit == 0 or c != first.get(key)]
        else:
            eligible = [15 if visit == 0 else 13] * 3
        assert cpu == eligible[stage] and win["sibling"] == cpu - 8
        attempts = visits[(key, visit)]
        assert stage == len(attempts) and not any(v["qualified"] for v in attempts)
        ticks = [b - a for a, b in zip(win["before"], win["after"])]
        total = sum(ticks)
        busy = total - ticks[3] - ticks[4]
        ok = total > 0 and 100 * busy <= total
        assert win["qualified"] == ok
        if visit == 0 and ok:
            first[key] = cpu
        order = ["base", variant, variant, "base"]
        if (visit + stage) % 2:
            order = [variant, "base", "base", variant]
        assert [r[0] for r in win["reports"]] == order
        times = defaultdict(list)
        for role, name in win["reports"]:
            assert name not in used
            used.add(name)
            r = json.load(archive.extractfile(f"{epoch}/{name}"))
            assert r["encoded_sha256"] == f["encoded_sha256"] and r["input_sha256"] == f["input_sha256"]
            assert r["provenance"]["cpu_affinity"] == str(cpu) and r["provenance"]["executable_sha256"] == identities[role]
            assert r["reference_version"] == "1.6.0" and r["reference_paths"][0] in r["loaded_shared_library_paths"]
            assert r["lifecycle"] == lifecycle and r["validation"]["full_output_per_batch"] and r["validation"]["guards_per_batch"]
            times[role].append(median(pair["vort_ns"] for pair in r["pairs"]))
        attempts.append(dict(qualified=ok, cpu=cpu, max_attempts=len(eligible),
                             speedup=geometric_mean(times["base"]) / geometric_mean(times[variant])))
    nrows = 8 if broad else 7
    assert len(visits) == nrows * 2 and len({key for key, visit in visits}) == nrows
    assert all(len(tries) == tries[-1]["max_attempts"] or tries[-1]["qualified"] for tries in visits.values())
    rows = {}
    for key, visit in visits:
        chosen = [v[-1] for (k, _), v in visits.items() if k == key and v[-1]["qualified"]]
        selected = {str(v["cpu"]): v["speedup"] for v in chosen}
        assert len(selected) == len(chosen)
        rows[key] = dict(qualified_by_cpu=selected, speedup=geometric_mean(selected.values()) if len(selected) == 2 else None)
    return dict(rows=rows, windows=len(windows), children=len(used),
                qualified=sum(w["qualified"] for w in windows))


def verify_profiles(archive, epoch, binary_hash, input_bytes):
    draws = []
    for draw in (0, 1):
        prefix = f"{epoch}/{draw}"
        report = json.load(archive.extractfile(prefix + ".json"))
        assert report["provenance"]["executable_sha256"] == binary_hash
        assert report["input_bytes"] == input_bytes and report["lifecycle"] == "cold"
        recording = archive.extractfile(prefix + ".record.log").read().decode()
        recorded = int(re.search(r"\((\d+) samples\)", recording).group(1))
        periods = Counter()
        lines = archive.extractfile(prefix + ".leaves").read().decode().splitlines()
        assert len(lines) == recorded
        for line in lines:
            fields, dso = line.strip().rsplit(" (", 1)
            period, ip, symbol = fields.split(maxsplit=2)
            if dso.endswith("/vort-decode-compare)"):
                periods[symbol] += int(period)
        total = sum(periods.values())
        draws.append(dict(samples=recorded, probe_periods=total,
                          top_by_probe_period={s: n / total for s, n in periods.most_common(12)}))
    return draws


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true", help="write the derived summary instead of checking it")
    args = parser.parse_args()
    raw = lzma.decompress((PACKAGE / "raw.tar.xz").read_bytes())
    with tarfile.open(fileobj=io.BytesIO(raw), mode="r:") as archive:
        manifest = json.load(archive.extractfile("fixtures.json"))
        fixtures = {(v["name"], v["size"], v["level"]): v for v in manifest}
        assert len(fixtures) == 72
        identities = json.load(archive.extractfile("identity.json"))
        summary = {epoch: verify_scope(archive, epoch, count, roles, fixtures, identities["sha256"])
                   for epoch, (count, roles) in RUNS.items()}
        summary["instructions_per_output_byte"] = verify_counters(archive, fixtures, identities["sha256"], "pmu")
        summary["sao_instructions_per_output_byte"] = verify_counters(archive, fixtures, identities["sha256"], "sao-pmu")
        for epoch in ("confirmation", "sao-confirmation"):
            summary[epoch] = verify_confirmation(archive, fixtures, identities["sha256"], epoch)
        summary["sao_profiles"] = verify_profiles(archive, "profile", identities["sha256"]["base"], 7251944)
        summary["mozilla_profiles"] = verify_profiles(archive, "mozilla-profile", identities["sha256"]["sao"], 1048576)
        sections = json.load(archive.extractfile("native-sections.json"))["images"]
        assert sections["sao"] == sections["portable"] and len(sections["sao"]) == 50
        wasi = json.load(archive.extractfile("sao-wasi.json"))
        assert wasi["status"] == "ok" and wasi["pointer_bits"] == 32 and wasi["results"][0]["exit_code"] == 0
        assert b"All 21 tests passed." in archive.extractfile("sao-wasi-test.log").read()
    target = PACKAGE / "summary.json"
    if args.write:
        target.write_text(json.dumps(summary, indent=2, sort_keys=True) + "\n")
    else:
        assert json.loads(target.read_text()) == summary
    for epoch in RUNS:
        result = summary[epoch]
        print(epoch, result["children"], "children", len(result["rows"]), "rows", result["geomean"])


if __name__ == "__main__":
    main()
