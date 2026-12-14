"""Bind archived source, terminal validation and static codegen to the candidate."""
import json
from pathlib import PurePosixPath
import re

from checks import BASE_REVISION, CODEGEN_ROLES, HELPERS, SOURCE_SCHEMA, STATIC_PROBES, VARIANT, llvm_debug_chain, normalized_assembly, require, sha


def terminal(raw, prefix):
    state = raw.json(prefix + '/state.json')
    require(raw.read(prefix + '/run.exit').strip() == b'0', 'Runner exit is not zero: ' + prefix)
    require(state['terminal'] is True and state['phase'] == 'complete' and
            type(state['pid']) is int and state['pid'] > 0 and 'active_child' not in state,
            'Runner lacks terminal completion: ' + prefix)
    return state


def apply_patch(preimage, hunks):
    """Apply unified text hunks in memory, preserving the final newline exactly."""
    source, result, cursor = preimage.splitlines(keepends=True), [], 0
    for header, lines in hunks:
        match = re.fullmatch(r'@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@.*\n?', header)
        require(match is not None, 'Malformed patch hunk')
        old_start, old_count = int(match[1]), int(match[2] or 1)
        new_start, new_count = int(match[3]), int(match[4] or 1)
        start = old_start - 1 if old_count else old_start
        require(cursor <= start <= len(source), 'Patch hunk order/range changed')
        result.extend(source[cursor:start]); cursor = start
        require(len(result) == (new_start - 1 if new_count else new_start), 'Patch destination range changed')
        consumed = emitted = 0
        for line in lines:
            require(line[:1] in (' ', '-', '+'), 'Malformed patch line')
            text = line[1:].encode()
            if line[0] in ' -':
                require(cursor < len(source) and source[cursor] == text, 'Patch preimage mismatch')
                cursor += 1; consumed += 1
            if line[0] in ' +':
                result.append(text); emitted += 1
        require((consumed, emitted) == (old_count, new_count), 'Patch hunk extent changed')
    return b''.join(result + source[cursor:])


def patch_check(raw, freeze):
    from binary_patch import binary_check, sections
    patch = raw.read('source/source.patch')
    require(sha(patch) == freeze['patch_sha256'] and len(patch) == freeze['patch_bytes'], 'Frozen full patch differs')
    blocks = sections(patch)
    require(set(blocks) == set(freeze['source_files_sha256']), 'Patch/snapshot source scope differs')
    for name, expected in freeze['source_files_sha256'].items():
        require(not PurePosixPath(name).is_absolute() and '..' not in PurePosixPath(name).parts, 'Unsafe source path')
        snapshot, preimage = raw.read('source/snapshots/' + name), raw.read('source/preimages/' + name)
        require(sha(snapshot) == expected, 'Source snapshot differs: ' + name)
        section = blocks[name]
        if 'GIT binary patch\n' in section:
            binary_check(section, preimage, snapshot)
            continue
        hunks, hunk = [], None
        for line in section.splitlines(keepends=True)[1:]:
            if line.startswith('@@ '):
                hunk = (line, []); hunks.append(hunk)
            elif line.startswith('\\ No newline at end of file'):
                require(hunk is not None and hunk[1], 'Misplaced patch newline marker')
                hunk[1][-1] = hunk[1][-1].removesuffix('\n')
            elif hunk is not None and line[:1] in (' ', '-', '+'):
                hunk[1].append(line)
            else:
                require(line.startswith(('index ', '--- ', '+++ ', 'new file mode ', 'deleted file mode ')),
                        'Unsupported source patch content')
        require(apply_patch(preimage, hunks) == snapshot, 'Text patch does not produce exact snapshot: ' + name)


