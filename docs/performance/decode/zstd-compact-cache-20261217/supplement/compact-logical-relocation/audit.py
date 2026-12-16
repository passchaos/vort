#!/usr/bin/env python3
"""Bounded metadata-only Compact12 FIFO model; no codec or timing execution."""
import collections
import hashlib
import json
import pathlib
import re
import sys
import types

ROOT = pathlib.Path(__file__).resolve().parent
def sha(data):
    return hashlib.sha256(data).hexdigest()

def load_parser(name):
    path = ROOT / "parser" / (name + ".py")
    module = types.ModuleType(name)
    module.__file__ = str(path)
    sys.modules[name] = module
    exec(compile(path.read_bytes(), str(path), "exec"), module.__dict__)
    return module

h = load_parser("wire_headers")
v = load_parser("verify_widths")

def descriptor(block, start, arrays):
    # Same forward normalized-count reader as the archived original census.
    mode = block[start]
    assert mode & 3 == 0
    at = start + 1
    modes = tuple((mode >> shift) & 3 for shift in (6, 4, 2))
    channels = []
    for i, ((_, limit, _), local, widths) in enumerate(
            zip(v.TABLES, modes, arrays, strict=True)):
        field_start = at
        if local == 2:
            cert, at = v.counts(block, at, limit, widths)
        elif local == 1:
            assert at < len(block) and block[at] < len(widths)
            at += 1
            cert = None
        else:
            cert = None
        raw = block[field_start:at]
        channels.append(dict(field=v.FIELDS[i], wire_mode=local,
                             start=field_start, end=at,
                             description_hex=raw.hex(),
                             description_sha256=sha(raw) if raw else None,
                             description_bytes=len(raw),
                             fresh_accuracy_log=cert["log"] if cert else None,
                             certificate=cert))
    return mode, modes, channels, at

def frame_content_size(data):
    assert data[:4] == bytes.fromhex("28b52ffd")
    flag = data[4]
    single = bool(flag & 32)
    at = 5 + int(not single)
    at += (0, 1, 2, 4)[flag & 3]
    fc = flag >> 6
    width = (1 if single else 0, 2, 4, 8)[fc]
    size = int.from_bytes(data[at:at + width], "little") if width else None
    if fc == 1:
        size += 256
    return size

def frame_kind(size):
    if size is None or size <= 512 * 1024:
        return "small"
    return "compact" if size <= 1024 * 1024 else "ordinary"

