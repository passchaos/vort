"""Pure evidence replay: no corpus/library/ELF/source-checkout dependency."""
import argparse
import builtins
import hashlib
import json
import math
import os
from pathlib import Path, PurePosixPath
import re
import sys
import tarfile
import types

BASE = '8e9f46beab8d882ebae7aa49990653bcabe65f70'
CANDIDATE_BASE = 'e3675c84be80c47b160daaff8cefd9b56c00abd8'
PATCH = 'c99f397f909f35e9a2f4fe32333aa56066f84a873dbdae39f2e1ab70640012e6'
BASE_PROBE = 'f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c'
CANDIDATE_PROBE = '3a940e0745557f88c7dd0f6b1c1f9e1b9a54fbd0a6ddf8767562dd25922bbb73'
REFERENCE = 'ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8'
SOURCE_DIGEST = '6ffa57ab5b64045af7f609b3f0fe007e83d81ef766619d519e50acf2d260dcaa'
PRODUCER_DIGEST = '7214559d95700d0001ee4e775078e62b38486ff95e283ce0195825e6b99b6d39'


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def map_digest(value):
    return digest(json.dumps(value, sort_keys=True).encode())


def read_archive(path):
    files = {}
    with tarfile.open(path, 'r:xz') as archive:
        for member in archive:
            name = member.name
            require(member.isfile() and name not in files, 'Unexpected/duplicate archive member')
            require(not name.startswith('/') and '..' not in PurePosixPath(name).parts, 'Unsafe archive path')
            require(PurePosixPath(name).suffix in {'.json', '.log', '.exit', '.py', '.txt', '.md', '.patch', '.zig', '.hex', '.stdout', '.stderr'} or PurePosixPath(name).name == 'SHA256SUMS', 'Unexpected binary artifact')
            files[name] = archive.extractfile(member).read()
    inventory = json.loads(files['inventory.json'])
    require(set(files) == set(inventory) | {'inventory.json'}, 'Inventory coverage differs')
    for name, receipt in inventory.items():
        require(receipt == {'bytes': len(files[name]), 'sha256': digest(files[name])}, 'Inventory bytes differ: ' + name)
    return files


def apply_patch(patch, originals):
    outputs = {}
    blocks = re.split(rb'(?=^diff --git )', patch, flags=re.M)
    for block in blocks:
        if not block:
            continue
        lines = block.splitlines(keepends=True)
        match = re.fullmatch(rb'diff --git a/(\S+) b/(\S+)\n', lines[0])
        require(match and match[1] == match[2], 'Unexpected patch path')
        name = match[1].decode()
        base = originals.get(name, b'').splitlines(keepends=True)
        position = 0
        output = []
        at = 1
        while at < len(lines):
            line = lines[at]
            if not line.startswith(b'@@ '):
                at += 1
                continue
            hunk = re.match(rb'@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@', line)
            require(hunk is not None, 'Malformed patch hunk')
            start = max(0, int(hunk[1]) - 1)
            require(position <= start <= len(base), 'Patch hunk offset differs')
            output += base[position:start]
            position = start
            old_count, new_count = 0, 0
            at += 1
            while at < len(lines) and not lines[at].startswith(b'@@ '):
                item = lines[at]
                if item.startswith(b'\\ No newline'):
                    raise ValueError('Unexpected no-newline patch record')
                require(item[:1] in (b' ', b'+', b'-'), 'Unexpected hunk record')
                data = item[1:]
                if item[:1] in (b' ', b'-'):
                    require(position < len(base) and base[position] == data, 'Patch preimage differs: ' + name)
                    position += 1
                    old_count += 1
                if item[:1] in (b' ', b'+'):
                    output.append(data)
                    new_count += 1
                at += 1
            require(old_count == int(hunk[2] or b'1') and new_count == int(hunk[4] or b'1'), 'Patch hunk count differs')
        output += base[position:]
        require(name not in outputs, 'Duplicate patched source')
        outputs[name] = b''.join(output)
    return outputs


