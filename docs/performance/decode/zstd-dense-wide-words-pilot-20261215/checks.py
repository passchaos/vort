"""Archived-only identity, tick and exact measurement replay helpers."""
import ast
import hashlib
import json
import math
import os
from pathlib import Path, PurePosixPath
import posixpath
import re
import statistics
import sys
import tarfile

ROOT = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
TARGETS = ['sao-full-cold', 'sao-full-prepared', 'mozilla-full-prepared', 'ooffice-full-prepared']
CONTROLS = ['nci-64k-cold', 'nci-64k-prepared', 'x-ray-64k-prepared', 'xml-64k-cold']
HELPERS = ('evidence.py', 'matrix.py', 'fixtures.py', 'pmu_evidence.py')
TOOLS = ('pack.py', 'replay.py', 'checks.py', 'proofs.py', 'negative.py', 'binary_patch.py', 'source_audit.py')
VARIANT = 'dense-wide-words'
SOURCE_SCHEMA = 'vort.zstd-dense-wide-word-source.v1'
CODEGEN_ROLES = ('baseline', 'candidate')
BASELINE_PROBE = 'f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c'
BASE_REVISION = 'b0c0870a7ab284836ba246bc9d3e8589a0c22745'
STATIC_PROBES = {'baseline': BASELINE_PROBE}
MAX_MEMBER_BYTES = 16 * 1024 * 1024
MAX_RAW_BYTES = 256 * 1024 * 1024
GATE = {'target_geomean_min': 1.03, 'sao_two_rows_min': 1.2, 'controls_min': .98, 'target_paired_CI_excludes_parity': True,
        'scope': 'filter for unchanged full144/3percent/Sao20percent/allfloors, noadoption'}

def require(condition, message):
    if not condition:
        raise ValueError(message)

def sha(data):
    return hashlib.sha256(data).hexdigest()

class MetadataPath:
    """Canonical archived absolute paths; never inspect the live filesystem."""
    def __init__(self, path):
        self.path = posixpath.normpath(str(path))

    def __str__(self):
        return self.path

    def resolve(self, *args, **kwargs):
        return self

    @property
    def name(self):
        return PurePosixPath(self.path).name

class Raw:
    def __init__(self, files, index):
        self.files, self.index = files, index

    def read(self, name):
        if name not in self.files:
            raise FileNotFoundError(name)
        return self.files[name]

    def json(self, name):
        return json.loads(self.read(name))

def integrity(raw):
    require(set(raw.files) == set(raw.index['files']), 'Missing or extra raw member')
    for name, identity in raw.index['files'].items():
        content = raw.read(name)
        require(len(content) == identity['bytes'] and sha(content) == identity['sha256'], 'Raw digest drift: ' + name)
    require(json.loads((ROOT / 'identities.json').read_bytes()) == raw.json('meta/identities.json'), 'Published identities differ')
    for name in TOOLS:
        require(sha((ROOT / name).read_bytes()) == sha(raw.read('packing-tools/' + name)), 'Replay tool differs: ' + name)
    for name in HELPERS:
        require(sha((ROOT / 'helpers' / name).read_bytes()) == sha(raw.read('helpers/' + name)), 'Replay helper differs: ' + name)

def load():
    index = json.loads((ROOT / 'archive-index.json').read_bytes())
    files = {}
    total_bytes = 0
    with tarfile.open(ROOT / 'raw.tar.xz', 'r:xz') as archive:
        for member in archive:
            require(member.isfile() and not PurePosixPath(member.name).is_absolute()
                    and '..' not in PurePosixPath(member.name).parts and member.name not in files, 'Invalid tar member')
            total_bytes += member.size
            require(0 <= member.size <= MAX_MEMBER_BYTES and total_bytes <= MAX_RAW_BYTES, 'Archive exceeds bounded replay memory')
            files[member.name] = archive.extractfile(member).read()
    raw = Raw(files, index)
    integrity(raw)
    return raw

def helpers():
    sys.path.insert(0, str(ROOT / 'helpers'))
    import evidence
    import matrix
    import fixtures
    import pmu_evidence
    evidence.Path = MetadataPath
    return evidence, matrix