def source_check(raw, candidate, frozen, identity):
    freeze = raw.json('source/freeze.json')
    require(freeze['schema'] == SOURCE_SCHEMA, 'Packed source freeze schema changed')
    registry = candidate['source']
    require(bool(registry['sha256']) and sha(json.dumps(registry['sha256'], sort_keys=True).encode()) == registry['digest'],
            'Candidate full source fingerprint differs')
    require(candidate == raw.json('validation/candidate.json'), 'Pilot/validation candidate differs')
    require(candidate['source_patch_sha256'] == freeze['patch_sha256'], 'Candidate patch binding differs')
    require(registry == freeze['source'] and freeze['base_revision'] == BASE_REVISION and
            freeze['no_performance_claim'] is True, 'Dense/Wide source epoch changed')
    require(raw.read('source/source.patch') == raw.read('validation/source.patch') and
            raw.json('source/freeze.json') == raw.json('validation/freeze.json'), 'Source/validation freeze differs')
    patch_check(raw, freeze)
    for name, expected in freeze['source_files_sha256'].items():
        require(registry['sha256'][name] == expected, 'Changed snapshot absent from source registry')
    inputs = raw.json('pilot/source-input.json')
    require(inputs['base_revision'] == freeze['base_revision'] and inputs['files_sha256'] == freeze['source_files_sha256'] and
            inputs['worktree'] == freeze['worktree'], 'Pilot source preparation boundary differs')
    require(identity['source'] == registry and identity['baseline'] == frozen['source'] and
            identity['source_patch_sha256'] == candidate['source_patch_sha256'] and
            identity['candidate_probe_sha256'] == candidate['executable_sha256'] and
            identity['baseline_probe_sha256'] == frozen['probe_sha256'], 'Archived source/probe identities differ')
    require(identity['before_sha256'] == identity['after_sha256'] == identity['expected_sha256'] and
            identity['all_before_after_equal'] is True, 'Source/probe/library/fixture identity drift')
    watched = identity['expected_sha256']
    for name, expected in registry['sha256'].items():
        require(watched[str(PurePosixPath(freeze['worktree']) / name)] == expected, 'Full source watch missing')
    require(watched[candidate['executable']] == candidate['executable_sha256'] and
            watched[frozen['probe']] == frozen['probe_sha256'], 'Probe watch missing')
    ref = frozen['references']['zstd']
    require(watched[ref['path']] == ref['file_sha256'][ref['path']], 'Pinned libzstd watch missing')
    for fixture in frozen['fixtures']:
        if fixture['codec'] == 'zstd':
            for path, digest in [('input_path', 'input_sha256'), ('encoded_input_path', 'encoded_sha256')]:
                require(watched[fixture[path]] == fixture[digest], 'Fixture watch missing')
    for name in HELPERS:
        require(sha(raw.read('helpers/' + name)) == registry['sha256']['tools/decode/' + name], 'Exact helper/source binding differs')
    require(raw.read('meta/baseline-equivalence.exit').strip() == b'0' and
            raw.read('meta/baseline-equivalence.stdout') == b'', 'Baseline source equivalence failed')
    expected = ['git', 'diff', '--exit-code', frozen['source']['revision'], freeze['base_revision'], '--',
                'src', 'tools', 'build', 'build.zig', 'build.zig.zon']
    require(raw.json('meta/baseline-equivalence.command.json') == expected, 'Baseline equivalence scope changed')
    state = terminal(raw, 'validation')
    plan = raw.json('validation/plan.json')
    labels = ['contracts', 'dense-control', 'wide-control', 'probe-build']
    require(plan['source'] == freeze['worktree'] and [s['label'] for s in plan['stages']] == labels,
            'Validation source/stages changed')
    require(state['events'] == [{'stage': label, 'exit': 0} for label in labels], 'Validation completion events differ')
    for stage in plan['stages']:
        label, command = stage['label'], stage['argv']
        require(raw.read('validation/' + label + '.exit').strip() == b'0' and
                raw.json('validation/' + label + '.command.json') == command, 'Validation command or terminal exit differs')
        log = raw.read('validation/' + label + '.log').decode()
        counts = re.findall(r'(\d+)/(\d+) steps succeeded', log)
        require(bool(counts) and all(int(a) > 0 and a == b for a, b in counts), 'Validation build summary incomplete')
        if label != 'probe-build':
            counts = re.findall(r'(\d+)/(\d+) tests passed', log)
            require(bool(counts) and all(int(a) > 0 and a == b for a, b in counts) and '-Doptimize=ReleaseSafe' in command and
                    command[-1] == 'test-zstd', 'Contract/control tests or mode changed')
        else:
            require('-Doptimize=ReleaseFast' in command and command[-1] == 'build-decode-compare', 'Probe build scope changed')
    filters = ['Zstd Dense Wide word', 'zstd dense sparse-literal blocks select grouped decode',
               'zstd wide borrowed sequence fields match by-value reference']
    require(all('-Dzstd-test-filter=' + text in stage['argv'] for text, stage in zip(filters, plan['stages'][:3], strict=True)),
            'Actual focused/control filter changed')
    assets_check(raw, freeze, registry, frozen)
    for path in freeze['bounded_test_prefix_assets']:
        bound = identity['source_assets'][path]; data = raw.read('source/snapshots/' + path)
        provenance = raw.json('source/snapshots/' + path.removesuffix('.prefix') + '.provenance.json')
        require(bound == {'sha256': sha(data), 'bytes': len(data),
                'encoded_input_path': provenance['source_fixture']['encoded_input_path'],
                'encoded_sha256': provenance['source_fixture']['encoded_sha256']}, 'Archived source prefix wire binding differs')
    source_audits(raw)
    return {'source_patch_sha256': freeze['patch_sha256'], 'source_digest': registry['digest'],
            'source_files': len(registry['sha256']), 'changed_snapshot_files': len(freeze['source_files_sha256']),
            'validation_terminal': True, 'full_patch_reconstructs_snapshots': True}


