"""Bounded decoding of Git binary literal hunks; never execute or decompress a codec."""
import math
import re
import zlib

from checks import require

MAX_ASSET_BYTES = 1024 * 1024
ALPHABET = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz!#$%&()*+-;<=>?@^_`{|}~'
VALUES = {char: index for index, char in enumerate(ALPHABET)}


def literal(size, lines):
    require(0 <= size <= MAX_ASSET_BYTES, 'Git literal exceeds bounded source asset size')
    compressed = bytearray()
    for line in lines:
        line = line.rstrip('\n')
        require(bool(line), 'Empty Git base85 line')
        marker = line[0]
        count = ord(marker) - ord('A') + 1 if 'A' <= marker <= 'Z' else ord(marker) - ord('a') + 27
        require(('A' <= marker <= 'Z' or 'a' <= marker <= 'z') and 1 <= count <= 52 and
                len(line) - 1 == 5 * math.ceil(count / 4), 'Malformed Git base85 extent')
        decoded = bytearray()
        for offset in range(1, len(line), 5):
            number = 0
            for char in line[offset:offset + 5]:
                require(char in VALUES, 'Invalid Git base85 digit')
                number = number * 85 + VALUES[char]
            require(number < 2**32, 'Git base85 word overflow')
            decoded.extend(number.to_bytes(4, 'big'))
        compressed.extend(decoded[:count])
        require(len(compressed) <= MAX_ASSET_BYTES + 65536, 'Git literal compressed extent exceeds bound')
    stream = zlib.decompressobj()
    try:
        data = stream.decompress(bytes(compressed), size + 1)
    except zlib.error as error:
        raise ValueError('Invalid Git binary literal zlib stream') from error
    require(len(data) == size and stream.eof and not stream.unconsumed_tail and not stream.unused_data,
            'Git literal zlib extent, termination or output differs')
    return data


def binary_check(section, preimage, snapshot):
    lines = section.splitlines(keepends=True)
    marker = lines.index('GIT binary patch\n')
    index, values = marker + 1, []
    while index < len(lines):
        if not lines[index].strip():
            index += 1; continue
        header = re.fullmatch(r'literal (\d+)\n?', lines[index])
        require(header is not None, 'Only bounded Git binary literal hunks are supported')
        index += 1; encoded = []
        while index < len(lines) and lines[index].strip():
            encoded.append(lines[index]); index += 1
        values.append(literal(int(header[1]), encoded))
    require(len(values) == 2 and values[0] == snapshot and values[1] == preimage,
            'Git binary forward/reverse literal does not bind exact source snapshots')


def sections(patch):
    lines = patch.decode().splitlines(keepends=True)
    result, name, block = {}, None, []
    for line in lines:
        if line.startswith('diff --git '):
            if name is not None:
                result[name] = ''.join(block)
            match = re.fullmatch(r'diff --git a/(\S+) b/(\S+)\n?', line)
            require(match is not None and match[1] == match[2] and match[1] not in result,
                    'Unsupported source patch rename, quoted path or duplicate')
            name, block = match[1], [line]
        else:
            require(name is not None, 'Source patch lacks file header')
            block.append(line)
    if name is not None:
        require(name not in result, 'Duplicate source patch path')
        result[name] = ''.join(block)
    return result


def first_block_shape(data):
    """Read only the fixed framing bytes; this does not decode a Zstd payload."""
    require(len(data) >= 8 and data[:4] == bytes.fromhex('28b52ffd'), 'Source asset lacks Zstd frame magic')
    descriptor = data[4]; single = bool(descriptor & 0x20); flag = descriptor >> 6
    require(not descriptor & 8, 'Source asset uses reserved frame bit')
    content_bytes = (1 if single else 0) if flag == 0 else (2, 4, 8)[flag - 1]
    header = 5 + (0 if single else 1) + (0, 1, 2, 4)[descriptor & 3] + content_bytes
    require(header + 3 <= len(data), 'Truncated source asset first-block header')
    block = int.from_bytes(data[header:header + 3], 'little'); kind = (block >> 1) & 3
    require(kind != 3, 'Reserved first-block type')
    payload_bytes = 1 if kind == 1 else block >> 3
    require(header + 3 + payload_bytes == len(data), 'Source asset is not exactly header plus first block')
    require(not block & 1 or descriptor & 4, 'Source prefix contains a complete frame without checksum')
    return {'first_block_type': kind, 'first_block_payload_bytes': payload_bytes, 'last_block': bool(block & 1)}
