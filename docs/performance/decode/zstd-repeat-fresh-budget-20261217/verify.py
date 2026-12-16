"""Verify archived bytes and receipts; run only the two pinned pure metadata readers."""
import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import struct
import sys
import tarfile
import types

SOURCE_DIGEST = '7f298cc686e10053bfefbf168c7de98f87600687188aec459c52cba1a0ffd0f6'
ELF_SHA = 'e3197446612a1fefaca8297e15f9a6a9f84c1b742a93fe5effe15f243c806d5c'
REF_SHA = '8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b'
WIRE_SHA = '955cd783f19d3c21caf6d98524f798e3d2f0dda63ceb2079b673c22d0da67c18'
PLAIN_SHA = 'ec498b089753acbfbf549a594cf3ed006c705c010a864064ee0ccd5aa6bf6819'
ORIGINAL_WIRE_SHA = '05ecd96dfb0067880698eacef78176eae7ee1da9ccfb16ea0729c9fb584b71ec'
ORIGINAL_PLAIN_SHA = 'b01b411ac3b5ce2fbf37242c0c59d2d236d2f7039937c1b1a0f18f4cc02549fe'
PARSER_SHAS = {'wire_headers.py': 'd61801e268fc070229b12de8840670344239601dd162c19f967de5f931e5a00f',
               'verify_widths.py': 'db3db22d11e67f7c5cc702f10e0df6cba76f6f779304ca3de67f2fcf95c1cc0a'}

def sha(data):
    return hashlib.sha256(data).hexdigest()

def require(ok, label):
    if not ok:
        raise ValueError(label)

def safe(name):
    p = PurePosixPath(name)
    require(name and not p.is_absolute() and '..' not in p.parts and str(p) == name, 'unsafe member: ' + name)

def frame(data):
    require(data[:4] == bytes.fromhex('28b52ffd'), 'standard magic')
    descriptor = data[4]
    require(not descriptor & 8, 'reserved frame descriptor')
    single, checksum = bool(descriptor & 32), bool(descriptor & 4)
    pos = 5 + (not single)
    pos += (0, 1, 2, 4)[descriptor & 3]
    flag = descriptor >> 6
    fcs_len = (1 << flag) if single or flag else 0
    size = int.from_bytes(data[pos:pos+fcs_len], 'little') + (256 if fcs_len == 2 else 0)
    pos += fcs_len
    blocks = []
    while True:
        require(pos + 3 <= len(data), 'block header bounds')
        at = pos
        header = int.from_bytes(data[pos:pos+3], 'little')
        kind, length, last = (header >> 1) & 3, header >> 3, bool(header & 1)
        require(kind != 3, 'reserved block')
        pos += 3
        end = pos + (1 if kind == 1 else length)
        require(end <= len(data), 'block payload bounds')
        blocks.append(dict(at=at, type=kind, length=length, last=last, payload_start=pos, payload_end=end))
        pos = end
        if last:
            break
    require(pos + (4 if checksum else 0) == len(data), 'exact frame endpoint')
    return dict(descriptor=descriptor, single=single, checksum=checksum, size=size, blocks=blocks)

def durations(node, path=''):
    if isinstance(node, dict):
        for key, value in node.items():
            here = path + '.' + key if path else key
            if key.endswith('_ns') or key == 'summary':
                yield here
            yield from durations(value, here)
    elif isinstance(node, list):
        for i, value in enumerate(node):
            yield from durations(value, f'{path}[{i}]')

