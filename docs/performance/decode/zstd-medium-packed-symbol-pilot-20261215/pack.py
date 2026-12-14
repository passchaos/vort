"""Pack a terminal medium-packed pilot without building or executing probes."""
import argparse
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile

from checks import BASELINE_PROBE, CODEGEN_ROLES, HELPERS, MAX_MEMBER_BYTES, MAX_RAW_BYTES, SOURCE_SCHEMA, STATIC_PROBES, TOOLS, VARIANT, plan_check, require, sha

HERE = Path(__file__).resolve().parent
SKIP_DIRS = {'__pycache__', 'cache', 'install', 'bin', '.zig-cache', '.git', 'payloads'}
SKIP_SUFFIXES = {'.pyc', '.o', '.a', '.so', '.wasm', '.bin', '.wire', '.plain', '.data', '.zst', '.gz', '.bz2', '.zip', '.xz'}


def location(value, pointer):
    if value is not None:
        return value.resolve(strict=True)
    return Path(Path('/tmp/' + pointer + '-current').read_text().strip()).resolve(strict=True)


def read(path):
    return json.loads(path.read_bytes())


def write(root, name, value):
    (root / name).write_text(json.dumps(value, indent=2, sort_keys=True) + '\n')


def main(args):
    os.sched_setaffinity(0, {0})
    validation = location(args.validation, 'vort-zstd-medium-packed-validation')
    pilot = location(args.pilot, 'vort-zstd-medium-packed-pilot')
    source = args.source.resolve(strict=True) if args.source else validation
    bundle = args.bundle.resolve()
    require(not (bundle / 'raw.tar.xz').exists(), 'Bundle archive already exists')
    for folder in (pilot, validation):
        state = read(folder / 'state.json')
        require((folder / 'run.exit').read_text().strip() == '0' and
                state['terminal'] is True and state['phase'] == 'complete', 'Evidence runner not terminal: ' + str(folder))
    plan = read(pilot / 'plan.json'); plan_check(plan)
    candidate = read(pilot / VARIANT / 'candidate.json')
    frozen = read(pilot / VARIANT / 'native-frozen.json')
    freeze = read(source / 'freeze.json')
    require(freeze['schema'] == SOURCE_SCHEMA and frozen['probe_sha256'] == BASELINE_PROBE, 'Packed source schema or primary baseline changed')
    require(candidate == read(validation / 'candidate.json'), 'Validation/pilot candidates differ')
    require(candidate['source_patch_sha256'] == freeze['patch_sha256'] == sha((source / 'source.patch').read_bytes()), 'Patch binding differs')
    require(candidate['source'] == freeze['source'], 'Candidate/frozen full source epoch differs')
    checkout = Path(freeze['worktree'])
    watches = {str(checkout / n): h for n, h in candidate['source']['sha256'].items()}
    watches.update({candidate['executable']: candidate['executable_sha256'], frozen['probe']: frozen['probe_sha256']})
    cg = read(validation / 'codegen.json')
    for role in CODEGEN_ROLES:
        require(role not in STATIC_PROBES or cg[role]['probe_sha256'] == STATIC_PROBES[role], 'Historical static role identity changed')
        watches[cg[role]['probe']] = cg[role]['probe_sha256']
    ref = frozen['references']['zstd']
    watches[ref['path']] = ref['file_sha256'][ref['path']]
    for fixture in frozen['fixtures']:
        if fixture['codec'] == 'zstd':
            watches[fixture['input_path']] = fixture['input_sha256']
            watches[fixture['encoded_input_path']] = fixture['encoded_sha256']
    before = {p: sha(Path(p).read_bytes()) for p in watches}
    require(before == watches, 'Actual source/probe/lib/fixture identity differs before packing')
    files, originals, omissions = {}, {}, []

    def add(path, name):
        require(path.is_file() and not path.is_symlink() and name not in files, 'Invalid/duplicate member: ' + name)
        data = path.read_bytes()
        require(len(data) <= MAX_MEMBER_BYTES, 'Member exceeds bounded replay memory: ' + name)
        require(data[:4] not in (b'\x7fELF', b'\0asm'), 'Binary member: ' + name)
        files[name] = data; originals[str(path)] = sha(data)

    def tree(folder, prefix):
        for path in sorted(folder.iterdir()):
            name = prefix + '/' + path.name
            if path.is_symlink():
                omissions.append({'path': name, 'reason': 'symlink', 'target': os.readlink(path)})
            elif path.is_dir():
                if path.name in SKIP_DIRS:
                    omissions.append({'path': name, 'reason': 'binary/cache directory'})
                else:
                    tree(path, name)
            elif path.is_file():
                with path.open('rb') as stream:
                    header = stream.read(4)
                if header in (b'\x7fELF', b'\0asm') or path.suffix in SKIP_SUFFIXES:
                    omissions.append({'path': name, 'reason': 'binary/cache/corpus payload; metadata identities retained'})
                else:
                    add(path, name)

    tree(pilot, 'pilot'); tree(validation, 'validation'); tree(source, 'source')
    for path in sorted(HERE.glob('actual-static-preflight*')):
        if path.is_file():
            add(path, 'tools-preflight/' + path.name)
    tree(HERE / 'failed-static-preflight-01', 'tools-preflight/failed-static-preflight-01')
    for name in ('static-preflight.json', 'frozen-preflight.json'):
        add(HERE / name, 'tools-preflight/' + name)
    attempts = []
    for attempt, prefix in enumerate(('actual-static-preflight', 'actual-static-preflight-02'), 1):
        names = {key: 'tools-preflight/' + prefix + '.' + suffix for key, suffix in
                 [('command', 'command.json'), ('log', 'log'), ('exit', 'exit')]}
        require(all(name in files for name in names.values()), 'Missing static preflight receipt')
        attempts.append({'attempt': attempt, **names, 'terminal_exit': int(files[names['exit']].strip())})
    require('tools-preflight/actual-static-preflight-result.json' in files, 'Current static preflight result missing')
    files['tools-preflight/provenance.json'] = (json.dumps({'attempts': attempts,
        'failed_tool_snapshots': 'tools-preflight/failed-static-preflight-01',
        'current_result': 'tools-preflight/actual-static-preflight-result.json',
        'scope': 'Static tool preflight provenance; source and benchmark acceptance unchanged'}, indent=2) + '\n').encode()
    for name in HELPERS:
        add(checkout / 'tools/decode' / name, 'helpers/' + name)
        require(sha(files['helpers/' + name]) == candidate['source']['sha256']['tools/decode/' + name], 'Exact helper differs')
    for name in TOOLS:
        add(HERE / name, 'packing-tools/' + name)
    command = ['git', 'diff', '--exit-code', frozen['source']['revision'], freeze['base_revision'], '--',
               'src', 'tools', 'build', 'build.zig', 'build.zig.zon']
    compared = subprocess.run(command, cwd=checkout, capture_output=True)
    require(compared.returncode == 0 and not compared.stdout, 'Baseline source equivalence failed')
    files.update({'meta/baseline-equivalence.command.json': (json.dumps(command, indent=2) + '\n').encode(),
                  'meta/baseline-equivalence.stdout': compared.stdout, 'meta/baseline-equivalence.stderr': compared.stderr,
                  'meta/baseline-equivalence.exit': (str(compared.returncode) + '\n').encode()})
    topology = {}
    for cpu in plan['cpu_choices']:
        fields = Path(f'/sys/devices/system/cpu/cpu{cpu}/topology/thread_siblings_list').read_text().strip().split(',')
        topology[str(cpu)] = [c for field in fields for c in
                              (range(int(field.split('-')[0]), int(field.split('-')[1]) + 1) if '-' in field else [int(field)])]
        require(len(topology[str(cpu)]) == 2 and cpu in topology[str(cpu)], 'Unsupported SMT topology')
    after = {p: sha(Path(p).read_bytes()) for p in watches}
    require(after == before and all(sha(Path(p).read_bytes()) == h for p, h in originals.items()), 'Inputs changed during packing')
    identity = {'schema': 'vort.zstd.medium-packed-identities.v1', 'source': candidate['source'],
                'baseline': frozen['source'], 'source_patch_sha256': candidate['source_patch_sha256'],
                'candidate_probe_sha256': candidate['executable_sha256'], 'baseline_probe_sha256': frozen['probe_sha256'],
                'codegen_probes': {role: {'path': cg[role]['probe'], 'sha256': cg[role]['probe_sha256']} for role in CODEGEN_ROLES},
                'topology': topology, 'expected_sha256': watches, 'before_sha256': before, 'after_sha256': after,
                'all_before_after_equal': True, 'source_tests_builds_sampling_signals_edits': False}
    files['meta/identities.json'] = (json.dumps(identity, indent=2, sort_keys=True) + '\n').encode()
    require(sum(map(len, files.values())) <= MAX_RAW_BYTES, 'Bundle exceeds bounded replay memory')
    bundle.mkdir(parents=True, exist_ok=True); (bundle / 'helpers').mkdir(exist_ok=True)
    for name in TOOLS:
        if HERE / name != bundle / name:
            shutil.copyfile(HERE / name, bundle / name)
    for name in HELPERS:
        (bundle / 'helpers' / name).write_bytes(files['helpers/' + name])
    write(bundle, 'identities.json', identity)
    write(bundle, 'archive-index.json', {'schema': 'vort.zstd.medium-packed-raw.v1',
        'files': {n: {'bytes': len(d), 'sha256': sha(d)} for n, d in sorted(files.items())}, 'omissions': omissions,
        'original_eight_sibling_ticks_preserved': True, 'adopted': False,
        'scope': 'Fixed two NCI targets/six controls; filter for unchanged full144 gate; no leadership claim'})
    with tarfile.open(bundle / 'raw.tar.xz', 'w:xz', preset=1) as archive:
        for name, data in sorted(files.items()):
            member = tarfile.TarInfo(name); member.size = len(data)
            member.mode, member.uid, member.gid, member.mtime = 0o644, 0, 0, 0
            archive.addfile(member, io.BytesIO(data))
    require(all(sha(Path(p).read_bytes()) == h for p, h in watches.items()) and
            all(sha(Path(p).read_bytes()) == h for p, h in originals.items()), 'Inputs changed during archive emission')
    write(bundle, 'preservation.json', {'all_original_files_unchanged': True, 'original_sha256': originals,
          'all_identity_files_unchanged': True, 'identity_files_before_after': len(watches)})
    print(json.dumps({'archive_files': len(files), 'archive_bytes': (bundle / 'raw.tar.xz').stat().st_size,
                      'sha256': sha((bundle / 'raw.tar.xz').read_bytes()), 'original_files': len(originals)}))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bundle', type=Path, default=HERE)
    parser.add_argument('--validation', type=Path)
    parser.add_argument('--pilot', type=Path)
    parser.add_argument('--source', type=Path, help='source freeze folder; defaults to validation folder')
    main(parser.parse_args())