def census(fixture, arrays):
    data = pathlib.Path(fixture["encoded_input_path"]).read_bytes()
    assert len(data) == fixture["encoded_bytes"]
    assert sha(data) == fixture["encoded_sha256"]
    fcs = frame_content_size(data)
    assert fcs == fixture["input_bytes"]
    headers = h.parse(data)
    previous = [None] * 3
    rows = []
    positive = []
    parsed, _ = v.parse_blocks(data, arrays)
    by_payload = {row["at"]: row for row in parsed}
    endpoint_checks = 0
    for ordinal, b in enumerate(headers["blocks"]):
        row = dict(block_ordinal=ordinal, block_header_offset=b["at"],
                   block_type=b["type"], last=b["last"],
                   payload_start=b["payload_start"], payload_end=b["payload_end"],
                   count=None, mode=None, wire_modes=None, channels=[],
                   description_bytes=0, compact_table_bytes=0,
                   compact_eligible=False, has_repeat=False)
        if b["type"] != 2:
            rows.append(row)
            continue
        block = data[b["payload_start"]:b["payload_end"]]
        literals, at = v.literal_payload(block)
        count, at = v.sequence_count(block, at)
        row.update(count=count, regenerated_literal_bytes=literals)
        if not count:
            assert at == len(block)
            rows.append(row)
            continue
        start = at
        mode, modes, channels, at = descriptor(block, start, arrays)
        assert at < len(block)
        prefix = block[start:at]
        for suffix in (b"", b"\x00\x00", b"\xff\xff"):
            again_mode, again_modes, _, end = descriptor(prefix + suffix, 0, arrays)
            assert (again_mode, again_modes, end) == (mode, modes, len(prefix))
        current = []
        for i, channel in enumerate(channels):
            local = modes[i]
            if local == 2:
                active = dict(mode=2, log=channel["fresh_accuracy_log"])
            elif local == 3:
                active = previous[i]
                assert active is not None
            else:
                active = dict(mode=local, log=v.TABLES[i][2] if local == 0 else 0)
            current.append(active)
            channel["resolved_mode"] = active["mode"]
            channel["resolved_accuracy_log"] = active["log"]
            channel["resolved_entropy_cells"] = 1 << active["log"]
            channel["fresh_compressed_cells"] = (
                1 << channel["fresh_accuracy_log"] if local == 2 else 0)
            channel["fresh_compressed_packed_bytes"] = (
                (7 if i == 1 else 5) * channel["fresh_compressed_cells"])
        previous = current
        all_resolved_compressed = all(table["mode"] == 2 for table in current)
        if all_resolved_compressed:
            old = by_payload[b["payload_start"]]
            marker = block[-1].bit_length() - 1
            consumed = old["initial_bits"] + sum(table["log"] for table in old["tables"]) - marker
            assert consumed % 8 == 0
            recovered = len(block) - 1 - consumed // 8
            assert recovered == at and old["sequences"] == count
            endpoint_checks += 1
        else:
            assert b["payload_start"] not in by_payload
        # For valid parser-generated FSE symbols, the pinned base/extra arrays,
        # log limits and fse_builder state formula prove the semantic fit masks.
        # No FSE table is built by this metadata program.
        logs = [channel["resolved_accuracy_log"] for channel in channels]
        cells = [channel["resolved_entropy_cells"] for channel in channels]
        eligible = (mode == 0xa8 and modes == (2, 2, 2)
                    and 0 < len(prefix) <= 256
                    and all(5 <= log <= limit
                            for log, (_, limit, _) in zip(logs, v.TABLES, strict=True)))
        packed = 5 * (cells[0] + cells[2]) + 7 * cells[1] if eligible else 0
        row.update(mode=f"0x{mode:02x}", wire_modes=list(modes),
                   channels=channels, has_repeat=3 in modes,
                   description_start=b["payload_start"] + start,
                   description_end=b["payload_start"] + at,
                   description_start_in_payload=start,
                   bitstream_offset_in_payload=at,
                   description_bytes=len(prefix), description_hex=prefix.hex(),
                   description_sha256=sha(prefix),
                   resolved_logs=logs, resolved_entropy_cells=cells,
                   compact_table_bytes=packed, compact_eligible=eligible,
                   compact_cells=sum(cells) if eligible else 0,
                   _prefix=prefix, _span=block[start:])
        rows.append(row)
        positive.append(row)
    summary = dict(total_blocks=len(rows), positive_sequence_blocks=len(positive),
                   mode_histogram=dict(collections.Counter(row["mode"] for row in positive)),
                   unique_whole_prefixes=len({row["description_hex"] for row in positive}),
                   compact_eligible_blocks=sum(row["compact_eligible"] for row in positive),
                   eligible_unique_prefixes=len({row["description_hex"] for row in positive if row["compact_eligible"]}),
                   eligible_description_bytes=sum(row["description_bytes"] for row in positive if row["compact_eligible"]),
                   eligible_packed_table_bytes=sum(row["compact_table_bytes"] for row in positive),
                   eligible_cells=sum(row["compact_cells"] for row in positive if row["compact_eligible"]),
                   packed_entry_byte_histogram=dict(collections.Counter(row["compact_table_bytes"] for row in positive if row["compact_eligible"])),
                   isolated_prefix_suffix_checks=len(positive),
                   independent_archived_parser_endpoint_checks=endpoint_checks)
    return fcs, rows, positive, summary

STAT_KEYS = (
    "logical_queries", "hits", "logical_misses", "choice_store_calls",
    "stores", "evictions", "eligibility_cells_scanned", "packed_cells",
    "packed_table_bytes", "appended_description_bytes",
    "restored_cells", "restored_table_bytes", "logical_table_relocated_bytes",
    "logical_description_relocated_bytes", "metadata_entries_shifted",
    "logical_metadata_relocated_bytes")
def zero_stats():
    return dict.fromkeys(STAT_KEYS, 0)
def sum_stats(frames):
    return {key: sum(frame[key] for frame in frames) for key in STAT_KEYS}

def simulate(rows, kind, budget):
    entries = []
    table_used = description_used = 0
    frames = []
    for decode in range(161):
        stats = zero_stats()
        if kind == "compact":
            for row in rows:
                stats["logical_queries"] += 1
                hit = None
                if row["mode"] == "0xa8":
                    hit = next((entry for entry in entries
                                if entry["count"] == row["count"]
                                and len(entry["_prefix"]) <= len(row["_span"])
                                and row["_span"][:len(entry["_prefix"])] == entry["_prefix"]), None)
                if hit is not None:
                    assert len(hit["_prefix"]) == row["description_bytes"]
                    stats["hits"] += 1
                    stats["restored_cells"] += hit["compact_cells"]
                    stats["restored_table_bytes"] += hit["compact_table_bytes"]
                    continue
                stats["logical_misses"] += 1
                # Both general and terminal mode20 paths call Choice.store.
                # Single predefined mode00/count1 bypasses it; Repeat does not store.
                stats["choice_store_calls"] += int(
                    not row["has_repeat"] and not (row["count"] == 1 and row["mode"] == "0x00"))
                if not row["compact_eligible"]:
                    continue
                size = row["compact_table_bytes"]
                desc = row["description_bytes"]
                assert size <= budget["table_pool_bytes"]
                assert desc <= budget["description_pool_bytes"]
                stats["eligibility_cells_scanned"] += row["compact_cells"]
                while (len(entries) == budget["slots"]
                       or table_used + size > budget["table_pool_bytes"]
                       or description_used + desc > budget["description_pool_bytes"]):
                    oldest = entries.pop(0)
                    table_used -= oldest["compact_table_bytes"]
                    description_used -= oldest["description_bytes"]
                    stats["evictions"] += 1
                    stats["logical_table_relocated_bytes"] += table_used
                    stats["logical_description_relocated_bytes"] += description_used
                    stats["metadata_entries_shifted"] += len(entries)
                    stats["logical_metadata_relocated_bytes"] += len(entries) * budget["entry_bytes"]
                entries.append(row)
                table_used += size
                description_used += desc
                stats["stores"] += 1
                stats["packed_cells"] += row["compact_cells"]
                stats["packed_table_bytes"] += size
                stats["appended_description_bytes"] += desc
                assert len(entries) <= budget["slots"]
                assert table_used <= budget["table_pool_bytes"]
                assert description_used <= budget["description_pool_bytes"]
                assert table_used == sum(entry["compact_table_bytes"] for entry in entries)
                assert description_used == sum(entry["description_bytes"] for entry in entries)
        assert stats["logical_queries"] == stats["hits"] + stats["logical_misses"]
        frames.append(stats)
    return dict(decode_count=161, cold_start=True,
                frame_boundary_same_kind_preserves_fifo=True, hit_refreshes_fifo=False,
                initial_frame=frames[0], first_warm_frame=frames[1],
                last_frame=frames[-1],
                all_post_prime_frames_equal=all(frame == frames[1] for frame in frames[1:]),
                phases=dict(priming=sum_stats(frames[:1]),
                            warmup_40_decodes=sum_stats(frames[1:41]),
                            recorded_120_decodes=sum_stats(frames[41:])),
                totals=sum_stats(frames),
                final_pool=dict(table_used=table_used, description_used=description_used,
                                entries=[dict(count=e["count"], prefix_sha256=e["description_sha256"],
                                              description_bytes=e["description_bytes"],
                                              table_bytes=e["compact_table_bytes"]) for e in entries]))