def load_modules(files, prefix, origin):
    # Exact archived modules define validators. Only virtual file access,
    # recorded topology and historical Python pathname are substituted.
    manifest = json.loads(files[prefix + '/producer-manifest.json'])
    for name, expected in manifest['sha256'].items():
        require(digest(files[prefix + '/' + name]) == expected, 'Producer input differs: ' + name)
    require(map_digest(manifest['sha256']) == manifest['digest'] == PRODUCER_DIGEST, 'Producer integrity digest differs')
    modules = {}
    for name in ('pmu_evidence', 'fixtures', 'evidence', 'matrix'):
        relative = 'tools/' + name + '.py'
        module = types.ModuleType(name)
        module.__file__ = '/archive/' + relative
        sys.modules[name] = module
        exec(compile(files[prefix + '/' + relative], module.__file__, 'exec'), module.__dict__)
        modules[name] = module
    root = origin['producer_root']
    class ArchivePath:
        def __init__(self, value):
            self.value = str(value)
        def __str__(self):
            return self.value
        def __truediv__(self, other):
            return ArchivePath(self.value.rstrip('/') + '/' + str(other))
        def key(self):
            require(self.value == root or self.value.startswith(root + '/'), 'Virtual path escaped recorded root')
            return prefix + '/' + self.value[len(root):].lstrip('/')
        def read_bytes(self):
            return files[self.key()]
        def read_text(self, encoding='utf-8', errors='strict'):
            return self.read_bytes().decode(encoding, errors)
        def is_file(self):
            return self.key() in files
    def module(name):
        result = types.ModuleType(name)
        result.__file__ = '/archive/' + name + '.py'
        sys.modules[name] = result
        code = files[prefix + '/' + name + '.py']
        if name == 'verify':
            imports = builtins.__import__
            def historical_import(target, *args, **kwargs):
                if target == 'sys':
                    return types.SimpleNamespace(executable=origin['python_executable'])
                return imports(target, *args, **kwargs)
            result.__dict__['__builtins__'] = vars(builtins) | {'__import__': historical_import}
        exec(compile(code, result.__file__, 'exec'), result.__dict__)
        return result
    common = module('common')
    common.ROOT = ArchivePath(root)
    common.Path = ArchivePath
    common.read = lambda path: json.loads(path.read_bytes())
    common.sha256 = lambda path: digest(path.read_bytes())
    plan = json.loads(files[prefix + '/plan.json'])
    common.topology = lambda cpu: plan['topology'][str(cpu)]
    report = module('report')
    verify = module('verify')
    return common, report, verify, modules


