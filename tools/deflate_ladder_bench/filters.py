#!/usr/bin/env python3
"""Build PNG-filtered L8 payloads so the Vort ladder sees the same bytes a
PNG row writer feeds into deflate.

usage: filters.py <raw> <width> <height> <out-prefix>

Writes <out-prefix>-none.bin (filter 0 every row) and <out-prefix>-adaptive.bin
(per-row minimum-sum-of-absolute-residuals over filters 0..4, the heuristic
imx's adaptive mode uses).
"""
import sys


def paeth(a, b, c):
    p = a + b - c
    pa = abs(p - a)
    pb = abs(p - b)
    pc = abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    if pb <= pc:
        return b
    return c


def filter_row(rows, y, bpp, kind):
    row = rows[y]
    prev = rows[y - 1] if y else bytes(len(row))
    if kind == 0:
        return bytes(row)
    out = bytearray(len(row))
    if kind == 1:  # Sub
        for i, value in enumerate(row):
            left = row[i - bpp] if i >= bpp else 0
            out[i] = (value - left) & 0xFF
    elif kind == 2:  # Up
        for i, value in enumerate(row):
            out[i] = (value - prev[i]) & 0xFF
    elif kind == 3:  # Average
        for i, value in enumerate(row):
            left = row[i - bpp] if i >= bpp else 0
            out[i] = (value - ((left + prev[i]) >> 1)) & 0xFF
    elif kind == 4:  # Paeth
        for i, value in enumerate(row):
            left = row[i - bpp] if i >= bpp else 0
            upleft = prev[i - bpp] if i >= bpp else 0
            out[i] = (value - paeth(left, prev[i], upleft)) & 0xFF
    else:
        raise ValueError(kind)
    return bytes(out)


def signed_sum(data):
    return sum(byte if byte < 128 else 256 - byte for byte in data)


def main():
    raw_path, width, height, prefix = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
    data = open(raw_path, "rb").read()
    stride = len(data) // height
    assert stride == width, (stride, width)
    rows = [data[y * width:(y + 1) * width] for y in range(height)]
    with open(prefix + "-none.bin", "wb") as none_out:
        for y in range(height):
            none_out.write(b"\x00" + bytes(rows[y]))
    with open(prefix + "-adaptive.bin", "wb") as adaptive_out:
        for y in range(height):
            best_kind = 0
            best = None
            for kind in range(5):
                candidate = filter_row(rows, y, 1, kind)
                score = signed_sum(candidate)
                if best is None or score < best:
                    best = score
                    best_kind = kind
            adaptive_out.write(bytes([best_kind]) + filter_row(rows, y, 1, best_kind))
    print(prefix, width, height)


if __name__ == "__main__":
    main()