def verify(package):
    manifest = json.loads((package / 'manifest.json').read_bytes())
    require(manifest['schema'] == 'vort.repeat-fresh-package.v1', 'package schema')
    archive_record = manifest['archive']
    safe(archive_record['path'])
    archive_path = package / archive_record['path']
    archive_bytes = archive_path.read_bytes()
    require(len(archive_bytes) == archive_record['bytes'] < 64 * 1024 * 1024, 'single small archive')
    require(sha(archive_bytes) == archive_record['sha256'], 'archive SHA')
    members = {}
    with tarfile.open(archive_path, 'r:xz') as archive:
        for member in archive:
            safe(member.name)
            require(member.isfile() and member.name not in members, 'regular unique archive member')
            require(member.size <= 16 * 1024 * 1024, 'member size cap')
            members[member.name] = archive.extractfile(member).read()
    require(len(members) == manifest['archive_members'] == 42, 'archive member count')
    index_bytes = members.pop(manifest['index']['member'])
    require(len(index_bytes) == manifest['index']['bytes'] and sha(index_bytes) == manifest['index']['sha256'], 'index SHA')
    index = json.loads(index_bytes)
    require(index['files'] == manifest['files'], 'internal/external file index')
    require(index['original_records'] == 37 and index['checksum_records'] == 3 and index['supplemental_records'] == 1, 'record groups')
    require(len(manifest['files']) == 41 and manifest['payload_records'] == 41, 'payload count')
    payload = {}
    for name, record in manifest['files'].items():
        safe(name)
        safe(record['member'])
        data = members.pop(record['member'])
        require(len(data) == record['bytes'] and sha(data) == record['sha256'], 'payload SHA: ' + name)
        payload[name] = data
    require(not members, 'unindexed members')
    read = lambda name: json.loads(payload[name])
    original_checks = {}
    for line in payload['SHA256SUMS'].decode().splitlines():
        digest, name = line.split('  ', 1)
        require(name not in original_checks, 'original checksum duplicate')
        require(sha(payload[name]) == digest, 'original checksum: ' + name)
        original_checks[name] = digest
    require(original_checks == manifest['original_checksums'] and len(original_checks) == 37, 'all original 37 records')
    original_checksum = read('checksum-terminal.json')
    require(original_checksum['exit_code'] == 0 and original_checksum['checked_files'] == 37, 'original checksum terminal')
    require(original_checksum['checksums_sha256'] == sha(payload['SHA256SUMS']), 'original checksum list receipt')
    require(original_checksum['stdout_sha256'] == sha(payload['checksum.stdout']), 'original checksum stdout')
    require(set(payload['checksum.stdout'].decode().splitlines()) == {name + ': OK' for name in original_checks}, '37 original checksum outcomes')

    provenance, metadata, proof = read('provenance.json'), read('metadata.json'), read('exact-description-proof.json')
    # Reject historical path reads and native/process/network/signal events.
    # Absolute paths inside the receipts remain inert strings.
    frozen_guard = read('supplemental/frozen-source-state.json')['source']
    forbidden = [manifest['original_root'], frozen_guard['root'], frozen_guard['dependency']['root'],
                 provenance['reference']['path'], provenance['manifest']['path'], proof['parser_archive']['path']]
    audit = {'historical_path_attempts': 0, 'forbidden_execution_attempts': 0}
    def audit_guard(event, args):
        if event == 'open' and args and isinstance(args[0], (str, bytes)):
            name = args[0].decode(errors='surrogateescape') if isinstance(args[0], bytes) else args[0]
            if any(name == old or name.startswith(old + '/') for old in forbidden):
                audit['historical_path_attempts'] += 1
                raise ValueError('historical path read forbidden: ' + name)
        if event.startswith(('subprocess.', 'ctypes.', 'socket.')) or event in ('os.kill', 'os.killpg'):
            audit['forbidden_execution_attempts'] += 1
            raise ValueError('execution event forbidden: ' + event)
    sys.addaudithook(audit_guard)
    original_wire, original_plain = payload['original.wire'], payload['original.plain']
    wire, plain, block_payload = payload['repeated-fresh.wire'], payload['reference.plain'], payload['block.payload']
    require(sha(original_wire) == ORIGINAL_WIRE_SHA and len(original_wire) == 3884, 'original wire identity')
    require(sha(original_plain) == ORIGINAL_PLAIN_SHA and len(original_plain) == 65536, 'original plain identity')
    require(sha(wire) == WIRE_SHA and len(wire) == 62041, 'synthetic wire identity')
    require(sha(plain) == PLAIN_SHA and len(plain) == 1048576, 'recorded reference plain identity')
    fixture = provenance['fixture']
    require(fixture['key'] == 'zstd/nci/65536/19' and fixture['scope'] == 'silesia', 'original dataset')
    require(fixture['encoded_sha256'] == ORIGINAL_WIRE_SHA and fixture['input_sha256'] == ORIGINAL_PLAIN_SHA, 'fixture hash provenance')
    require(fixture['generator'] == dict(api='ZSTD_compress', level=19, version='1.6.0'), 'fixture generator')
    original_frame, synthetic = frame(original_wire), frame(wire)
    require(original_frame['size'] == 65536 and len(original_frame['blocks']) == 1, 'original single block')
    old_block = original_frame['blocks'][0]
    require(old_block['type'] == 2 and original_wire[old_block['payload_start']:old_block['payload_end']] == block_payload, 'unchanged source payload')
    require(len(block_payload) == 3874, 'payload length')
    expected_wire = bytes.fromhex('28b52ffd') + b'\xa0' + struct.pack('<I', 1048576)
    for i in range(16):
        expected_wire += ((len(block_payload) << 3) | 4 | (i == 15)).to_bytes(3, 'little') + block_payload
    require(expected_wire == wire, 'exact sixteen-header reassembly')
    require(synthetic['descriptor'] == 0xa0 and synthetic['single'] and not synthetic['checksum'] and synthetic['size'] == 1048576, 'synthetic FCS/lifecycle')
    require(len(synthetic['blocks']) == 16 and metadata['repcode_reset'] is False and metadata['compressed_payload_modified'] is False, 'sixteen unmodified payloads')
    require(metadata['sequence_count'] == 1342 and metadata['sequence_mode'] == '0xa8', 'minimum count/mode metadata')
    for i, block in enumerate(synthetic['blocks']):
        record = metadata['blocks'][i]
        require(wire[block['payload_start']:block['payload_end']] == block_payload, 'identical payload')
        require(record['index'] == i and record['header_offset'] == block['at'] and record['payload_offset'] == block['payload_start'], 'minimum block endpoint')
        require(record['last'] == (i == 15) and record['payload_sha256'] == sha(block_payload), 'block last/hash')
        require(record['sequence_count'] == 1342 and record['sequence_mode'] == '0xa8', 'each block count/mode')

    # Only these exact, previously archived pure-reader modules are executed.
    # Their __main__ branches are false; no repro/CLI scripts are imported.
    loaded = {}
    for filename, expected_sha in PARSER_SHAS.items():
        data = payload['parser/' + filename]
        require(sha(data) == expected_sha, 'pinned pure helper: ' + filename)
        name = filename[:-3]
        module = types.ModuleType(name)
        module.__file__ = str(package / 'pure-metadata' / filename)
        loaded[name] = module
        sys.modules[name] = module
        exec(compile(data, module.__file__, 'exec'), module.__dict__)
    h, v = loaded['wire_headers'], loaded['verify_widths']
    source_zstd = payload['source/src/zstd.zig']
    arrays = v.extra_arrays(source_zstd)
    require(proof['source_zstd_sha256'] == sha(source_zstd) and proof['parser_sha256'] == PARSER_SHAS, 'metadata reader source identities')
    parsed = h.parse(wire)
    require([(b['at'], b['type'], b['payload_start'], b['payload_end']) for b in parsed['blocks']] == [(b['at'], b['type'], b['payload_start'], b['payload_end']) for b in synthetic['blocks']], 'independent parser endpoints')
    rows = []
    for block in synthetic['blocks']:
        data = wire[block['payload_start']:block['payload_end']]
        _, at = v.literal_payload(data)
        count, at = v.sequence_count(data, at)
        start = at
        require(count == 1342 and data[start] == 0xa8, 'pure metadata count/mode')
        at += 1
        channels = []
        for field, (_, limit, _), extra in zip(v.FIELDS, v.TABLES, arrays, strict=True):
            begin = at
            certificate, at = v.counts(data, at, limit, extra)
            channels.append(dict(field=field, log=certificate['log'], cells=1 << certificate['log'], description_bytes=at-begin, description_sha256=sha(data[begin:at])))
        prefix = data[start:at]
        require(len(prefix) == 64 and at < len(data), 'complete fresh descriptor')
        for suffix in (b'', b'\x00\x00', b'\xff\xff'):
            isolated, end = prefix + suffix, 1
            for (_, limit, _), extra in zip(v.TABLES, arrays, strict=True):
                _, end = v.counts(isolated, end, limit, extra)
            require(end == 64, 'self-termination with suffix')
        packed = sum((7 if c['field'] == 'of' else 5) * c['cells'] for c in channels)
        require([c['log'] for c in channels] == [8, 8, 8] and packed == 4352, 'actual single-key table capacity')
        rows.append(dict(header_offset=block['at'], payload_sha256=sha(data), positive_sequence_count=count, mode='0xa8', description_start_in_payload=start, description_end_in_payload=at, description_bytes=64, description_sha256=sha(prefix), packed_table_bytes=packed, channels=channels, isolated_self_termination_and_suffix_invariance=True))
    require(rows == proof['rows'], 'all sixteen archived metadata rows')
    require(len({(r['positive_sequence_count'], r['description_sha256'], r['description_bytes']) for r in rows}) == 1, 'one exact count+descriptor key')
    model = dict(occurrences_saturated=9, pending_table_bytes_saturated=min(16*4352, 49153), pending_description_bytes_saturated=min(16*64, 1025), prior_after_success='blocked', scope='State metadata model only; runtime cache hit counts not observed')
    require(proof['current_policy_model'] == model, 'occurrence model')
    require(proof['occurrences'] == 16 and proof['unique_exact_count_and_description_keys'] == 1 and proof['one_key_packed_table_bytes'] == 4352 and proof['one_key_description_bytes'] == 64, 'exact-key certificate totals')
    require(all(proof[k] is True for k in ('one_key_fits_table_pool', 'one_key_fits_description_pool', 'one_key_fits_slots', 'counted_occurrence_slots_exceed_8')), 'distinct-key capacity')

    ref, ref_process, cli = read('reference-terminal.json'), read('reference-process-terminal.json'), read('cli-terminal.json')
    require(ref['valid'] is True and ref['is_error'] is False and ref['calls'] == 1 and ref['return_size_t'] == 1048576 and ref['reference_version'] == '1.6.0', 'recorded native reference receipt')
    require(ref['decoded']['sha256'] == PLAIN_SHA and ref['decoded']['bytes'] == len(plain), 'reference output receipt')
    require(json.loads(payload['reference.stdout']) == ref, 'original reference stdout')
    require(ref_process['exit_code'] == 0 and ref_process['reference_ZSTD_decompress_calls'] == 1, 'reference process terminal')
    require(ref_process['stdout_sha256'] == sha(payload['reference.stdout']) and ref_process['stderr_sha256'] == sha(payload['reference.stderr']), 'reference stdio SHA')
    expected_blocks = [dict(index=i, sha256=sha(plain[i*65536:(i+1)*65536]), equals_original_plain=plain[i*65536:(i+1)*65536] == original_plain) for i in range(16)]
    require(ref['decoded_blocks'] == expected_blocks and ref['equals_16_original_plain_copies'] is False and plain != original_plain*16, 'carried-history output evidence')
    report = read('cli-report.json')
    require(cli['exit_code'] == 0 and payload['cli.exit'] == b'0\n' and cli['CLI_invocations'] == 1, 'CLI actual terminal')
    require(cli['argv'] == read('cli-command.json'), 'original CLI argv')
    original_root = manifest['original_root']
    candidate_path, reference_path = provenance['candidate']['path'], provenance['reference']['path']
    expected_argv = ['taskset', '-c', '0', candidate_path, '--codec', 'zstd', '--input', original_root+'/reference.plain', '--encoded-input', original_root+'/repeated-fresh.wire', '--iterations', '1', '--rounds', '2', '--warmup', '0', '--lifecycle', 'prepared', '--reference', reference_path, '--output', original_root+'/cli-report.json']
    require(cli['argv'] == expected_argv, 'one original prepared command')
    require(cli['stdout_sha256'] == sha(payload['cli.stdout']) and cli['stderr_sha256'] == sha(payload['cli.stderr']), 'CLI stdio SHA')
    require(cli['report_sha256'] == sha(payload['cli-report.json']) and json.loads(payload['cli.stdout']) == report, 'CLI report receipt')
    require(report['schema'] == 'vort.decode-compare.v1' and report['codec'] == 'zstd' and report['lifecycle'] == 'prepared', 'CLI schema/lifecycle')
    require((report['iterations'], report['rounds'], report['warmup']) == (1, 2, 0) and len(report['pairs']) == 2 and report['warmup_pairs'] == [], 'one prime plus two recorded decodes')
    require(cli['prepared_priming_decodes_per_implementation'] == 1 and cli['recorded_decodes_per_implementation'] == 2 and cli['total_decodes_per_implementation'] == 3, 'recorded decode budget')
    require(report['input_bytes'] == len(plain) and report['encoded_bytes'] == len(wire) and report['input_sha256'] == PLAIN_SHA and report['encoded_sha256'] == WIRE_SHA and report['reference_version'] == '1.6.0', 'CLI input/reference identities')
    require(all(report['validation'][k] is True for k in ('every_iteration_count', 'full_output_per_batch', 'guards_per_batch', 'input_unchanged_per_batch', 'prepared_priming')), 'recorded full-output and guards')
    require(report['validation'] == cli['validation'], 'CLI validation receipt')
    require(report['alignment']['guard_bytes'] == 64, 'guard scope')
    require([(p['pair_id'], p['first']) for p in report['pairs']] == [(0, 'vort'), (1, 'reference')], 'balanced recorded pairs')
    require(all(p['vort_mix'] == p['reference_mix'] for p in report['pairs']), 'recorded output/count mixes')
    benchmark = report['provenance']
    require(benchmark['executable_sha256'] == ELF_SHA and benchmark['cpu_affinity'] == '0' and benchmark['benchmark_threads'] == 1 and benchmark['codec_thread_policy'] == 'single', 'ELF/CPU/thread scope')
    require(benchmark['optimize'] == 'ReleaseFast' and benchmark['zig_version'] == '0.16.0' and benchmark['target_cpu'] == 'skylake+pku+sgx', 'compile provenance receipt')
    require(report['reference_paths'] == [reference_path] and reference_path in report['loaded_shared_library_paths'], 'pinned loader receipt')

    frozen_bytes = payload['supplemental/frozen-source-state.json']
    frozen = json.loads(frozen_bytes)['source']
    require(sha(frozen_bytes) == provenance['frozen_source_state']['sha256'], 'archived frozen state identity')
    recomputed = sha(json.dumps({k:v for k,v in frozen.items() if k != 'digest'}, sort_keys=True).encode())
    require(recomputed == frozen['digest'] == SOURCE_DIGEST == cli['source_digest'] == provenance['source_digest'] == manifest['source_digest'], 'source-state digest')
    require(len(frozen['sha256']) == 3333 and len(frozen['dependency']['sha256']) == 18, 'source/Vail identity scope')
    before, after = read('cli-identity-before.json'), read('cli-identity-after.json')
    require(before == after and cli['all_inputs_source_dependency_unchanged'] is True, 'recorded before/after identity maps')
    for name, digest in frozen['sha256'].items():
        require(before[frozen['root']+'/'+name]['sha256'] == digest, 'recorded source identity: ' + name)
    for name, digest in frozen['dependency']['sha256'].items():
        require(before[frozen['dependency']['root']+'/'+name]['sha256'] == digest, 'recorded Vail identity: ' + name)
    selected = [n for n in payload if n.startswith('source/')]
    require(len(selected) == 6, 'selected source byte scope')
    for name in selected:
        original_name = name.removeprefix('source/')
        require(sha(payload[name]) == frozen['sha256'][original_name], 'selected source bytes: ' + name)
    require(before[candidate_path]['sha256'] == provenance['candidate']['sha256'] == ELF_SHA == manifest['candidate']['sha256'], 'candidate binary provenance only')
    require(before[reference_path]['sha256'] == provenance['reference']['sha256'] == REF_SHA == manifest['reference']['sha256'], 'reference binary provenance only')
    require(before[original_root+'/reference.plain']['sha256'] == PLAIN_SHA and before[original_root+'/repeated-fresh.wire']['sha256'] == WIRE_SHA, 'recorded synthetic input maps')
    eligibility, result = read('duration-eligibility.json'), read('result.json')
    require(eligibility['all_raw_duration_fields_eligible'] is False and eligibility['marked_paths'] == list(durations(report)), 'all raw durations ineligible')
    require(provenance['all_durations_eligible'] is False and cli['all_duration_fields_eligible'] is False and cli['timing_eligible'] is False and result['timing_eligible'] is False and manifest['all_durations_eligible'] is False, 'timing scope')
    require(result['cache_hit_counts_observed'] is False and cli['cache_hit_counts_reported'] is False and manifest['cache_hit_counts_observed'] is False, 'no invented cache hit observations')
    require(all(record['performance_claim'] is False for record in (result, provenance, cli, proof, manifest)), 'no performance claim')
    require(result['current_occurrence_capacity_model'] == model and result['exact_key_count'] == 1 and result['fresh_occurrences'] == 16 and result['packed_table_bytes_per_key'] == 4352 and result['descriptor_bytes_per_key'] == 64, 'result model agreement')
    metadata_terminal = read('metadata-process-terminal.json')
    require(metadata_terminal['exit_code'] == 0 and metadata_terminal['native_calls'] == 0 and metadata_terminal['pure_metadata_only'] is True, 'pure metadata terminal')
    require(metadata_terminal['stdout_sha256'] == sha(payload['metadata-proof.stdout']) and metadata_terminal['stderr_sha256'] == sha(payload['metadata-proof.stderr']), 'pure metadata stdio')
    return dict(schema='vort.repeat-fresh-offline-verification.v1', verified=True,
                original_records=37, checksum_records=3, supplemental_records=1, payload_records=41,
                archive_sha256=archive_record['sha256'], wire_sha256=WIRE_SHA, reference_plain_sha256=PLAIN_SHA,
                fresh_occurrences=16, exact_keys=1, sequence_count=1342, descriptor_bytes=64, table_bytes=4352,
                source_digest=SOURCE_DIGEST, source_identity_receipts=3333, dependency_identity_receipts=18,
                selected_source_byte_files=6, native_reference_receipt_exit=0, CLI_receipt_exit=0,
                binary_bytes_included=False, decoded_plain_included=True, decoder_rerun=False,
                native_execution=False, subprocess_execution=False, historical_paths_opened=False, audit_guard=audit,
                timing_eligible=False, cache_hit_counts_observed=False, performance_claim=False,
                limitation='Validates exact bytes and original decode receipts; does not rerun a decoder or verify omitted binary/full-source bytes.')

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--package', type=Path, default=Path(__file__).resolve().parent)
    parser.add_argument('--output', type=Path)
    options = parser.parse_args()
    result = verify(options.package)
    text = json.dumps(result, indent=2, sort_keys=True) + '\n'
    if options.output:
        options.output.write_text(text)
    print(text, end='')
