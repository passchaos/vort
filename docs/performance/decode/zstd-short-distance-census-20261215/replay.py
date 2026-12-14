"""Replay only frozen-wire copy8 census metadata and 72 joint matrices; no codec calls."""
import argparse
import copy
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import tarfile

NAMES = ('dickens', 'mozilla', 'mr', 'nci', 'ooffice', 'osdb', 'reymont', 'samba', 'sao', 'webster', 'x-ray', 'xml')
FIELDS = ('key', 'codec', 'name', 'size', 'level', 'scope', 'input_path', 'encoded_input_path',
          'input_bytes', 'input_first_byte', 'encoded_bytes', 'input_sha256', 'encoded_sha256', 'generator')


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def profile_check(profile):
    for key in ('sequence_count', 'match_bytes', 'eligible_count', 'eligible_bytes'):
        require(type(profile[key]) is int and 0 <= profile[key] < 2**64, 'Invalid census counter')
    counts, byte_counts = profile['joint_counts'], profile['joint_bytes']
    require(len(counts) == len(byte_counts) == 8 and all(len(row) == 57 for row in counts + byte_counts),
            'Census joint matrix dimensions changed')
    for count_row, byte_row in zip(counts, byte_counts, strict=True):
        for column, (count, size) in enumerate(zip(count_row, byte_row, strict=True)):
            require(type(count) is int and type(size) is int and 0 <= count < 2**64 and 0 <= size < 2**64 and
                    size == count * (column + 8), 'Joint count/length bytes disagree')
    require(sum(map(sum, counts)) == profile['eligible_count'] and sum(map(sum, byte_counts)) == profile['eligible_bytes'] and
            profile['eligible_count'] <= profile['sequence_count'] and profile['eligible_bytes'] <= profile['match_bytes'] and
            profile['zeroEligible'] == (profile['eligible_count'] == 0), 'Census totals or zero status disagree')


def verify(files):
    read = lambda name: json.loads(files[name])
    report, manifest = read('report.json'), read('manifest.json')
    require(report['schema'] == 'vort.zstd.short-distance-census.v1' and report['complete'] is True and
            report['manifest']['sha256'] == sha(files['manifest.json']) and manifest['schema'] == 'vort.decode-matrix.v1',
            'Census/manifest schema, completion or identity differs')
    expected = {f'zstd/{name}/{size}/{level}' for name in NAMES for size in ('65536', '1048576', 'full') for level in (3, 19)}
    fixtures = {f['key']: f for f in manifest['fixtures'] if f['codec'] == 'zstd'}
    require(sum(f['codec'] == 'zstd' for f in manifest['fixtures']) == 72 and set(fixtures) == expected and len(report['rows']) == 72 and
            len({f['encoded_sha256'] for f in fixtures.values()}) == 72, 'Missing/duplicate diagnostic fixture matrix')
    require(report['manifest']['source_revision'] == manifest['source']['revision'] and
            report['manifest']['frozen_manifest'] == manifest['frozen_manifest'] and
            report['manifest']['original_native_freeze'] == manifest['original_native_freeze'], 'Borrowed manifest provenance differs')
    analysis = report['analysis']
    require(analysis['api'] == 'benchmarkNativeSequenceCopyProfile' and analysis['output_writes'] is False and
            analysis['production_executor_hits_measured'] is False and analysis['dynamic_timing'] is False and
            analysis['timing_eligible'] is False and analysis['joint_axes'] ==
            {'first': 'match_offset', 'first_min': 8, 'first_max': 15, 'second': 'match_length', 'second_min': 8, 'second_max': 64},
            'Diagnostic analysis scope or axes changed')
    aggregate = {'wire_count': 72, 'unique_wire_count': 72, 'input_bytes': 0, 'encoded_bytes': 0, 'zero_eligible_wire_count': 0,
                 'profile': {'sequence_count': 0, 'match_bytes': 0, 'eligible_count': 0, 'eligible_bytes': 0,
                             'joint_counts': [[0] * 57 for _ in range(8)], 'joint_bytes': [[0] * 57 for _ in range(8)], 'zeroEligible': True}}
    visited = set()
    for row in report['rows']:
        fixture = row['fixture']; key = fixture['key']
        require(key in fixtures and key not in visited and fixture == {field: fixtures[key][field] for field in FIELDS},
                'Diagnostic row fixture identity changed or duplicated')
        visited.add(key); validation = row['validation']
        require(validation['public_api'] == 'decodeFrameInto' and validation['written_bytes'] == fixture['input_bytes'] and
                all(validation[k] is True for k in ('completed_before_profile', 'full_plain_equal', 'output_guards_intact',
                    'source_unchanged_after_decode', 'source_unchanged_after_profile', 'manifest_paths_hashes_sizes_verified')),
                'Public decode-before-profile validation missing')
        profile = row['profile']; profile_check(profile)
        aggregate['input_bytes'] += fixture['input_bytes']; aggregate['encoded_bytes'] += fixture['encoded_bytes']
        aggregate['zero_eligible_wire_count'] += int(profile['zeroEligible'])
        for field in ('sequence_count', 'match_bytes', 'eligible_count', 'eligible_bytes'):
            aggregate['profile'][field] += profile[field]
        for field in ('joint_counts', 'joint_bytes'):
            for i in range(8):
                for j in range(57):
                    aggregate['profile'][field][i][j] += profile[field][i][j]
    aggregate['profile']['zeroEligible'] = aggregate['profile']['eligible_count'] == 0
    profile_check(aggregate['profile']); require(aggregate == report['aggregate'], '72-row census aggregate differs')
    identities = read('identities.json'); executable = read('validation/' + identities['executable_name'])
    command = read('validation/' + identities['run_label'] + '.command.json')
    require(command[:4] == ['taskset', '-c', '6', executable['path']] and
            command[command.index('--manifest-sha256') + 1] == sha(files['manifest.json']) and
            command[command.index('--manifest') + 1] == report['manifest']['path'], 'Diagnostic command/probe binding differs')
    for label in (identities['build_label'], identities['run_label']):
        require(files['validation/' + label + '.exit'].strip() == b'0', 'Diagnostic runner lacks terminal zero exit')
    prefix = 'validation/' + identities['source_prefix'] + '/'
    receipt = read(prefix + 'static-receipt.json')
    patch = receipt['full_corrected_source_patch']
    require(sha(files[prefix + 'source.patch']) == patch['sha256'] == executable['source_patch_sha256'] and
            len(files[prefix + 'source.patch']) == patch['bytes'], 'Corrected diagnostic source patch differs')
    for name, identity in receipt['source_files'].items():
        data = files[prefix + 'candidate-source/' + name]
        require(sha(data) == identity['sha256'] and len(data) == identity['bytes'], 'Corrected diagnostic source snapshot differs')
    original = read('validation/executable.json'); first = read('validation/first-binary-preservation.json')
    require(first['sha256'] == original['sha256'] and first['original_install'] == original['path'] and first['same_bytes'] is True and
            identities['expected'][first['preserved_binary']] == first['sha256'], 'Retained first binary identity differs')
    require(files['validation/census.exit'].strip() == b'1' and b'StreamTooLong' in files['validation/census.log'],
            'Original failed census runtime receipt missing')
    from source_proof import verify_source
    source = verify_source(files)
    require(identities['before'] == identities['after'] == identities['expected'] and
            identities['expected'][executable['path']] == executable['sha256'], 'Diagnostic source/probe/fixture identities drifted')
    for fixture in fixtures.values():
        for path, digest in [('input_path', 'input_sha256'), ('encoded_input_path', 'encoded_sha256')]:
            require(identities['expected'][fixture[path]] == fixture[digest], 'Diagnostic fixture watch missing')
    return {'schema': 'vort.zstd.short-distance-census-replay.v1', 'complete_replay': True, 'rows': 72,
            'aggregate': aggregate, 'source_proof': source, 'source_or_probe_executions': 0, 'timing_eligible': False,
            'production_executor_hits_measured': False, 'dynamic_timing': False,
            'scope': 'Independent frozen-wire sequence-shape metadata; no Dense/Wide timing or execution-hit inference'}