def replay_epoch(files, prefix, origin):
    read = lambda name: json.loads(files[prefix + '/' + name])
    common, report, verify, modules = load_modules(files, prefix, origin)
    plan, frozen, candidate = read('plan.json'), read('frozen.json'), read('candidate.json')
    modules['evidence'].validate_manifest(frozen)
    require(plan['root'] == origin['producer_root'] and plan['expected_rows'] == 144 and plan['expected_wires'] == 72, 'Scope differs')
    require(frozen['source']['revision'] == BASE and frozen['probe_sha256'] == BASE_PROBE, 'Baseline identity differs')
    require(candidate['source']['revision'] == CANDIDATE_BASE and candidate['executable_sha256'] == CANDIDATE_PROBE and candidate['source_patch_sha256'] == PATCH, 'Candidate identity differs')
    require(digest(files[prefix + '/source.patch']) == PATCH, 'Exact dirty patch differs')
    source = read('complete-source.json')
    require(map_digest(source['sha256']) == source['digest'] == SOURCE_DIGEST, 'Complete source identity differs')
    require(map_digest(candidate['source']['sha256']) == candidate['source']['digest'], 'Original build source digest differs')
    require(all(source['sha256'].get(n) == h for n, h in candidate['source']['sha256'].items()), 'Original build inputs differ')
    baseline = read('baseline-source.json')
    require(map_digest(baseline['sha256']) == baseline['digest'] and baseline['revision'] == BASE and baseline['equivalence_exit_code'] == 0, 'Baseline source receipt differs')
    for name in source['tracked_changed'] + source['untracked']:
        require(digest(files[prefix + '/snapshot/' + name]) == source['sha256'][name], 'Source snapshot differs')
    require(plan['initial_outer_pairs'] == 2 and plan['retime_outer_pairs'] == 8 and plan['children_per_side'] == 3, 'Outer sampling schedule differs')
    require(plan['observer_cpu'] == 0 and plan['smt_sibling_limit'] == 0.01, 'Observer/SMT policy differs')
    require(plan['full_acceptance'] == read('original/pilot-plan.json')['full_acceptance'], 'Acceptance thresholds differ')
    require(plan['targets'] == read('original/pilot-plan.json')['targets'] and plan['controls'] == read('original/pilot-plan.json')['controls'], 'Predeclared workloads differ')
    physical = []
    for cpu in plan['cpu_choices']:
        peers = plan['topology'][str(cpu)]
        require(set(peers) == {cpu, cpu ^ 8} and 0 not in peers and not set(peers) & set(physical), 'Recorded physical topology differs')
        physical += peers
    ref = frozen['references']['zstd']
    require(ref['version'] == '1.6.0' and ref['file_sha256'][ref['path']] == REFERENCE, 'Pinned reference differs')
    progress, audit = verify.replay(read('progress.json'))
    summary = report.aggregate(progress)
    require(summary == read('summary.json'), 'Reconstructed terminal summary differs')
    expected_labels = set(progress['attempts'])
    actual_labels = {name.split('/')[2] for name in files if name.startswith(prefix + '/attempts/') and '/' in name[len(prefix + '/attempts/'):]}
    require(actual_labels == expected_labels, 'Attempt directories were skipped or invented')
    for label, attempt in progress['attempts'].items():
        window = read('attempts/' + label + '/window.json')
        require(window['observer_affinity'] == [0] and window['process_signal_actions'] == [], 'Observer or signal receipt differs')
        for phase in ('sibling_before', 'sibling_after'):
            receipt = window[phase]
            ticks = receipt['ticks']
            require(len(ticks) == 8 and all(type(x) is int and x >= 0 for x in ticks), 'Raw SMT ticks differ')
            require(receipt['busy'] == sum(ticks[:3] + ticks[5:]) and receipt['total'] == sum(ticks), 'SMT busy/total not derived from raw ticks')
    children = {name for name in files if re.fullmatch(re.escape(prefix) + r'/attempts/[^/]+/\d+-(?:base|candidate)-\d+\.json', name)}
    summaries = {name for name in files if re.fullmatch(re.escape(prefix) + r'/attempts/[^/]+/summary\.json', name)}
    require(len(children) == audit['raw_children'] and len(summaries) == audit['completed_attempts'], 'Raw child/window traversal differs')
    require(all(a['stage'] == 'completion' and a['exit_code'] == 0 for a in progress['attempts'].values()), 'A benchmark child/window failed')
    counts = {'attempts': len(expected_labels), 'raw_children': len(children), 'row_windows': len(summaries),
              'qualified_initial': len(progress['initial']), 'qualified_retimes': len(progress['retests']),
              'matrix_windows': sum(a['lane'] == 'matrix' for a in progress['attempts'].values()),
              'independent_windows': sum(a['lane'] == 'independent' for a in progress['attempts'].values()),
              'rejected_smt_windows': audit['rejected_smt_attempts'], 'failed_child_or_window': 0}
    return summary, progress, counts