def codegen_check(raw, candidate, identity):
    cg = raw.json('validation/codegen.json')
    require(cg == raw.json('pilot/' + VARIANT + '/codegen.json'), 'Pilot/static codegen differs')
    result = {}
    for role in CODEGEN_ROLES:
        item = cg[role]
        require(identity['codegen_probes'][role] == {'path': item['probe'], 'sha256': item['probe_sha256']} and
                identity['expected_sha256'][item['probe']] == item['probe_sha256'], 'Static probe role binding differs')
        require(role not in STATIC_PROBES or item['probe_sha256'] == STATIC_PROBES[role], 'Independent baseline CG changed')
        if role == 'candidate':
            require((item['probe'], item['probe_sha256']) == (candidate['executable'], candidate['executable_sha256']),
                    'Dense/Wide CG tied to wrong candidate')
        require(bool(item['entries']), 'Static codegen entries missing')
        for entry in item['entries']:
            asm, code = raw.read('validation/' + entry['asm']), raw.read('validation/' + entry['code'])
            require(sha(asm) == entry['asm_sha256'] and sha(code) == entry['code_sha256'] and len(code) == entry['bytes'],
                    'Static assembly/code digest or extent differs')
            instructions = [line for line in asm.decode().splitlines() if re.match(r'^\s*[0-9a-f]+:\s+\S', line)]
            facts = {'instructions': len(instructions),
                     'conditional_branches': sum(bool(re.search(r'\s+j(?!mp)[a-z]+\s', s)) for s in instructions),
                     'stack_references': sum(bool(re.search(r'\[(?:r|e)(?:sp|bp)[^]]*\]', s)) for s in instructions),
                     'calls': [s.strip() for s in instructions if re.search(r'\s+call\s', s)],
                     'rsp_subtractions': [s.strip() for s in instructions if re.search(r'\s+sub\s+rsp,', s)]}
            require(all(entry[key] == value for key, value in facts.items()), 'Static whole-function facts differ')
        result[role] = {'probe_sha256': item['probe_sha256'], 'entries': len(item['entries'])}
    result['word_CG'] = word_check(raw, cg)
    require(raw.read('validation/emit-ir.exit').strip() == b'0' and raw.json('validation/emit-ir.command.json'),
            'Actual IR emission lacks terminal command/exit')
    ready = raw.json('pilot/ready.json')
    require(ready['stage_exits'] == {label: 0 for label in ('contracts', 'dense-control', 'wide-control', 'probe-build', 'emit-ir')} and
            ready['no_builds_during_timing'] is True, 'Dense/Wide timing started before complete preparation')
    return result


def assets_check(raw, freeze, registry, frozen=None):
    from binary_patch import MAX_ASSET_BYTES, first_block_shape
    paths = freeze['bounded_test_prefix_assets']
    require(bool(paths), 'Real Wide first-block source asset missing')
    for path in paths:
        data = raw.read('source/snapshots/' + path)
        require(0 < len(data) <= MAX_ASSET_BYTES and sha(data) == registry['sha256'][path], 'Source prefix identity differs')
        provenance_path = path.removesuffix('.prefix') + '.provenance.json'
        provenance = raw.json('source/snapshots/' + provenance_path)
        shape = first_block_shape(data)
        require(provenance['schema'] == 'vort.zstd.first-block-test-fixture.v1' and
                provenance['asset'] == PurePosixPath(path).name and provenance['asset_bytes'] == len(data) and
                provenance['asset_sha256'] == sha(data) and provenance['first_block_last'] == shape['last_block'] and
                provenance['first_block_payload_bytes'] == shape['first_block_payload_bytes'] and
                'incomplete frame prefix' in provenance['meaning'], 'Source prefix provenance differs')
        require(provenance['source_wire_verified_sha256'] == provenance['source_fixture']['encoded_sha256'] and
                provenance['source_plain_verified_sha256'] == provenance['source_fixture']['input_sha256'], 'Prefix source fixture digest differs')
        if frozen is not None:
            fixture = next(f for f in frozen['fixtures'] if f['key'] == provenance['source_fixture']['key'])
            require(provenance['source_fixture'] == fixture, 'Prefix source fixture differs from actual frozen matrix')


def source_audits(raw):
    from source_audit import audit
    before = raw.read('source/preimages/src/zstd.zig').decode()
    after = raw.read('source/snapshots/src/zstd.zig').decode()
    module = raw.read('source/snapshots/src/zstd/sequence/dense_word_execute.zig').decode()
    result = audit(before, after, module)
    stored = raw.json('source/implementation/static-audit.json')
    require(stored['schema'] == 'vort.dense-wide-word-source-audit.v1' and stored['base'] == BASE_REVISION and
            stored['passed'] is True and all(result['checks'].values()) and stored['checks'] == result['checks'] and
            stored['function_identities'] == result['function_identities'], 'Exact source normalization/identity audit differs')
    for name, text in result['normalized'].items():
        require(raw.read('source/implementation/' + name + '.normalized.zig').decode() == text + ('\n' if name != 'root' else ''),
                'Stored normalized source differs: ' + name)
    return result['checks']