def main():
    params = json.loads((ROOT / "parameters.json").read_bytes())
    inputs = json.loads((ROOT / "inputs.json").read_bytes())
    arrays_source = (ROOT / "source" / "extra_bit_arrays.zig").read_bytes()
    arrays = v.extra_arrays(arrays_source)
    for i, field in enumerate(v.FIELDS):
        found, = re.findall(rf"const {field}_base = \[_\]usize\{{([^}}]*)\}};", arrays_source.decode())
        bases = [int(value.strip().replace("_", ""), 0) for value in found.split(",") if value.strip()]
        assert len(bases) == len(arrays[i])
        assert max(bases) < (1 << (32 if field == "of" else 17))
        assert max(arrays[i]) <= 31
    for filename, expected in params["parser_sha256"].items():
        assert sha((ROOT / "parser" / filename).read_bytes()) == expected
    pins = {}
    for source in params["production_inputs"]:
        data = pathlib.Path(source["path"]).read_bytes()
        assert sha(data) == source["sha256"]
        pins[source["path"]] = sha(data)
    result = dict(schema="vort.compact12-relocation-metadata-audit.v1",
                  cpu_affinity_expected=[0], native_execution=False,
                  timing_execution=False, performance_claim_eligible=False,
                  budget=params["budget"], provenance=params["provenance"],
                  limitations=params["limitations"],
                  independent_ring_receipts=json.loads((ROOT / "ring-receipts.json").read_bytes()),
                  production_source_sha256_verified=pins, wires=[])
    expected = {
        "zstd/nci/1048576/19": (960, 6, 0, 41472, 0, 0, 7680),
        "zstd/dickens/1048576/3": (0, 1288, 1281, 8902656, 53125632, 391013, 1648640),
        "zstd/mozilla/1048576/3": (0, 4025, 4017, 8840832, 61672960, 1334765, 1617728),
        "zstd/sao/full/3": (0, 0, 0, 0, 0, 0, 0),
    }
    for fixture in inputs["fixtures"]:
        fcs, all_rows, positive, summary = census(fixture, arrays)
        kind = frame_kind(fcs)
        modeled = simulate(positive, kind, params["budget"])
        totals = modeled["totals"]
        actual = tuple(totals[key] for key in (
            "hits", "stores", "evictions", "packed_table_bytes",
            "logical_table_relocated_bytes", "logical_description_relocated_bytes",
            "eligibility_cells_scanned"))
        assert actual == expected[fixture["key"]], (fixture["key"], actual, expected[fixture["key"]])
        if fixture["name"] == "mozilla":
            assert totals["choice_store_calls"] == 54 * 161
        if fixture["name"] == "nci":
            assert totals["restored_cells"] == 1228800
        iterations = inputs["config"]["iterations"][fixture["size"]]
        result["wires"].append(dict(
            fixture=fixture, frame_content_size=fcs, actual_compact12_frame_kind=kind,
            baseline826_frame_kind="ordinary",
            actual_manifest_prepared_decode_count=1 + iterations * (inputs["config"]["warmup"] + inputs["config"]["rounds"]),
            uniform_simulation_decode_count=161,
            summary=summary, compact12_lifecycle=modeled,
            blocks=[{key: value for key, value in row.items() if not key.startswith("_")} for row in all_rows]))
    print(json.dumps(result, indent=2, sort_keys=True))
if __name__ == "__main__":
    main()