def replay_pilot(files, origin):
    read = lambda name: json.loads(files['pilot/' + name])
    common, _report, _verify, modules = load_modules(files, 'producer', origin)
    evidence, matrix = modules['evidence'], modules['matrix']
    frozen = read('native-frozen.json')
    candidate = read('candidate.json')
    full_plan = json.loads(files['producer/plan.json'])
    pilot_plan = read('parent-plan.json')
    require(full_plan['targets'] == pilot_plan['targets'] and full_plan['controls'] == pilot_plan['controls'], 'Pilot/full workload declarations differ')
    tasks = {matrix.task_id(t): t for t in frozen['tasks'] if t['fixture']['codec'] == 'zstd'}
    probes = {'base': {'path': frozen['probe'], 'sha256': frozen['probe_sha256']},
              'trial': {'path': candidate['executable'], 'sha256': candidate['executable_sha256']}}
    visited = set()
    rows = {}
    for name, selection in read('screen.json').items():
        task = tasks[full_plan['workload_task_ids'][name]]
        for label in selection['attempts']:
            summary = read(label + '/summary.json')
            cpu = summary['cpu']
            require(files['pilot/' + label + '.exit'].strip() == b'0', 'Pilot sampling failed')
            pairs, strata = [], []
            for outer in range(8):
                order = ('base', 'trial') if outer % 2 == 0 else ('trial', 'base')
                selected, child_times = {}, {}
                config = frozen['config'] | {'cpu': cpu}
                for role in order:
                    reports = []
                    argv = ['taskset', '-c', str(cpu), *matrix.arguments(probes[role]['path'], task, frozen['references'], config)]
                    for child in range(3):
                        path = 'pilot/' + label + f'/pair{outer}-{role}-{child}.json'
                        require(path not in visited, 'Pilot child repeated')
                        visited.add(path)
                        raw = json.loads(files[path])
                        require(raw['argv'] == argv and raw['stderr'] == '', 'Pilot command differs')
                        reports.append(evidence.validate_report(raw['probe'], task, frozen | {'config': config, 'probe_sha256': probes[role]['sha256']}, verify_files=False))
                    index = matrix.least_delayed_child(reports)
                    selected[role] = reports[index]
                    child_times[role] = {'selected': index, 'vort_median_ns': [r['summary']['vort_median_ns'] for r in reports]}
                a, b = selected['base'], selected['trial']
                pairs.append({'order': list(order), 'child_times': child_times,
                              'candidate_over_baseline': a['summary']['vort_median_ns'] / b['summary']['vort_median_ns'],
                              'co_timed_libzstd': a['summary']['reference_median_ns'] / b['summary']['reference_median_ns']})
                strata.append({'pairs': [{'first': x['first'], 'vort_ns': y['vort_ns'], 'reference_ns': x['vort_ns']}
                                          for x, y in zip(a['pairs'], b['pairs'], strict=True)]})
            require(summary['paired'] == pairs and summary['bootstrap'] == evidence.bootstrap_log_mean(strata, seed=0x20261214, resamples=2000), 'Pilot raw selection/bootstrap differs')
            require(summary['geomean_median_ratio'] == common.geom(p['candidate_over_baseline'] for p in pairs) and summary['reference_ratio'] == common.geom(p['co_timed_libzstd'] for p in pairs), 'Pilot ratios differ')
            if label == selection['qualified']:
                require(summary['sibling_busy'] <= 0.01, 'Pilot selected an SMT-rejected window')
                rows[name] = {'attempt': label, 'candidate_over_baseline': summary['geomean_median_ratio'],
                              'co_timed_reference_ratio': summary['reference_ratio'], 'paired_bootstrap': summary['bootstrap'],
                              'cpu': cpu, 'sibling': summary['sibling'], 'sibling_busy': summary['sibling_busy']}
    actual = {name for name in files if re.fullmatch(r'pilot/[^/]+/pair\d+-(?:base|trial)-\d+\.json', name)}
    require(actual == visited and len(rows) == 7, 'Pilot raw traversal differs')
    aggregate = read('aggregate.json')
    require(aggregate['rows'] == rows and aggregate['target_geomean'] == common.geom(rows[n]['candidate_over_baseline'] for n in pilot_plan['targets']) and aggregate['control_geomean'] == common.geom(rows[n]['candidate_over_baseline'] for n in pilot_plan['controls']), 'Separate pilot aggregate differs')
    return aggregate, len(visited)


