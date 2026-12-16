"""Verify candidate table-width certificates against observed frozen Wide blocks."""

import argparse
from collections import defaultdict
import hashlib
import json
from pathlib import Path
import re

from wire_headers import parse as frame_headers

TABLES = ((36, 9, 6), (32, 8, 5), (53, 9, 6))
FIELDS = ("ll", "of", "ml")


def sha(data):
    return hashlib.sha256(data).hexdigest()


def extra_arrays(source):
    text = source.decode()
    arrays = []
    for name, (count, _, _) in zip(FIELDS, TABLES, strict=True):
        group, = re.findall(rf"const {name}_bits = \[_\]u8\{{([^}}]*)\}};", text)
        widths = [int(value.strip()) for value in group.split(",") if value.strip()]
        assert len(widths) == count and widths == sorted(widths)
        arrays.append(widths)
    return arrays


def literal_payload(block):
    kind, shape = block[0] & 3, (block[0] >> 2) & 3
    if kind < 2:
        size = (1, 2, 1, 3)[shape]
        value = int.from_bytes(block[:size], "little")
        generated = value >> (3 if size == 1 else 4)
        consumed = size + (1 if kind == 1 else generated)
    else:
        size, width = (3, 3, 4, 5)[shape], (10, 10, 14, 18)[shape]
        value = int.from_bytes(block[:size], "little") >> 4
        generated = value & ((1 << width) - 1)
        consumed = size + (value >> width)
    assert consumed < len(block)
    return generated, consumed


def sequence_count(block, at):
    first = block[at]
    if first < 128:
        return first, at + 1
    if first < 255:
        return ((first - 128) << 8) + block[at + 1], at + 2
    return 0x7F00 + int.from_bytes(block[at + 1:at + 3], "little"), at + 3


def counts(block, start, limit, widths):
    bit = start * 8

    def get(width):
        nonlocal bit
        assert 0 < width <= 9 and bit + width <= len(block) * 8
        at, offset = divmod(bit, 8)
        raw = int.from_bytes(block[at:at + 3], "little")
        bit += width
        return (raw >> offset) & ((1 << width) - 1)

    accuracy = get(4) + 5
    assert 5 <= accuracy <= limit
    total, probabilities = 1 << accuracy, []
    remaining = total
    while remaining:
        maximum_bits = (remaining + 1).bit_length()
        low = get(maximum_bits - 1)
        cutoff = (1 << maximum_bits) - remaining - 2
        if low >= cutoff:
            combined = low + (get(1) << (maximum_bits - 1))
            low = combined if combined < 1 << (maximum_bits - 1) else combined - cutoff
        probability = 1 if low == 0 else low - 1
        assert 0 <= probability <= remaining
        probabilities.append(probability)
        remaining -= probability
        if low == 1:
            while True:
                run = get(2)
                probabilities.extend([0] * run)
                if run < 3:
                    break
        assert len(probabilities) <= len(widths)
    assert len(probabilities) >= 2 and probabilities[-1] > 0
    active = [(width, probability) for width, probability in zip(widths, probabilities) if probability]
    exact = max(width + accuracy - probability.bit_length() + 1 for width, probability in active)
    states = max(width + accuracy - next_value.bit_length() + 1
                 for width, probability in active for next_value in range(probability, 2 * probability))
    assert exact == states
    extra = widths[len(probabilities) - 1]
    assert extra == max(width for width, _ in active)
    end = (bit + 7) // 8
    certificate = dict(mode=2, log=accuracy, states=total, symbols=len(probabilities),
                       highest_symbol=len(probabilities) - 1, max_extra=extra,
                       exact=exact, constant_bound=extra + accuracy,
                       description=block[start:end].hex())
    return certificate, end