def plan_check(plan):
    require(plan['targets'] == TARGETS and plan['controls'] == CONTROLS, 'Frozen targets/control classification changed')
    require(plan['outer_pairs'] == 8 and plan['children_per_side'] == 3 and plan['smt_sibling_limit'] == .01, 'Sampling plan changed')
    require(plan['cpu_choices'] == [11, 2, 13, 4, 6], 'CPU retry order changed')
    require(plan['target_bootstrap'] == {'seed': 0x20261214, 'resamples': 2000, 'fixed_strata':
        '4 target rows x 8 selected outer child draws; resample measured pairs within AB/BA order, do not resample corpus or outer draws'}, 'Target bootstrap plan changed')
    require(plan['pilot_advance'] == GATE, 'Dense/Wide advancement gate changed')
    require([v['name'] for v in plan['variants']] == [VARIANT], 'Candidate variant changed')
    require(plan['full_acceptance'] == {'required_zstd_rows': 144, 'minimum_whole_matrix_geomean': 1.03,
                                      'confidence_interval_excludes_parity': True, 'known_sao_cliff_minimum': 1.2,
                                      'all_row_floor': .98}, 'Full acceptance bar changed')


def predeclared_check(declaration, plan):
    require(declaration['schema'] == 'vort.zstd-dense-wide-words-predeclared.v1' and
            declaration['base'] == BASE_REVISION and declaration['targets'] == TARGETS and declaration['controls'] == CONTROLS,
            'Independent source predeclaration changed')
    require(declaration['sampling'] == {key: plan[key] for key in
            ('outer_pairs', 'children_per_side', 'cpu_choices', 'smt_sibling_limit')} and
            declaration['full_acceptance'] == plan['full_acceptance'] and declaration['advance_gate'] ==
            {'target_geomean_min': 1.03, 'paired_CI_excludes_parity': True, 'sao_two_rows_min': 1.2, 'controls_min': .98},
            'Predeclared sampling or conditional/full gate differs')

def geom(values):
    return math.exp(statistics.mean(map(math.log, values)))

def key_mapping(raw, variant):
    tree = ast.parse(raw.read('pilot/' + variant + '/measure.py'))
    matches = [node.value for node in tree.body if isinstance(node, ast.Assign)
               and any(isinstance(target, ast.Name) and target.id == 'keys' for target in node.targets)]
    require(len(matches) == 1, 'Original workload mapping missing')
    return ast.literal_eval(matches[0])

def window(raw, variant, label, frozen, candidate, task, plan, modules):
    evidence, matrix = modules
    prefix = 'pilot/' + variant + '/' + label + '/'
    stored = raw.json(prefix + 'summary.json')
    cpu = stored['cpu']
    topology = json.loads((ROOT / 'identities.json').read_bytes())['topology']
    require(cpu in plan['cpu_choices'] and sorted(topology[str(cpu)]) == sorted([cpu, stored['sibling']]), 'Recorded SMT topology mismatch')
    require(type(stored['sibling_busy']) in (int, float) and 0 <= stored['sibling_busy'] <= 1, 'Invalid recorded SMT fraction')
    roles = {'base': {'path': frozen['probe'], 'sha256': frozen['probe_sha256']},
             'trial': {'path': candidate['executable'], 'sha256': candidate['executable_sha256']}}
    require(cpu == int(label.rsplit('-', 2)[1]), 'Window CPU/label differs')
    config = frozen['config'] | {'cpu': cpu}
    strata, paired, visited = [], [], set()
    for index in range(plan['outer_pairs']):
        order = ('base', 'trial') if index % 2 == 0 else ('trial', 'base')
        controls = {}
        record = {'order': list(order), 'child_times': {}}
        for role in order:
            children = []
            for child in range(plan['children_per_side']):
                name = prefix + f'pair{index}-{role}-{child}.json'
                item = raw.json(name)
                expected = ['taskset', '-c', str(cpu)] + matrix.arguments(roles[role]['path'], task, frozen['references'], config)
                require(item['argv'] == expected and isinstance(item['stderr'], str), 'Raw command binding changed')
                report = item['probe']
                evidence.validate_report(report, task, frozen | {'config': config, 'probe_sha256': roles[role]['sha256']}, verify_files=False)
                children.append(report)
                visited.add(name)
            selected = matrix.least_delayed_child(children)
            controls[role] = children[selected]
            record['child_times'][role] = {'selected': selected,
                'vort_median_ns': [item['summary']['vort_median_ns'] for item in children]}
        before, after = controls['base'], controls['trial']
        pairs = []
        for base_pair, trial_pair in zip(before['pairs'], after['pairs'], strict=True):
            require(base_pair['pair_id'] == trial_pair['pair_id'] and base_pair['first'] == trial_pair['first'], 'Inner pair identity changed')
            pairs.append({'first': base_pair['first'], 'vort_ns': trial_pair['vort_ns'], 'reference_ns': base_pair['vort_ns']})
        strata.append({'pairs': pairs})
        record['candidate_over_baseline'] = before['summary']['vort_median_ns'] / after['summary']['vort_median_ns']
        record['co_timed_libzstd'] = before['summary']['reference_median_ns'] / after['summary']['reference_median_ns']
        paired.append(record)
    bootstrap = evidence.bootstrap_log_mean(strata, seed=0x20261214, resamples=2000)
    tick_check(stored)
    result = {'paired': paired, 'geomean_median_ratio': geom(record['candidate_over_baseline'] for record in paired),
              'reference_ratio': geom(record['co_timed_libzstd'] for record in paired), 'bootstrap': bootstrap,
              'cpu': cpu, 'sibling': stored['sibling'], 'sibling_busy': stored['sibling_busy'],
              'sibling_ticks_before': stored['sibling_ticks_before'], 'sibling_ticks_after': stored['sibling_ticks_after'],
              'probes': roles, 'fixture': task['fixture']['key']}
    require(result == stored, 'Window summary / least-delayed selection / bootstrap changed: ' + label)
    expected_names = {name for name in raw.files if name.startswith(prefix) and re.fullmatch(r'pair\d+-(base|trial)-\d+\.json', name.removeprefix(prefix))}
    require(visited == expected_names, 'Extra or missing raw child in window')
    return result, visited

