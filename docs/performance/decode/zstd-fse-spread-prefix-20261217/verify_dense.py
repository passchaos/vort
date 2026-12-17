"""Replay the Mozilla Dense block geometry and the 17–48 byte copy experiment."""
import argparse
import io
import json
import lzma
from pathlib import Path
from statistics import geometric_mean
import tarfile

from verify import verify_counters, verify_scope

PACKAGE = Path(__file__).resolve().parent


def census(archive, fixtures, hashes):
    rows = {}
    for path in archive.getnames():
        if not path.startswith("mozilla-census/") or not path.endswith(".json"):
            continue
        record = json.load(archive.extractfile(path))
        name, size, level, life = Path(path).stem.split(".")
        f = fixtures[(name, size, int(level))]
        assert record["complete"] and not record["performance_claim"]
        assert record["written"] == record["reference_written"] == f["input_bytes"]
        assert record["input_sha256"] == record["decoded_sha256"] == f["input_sha256"]
        assert record["encoded_sha256"] == f["encoded_sha256"]
        assert record["reference_sha256"] == hashes["reference"] and record["reference_version"] == "1.6.0"
        assert record["reference_path"] in record["loaded_shared_library_paths"]
        assert record["recorded_decode_count"] == 1 and record["priming_decode_count"] == (life == "prepared")
        assert record["block_count"] == len(record["blocks"]) and record["dropped"] == record["orphan_events"] == 0
        totals = dict(blocks=record["block_count"], resolved=0, admitted=0, fallback=0, match_bytes=0,
                      eligible_17_32=0, eligible_33_48=0, eligible_bytes=0)
        for block in record["blocks"]:
            assert block["completed"]
            counts = block["counts"]
            assert sum(map(sum, counts["resolved"]["counts"])) == counts["declared_sequences"]
            for l in range(4):
                for o in range(4):
                    for metric in ("counts", "bytes"):
                        assert counts["resolved"][metric][l][o] == counts["admitted"][metric][l][o] + counts["fallback"][metric][l][o]
                    for role in ("resolved", "admitted", "fallback"):
                        totals[role] += counts[role]["counts"][l][o]
                    totals["match_bytes"] += counts["resolved"]["bytes"][l][o]
                    if l in (1, 2) and o >= 1:
                        totals["eligible_17_32" if l == 1 else "eligible_33_48"] += counts["admitted"]["counts"][l][o]
                        totals["eligible_bytes"] += counts["admitted"]["bytes"][l][o]
        rows[Path(path).stem] = totals
    assert len(rows) == 10
    for key, totals in rows.items():
        if key.endswith(".cold"):
            assert totals == rows[key.removesuffix(".cold") + ".prepared"]
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true")
    args = parser.parse_args()
    data = lzma.decompress((PACKAGE / "dense-followup.tar.xz").read_bytes())
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:") as archive:
        fixtures = {(f["name"], f["size"], f["level"]): f for f in json.load(archive.extractfile("fixtures.json"))}
        identities = json.load(archive.extractfile("dense-identity.json"))["sha256"]
        screen = verify_scope(archive, "short-screen", 8, 4, fixtures, identities)
        summary = dict(census=census(archive, fixtures, identities), screen=screen,
                       instructions_per_byte=verify_counters(archive, fixtures, identities, "short-pmu"),
                       mozilla_speedup=geometric_mean(v["speedup"] for k, v in screen["rows"].items() if k.startswith("mozilla.")))
    dest = PACKAGE / "dense-summary.json"
    if args.write:
        dest.write_text(json.dumps(summary, sort_keys=True, indent=2) + "\n")
    else:
        assert json.loads(dest.read_text()) == summary
    print("Mozilla", summary["mozilla_speedup"], "across four whole-frame conditions")


if __name__ == "__main__":
    main()