def parse_blocks(data, arrays):
    previous = [None] * 3
    blocks = []
    tables = 0
    for ordinal, header in enumerate(frame_headers(data)["blocks"]):
        if header["type"] != 2:
            continue
        block = data[header["payload_start"]:header["payload_end"]]
        literals, at = literal_payload(block)
        sequences, at = sequence_count(block, at)
        if not sequences:
            assert at == len(block)
            continue
        mode = block[at]
        at += 1
        assert mode & 3 == 0
        modes = tuple((mode >> shift) & 3 for shift in (6, 4, 2))
        active = []
        for i, ((_, limit, default), local, widths) in enumerate(zip(TABLES, modes, arrays, strict=True)):
            if local == 2:
                current, at = counts(block, at, limit, widths)
                tables += 1
            elif local == 3:
                current = previous[i]
                assert current is not None
            else:
                if local == 1:
                    assert block[at] < len(widths)
                    at += 1
                current = dict(mode=local, log=default if local == 0 else 0)
            active.append(current)
        previous = active
        if any(table["mode"] != 2 for table in active):
            continue
        assert at < len(block) and block[-1] != 0
        bits = (len(block) - 1 - at) * 8 + block[-1].bit_length() - 1
        bits -= sum(table["log"] for table in active)
        assert bits >= 0
        blocks.append(dict(block=ordinal, at=header["payload_start"], literals=literals,
                           sequences=sequences, initial_bits=bits, fresh=int(modes == (2, 2, 2)),
                           table_entries=sum(table["states"] for table in active), tables=active))
    return blocks, tables


def bind(wire, observed):
    by_shape = defaultdict(list)
    fields = ("literals", "sequences", "initial_bits", "fresh", "table_entries")
    for row in wire:
        by_shape[tuple(row[k] for k in fields)].append(row)
    matches = []
    previous_block = -1
    for row in observed:
        match, = by_shape[tuple(row[k] for k in fields)]
        assert match["block"] > previous_block
        previous_block = match["block"]
        exact = sum(table["exact"] for table in match["tables"])
        constant = sum(table["constant_bound"] for table in match["tables"])
        assert exact == row["table_bound"] <= constant
        assert match["tables"][2]["max_extra"] == row["match_extra_bound"]
        assert row["max_used"] <= exact
        matches.append(match | dict(exact=exact, constant=constant,
                                    physical_nonterminal=row["physical_nonterminal"],
                                    ml_bound=row["match_extra_bound"]))
    return matches


def collect(manifest, census, arrays):
    results = {}
    for fixture in manifest["fixtures"]:
        name = f'zstd_{fixture["name"]}_{fixture["size"]}_{fixture["level"]}'
        wire = Path(fixture["encoded_input_path"]).read_bytes()
        assert len(wire) == fixture["encoded_bytes"] and sha(wire) == fixture["encoded_sha256"], name
        blocks, tables = parse_blocks(wire, arrays)
        matches = bind(blocks, census[name + "_cold"]["records"])
        assert matches == bind(blocks, census[name + "_prepared"]["records"]), name
        exact = [b for b in matches if b["fresh"] and b["exact"] <= 56 and b["ml_bound"] == 0]
        constant = [b for b in exact if b["constant"] <= 56]
        results[name] = dict(compressed_tables=tables, wide_blocks=len(matches),
                             exact_blocks=len(exact), constant_blocks=len(constant),
                             exact_sequences=sum(b["physical_nonterminal"] for b in exact),
                             constant_sequences=sum(b["physical_nonterminal"] for b in constant),
                             wide=matches, wire_sha256=fixture["encoded_sha256"])
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("census", type=Path)
    parser.add_argument("source", type=Path)
    parser.add_argument("result", type=Path)
    parser.add_argument("--replay", action="store_true")
    args = parser.parse_args()
    files = dict(manifest=args.manifest.read_bytes(), census=args.census.read_bytes(),
                 source=args.source.read_bytes())
    arrays = extra_arrays(files["source"])
    wires = collect(json.loads(files["manifest"]), json.loads(files["census"]), arrays)
    sums = {key: sum(row[key] for row in wires.values()) for key in (
        "compressed_tables", "wide_blocks", "exact_blocks", "constant_blocks",
        "exact_sequences", "constant_sequences")}
    results = dict(inputs={name: sha(data) for name, data in files.items()},
                   widths=arrays, wires=wires, sums=sums)
    if args.replay:
        assert results == json.loads(args.result.read_bytes())
    else:
        args.result.write_text(json.dumps(results, indent=2, sort_keys=True) + "\n")
    print("frozen wires", len(wires), sums)
    for key in ("zstd_sao_full_3", "zstd_x-ray_65536_3"):
        row = wires[key]
        print(key, {k: v for k, v in row.items() if k != "wide"})


if __name__ == "__main__":
    main()
