#!/usr/bin/env python3
"""Exercise raw and zlib file and pipe commands against zlib-produced streams."""

import argparse
import mmap
from pathlib import Path
import subprocess
import tempfile
import zlib

from stdio_cli_gate import SENTINEL, TIMEOUT, failure, pipe_expect, pipe_select_supported, require, success


DICTIONARY = bytes(range(251)) * 210 + b"preset history suffix: " * 100
PLAIN = DICTIONARY[-2000:] + (b"vort\x00raw and zlib\xff" + bytes(range(53))) * 1900


def encode(plain, wbits, dictionary=None, level=6, strategy=zlib.Z_DEFAULT_STRATEGY):
    options = {"zdict": dictionary} if dictionary is not None else {}
    encoder = zlib.compressobj(level, wbits=wbits, strategy=strategy, **options)
    return encoder.compress(plain) + encoder.flush()


def check_modes(prefix, cwd):
    dictionary_path = cwd / "preset.dict"
    dictionary_path.write_bytes(DICTIONARY)
    (cwd / "wrong.dict").write_bytes(b"incorrect preset")
    output = cwd / "out"
    source = cwd / "input"

    def run(command, src, dst, *options, wire=b""):
        return subprocess.run([*prefix, command, src, dst, *options], cwd=cwd, input=wire,
                              capture_output=True, timeout=TIMEOUT)

    for wbits, fmt in [(-15, "raw"), (15, "zlib")]:
        for preset in [False, True]:
            dictionary = DICTIONARY if preset else None
            args = [dictionary_path.name] if preset else []
            command = f"decode-{fmt}{'-dict' if preset else ''}-file"
            wire = encode(PLAIN, wbits, dictionary)
            source.write_bytes(wire)
            success(command, run(command, "-", "-", *args, str(len(PLAIN)), wire=wire), PLAIN)
            success(command, run(command, source.name, "-", *args), PLAIN)
            output.write_bytes(SENTINEL)
            success(command, run(command, "-", output.name, *args, wire=wire))
            require(output.read_bytes() == PLAIN, f"{command}: incomplete pipe-to-file output")
            dict_count = f" dictionary_bytes={len(DICTIONARY)}" if preset else ""
            status = f"compressed_bytes={len(wire)}{dict_count} decoded_bytes={len(PLAIN)} path={output.name}\n"
            success(command, run(command, source.name, output.name, *args), status.encode())
            for cut, error, limit in [(wire[:-1], "TruncatedFrame", []),
                                      (wire + b"suffix", "TrailingData", []),
                                      (wire, "OutputLimitExceeded", [str(len(PLAIN) - 1)])]:
                output.write_bytes(SENTINEL)
                failure(command, run(command, "-", output.name, *args, *limit, wire=cut), error)
                require(output.read_bytes() == SENTINEL, f"{command}: published failed decode")

        command = f"decode-{fmt}-file"
        for level, strategy in [(0, zlib.Z_DEFAULT_STRATEGY), (6, zlib.Z_FIXED)]:
            success(command, run(command, "-", "-", wire=encode(PLAIN, wbits, level=level, strategy=strategy)), PLAIN)
        success(command, run(command, "-", "-", "0", wire=encode(b"", wbits)))

    first = encode(PLAIN, 15, DICTIONARY)
    source.write_bytes(first)
    failure("missing DICTID binding", run("decode-zlib-file", "-", "-", wire=first), "NeedDictionary")
    for src in [source.name, "-"]:
        output.write_bytes(SENTINEL)
        failure("wrong DICTID binding", run("decode-zlib-dict-file", src, output.name, "wrong.dict", wire=first),
                "ChecksumMismatch")
        require(output.read_bytes() == SENTINEL, "rejected dictionary changed the destination")
    corrupt = first[:-1] + bytes([first[-1] ^ 1])
    output.write_bytes(SENTINEL)
    failure("zlib footer", run("decode-zlib-dict-file", "-", output.name, dictionary_path.name, wire=corrupt),
            "ChecksumMismatch")
    require(output.read_bytes() == SENTINEL, "checksum failure replaced output")

    for preset in [False, True]:
        command = f"decode-zlib-{'dict-' if preset else ''}concat-file"
        args = [dictionary_path.name] if preset else []
        stream = (first if preset else encode(PLAIN, 15)) + encode(b"", 15) + encode(b"last", 15)
        plain = PLAIN + b"last"
        success(command, run(command, "-", "-", *args, str(len(plain)), wire=stream), plain)
        source.write_bytes(stream)
        dict_count = f" dictionary_bytes={len(DICTIONARY)}" if preset else ""
        status = f"compressed_bytes={len(stream)}{dict_count} decoded_bytes={len(plain)} path={output.name}\n"
        success(command, run(command, source.name, output.name, *args), status.encode())
        require(output.read_bytes() == plain, f"{command}: wrong named output")
        failure(command, run(command, "-", "-", *args, str(len(plain) - 1), wire=stream),
                "OutputLimitExceeded", plain)


def check_live(prefix, cwd):
    first = b"flushed prefix" * 50
    for wbits, command in [(-15, "decode-raw-file"), (15, "decode-zlib-file")]:
        encoder = zlib.compressobj(wbits=wbits)
        head = encoder.compress(first) + encoder.flush(zlib.Z_SYNC_FLUSH)
        tail = encoder.compress(b"tail") + encoder.flush()
        with subprocess.Popen([*prefix, command, "-", "-"], cwd=cwd, stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0) as proc:
            try:
                proc.stdin.write(head)
                pipe_expect(proc, command, first)
                stdout, stderr = proc.communicate(tail, timeout=TIMEOUT)
                require(proc.returncode == 0 and stdout == b"tail" and not stderr, f"{command}: invalid tail")
            finally:
                if proc.poll() is None:
                    proc.kill()


def check_large_dictionary(prefix, cwd):
    preset = cwd / "large.dict"
    with preset.open("w+b") as f:
        f.seek(128 * 1024 * 1024)
        f.write(DICTIONARY)
        f.flush()
        with mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as full:
            wire = encode(PLAIN, 15, full)
            require(wire[1] & 32 and int.from_bytes(wire[2:6], "big") == zlib.adler32(full),
                    "missing full-dictionary reference ID")
    for cmd, data in [("decode-zlib-dict-concat-file", wire * 2), ("decode-raw-dict-file", wire[6:-4])]:
        result = subprocess.run([*prefix, cmd, "-", "-", preset.name], cwd=cwd, input=data,
                                capture_output=True, timeout=TIMEOUT)
        success(cmd, result, PLAIN * 2 if cmd == "decode-zlib-dict-concat-file" else PLAIN)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path)
    parser.add_argument("--wasi-runner", type=Path)
    args = parser.parse_args()
    prefix = [str(args.cli.resolve())]
    if args.wasi_runner:
        prefix[:0] = ["node", "--no-warnings", str(args.wasi_runner.resolve())]
    with tempfile.TemporaryDirectory(prefix="vort-deflate-stdio-") as directory:
        cwd = Path(directory)
        check_modes(prefix, cwd)
        check_large_dictionary(prefix, cwd)
        if pipe_select_supported():
            check_live(prefix, cwd)
    print(f"raw_zlib_stdio_cli mode={'wasi' if args.wasi_runner else 'native'} zlib={zlib.ZLIB_RUNTIME_VERSION} status=ok")


if __name__ == "__main__":
    main()