def replay(path):
    files = read_archive(path)
    read = lambda name: json.loads(files[name])
    origin = read('archive-provenance.json')
    first, first_progress, first_counts = replay_epoch(files, 'first-run', origin)
    final, final_progress, final_counts = replay_epoch(files, 'producer', origin)
    require(not first['complete'] and first['rows'] == 144 and files['first-run/run.exit'].strip() == b'2', 'First terminal epoch differs')
    require(final['complete'] and final['rows'] == 144 and files['producer/run.exit'].strip() == b'0', 'Final retimes remain incomplete')
    require(first_progress['initial'] == final_progress['initial'], 'Initial rows changed on resume')
    require(all(final_progress['retests'][k] == v for k, v in first_progress['retests'].items()), 'Qualified old retimes changed')
    for name, data in files.items():
        if name.startswith('first-run/attempts/'):
            target = 'producer/' + name.removeprefix('first-run/')
            require(files.get(target) == data, 'Prior raw attempt changed on resume')
    source = read('producer/complete-source.json')
    originals = {n: files['baseline-snapshots/' + n] for n in source['tracked_changed']}
    baseline = read('producer/baseline-source.json')
    require(all(digest(v) == baseline['sha256'][n] for n, v in originals.items()), 'Baseline snapshot differs')
    patched = apply_patch(files['producer/source.patch'], originals)
    require(set(patched) == set(source['tracked_changed'] + source['untracked']), 'Patch file set differs')
    require(all(v == files['producer/snapshot/' + n] for n, v in patched.items()), 'Exact dirty patch does not reproduce source snapshots')
    identity = read('current-identity.json')
    require(identity['source_sha256'] == source['sha256'] and identity['source_digest'] == SOURCE_DIGEST, 'Current-source check differs')
    require(identity['source_revision'] == CANDIDATE_BASE and identity['reference_actual_sha256'] == REFERENCE, 'Current probe/reference identity differs')
    require(identity['probes']['baseline']['actual'] == BASE_PROBE and identity['probes']['candidate']['actual'] == CANDIDATE_PROBE, 'Current probe hash differs')
    require(identity['probe_executions'] == 0 and identity['signal_actions'] == [], 'Archival check executed probes/signals')
    require(files['archive-supervision/verification.exit'].strip() == b'1' and b'Matrix remains incomplete' in files['archive-supervision/verification.log'], 'Initial strict-verification failure differs')
    require(files['archive-supervision/final-verification.exit'].strip() == b'0', 'Final strict verification did not pass')
    require(files['producer/validation/contracts.exit'].strip() == b'0' and b'15/15 tests passed' in files['producer/validation/contracts.log'], 'Focused ReleaseSafe tests differ')
    require(files['producer/validation/probe-build.exit'].strip() == b'0' and b'11/11 steps succeeded' in files['producer/validation/probe-build.log'], 'ReleaseFast probe build differs')
    pilot, pilot_child_count = replay_pilot(files, origin)
    require(pilot['complete'] and not pilot['adopted'] and len(pilot['rows']) == 7, 'Separate pilot differs')
    return {'schema': 'vort.zstd.count-low-full-archive-aggregate.v1', 'complete': True,
            'adopted': False, 'industry_leadership': False, 'first_run': first, 'final': final,
            'counts': {'first_run': first_counts, 'final_cumulative': final_counts,
                       'new_children_after_first_run': final_counts['raw_children'] - first_counts['raw_children'],
                       'separate_pilot_children': pilot_child_count, 'archive_files': len(files),
                       'inventory_files': len(files) - 1},
            'separate_pilot': pilot, 'source_digest': SOURCE_DIGEST, 'producer_digest': PRODUCER_DIGEST,
            'baseline_probe_sha256': BASE_PROBE, 'candidate_probe_sha256': CANDIDATE_PROBE,
            'reference_sha256': REFERENCE, 'archive_sha256': digest(Path(path).read_bytes()),
            'gate_limits': 'Quantitative gate is distinct from full functional/portability gates, memory and industry leadership',
            'replay_scope': 'All raw children and both epochs recomputed from archived exact validators; no historical external files'}


if __name__ == '__main__':
    os.sched_setaffinity(0, {0})
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path)
    parser.add_argument('--check', type=Path)
    parser.add_argument('--out', type=Path)
    args = parser.parse_args()
    result = replay(args.archive)
    if args.check:
        require(result == json.loads(args.check.read_bytes()), 'Published aggregate differs')
        print(json.dumps({'verified': True, 'rows': result['final']['rows'], 'counts': result['counts'],
                          'quantitative_gate_pass': result['final']['quantitative_gate_pass']}))
    elif args.out:
        require(not args.out.exists(), 'Output already exists')
        args.out.write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
        print(json.dumps({'written': str(args.out), 'rows': result['final']['rows'], 'counts': result['counts']}))
    else:
        print(json.dumps(result, indent=2, sort_keys=True))
