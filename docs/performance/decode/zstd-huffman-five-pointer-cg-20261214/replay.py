"""Recount frozen static Huf assembly and source identities without ELF or tools."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import tarfile

ROOT = Path(__file__).resolve().parent


def require(value, message):
    if not value:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def load():
    index = json.loads((ROOT / 'archive-index.json').read_bytes())
    files = {}
    with tarfile.open(ROOT / 'raw.tar.xz', 'r:xz') as archive:
        for m in archive:
            require(m.isfile() and not PurePosixPath(m.name).is_absolute() and '..' not in PurePosixPath(m.name).parts and m.name not in files, 'Invalid archive member')
            files[m.name] = archive.extractfile(m).read()
    require(set(files) == set(index['files']), 'Raw coverage differs')
    for name, expected in index['files'].items():
        require(expected == {'bytes': len(files[name]), 'sha256': sha(files[name])}, 'Raw checksum differs: ' + name)
    return files


def decode(text):
    rows = []
    pattern = re.compile(r'^\s*([0-9a-fA-F]+):\s+([a-z][a-z0-9.]*)\s*(.*?)\s*$')
    for line in text.splitlines():
        m = pattern.match(line)
        if m:
            rows.append({'pc': int(m[1], 16), 'mnemonic': m[2], 'operands': m[3]})
    return rows


def count(rows):
    return {'instructions': len(rows),
            'conditional_branches': sum(x['mnemonic'].startswith('j') and x['mnemonic'] != 'jmp' for x in rows),
            'stack_refs': sum(bool(re.search(r'\[(?:r|e)(?:bp|sp)[^]]*\]', x['operands'])) for x in rows),
            'calls': sum(x['mnemonic'] == 'call' for x in rows)}


def apply_patch(data, originals):
    outputs = {}
    for block in re.split(rb'(?=^diff --git )', data, flags=re.M):
        if not block:
            continue
        lines = block.splitlines(keepends=True)
        header = re.fullmatch(rb'diff --git a/(\S+) b/(\S+)\n', lines[0])
        require(header and header[1] == header[2], 'Source patch path differs')
        name = header[1].decode()
        source, position, result, index = originals[name].splitlines(keepends=True), 0, [], 1
        while index < len(lines):
            m = re.match(rb'@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@', lines[index])
            if not m:
                index += 1
                continue
            start = max(0, int(m[1]) - 1)
            require(position <= start <= len(source), 'Patch source offset differs')
            result += source[position:start]
            position, old, new = start, 0, 0
            index += 1
            while index < len(lines) and not lines[index].startswith(b'@@ '):
                line = lines[index]
                require(line[:1] in (b' ', b'+', b'-'), 'Unsupported patch record')
                if line[:1] in (b' ', b'-'):
                    require(position < len(source) and source[position] == line[1:], 'Source patch preimage differs')
                    position += 1
                    old += 1
                if line[:1] in (b' ', b'+'):
                    result.append(line[1:])
                    new += 1
                index += 1
            require(old == int(m[2] or b'1') and new == int(m[4] or b'1'), 'Patch counts differ')
        result += source[position:]
        outputs[name] = b''.join(result)
    return outputs


def replay(files):
    read = lambda n: json.loads(files[n])
    supplied = read('supplied-cg.json')
    freeze = read('origin/freeze.json')
    require(sha(files['origin/source.patch']) == freeze['patch_sha256'] == supplied['frozen_plan']['source_patch_sha256'] == '8f3a09fed0ce15909c5f210ab1b23314a6fdbc18671a1a918e7f6ff73668c75a', 'Frozen source patch identity differs')
    originals = {n: files['preimages/' + n] for n in freeze['source_files_sha256']}
    patched = apply_patch(files['origin/source.patch'], originals)
    require(set(patched) == set(originals), 'Patched file set differs')
    for n, expected in freeze['source_files_sha256'].items():
        require(sha(files['sources/' + n]) == expected and patched[n] == files['sources/' + n], 'Frozen changed-source snapshot differs')
    require(files['validation/source.patch'] == files['origin/source.patch'] and files['validation/freeze.json'] == files['origin/freeze.json'], 'Validation source epoch differs')
    require(files['validation/contracts.exit'].strip() == files['validation/probe-build.exit'].strip() == b'0', 'Focused gate failed')
    require(b'14/14 tests passed' in files['validation/contracts.log'] and b'11/11 steps succeeded' in files['validation/probe-build.log'], 'Focused gate count differs')
    audit = read('origin/source-audits.json')
    require(audit['prepared_synthetic_geometry_cases'] == 7168 and audit['prepared_eight_control_cases'] == 210 and audit['real_fixture_bytes_exact'] is True, 'Focused geometry/control scope differs')
    tables, whole = {}, {}
    commands = read('decoded/commands.json')
    require(len(commands) == 6 and all(x['exit'] == 0 and x['argv'][0] == 'objdump' for x in commands), 'Static decode commands differ')
    for index, role in enumerate(('baseline', 'candidate')):
        for kind in ('whole', 'five_body', 'eight_body'):
            rows = decode(files[f'decoded/{role}-{kind}.asm'].decode())
            counts = count(rows)
            expected = supplied[kind][index]
            require(counts == {k: expected[k] for k in counts}, 'Exact CG counts differ: ' + role + '-' + kind)
            if kind == 'whole':
                whole[role] = {x['pc']: x for x in rows}
            tables[role + '-' + kind] = counts
    candidate = whole['candidate']
    require(candidate[0x12b2f37]['mnemonic'] == 'add' and candidate[0x12b2f37]['operands'] == 'rcx,0x5', 'Common induction update differs')
    require(candidate[0x12b2c02]['mnemonic'] == 'mov' and '[rbp-0x88]' in candidate[0x12b2c02]['operands'] and
            candidate[0x12b2f3b]['mnemonic'] == 'cmp' and '[rbp-0x88]' in candidate[0x12b2f3b]['operands'], 'New limit spill/compare differs')
    old = whole['baseline']
    require('[rbp-0x68]' in old[0x12b2f2f]['operands'] and '[rbp-0x68]' in old[0x12b2f37]['operands'] and
            old[0x12b2f33]['operands'] == 'rsi,0xfffffffffffffffb' and
            old[0x12b2f3b]['mnemonic'] == 'cmp' and old[0x12b2f3b]['operands'] == 'rsi,0x4',
            'Removed old remaining-counter sequence differs')
    require(supplied['decision'].startswith('REJECT_NO_TIMING') and supplied['performance_claim'] == 'none', 'Declared stop decision changed')
    return {'schema': 'vort.zstd.five-pointer-static-replay.v1', 'complete_replay': True,
            'counts': tables, 'source_files': len(originals), 'source_patch_bytes': len(files['origin/source.patch']),
            'source_patch_sha256': freeze['patch_sha256'], 'binary_identity': supplied['binary'],
            'geometry_cases': 7168, 'eight_control_cases': 210, 'focused_tests': 14, 'probe_build_steps': 11,
            'decision': 'REJECT_NO_TIMING', 'common_induction_persists': True, 'new_end_limit_spill': True,
            'eight_body_byte_identity_claim': False, 'timing_started': False, 'adopted': False,
            'full_gate_completed': False, 'dynamic_or_causal_performance_claim': False,
            'source_or_probe_executions': 0}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--check', type=Path)
    args = parser.parse_args()
    os.sched_setaffinity(0, {0})
    result = replay(load())
    if args.check:
        require(result == json.loads(args.check.read_bytes()), 'Published summary differs')
    if args.out:
        require(not args.out.exists(), 'Output exists')
        args.out.write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
    print(json.dumps({'complete_replay': True, 'decision': result['decision'], 'counts': result['counts']}))
