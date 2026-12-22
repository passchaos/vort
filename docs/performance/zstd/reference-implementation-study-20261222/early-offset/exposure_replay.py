"""Replay the producer's FSE decoder on the original sequence sections, retaining FSE/repeat history."""
from collections import Counter
import gzip
import hashlib
import io
import json
import re
import struct
import zlib


def digest(data):
    return hashlib.sha256(data).hexdigest()


def check(ok, detail):
    if not ok:
        raise ValueError(str(detail))


def project(wire):
    """Save exact absolute byte spans; the input/output of these spans is bit-aligned to byte 0."""
    check(wire[:4] == bytes.fromhex('28b52ffd'), 'Zstd magic')
    desc = wire[4]
    single = bool(desc & 32)
    pos = 5 + (not single) + (0, 1, 2, 4)[desc & 3] + (int(single), 2, 4, 8)[desc >> 6]
    mapping = {'frame_header': wire[:pos].hex(), 'blocks': []}
    sections = bytearray()
    while True:
        start = pos
        header = int.from_bytes(wire[pos:pos+3], 'little')
        pos += 3
        kind, n = (header >> 1) & 3, header >> 3
        body = wire[pos:pos + (1 if kind == 1 else n)]
        block = {'block_header_offset': start, 'block_header_hex': wire[start:pos].hex(), 'kind': kind,
                 'wire_body_bytes': len(body)}
        check(kind <= 2 and len(body) == (1 if kind == 1 else n), 'Invalid registered block')
        if kind == 2:
            fmt, typ = (body[0] >> 2) & 3, body[0] & 3
            if typ < 2:
                head = (1, 2, 1, 3)[fmt]
                size = int.from_bytes(body[:head], 'little') >> (3 if head == 1 else 4)
                stored = 1 if typ == 1 else size
            else:
                head = (3, 3, 4, 5)[fmt]
                bits = (10, 10, 14, 18)[fmt]
                stored = (int.from_bytes(body[:head], 'little') >> (4 + bits)) & ((1 << bits) - 1)
            offset = head + stored
            section = body[offset:]
            check(section, 'Missing sequence section')
            block.update(literal_header_hex=body[:head].hex(), wire_offset=pos+offset, section_offset=len(sections),
                         bytes=len(section), sha256=digest(section))
            sections.extend(section)
        mapping['blocks'].append(block)
        pos += len(body)
        if header & 1:
            break
    mapping['checksum_bytes'] = 4 * bool(desc & 4)
    check(pos + mapping['checksum_bytes'] == len(wire), 'Trailing bytes')
    return mapping, bytes(sections)


def envelope(mapping, sections, wire_length):
    """Supply the original entropy bytes to iterate() with zero-length literal payloads."""
    data = bytearray.fromhex('28b52ffd0000')
    position = len(bytes.fromhex(mapping['frame_header']))
    used = 0
    for i, block in enumerate(mapping['blocks']):
        last = int(i == len(mapping['blocks']) - 1)
        h = int.from_bytes(bytes.fromhex(block['block_header_hex']), 'little')
        kind = block['kind']
        check(h & 1 == last and (h >> 1) & 3 == kind and block['block_header_offset'] == position,
              'Block header position')
        check(block['wire_body_bytes'] == (1 if kind == 1 else h >> 3), 'Block body length')
        position += 3 + block['wire_body_bytes']
        if kind == 2:
            check(block['section_offset'] == used and block['wire_offset'] == position - block['bytes'],
                  'Sequence section position')
            raw = sections[used:used+block['bytes']]
            check(len(raw) == block['bytes'] and digest(raw) == block['sha256'], 'Sequence section')
            used += len(raw)
            body = b'\0' + raw
            data.extend(((len(body) << 3) | 4 | last).to_bytes(3, 'little'))
            data.extend(body)
        else:
            data.extend(last.to_bytes(3, 'little'))
    check(used == len(sections) and position + mapping['checksum_bytes'] == wire_length, 'Section coverage')
    return bytes(data)