def word_check(raw, cg=None):
    audit = raw.json('validation/word-cg-audit.json')
    require(audit['schema'] == 'vort.zstd-dense-wide-words-cg-audit.v1' and audit['dynamic_gain_inferred'] is False,
            'Dense/Wide word audit schema or inference changed')
    result = {}
    for kernel in audit['kernels']:
        ir = raw.read('validation/' + kernel['ir_file'])
        require(sha(ir) == kernel['ir_sha256'], 'Kernel IR identity differs')
        source = raw.read('source/snapshots/' + kernel['source_path'])
        require(sha(source) == kernel['source_sha256'], 'Kernel source identity differs')
        lines = source.decode().splitlines(); sites = kernel['word_lines']
        require(bool(sites) and all(type(n) is int and 0 < n <= len(lines) and ('S.word(' in lines[n-1] or 'symbolWordUnchecked(' in lines[n-1]) and
                word + '_word' in lines[n-1] for word, n in sites.items()), 'Actual source word callsite differs')
        metadata = raw.read('validation/' + kernel['metadata_file'])
        require(sha(metadata) == kernel['metadata_sha256'], 'Kernel debug metadata identity differs')
        nodes = dict(re.findall(r'^(!\d+) = (.*)$', metadata.decode(), re.M))
        functions = re.findall(r'^(define [^\n]*\{)\n(.*?)\n}', ir.decode(), re.M | re.S)
        bodies = [body for header, body in functions if kernel['symbol'] in header]
        require(len(bodies) == 1, 'Kernel IR symbol missing or ambiguous')
        rebuilt = []
        for instruction in bodies[0].splitlines():
            load = re.search(r'\bload (i\d+), ptr .*?!dbg (!\d+)', instruction)
            if load is None:
                continue
            chain = llvm_debug_chain(nodes, load[2])
            for word, line in sites.items():
                if any(x['line'] == line and x['file'] and x['file'].endswith(kernel['source_path']) for x in chain):
                    rebuilt.append({'word': word, 'line': line, 'ir': instruction.strip(),
                                    'llvm_type': load[1], 'debug_chain': chain})
        require(sorted(json.dumps(x, sort_keys=True) for x in rebuilt) ==
                sorted(json.dumps(x, sort_keys=True) for x in kernel['typed_loads_by_source_word']),
                'Actual word loads/debug chains differ')
        root_lines = raw.read('source/snapshots/src/zstd.zig').decode().splitlines()
        values = [x for x in rebuilt if any(d['file'] and d['file'].endswith('/std/mem.zig') for d in x['debug_chain'])]
        bounds = [x for x in rebuilt if any(d['file'] and d['file'].endswith('/src/zstd.zig') and d['line'] and
                  0 < d['line'] <= len(root_lines) and 'std.debug.assert' in root_lines[d['line'] - 1] and
                  'self.len' in root_lines[d['line'] - 1] for d in x['debug_chain'])]
        encode = lambda rows: sorted(json.dumps(x, sort_keys=True) for x in rows)
        require(encode(values) == encode(kernel['symbol_value_loads']) and
                encode(bounds) == encode(kernel['bounds_assumption_loads']) and
                len(values) + len(bounds) == len(rebuilt) and not set(encode(values)) & set(encode(bounds)),
                'Symbol-value/bounds-assumption classification differs')
        require(kernel['symbol'] not in result, 'Duplicate compiled kernel variant')
        result[kernel['symbol']] = {'kind': kernel['name'], 'typed_integer_trace_records': len(rebuilt),
            'symbol_value_IR_records': len(values), 'bounds_assumption_IR_records': len(bounds),
            'types_by_word': {word: [x['llvm_type'] for x in rebuilt if x['word'] == word] for word in sites},
            'IR_debug_chains_and_classifications_recomputed': True, 'dynamic_machine_load_count_inferred': False}
    require({x['kind'] for x in result.values()} == {'dense', 'wide'}, 'Dense/Wide actual kernel audit missing')
    if cg is not None:
        expected = {x['symbol'] for x in cg['candidate']['entries'] if
                    'SplitDenseHuffmanSequencesNative' in x['symbol'] or 'SplitWideHuffmanSequencesWords' in x['symbol']}
        require(set(result) == expected, 'Actual compiled Dense/Wide variants not fully audited')
    return {'kernels': result, 'compiled_variants': len(result), 'dynamic_gain_inferred': False}
