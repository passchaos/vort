"""Verify geometry and aggregate saved Zstd routing metadata; never decode payload."""
import argparse
import collections
import copy
import hashlib
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parent


def require(ok, message):
    if not ok:
        raise ValueError(message)


def summary(records):
    routes = collections.defaultdict(list)
    for record in records:
        routes[record["predicted_route"]].append(record)
    result = {}
    for route, rows in routes.items():
        result[route] = dict(
            blocks=len(rows), sequences=sum(r["sequence_count"] for r in rows),
            literals=sum(r["literals_bytes"] for r in rows),
            literal_range=[min(r["literals_bytes"] for r in rows), max(r["literals_bytes"] for r in rows)],
            sequence_range=[min(r["sequence_count"] for r in rows), max(r["sequence_count"] for r in rows)],
            block_bytes_range=[min(r["block_bytes"] for r in rows), max(r["block_bytes"] for r in rows)],
            huffman_width_histogram=dict(collections.Counter(r["huffman_width"] for r in rows)),
            fse_logs_histogram={",".join(map(str, key)): value for key, value in collections.Counter(tuple(r["fse_logs"]) for r in rows).items()},
            denied_histogram=dict(collections.Counter(d for r in rows for d in r["dw_dispatch_denied"])))
    return json.loads(json.dumps(result))


def replay(data, identity):
    require(data["schema"] == "vort.zstd-two-wire-dispatch-census.v1" and data["source_revision"] == "959be7d", "source scope")
    require(len(data["fixtures"]) == 2, "fixture count")
    result = {"schema": "vort.zstd-routing-census-summary.v1", "payload_decoded": False, "executor_hits_observed": False, "throughput_measured": False, "fixtures": {}}
    seen = set()
    for fixture in data["fixtures"]:
        key = fixture["key"]
        require(key not in seen and key in identity["fixtures"], "fixture key")
        seen.add(key)
        frozen = identity["fixtures"][key]
        require(fixture["wire_sha256"] == frozen["encoded_sha256"] and fixture["wire_bytes"] == frozen["encoded_bytes"] and fixture["input_bytes"] == frozen["input_bytes"], "fixture identity")
        require(fixture["dictionary_id"] == 0 and fixture["content_size"] == fixture["input_bytes"] and fixture["window_size"] > 0, "frame geometry")
        rows = fixture["blocks"]
        require(len(rows) == fixture["block_count"] and rows, "block count")
        previous_end = 0
        for index, row in enumerate(rows):
            require(row["block_index"] == index and row["block_type"] == 2 and row["last"] is (index == len(rows) - 1), "block order")
            require(row["payload_offset"] == row["header_offset"] + 3 and row["header_offset"] >= previous_end and 0 < row["block_bytes"] <= 131072, "block range")
            previous_end = row["payload_offset"] + row["block_bytes"]
            require(previous_end <= fixture["wire_bytes"], "wire end")
            literal, sequences = row["literals_bytes"], row["sequence_count"]
            require(0 <= literal <= 131072 and sequences > 0, "literal/sequence size")
            require(row["literals_kind"] in ("compressed", "treeless") and row["huffman_stream_count"] == 4, "literal kind")
            require(row["huffman_complete_11"] is True and 1 <= row["huffman_width"] <= 11, "saved Huffman capability")
            require(len(row["huffman_stream_bytes"]) == len(row["huffman_marker_bits"]) == 4 and all(n > 0 for n in row["huffman_stream_bytes"]) and all(0 <= n <= 7 for n in row["huffman_marker_bits"]), "stream geometry")
            require(sum(row["huffman_stream_bytes"]) + 6 + row["huffman_description_bytes"] == row["literals_encoded_bytes"], "literal encoded size")
            require(row["sequence_mode_byte"] == 0xA8 and row["wire_modes"] == row["resolved_modes"] == [2, 2, 2], "fresh all-FSE modes")
            require(len(row["fse_logs"]) == len(row["fse_normalized_header_bytes"]) == len(row["fse_normalized_sha256"]) == 3 and all(5 <= n <= 9 for n in row["fse_logs"]), "FSE metadata")
            count_bytes = 1 if sequences < 128 else 2 if sequences < 32512 else 3
            sequence_start = row["literals_header_bytes"] + row["literals_encoded_bytes"] + count_bytes + 1 + sum(row["fse_normalized_header_bytes"])
            require(sequence_start == row["sequence_bitstream_offset"] and row["sequence_bitstream_bytes"] == row["block_bytes"] - sequence_start and row["sequence_bitstream_bytes"] > 0, "sequence stream range")
            require(row["medium_eligible"] is False and row["block_bytes"] > 4096, "medium exclusion")
            eligible = sequences >= 1024 or literal >= 16384
            require(row["dw_dispatch_eligible"] is eligible and row["dense_capacity_fits"] is (literal <= 16384) and row["wide_capacity_fits"] is (literal <= 131072), "capacity and split guard")
            expected = "dense" if eligible and literal <= 16384 else "wide" if eligible else "generic_allfse"
            require(row["predicted_route"] == expected and literal >= 4096, "predicted route")
            require(row["dw_dispatch_denied"] == ([] if eligible else ["seq_lt_1024_and_literals_lt_16384"]), "denied reason")
            require(row["executor_decline_observed"] is None, "unobserved executor scope")
        aggregate = summary(rows)
        require(aggregate == fixture["summary"], "saved summary")
        result["fixtures"][key] = {
            "blocks": len(rows), "routes": aggregate,
            "new_huffman_descriptions": sum(r["huffman_description_bytes"] != 0 for r in rows),
            "distinct_new_huffman_descriptions": len({r["huffman_description_sha256"] for r in rows if r["huffman_description_bytes"] != 0}),
            "distinct_normalized_triplets": len({tuple(r["fse_normalized_sha256"]) for r in rows}),
        }
    require(seen == set(identity["fixtures"]), "fixture completeness")
    result["blocks"] = sum(f["blocks"] for f in result["fixtures"].values())
    require(result["blocks"] == 314, "total blocks")
    return result


def negative(data, identity):
    cases = []
    for field, value in (("predicted_route", "generic_allfse"), ("dw_dispatch_eligible", False), ("sequence_mode_byte", 0xB8), ("sequence_bitstream_offset", 0), ("executor_decline_observed", False), ("payload_offset", 0), ("huffman_stream_bytes", [1, 1, 1, 1])):
        changed = copy.deepcopy(data)
        changed["fixtures"][0]["blocks"][0][field] = value
        cases.append(changed)
    changed = copy.deepcopy(data)
    changed["fixtures"][0]["wire_sha256"] = "0" * 64
    cases.append(changed)
    changed = copy.deepcopy(data)
    changed["fixtures"][0]["blocks"].pop()
    cases.append(changed)
    for changed in cases:
        try:
            replay(changed, identity)
        except (ValueError, KeyError):
            pass
        else:
            raise ValueError("routing mutation accepted")
    return {"mutations_rejected": len(cases), "scope": "saved metadata geometry/routing; no payload decoder"}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", type=Path)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--negative-tests", action="store_true")
    args = parser.parse_args()
    data = json.loads((ROOT / "census.json").read_bytes())
    identity = json.loads((ROOT / "fixture-identity.json").read_bytes())
    result = negative(data, identity) if args.negative_tests else replay(data, identity)
    if args.check:
        require(result == json.loads(args.check.read_bytes()), "published result")
    text = json.dumps(result, indent=2, sort_keys=True) + "\n"
    if args.output:
        args.output.write_text(text)
    else:
        print(text, end="")