def decoder(root, support):
    # Use original source code before the producer's collection loop. The
    # normalization prefix is the same one the producer lifted from model.py.
    source = (root / 'exposure.py').read_text()
    model = (support / 'model.py').read_text()
    ns = {'source': (support / 'src/zstd.zig').read_text(),
          'preset': (support / 'src/zstd/sequence/predefined.zig').read_text(), 're': re}
    exec(source[source.index('formats={}'):source.index('model=(')], ns)
    exec(model[model.index('def normalized('):model.index('    raw=(C.c_short')] +
         '    return count,values,table_log\n', ns)
    exec(source[source.index('def table('):source.index('def trace(')], ns)
    return ns['iterate']


def external_triples(path, count):
    """The producer compared one complete decode from a repeated diagnostic trace."""
    digestor = hashlib.sha256()
    n = 0
    if count:
        with gzip.open(path, 'rt') as log:
            for line in log:
                fields = line.split()
                if fields and fields[0] in ('s', 'o', 'seq'):
                    digestor.update(struct.pack('<III', *map(int, fields[2:5])))
                    n += 1
                    if n == count:
                        break
    check(n == count, f'Incomplete trace {path.name}')
    return digestor.hexdigest()


def own_trace_recipe(path):
    raw = gzip.decompress(path.read_bytes())
    body = raw[:len(raw)//3]
    check(body*3 == raw, 'Expected three identical full traces')
    return [line for line in body.decode().splitlines() if not line.startswith('seq ')]


def replay(root, support, records, wires=None, trace_root=None):
    iterate = decoder(root, support)
    plan = json.loads((root / 'plan.json').read_bytes())
    checked = {}
    for label, row in plan['rows'].items():
        record = records[label]
        check((record['wire_sha256'], record['wire_bytes']) == (row['wire_sha256'], row['wire_bytes']), label)
        sections = (support / 'sections' / label).read_bytes()
        mapping = record['wire_sections']
        stream = envelope(mapping, sections, row['wire_bytes'])
        if wires is not None:
            candidates = [wires / row['wire_sha256'], wires / row['wire'].split('/')[-1]]
            actual = next((p.read_bytes() for p in candidates if p.is_file() and digest(p.read_bytes()) == row['wire_sha256']), None)
            check(actual is not None and project(actual) == (mapping, sections), f'Whole wire {label}')
        count = Counter()
        triples = hashlib.sha256()
        own = record.get('trace_headers')
        trace = io.BytesIO()
        iterator = iter(iterate(stream))
        def consume(item, out=None, position=0):
            ll, ml, offset, width, grouped, llbits, mlbits = item
            triples.update(struct.pack('<III', ll, ml, offset))
            count['total'] += 1
            if grouped:
                count['grouped'] += 1
                if width <= 1:
                    count['grouped_rep'] += 1
                    for key, observed in [('rep_1bit', width == 1), ('rep_ll0', ll == 0),
                                          ('rep_ll_bits', llbits > 0), ('rep_ml_bits', mlbits > 0)]:
                        if observed:
                            count[key] += 1
            if out is not None:
                out.write(f'seq {position} {ll} {ml} {offset}\n'.encode())
            return ll + ml
        if own is not None:
            for line in own:
                trace.write((line+'\n').encode())
                if line.startswith('block '):
                    position = 0
                    for _ in range(int(line.split()[3])):
                        position += consume(next(iterator), trace, position)
            check(next(iterator, None) is None, 'Extra trace sequence')
            raw = trace.getvalue()*3
            compressor = zlib.compressobj(9, zlib.DEFLATED, -15)
            original = (bytes.fromhex(record['trace_gzip_header']) + compressor.compress(raw) + compressor.flush() +
                        struct.pack('<II', zlib.crc32(raw), len(raw)))
            check(digest(original) == record['trace_sha256'], f'Original trace gzip {label}')
            (root / ('trace-'+label+'.gz')).write_bytes(original)
        else:
            for item in iterator:
                consume(item)
        check(triples.hexdigest() == record['observed_triples_sha256'], f'Observed LL/ML/distance trace {label}')
        if trace_root is not None:
            original = trace_root / record['trace_location']
            check(digest(original.read_bytes()) == record['trace_sha256'] and
                  external_triples(original, count['total']) == triples.hexdigest(), f'Original independent trace {label}')
        checked[label] = dict(count)
    check(checked == json.loads((root / 'exposure.json').read_bytes()), 'Original grouped offset exposure')
    return sum(r.get('total', 0) for r in checked.values())
