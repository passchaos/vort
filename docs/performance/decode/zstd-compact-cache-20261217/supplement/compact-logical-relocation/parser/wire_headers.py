"""Read original wire bytes, verify identities, and bind observed calls to blocks."""
import argparse
import hashlib
import json
import os
from pathlib import Path

ROOT = Path(__file__).resolve().parent


def require(value, message):
    if not value:
        raise ValueError(message)


def parse(data):
    require(data[:4] == bytes.fromhex('28b52ffd'), 'Expected standard Zstd frame')
    descriptor = data[4]
    require(not descriptor & 0x18, 'Reserved descriptor flag')
    single, checksum, fc = bool(descriptor & 32), bool(descriptor & 4), descriptor >> 6
    at = 5 + (not single) + (0, 1, 2, 4)[descriptor & 3] + (1 if single else 0, 2, 4, 8)[fc]
    header = data[:at].hex()
    blocks = []
    while True:
        require(at + 3 <= len(data), 'Truncated block header')
        word = int.from_bytes(data[at:at + 3], 'little')
        kind, size, last = (word >> 1) & 3, word >> 3, bool(word & 1)
        require(kind != 3, 'Reserved block type')
        end = at + 3 + (1 if kind == 1 else size)
        require(end <= len(data), 'Truncated block payload')
        blocks.append(dict(at=at, header_hex=data[at:at + 3].hex(), type=kind, decoded_or_compressed_size=size,
                           last=last, payload_start=at + 3, payload_end=end))
        at = end
        if last:
            break
    require(at + (4 if checksum else 0) == len(data), 'Frame length or checksum trailer mismatch')
    return dict(frame_header_hex=header, blocks=blocks, trailer_hex=data[at:].hex(), encoded_bytes=len(data))


def bind(headers, report):
    counts, offsets = {}, {}
    for record in report['records']:
        offset = record['source_offset']
        require(offset is not None, 'Observed call is outside original input backing')
        blocks = [(i, b) for i, b in enumerate(headers['blocks']) if b['payload_start'] <= offset < b['payload_end']]
        require(len(blocks) == 1 and blocks[0][1]['type'] == 2, 'Call does not bind to a compressed block')
        i = str(blocks[0][0])
        counts[i] = counts.get(i, 0) + 1
        offsets[str(offset)] = offsets.get(str(offset), 0) + 1
    require(all(v <= 1 for v in counts.values()), 'Observed repeated HUF materialization in one block')
    return dict(block_huffman_calls=counts, repeated_source_offsets={k: v for k, v in offsets.items() if v > 1})


def main(check):
    manifest = json.loads((ROOT / 'frozen-manifest.json').read_bytes())
    witnesses, rows = [], []
    for f in manifest['fixtures']:
        key = f"{f['name']}-{f['size']}-L{f['level']}"
        data = Path(f['encoded_input_path']).read_bytes()
        require(hashlib.sha256(data).hexdigest() == f['encoded_sha256'], 'Original compressed wire identity changed')
        headers = parse(data)
        witnesses.append(dict(key=key, encoded_sha256=f['encoded_sha256'], **headers))
        report = json.loads((ROOT / 'reports' / (key + '-cold') / 'report.json').read_bytes())
        bound = bind(headers, report)
        rows.append(dict(wire=key, blocks=len(headers['blocks']), compressed_blocks=sum(b['type'] == 2 for b in headers['blocks']),
                         huffman_calls=report['record_count'], eight_batches=sum(v['eight_batches'] for v in report['records']), **bound))
        prepared = json.loads((ROOT / 'reports' / (key + '-prepared') / 'report.json').read_bytes())
        require(bind(headers, prepared) == bound, 'Cold/prepared observed block binding differs')
    old = json.loads((ROOT / 'wire-block-audit.json').read_bytes())
    require(rows == old['rows'], 'Independent header parser differs from existing block audit')
    value = dict(schema='vort.zstd-original-wire-header-witnesses.v1', wires=witnesses,
                 live_full_wire_sha256_verified=True, original_payload_bytes_archived=False,
                 scope='Header witnesses extracted after full original-wire SHA validation; offline witnesses do not independently authenticate omitted payload bytes')
    path = ROOT / 'wire-header-witnesses.json'
    if check:
        require(value == json.loads(path.read_bytes()), 'Header witnesses changed')
    else:
        path.write_text(json.dumps(value, indent=2) + '\n')
    print(json.dumps(dict(complete=True, original_wires=len(witnesses), compressed_blocks=sum(v['compressed_blocks'] for v in rows),
                         calls=sum(v['huffman_calls'] for v in rows), repeated_materializations=0)))


if __name__ == '__main__':
    os.sched_setaffinity(0, {0})
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true')
    main(parser.parse_args().check)
