"""Pack the genuine incomplete eight-row guard screen and complete contract evidence."""
import argparse
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile

from checks import BASELINE_PROBE, HELPERS, TOOLS, VARIANT, plan_check, require, sha

HERE = Path(__file__).resolve().parent
VALIDATION = Path('/tmp/vort-zstd-generic-retain-validation.6l3_8y85')
PILOT = Path('/tmp/vort-zstd-generic-retain-pilot.hq23et97')


def read(path):return json.loads(path.read_bytes())


def main(args):
    os.sched_setaffinity(0, {0}); validation, pilot = args.validation, args.pilot
    state = read(pilot / 'state.json'); require(state['terminal'] is True and state['phase'] == 'failed' and
        (pilot / 'run.exit').read_text().strip() == '1' and 'SMT-unqualified' in state['error'], 'Genuine partial runner state differs')
    plan = read(pilot / 'plan.json'); plan_check(plan)
    frozen = read(pilot / VARIANT / 'native-frozen.json'); candidate = read(validation / 'candidate.json')
    require(candidate == read(pilot / VARIANT / 'candidate.json') and frozen['probe_sha256'] == BASELINE_PROBE,
            'Candidate or independent primary baseline differs')
    source = read(validation / 'source.json'); require(source == candidate['source'], 'Current source entity differs')
    inputs = read(pilot / 'source-input.json'); checkout = Path(inputs['worktree'])
    expected = {str(checkout / name): digest for name, digest in source['sha256'].items()}
    expected[candidate['executable']] = candidate['executable_sha256']; expected[frozen['probe']] = frozen['probe_sha256']
    reference = frozen['references']['zstd']; expected[reference['path']] = reference['file_sha256'][reference['path']]
    for fixture in frozen['fixtures']:
        if fixture['codec'] == 'zstd':
            expected[fixture['input_path']] = fixture['input_sha256']; expected[fixture['encoded_input_path']] = fixture['encoded_sha256']
    before = {name: sha(Path(name).read_bytes()) for name in expected}; require(before == expected, 'Live source/probe/library/fixture identity differs')
    files, original = {}, {}
    def add(path, name):
        require(path.is_file() and not path.is_symlink() and name not in files, 'Invalid/duplicate guard evidence member')
        data = path.read_bytes(); require(data[:4] not in (b'\x7fELF', b'\0asm') and len(data) <= 32 * 1024**2, 'Binary or oversized guard member')
        files[name] = data; original[str(path)] = sha(data)
    def tree(folder, prefix):
        for path in sorted(folder.iterdir()):
            if path.is_symlink() or path.name in ('.git', '.zig-cache', 'cache', 'bin', 'install', '__pycache__'):continue
            if path.is_dir():tree(path, prefix + '/' + path.name)
            elif path.suffix not in ('.o', '.so', '.a', '.bin', '.wire', '.plain', '.wasm', '.pyc'):
                with path.open('rb') as source_file:header = source_file.read(4)
                if header not in (b'\x7fELF', b'\0asm'):add(path, prefix + '/' + path.name)
    tree(pilot, 'pilot'); tree(validation, 'validation')
    for name in inputs['files_sha256']:
        add(checkout / name, 'source/snapshots/' + name)
        old = subprocess.run(['git', 'show', inputs['base_revision'] + ':' + name], cwd=checkout, capture_output=True)
        files['source/preimages/' + name] = old.stdout if old.returncode == 0 else b''
    command = ['git', 'diff', '--exit-code', frozen['source']['revision'], inputs['base_revision'], '--',
               'src', 'tools', 'build', 'build.zig', 'build.zig.zon']
    equivalent = subprocess.run(command, cwd=checkout, capture_output=True)
    require(equivalent.returncode == 0 and not equivalent.stdout, 'Production baseline equivalence failed')
    files['source/baseline-equivalence.command.json'] = json.dumps(command).encode()
    files['source/baseline-equivalence.exit'] = str(equivalent.returncode).encode(); files['source/baseline-equivalence.diff'] = equivalent.stdout
    baseline = args.baseline_asm
    add(baseline, 'baseline/generic.asm')
    files['baseline/generic-cg.json'] = json.dumps({'probe_sha256': BASELINE_PROBE, 'asm_sha256': sha(files['baseline/generic.asm']),
        'scope': 'original f49 GenericSplit static assembly; no dynamic copy costs'}, indent=2).encode()
    for name in HELPERS:add(checkout / 'tools/decode' / name, 'helpers/' + name)
    for name in TOOLS:add(HERE / name, 'packing-tools/' + name)
    topology = {str(cpu): [int(x) for x in Path(f'/sys/devices/system/cpu/cpu{cpu}/topology/thread_siblings_list').read_text().split(',')]
                for cpu in plan['cpu_choices']}
    after = {name: sha(Path(name).read_bytes()) for name in expected}; require(after == before, 'Guard identities changed during packing')
    identity = {'source': source, 'baseline': frozen['source'], 'expected_sha256': expected, 'before_sha256': before,
        'after_sha256': after, 'topology': topology, 'all_before_after_equal': True,
        'candidate_probe_sha256': candidate['executable_sha256'], 'baseline_probe_sha256': BASELINE_PROBE}
    files['meta/identities.json'] = json.dumps(identity, indent=2, sort_keys=True).encode()
    bundle = args.bundle; bundle.mkdir(parents=True, exist_ok=True); require(not (bundle / 'raw.tar.xz').exists(), 'Guard archive exists')
    for name in TOOLS:
        if HERE / name != bundle / name:shutil.copyfile(HERE / name, bundle / name)
    (bundle / 'helpers').mkdir(exist_ok=True)
    for name in HELPERS:(bundle / 'helpers' / name).write_bytes(files['helpers/' + name])
    (bundle / 'identities.json').write_bytes(files['meta/identities.json'])
    with (bundle / 'archive-index.json').open('x') as output:
        json.dump({'schema': 'vort.zstd.generic-retention-partial-raw.v1', 'files': {name: {'bytes': len(data), 'sha256': sha(data)}
            for name, data in files.items()}, 'complete': False, 'adopted': False, 'planned_rows': 8,
            'original_eight_sibling_ticks_preserved': True}, output, indent=2); output.write('\n')
    with tarfile.open(bundle / 'raw.tar.xz', 'w:xz', preset=1) as archive:
        for name, data in sorted(files.items()):
            member = tarfile.TarInfo(name); member.size = len(data); member.mode = 0o644; member.mtime = 0
            archive.addfile(member, io.BytesIO(data))
    require(all(sha(Path(name).read_bytes()) == digest for name, digest in original.items()) and
            all(sha(Path(name).read_bytes()) == digest for name, digest in expected.items()), 'Guard source/evidence changed during archive emission')
    print(json.dumps({'members': len(files), 'archive_bytes': (bundle / 'raw.tar.xz').stat().st_size,
                      'archive_sha256': sha((bundle / 'raw.tar.xz').read_bytes())}))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--validation', type=Path, default=VALIDATION)
    parser.add_argument('--pilot', type=Path, default=PILOT)
    parser.add_argument('--bundle', type=Path, required=True)
    parser.add_argument('--baseline-asm', type=Path, default=Path('/tmp/vort-zstd-sao-profile-evidence-tools.0jfxv6ph/retention-cg/generic-split-asm.stdout'))
    main(parser.parse_args())