def negative_tests(files):
    cases = []
    mutations = [('joint count changed', lambda r: r['rows'][0]['profile']['joint_counts'][0].__setitem__(0, r['rows'][0]['profile']['joint_counts'][0][0] + 1)),
                 ('joint byte count changed', lambda r: r['rows'][0]['profile']['joint_bytes'][0].__setitem__(0, r['rows'][0]['profile']['joint_bytes'][0][0] + 1)),
                 ('public output validation disabled', lambda r: r['rows'][0]['validation'].__setitem__('full_plain_equal', False)),
                 ('manifest identity changed', lambda r: r['manifest'].__setitem__('sha256', '0' * 64)),
                 ('one fixture row dropped', lambda r: r['rows'].pop()),
                 ('aggregate changed', lambda r: r['aggregate'].__setitem__('eligible_count', 0))]
    for name, mutate in mutations:
        changed = dict(files); report = json.loads(files['report.json']); mutate(report)
        changed['report.json'] = json.dumps(report).encode()
        try:verify(changed)
        except (ValueError, KeyError) as error:cases.append({'name': name, 'rejected': True, 'reason': str(error)})
        else:raise ValueError('Census mutation accepted: ' + name)
    return {'passed': len(cases), 'unexpected_acceptances': 0, 'cases': cases,
            'source_or_probe_executions': 0, 'timing_eligible': False}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bundle', type=Path, default=Path(__file__).resolve().parent)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--negative-tests', action='store_true')
    args = parser.parse_args(); os.sched_setaffinity(0, {0})
    index = json.loads((args.bundle / 'archive-index.json').read_bytes()); files = {}; total = 0
    with tarfile.open(args.bundle / 'raw.tar.xz', 'r:xz') as archive:
        for member in archive:
            require(member.isfile() and not PurePosixPath(member.name).is_absolute() and '..' not in PurePosixPath(member.name).parts and
                    member.name not in files and 0 <= member.size <= 16 * 1024**2, 'Invalid diagnostic archive member')
            total += member.size; require(total <= 128 * 1024**2, 'Diagnostic archive exceeds replay bound')
            files[member.name] = archive.extractfile(member).read()
    require(set(files) == set(index['files']), 'Diagnostic raw members missing or extra')
    for name, identity in index['files'].items():
        require(sha(files[name]) == identity['sha256'] and len(files[name]) == identity['bytes'], 'Diagnostic raw digest drift')
    require(index['schema'] == 'vort.zstd.short-distance-census-raw.v1' and index['timing_eligible'] is False,
            'Wrong separate diagnostic archive')
    for name in ('pack.py', 'replay.py', 'source_proof.py'):
        require((args.bundle / name).read_bytes() == files['tools/' + name], 'Diagnostic replay tool identity changed')
    result = negative_tests(files) if args.negative_tests else verify(files)
    if args.out:
        with args.out.open('x') as output:json.dump(result, output, indent=2); output.write('\n')
    print(json.dumps({'complete_replay': result.get('complete_replay'), 'rows': result.get('rows'),
                      'negative_tests': result.get('passed'), 'timing_eligible': False}))
