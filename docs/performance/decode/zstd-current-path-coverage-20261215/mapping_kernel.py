"""Pure ELF64/PT_LOAD and perf metadata mapping; never invokes a codec."""
import hashlib
import re
import struct


def require(value, message):
    if not value:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


class Elf:
    def __init__(self, data):
        require(data[:6] == b'\x7fELF\x02\x01', 'Expected little endian ELF64')
        self.data = data
        h = struct.unpack_from('<HHIQQQIHHHHHH', data, 16)
        self.kind, machine = h[:2]
        require(machine == 62, 'Expected x86_64 ELF')
        phoff, shoff, phsize, phnum, shsize, shnum = h[4], h[5], h[8], h[9], h[10], h[11]
        self.loads = []
        for i in range(phnum):
            p = struct.unpack_from('<IIQQQQQQ', data, phoff + i * phsize)
            if p[0] == 1:
                self.loads.append(dict(flags=p[1], offset=p[2], address=p[3], size=p[5], memory=p[6]))
        sections = [struct.unpack_from('<IIQQQQIIQQ', data, shoff + i * shsize) for i in range(shnum)]
        self.symbols = []
        for s in sections:
            if s[1] != 2:
                continue
            names = sections[s[6]]
            strings = data[names[4]:names[4] + names[5]]
            for at in range(s[4], s[4] + s[5], s[9]):
                name, info, other, section, address, size = struct.unpack_from('<IBBHQQ', data, at)
                if section and (info & 15) == 2 and size:
                    end = strings.find(b'\0', name)
                    self.symbols.append(dict(name=strings[name:end].decode(), address=address, size=size))
        self.symbols.sort(key=lambda s: (s['address'], s['name']))

    def code(self, start, end):
        p, = [p for p in self.loads if p['flags'] & 1 and p['address'] <= start < end <= p['address'] + p['size']]
        at = p['offset'] + start - p['address']
        return self.data[at:at + end - start]

    def mapping(self, m):
        # MMAP offsets are page-aligned and can precede an unaligned PT_LOAD.
        candidates = []
        for p in self.loads:
            if not p['flags'] & 1:
                continue
            if (p['offset'] & ~4095) <= m['offset'] < (p['offset'] + p['size'] + 4095) & ~4095:
                virtual = p['address'] + m['offset'] - p['offset']
                candidates.append(m['base'] - virtual)
        require(len(set(candidates)) == 1, 'MMAP has no unique executable PT_LOAD load bias')
        return candidates[0]


SAMPLE = re.compile(r'^\s*(\d+)/(\d+)\s+(\d+\.\d+):\s+(\d+)\s+([0-9a-f]+)\s+(.+) \((.+)\)$')
MMAP = re.compile(r'^\s*(\d+)/(\d+)\s+(\d+\.\d+): PERF_RECORD_MMAP2 \d+/\d+: \[0x([0-9a-f]+)\(0x([0-9a-f]+)\) @ (?:0x)?([0-9a-f]+) [^\]]+\]: ([rwxps-]+) (.+)$')


def mappings(raw):
    result = []
    for ordinal, line in enumerate(raw.decode().splitlines()):
        if 'PERF_RECORD_MMAP2' not in line:
            continue
        m = MMAP.fullmatch(line)
        require(m is not None, 'Unparsed MMAP event')
        pid, tid, time, base, length, offset, flags, dso = m.groups()
        result.append(dict(pid=int(pid), tid=int(tid), time=float(time), base=int(base, 16),
                           length=int(length, 16), offset=int(offset, 16), flags=flags, dso=dso, ordinal=ordinal))
    return result


def samples(raw):
    result = []
    for line in raw.decode().splitlines():
        if not line.strip():
            continue
        m = SAMPLE.fullmatch(line)
        require(m is not None, 'Unparsed sample')
        pid, tid, time, period, ip, symbol, dso = m.groups()
        result.append(dict(pid=int(pid), tid=int(tid), time=float(time), period=int(period),
                           ip=int(ip, 16), reported_symbol=symbol, dso=dso))
    return result


def resolve(s, maps, elf):
    eligible = [m for m in maps if m['pid'] == s['pid'] and m['dso'] == s['dso'] and m['time'] <= s['time']
                and 'x' in m['flags'] and m['base'] <= s['ip'] < m['base'] + m['length']]
    require(eligible, 'Sample not contained in a preceding executable MMAP')
    m = max(eligible, key=lambda m: (m['time'], m['ordinal']))
    bias = elf.mapping(m)
    linked = s['ip'] - bias
    elf.code(linked, linked + 1)
    hits = [v for v in elf.symbols if v['address'] <= linked < v['address'] + v['size']]
    require(len({(v['address'], v['size']) for v in hits}) <= 1, 'Overlapping distinct ELF function ranges')
    named = [v for v in hits if s['reported_symbol'] == v['name'] or s['reported_symbol'].startswith(v['name'] + '+0x')]
    require(len(named) <= 1, 'Ambiguous exact ELF alias')
    return linked, bias, (named[0]['name'] if named else hits[0]['name'] if hits else None)


def nm_symbols(raw):
    result = {}
    for line in raw.decode().splitlines():
        fields = line.split(maxsplit=3)
        if len(fields) == 4 and len(fields[1]) > 1:
            address, size, kind, name = fields
            if kind.lower() == 't':
                result[name] = (int(address, 16), int(size, 16))
    return result


def disassembly(raw):
    result = {}
    for line in raw.decode().splitlines():
        m = re.match(r'^\s*([0-9a-f]+):\s*((?:[0-9a-f]{2} )+)\s*(.*)$', line)
        if m:
            result[int(m[1], 16)] = (bytes.fromhex(m[2]), m[3])
    return result
