#!/usr/bin/env python3
"""Bounded raw Deflate direct-chunk differential checks with Python zlib."""

import argparse
import json
import pathlib
import subprocess
import zlib


def randomish(size):
    state = 0x12345678
    result = bytearray(size)
    for index in range(size):
        state = (state * 1664525 + 1013904223) & 0xFFFFFFFF
        result[index] = state >> 24
    return bytes(result)


def payloads():
    return [
        ("empty", b""),
        ("tiny", b"hello direct raw chunks"),
        ("text", b"the quick brown fox jumps over the lazy dog\n" * 256),
        ("history", b"0123456789abcdef" * 4096),
        ("randomish", randomish(32768)),
    ]


def compress(plain, *, level=6, strategy=zlib.Z_DEFAULT_STRATEGY, dictionary=None, split=False):
    options = {"zdict": dictionary} if dictionary is not None else {}
    encoder = zlib.compressobj(level, zlib.DEFLATED, -15, 8, strategy, **options)
    if split:
        middle = len(plain) // 2
        return encoder.compress(plain[:middle]) + encoder.flush(zlib.Z_SYNC_FLUSH) + encoder.compress(plain[middle:]) + encoder.flush()
    return encoder.compress(plain) + encoder.flush()


def reference(frame, dictionary=None):
    options = {"zdict": dictionary} if dictionary is not None else {}
    decoder = zlib.decompressobj(-15, **options)
    plain = decoder.decompress(frame) + decoder.flush()
    if not decoder.eof:
        raise AssertionError("raw reference did not reach the complete stream EOF")
    if decoder.unconsumed_tail:
        raise AssertionError("raw reference left unconsumed input before EOF")
    return plain, len(frame) - len(decoder.unused_data), decoder.unused_data


def require_rejected(frame, dictionary=None):
    try:
        reference(frame, dictionary)
    except (zlib.error, AssertionError):
        return
    raise AssertionError("Python zlib accepted a malformed or truncated case")