def select_window(screen, workload, summaries, plan):
    item = screen[workload]
    attempts = item['attempts']
    expected = [workload + '-' + str(cpu) + '-throughput' for cpu in plan['cpu_choices'][:len(attempts)]]
    require(attempts == expected and bool(attempts), 'Retry order changed')
    choices = [label for label in attempts if summaries[label]['sibling_busy'] <= plan['smt_sibling_limit']]
    if not choices:
        require('qualified' not in item and len(attempts) == len(plan['cpu_choices']), 'Unqualified row was promoted or retries omitted')
        return None
    require(item.get('qualified') == choices[0] and attempts[-1] == choices[0], 'SMT-rejected window promoted or extra retry after qualification')
    return choices[0]

def tick_check(stored):
    before, after = stored['sibling_ticks_before'], stored['sibling_ticks_after']
    require(len(before) == len(after) == 8 and all(type(x) is int and x >= 0 for x in before + after), 'Wrong raw SMT tick vector')
    delta = [b - a for a, b in zip(before, after, strict=True)]
    require(all(x >= 0 for x in delta) and sum(delta) > 0, 'Invalid raw SMT tick delta')
    ratio = sum(delta[:3] + delta[5:]) / sum(delta)
    require(stored['sibling_busy'] == ratio, 'SMT fraction does not match original eight fields')
    return ratio


def normalized_assembly(data):
    rows = [m for line in data.decode().splitlines() if (m := re.match(r'^\s*([0-9a-f]+):\s+(.*)$', line))]
    addresses = {row[1]: i for i, row in enumerate(rows)}
    result = []
    for row in rows:
        instruction = row[2]
        jump = re.match(r'(j\w+)\s+([0-9a-f]+)\s*(?:<([^>]+)>)?', instruction)
        call = re.match(r'call\s+([0-9a-f]+)\s+<([^>]+)>', instruction)
        if jump:
            instruction = jump[1] + ' target=' + str(addresses.get(jump[2], jump[3]))
        elif call:
            instruction = 'call ' + call[2]
        result.append(instruction)
    return result


def llvm_debug_chain(nodes, identifier):
    """Resolve archived DILocation inline chains and source files without filesystem access."""
    def scope_file(node, seen=None):
        seen = set() if seen is None else seen
        if node in seen or node not in nodes:
            return None
        seen.add(node); text = nodes[node]
        if '!DIFile(' in text:
            filename = re.search(r'filename: "([^"\n]+)"', text)
            directory = re.search(r'directory: "([^"\n]*)"', text)
            return str(PurePosixPath(directory[1] if directory else '') / filename[1]) if filename else None
        parent = re.search(r'\bfile: (!\d+)', text) or re.search(r'\bscope: (!\d+)', text)
        return scope_file(parent[1], seen) if parent else None

    result, seen = [], set()
    while identifier:
        require(identifier not in seen and identifier in nodes and '!DILocation(' in nodes[identifier],
                'Missing or cyclic word DILocation')
        seen.add(identifier); text = nodes[identifier]
        line = re.search(r'\bline: (\d+)', text); scope = re.search(r'\bscope: (!\d+)', text)
        result.append({'metadata': identifier.lstrip('!'), 'line': int(line[1]) if line else None,
                       'file': scope_file(scope[1]) if scope else None})
        parent = re.search(r'\binlinedAt: (!\d+)', text)
        identifier = parent[1] if parent else None
    return result