def invoke(probe, frame_path, plain_path, mode, dictionary_path, consumed, error, capacity):
    command = [str(probe), str(frame_path), str(plain_path), mode, str(dictionary_path) if dictionary_path else "-", str(consumed), error or "-", str(capacity)]
    result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30)
    if result.returncode:
        raise RuntimeError(f"raw probe failed ({result.returncode}): {command}\n{result.stderr.decode(errors='replace')}")
    receipt = json.loads(result.stdout)
    if receipt.get("schema") != "vort.deflate.raw-direct-probe.v1" or receipt.get("status") != "ok":
        raise AssertionError(receipt)
    if receipt.get("mode") != mode or receipt.get("output_capacity") != capacity or receipt.get("repeat_calls") != 2:
        raise AssertionError(receipt)
    if receipt.get("decode_status") != ("rejected" if error else "decoded"):
        raise AssertionError(receipt)
    if error:
        if receipt.get("expected_error") != error:
            raise AssertionError(receipt)
    elif receipt.get("input_read") != consumed or receipt.get("output_written") != plain_path.stat().st_size:
        raise AssertionError(receipt)
    return receipt


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--probe-native", type=pathlib.Path, required=True)
    parser.add_argument("--probe-x86", type=pathlib.Path, required=True)
    parser.add_argument("--output-dir", type=pathlib.Path, required=True)
    args = parser.parse_args()
    args.output_dir.mkdir(parents=True, exist_ok=True)
    probes = [("native", args.probe_native.resolve()), ("x86", args.probe_x86.resolve())]
    cases = []
    block_kinds = set()

    def case(name, frame, plain, *, dictionary=None, error=None, capacity=None, modes=None, source="python-zlib", trailing=None):
        if capacity is None:
            capacity = len(plain)
        if not error:
            decoded, consumed, unused = reference(frame, dictionary)
            if decoded != plain or unused != (trailing or b""):
                raise AssertionError(f"Python reference mismatch: {name}")
            if frame:
                block_kinds.add((frame[0] >> 1) & 3)
        else:
            consumed = 0
            if error == "OutputTooSmall":
                decoded, _, _ = reference(frame, dictionary)
                if decoded != plain or capacity >= len(plain):
                    raise AssertionError("invalid output-capacity rejection case")
            else:
                require_rejected(frame, dictionary)
        frame_path = args.output_dir / f"{name}.raw"
        plain_path = args.output_dir / f"{name}.plain"
        frame_path.write_bytes(frame)
        plain_path.write_bytes(plain)
        dictionary_path = None
        if dictionary is not None:
            dictionary_path = args.output_dir / f"{name}.dictionary"
            dictionary_path.write_bytes(dictionary)
        if modes is None:
            modes = ("byte", "patterned", "single") if len(frame) <= 4096 else ("patterned", "single")
        receipts = []
        for mode in modes:
            for architecture, probe in probes:
                receipt = invoke(probe, frame_path, plain_path, mode, dictionary_path, consumed, error, capacity)
                if architecture == "x86" and receipt.get("pointer_bits") != 32:
                    raise AssertionError("x86 probe did not use 32-bit pointers")
                receipts.append({"architecture": architecture, **receipt})
        cases.append({
            "name": name,
            "source": source,
            "frame_bytes": len(frame),
            "plain_bytes": len(plain),
            "dictionary_bytes": len(dictionary) if dictionary is not None else None,
            "first_block_type": (frame[0] >> 1) & 3 if frame else None,
            "reference_input_read": consumed if not error else None,
            "reference_eof": True if not error else error == "OutputTooSmall",
            "trailing_bytes": len(trailing or b""),
            "expected_error": error,
            "output_capacity": capacity,
            "receipts": receipts,
        })

    for name, plain in payloads():
        for kind, level, strategy in (("stored", 0, zlib.Z_DEFAULT_STRATEGY), ("fixed", 6, zlib.Z_FIXED), ("default", 6, zlib.Z_DEFAULT_STRATEGY)):
            frame = compress(plain, level=level, strategy=strategy)
            case(f"{name}-{kind}", frame, plain)

    history = payloads()[3][1]
    for kind, strategy in (("fixed", zlib.Z_FIXED), ("dynamic", zlib.Z_DEFAULT_STRATEGY)):
        frame = compress(history, strategy=strategy, split=True)
        case(f"multi-block-history-{kind}", frame, history)
        suffix = compress(b"another stream") + b"tail"
        case(f"prefix-history-{kind}", frame + suffix, history, trailing=suffix, capacity=len(history) + 17)

    small_dictionary = b"abcdefghijklmnop"
    large_dictionary = randomish(49152)
    for name, dictionary, plain in (
        ("small", small_dictionary, b"X" + small_dictionary),
        ("window-tail", large_dictionary, large_dictionary[-8192:] + b"tail" + large_dictionary[-4096:]),
        ("empty", b"", b"explicit empty dictionary"),
    ):
        frame = compress(plain, dictionary=dictionary)
        case(f"dictionary-{name}", frame, plain, dictionary=dictionary)
        if name == "small":
            suffix = b"trailing raw bytes"
            case("dictionary-prefix", frame + suffix, plain, dictionary=dictionary, trailing=suffix)
            case("dictionary-missing", frame, plain, error="InvalidMatch", modes=("byte",))

    # Known Fixed and Stored fixtures have stable error classes across APIs.
    known = bytes.fromhex("cb48cdc9c90700")
    case("empty-input", b"", b"", error="TruncatedFrame", modes=("byte",))
    case("fixed-truncated", known[:-1], b"hello", error="TruncatedFrame", modes=("byte", "single"))
    case("stored-truncated", b"\x01\x04\x00\xfb\xffabc", b"abcd", error="TruncatedFrame", modes=("byte",))
    case("fixed-output-short", known, b"hello", error="OutputTooSmall", capacity=4, modes=("byte", "single"))
    case("fixed-output-zero", known, b"hello", error="OutputTooSmall", capacity=0, modes=("byte",))
    case("invalid-block-type", b"\x07", b"", error="InvalidDeflateBlockType", modes=("byte",))
    case("stored-length-mismatch", b"\x01\x00\x00\x00\x00", b"", error="StoredLengthMismatch", modes=("byte",))
    if not {0, 1, 2}.issubset(block_kinds):
        raise AssertionError(f"missing Stored/Fixed/Dynamic reference coverage: {block_kinds}")

    report = {
        "schema": "vort.deflate.raw-direct-diff.v1",
        "status": "ok",
        "python_zlib_compile": zlib.ZLIB_VERSION,
        "python_zlib_runtime": zlib.ZLIB_RUNTIME_VERSION,
        "max_payload_bytes": max(item["plain_bytes"] for item in cases),
        "max_frame_bytes": max(item["frame_bytes"] for item in cases),
        "successful_first_block_types": sorted(block_kinds),
        "cases": cases,
        "case_count": len(cases),
        "executions": sum(len(item["receipts"]) for item in cases),
    }
    report_path = args.output_dir / "report.json"
    report_path.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    print(json.dumps({"status": "ok", "report": str(report_path), "cases": len(cases), "executions": report["executions"]}, sort_keys=True))


if __name__ == "__main__":
    main()
