"""Bind archived source, terminal validation and static codegen to the candidate."""
import json
from pathlib import PurePosixPath
import re

from checks import CODEGEN_ROLES, HELPERS, SOURCE_SCHEMA, STATIC_PROBES, VARIANT, llvm_debug_chain, normalized_assembly, require, sha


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
    patch = raw.read('source/source.patch')
    require(sha(patch) == freeze['patch_sha256'], 'Frozen patch digest differs')
    if 'patch_bytes' in freeze:
        require(len(patch) == freeze['patch_bytes'], 'Frozen patch extent differs')
    sections, current, hunk = {}, None, None
    for line in patch.decode().splitlines(keepends=True):
        if line.startswith('diff --git '):
            match = re.fullmatch(r'diff --git a/(\S+) b/(\S+)\n?', line)
            require(match is not None and match[1] == match[2], 'Unsupported rename or quoted patch path')
            current = match[1]
            require(current not in sections, 'Duplicate patch path')
            sections[current] = []; hunk = None
        elif line.startswith('@@ '):
            require(current is not None, 'Patch hunk lacks file')
            hunk = (line, []); sections[current].append(hunk)
        elif line.startswith('\\ No newline at end of file'):
            require(hunk is not None and hunk[1], 'Misplaced patch newline marker')
            hunk[1][-1] = hunk[1][-1].removesuffix('\n')
        elif hunk is not None and line[:1] in (' ', '-', '+'):
            hunk[1].append(line)
        elif line.startswith(('index ', '--- ', '+++ ', 'new file mode ', 'deleted file mode ')):
            pass
        else:
            require(False, 'Unsupported non-text or mode-only patch content')
    require(set(sections) == set(freeze['source_files_sha256']), 'Patch/snapshot source scope differs')
    for name, expected in freeze['source_files_sha256'].items():
        require(not PurePosixPath(name).is_absolute() and '..' not in PurePosixPath(name).parts, 'Unsafe source path')
        snapshot = raw.read('source/snapshots/' + name)
        require(sha(snapshot) == expected, 'Source snapshot differs: ' + name)
        require(apply_patch(raw.read('source/preimages/' + name), sections[name]) == snapshot,
                'Patch does not produce frozen snapshot: ' + name)


def source_check(raw, candidate, frozen, identity):
    freeze = raw.json('source/freeze.json')
    require(freeze['schema'] == SOURCE_SCHEMA, 'Packed source freeze schema changed')
    registry = candidate['source']
    require(bool(registry['sha256']) and sha(json.dumps(registry['sha256'], sort_keys=True).encode()) == registry['digest'],
            'Candidate full source fingerprint differs')
    require(candidate == raw.json('validation/candidate.json'), 'Pilot/validation candidate differs')
    require(candidate['source_patch_sha256'] == freeze['patch_sha256'], 'Candidate patch binding differs')
    require(registry == freeze['source'] and freeze['no_performance_claim'] is True and
            freeze['strict_whole_output_suffix_preserved'] is True and freeze['production_scope'] ==
            {'capacity': 4096, 'padding': 16, 'raw_mode': 168, 'two_private_medium_callers': True,
             'prepared_noinline_spec_state': True, 'old_dense_portable_reference_unchanged': True},
            'Packed source epoch, capacity or strict suffix policy changed')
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
    require(plan['source'] == freeze['worktree'] and len(plan['stages']) == 2, 'Validation source/stages changed')
    require(state['events'] == [{'stage': 'contracts', 'exit': 0}, {'stage': 'probe-build', 'exit': 0}], 'Validation event completion differs')
    for label, command in zip(('contracts', 'probe-build'), plan['stages'], strict=True):
        require(raw.read('validation/' + label + '.exit').strip() == b'0' and
                raw.json('validation/' + label + '.command.json') == command and
                bool(raw.read('validation/' + label + '.log')), 'Validation stage terminal/command/log differs')
    require('-Doptimize=ReleaseSafe' in plan['stages'][0] and '-Dzstd-test-filter=Zstd medium dense' in plan['stages'][0] and
            plan['stages'][0][-1] == 'test-zstd' and '-Doptimize=ReleaseFast' in plan['stages'][1] and
            plan['stages'][1][-1] == 'build-decode-compare', 'Validation contract or probe build scope changed')
    for label in ('contracts', 'probe-build'):
        log = raw.read('validation/' + label + '.log').decode()
        counts = re.findall(r'(\d+)/(\d+) steps succeeded', log)
        require(bool(counts) and all(a == b for a, b in counts), 'Validation build summary not complete')
    counts = re.findall(r'(\d+)/(\d+) tests passed', raw.read('validation/contracts.log').decode())
    require(bool(counts) and all(a == b for a, b in counts), 'Focused contracts test summary not complete')
    require('source/design.json' in raw.files, 'Prepared execution design missing')
    require('source/implementation/implementation.delta.patch' in raw.files and
            'source/implementation/static-checks.json' in raw.files and
            'source/contracts/medium_dense_tests.patch' in raw.files and 'source/contracts/identity.json' in raw.files,
            'Implementation or test ancestor provenance missing')
    return {'source_patch_sha256': freeze['patch_sha256'], 'source_digest': registry['digest'],
            'source_files': len(registry['sha256']), 'changed_snapshot_files': len(freeze['source_files_sha256']),
            'validation_terminal': True, 'full_patch_reconstructs_snapshots': True}


def codegen_check(raw, candidate, identity):
    cg = raw.json('validation/codegen.json')
    require(cg == raw.json('pilot/' + VARIANT + '/codegen.json'), 'Pilot/static codegen differs')
    result = {}
    for role in CODEGEN_ROLES:
        item = cg[role]
        require(role not in STATIC_PROBES or item['probe_sha256'] == STATIC_PROBES[role], 'Historical static role identity changed')
        require(identity['codegen_probes'][role] == {'path': item['probe'], 'sha256': item['probe_sha256']}, 'Static role watch binding differs')
        require(identity['expected_sha256'][item['probe']] == item['probe_sha256'], 'Codegen probe watch missing')
        if role == 'prepared':
            require((item['probe'], item['probe_sha256']) == (candidate['executable'], candidate['executable_sha256']),
                    'Prepared codegen tied to wrong candidate')
        require(bool(item['entries']), 'Static codegen entries missing')
        for entry in item['entries']:
            asm, code = raw.read('validation/' + entry['asm']), raw.read('validation/' + entry['code'])
            require(sha(asm) == entry['asm_sha256'] and sha(code) == entry['code_sha256'] and len(code) == entry['bytes'],
                    'Static code or assembly digest/extent differs')
            instructions = [s for s in asm.decode().splitlines() if re.match(r'^\s*[0-9a-f]+:\s+\S', s)]
            facts = {'instructions': len(instructions),
                     'conditional_branches': sum(bool(re.search(r'\s+j(?!mp)[a-z]+\s', s)) for s in instructions),
                     'stack_references': sum(bool(re.search(r'\[(?:r|e)(?:sp|bp)[^]]*\]', s)) for s in instructions),
                     'calls': [s.strip() for s in instructions if re.search(r'\s+call\s', s)],
                     'rsp_subtractions': [s.strip() for s in instructions if re.search(r'\s+sub\s+rsp,', s)]}
            require(all(entry[key] == value for key, value in facts.items()), 'Static whole-function facts differ')
        result[role] = {'probe_sha256': item['probe_sha256'], 'entries': len(item['entries'])}
    require(any('runNative' in e['symbol'] and 'dense_prepared' in e['symbol'] for e in cg['prepared']['entries']),
            'Prepared execution boundary static slice missing')
    attributes = raw.json('validation/llvm-attributes.json')
    ir = raw.read('validation/prepared-kernels.ll')
    require(sha(ir) == attributes['kernel_ir_sha256'], 'Actual emitted kernel IR digest differs')
    headers = [line for line in ir.decode().splitlines() if line.startswith('define ')]
    require(headers == attributes['headers'], 'Actual emitted IR signatures differ')
    kernel = next(line for line in headers if 'dense_prepared' in line and 'runNative' in line)
    parameters = kernel.split('runNative"(', 1)[1].split(') unnamed_addr', 1)[0].split(', ')
    require(len(parameters) == 8 and parameters[0] == 'ptr readonly %.0.val' and parameters[1] == 'i64 %.8.val' and
            'ptr noalias' in parameters[2] and 'readonly' in parameters[2] and parameters[2].endswith(' %0') and
            'ptr noalias' in parameters[3] and parameters[3].endswith(' %1') and kernel.count('noalias') == 2 and
            attributes['kernel_noalias_count'] == 2 and attributes['explicit_spec_state_noalias'] is True,
            'Explicit spec/state noalias or span scalar lowering differs')
    audit = raw.json('validation/cg-audit.json')
    require(audit['explicit_spec_state_attributes_verified'] is True and audit['kernel_runtime_words'] == len(parameters) and
            audit['prepared_span_scalar_lowering'] is True and audit['kernel_no_section_or_tree_parameter'] is True and
            audit['kernel_no_state_spec_reads_in_source'] is True and audit['kernel_noalias_parameter_numbers'] == ['%0', '%1'] and
            b'state.spec' not in raw.read('source/snapshots/src/zstd/sequence/dense_prepared.zig') and
            audit['static_functions_total_bytes'] == sum(e['bytes'] for e in cg['prepared']['entries']) and
            audit['static_base_bytes'] == sum(e['bytes'] for e in cg['base_medium']['entries']) and
            audit['static_cg_not_dynamic_throughput'] is True, 'Concrete prepared boundary CG audit differs')
    if 'static_previous_prepared_bytes' in audit:
        require(audit['static_previous_prepared_bytes'] == sum(e['bytes'] for e in cg['previous_prepared']['entries']),
                'Previous prepared static extent differs')
    require(raw.read('validation/emit-ir.exit').strip() == b'0' and
            raw.json('validation/emit-ir.command.json'), 'IR emission lacks terminal command/exit')
    ready = raw.json('pilot/ready.json')
    require(ready['contracts_exit'] == ready['probe_build_exit'] == ready['emit_ir_exit'] == 0 and
            ready['no_builds_during_timing'] is True, 'Pilot started before validated source/CG boundary')
    result['explicit_spec_state_noalias'] = True
    result['prepared_span_scalar_lowering'] = True
    result['word_CG'] = word_check(raw, cg, ir)
    require(ready['word_cg_screen'] == result['word_CG']['screen'], 'Pilot word CG readiness differs')
    return result


def word_check(raw, cg, ir):
    """Check source callsites and their typed LLVM loads; retain static claims separately."""
    audit = raw.json('validation/word-cg-audit.json')
    require(audit['schema'] == 'vort.zstd-medium-packed-cg-audit.v1' and audit['dynamic_gain_inferred'] is False,
            'Packed word audit schema or inference changed')
    source = raw.read('source/snapshots/src/zstd/sequence/dense_prepared.zig')
    sites = {m[1]: n for n, line in enumerate(source.decode().splitlines(), 1)
             if (m := re.match(r'\s*const (ll|of|ml)_word(?:\s*:\s*u64)? = S\.word\(', line))}
    declared = audit['source']
    require(set(sites) == {'ll', 'of', 'ml'} and declared['word_calls'] == 3 and
            len(re.findall(rb'S\.word\(', source)) == 3 and sites == declared['word_lines'] and
            sha(source) == declared['source_sha256'], 'Packed source word callsite binding differs')
    actual = audit['actual_ir']
    require(actual['kernel_ir_sha256'] == sha(ir), 'Word audit tied to wrong emitted kernel IR')
    metadata = raw.read('validation/' + actual['word_load_metadata_file'])
    require(sha(metadata) == actual['word_load_metadata_sha256'], 'Word load metadata digest differs')
    nodes = dict(re.findall(r'^(!\d+) = (.*)$', metadata.decode(), re.M))
    require(len(nodes) == len(re.findall(r'^!\d+ = ', metadata.decode(), re.M)), 'Duplicate word debug metadata')

    records = actual['typed_loads_by_source_word']
    bodies = re.findall(r'^define [^\n]*dense_prepared[^\n]*runNative[^\n]*\{\n(.*?)\n}', ir.decode(), re.M | re.S)
    require(len(bodies) == 1, 'Packed kernel IR body missing or duplicated')
    rebuilt = []
    for instruction in bodies[0].splitlines():
        load = re.search(r'\bload (i\d+), ptr .*?!dbg (!\d+)', instruction)
        if load is None:
            continue
        chain = llvm_debug_chain(nodes, load[2])
        for word, line in sites.items():
            if any(location['line'] == line and location['file'] and
                   location['file'].endswith('src/zstd/sequence/dense_prepared.zig') for location in chain):
                rebuilt.append({'word': word, 'line': line, 'ir': instruction.strip(),
                                'llvm_type': load[1], 'debug_chain': chain})
    require(sorted(json.dumps(item, sort_keys=True) for item in records) ==
            sorted(json.dumps(item, sort_keys=True) for item in rebuilt), 'Packed typed loads or debug chains differ')
    counts = {}
    for item in rebuilt:
        counts[item['llvm_type']] = counts.get(item['llvm_type'], 0) + 1
    require(all(type(declared[key]) is bool for key in ('unchanged_layout', 'late_base_next_at_logical_use')) and
            type(audit['comparison']['normalized_kernel_equal_to_previous']) is bool and
            audit['comparison']['static_only'] is True and type(audit['screen']['advance_to_timing']) is bool and
            isinstance(audit['screen']['reason'], str), 'Packed static claim metadata changed')
    per_word = {word: [item['llvm_type'] for item in records if item['word'] == word] for word in sites}
    require(actual['typed_loads_per_word'] == per_word, 'Actual typed load classification differs')
    current = next(e for e in cg['prepared']['entries'] if 'dense_prepared' in e['symbol'])
    previous = next(e for e in cg['previous_prepared']['entries'] if 'dense_prepared' in e['symbol'])
    new = normalized_assembly(raw.read('validation/' + current['asm']))
    old = normalized_assembly(raw.read('validation/' + previous['asm']))
    comparison = audit['comparison']
    require(comparison['normalized_kernel_equal_to_previous'] == (new == old) and
            comparison['current_normalized_sha256'] == sha(json.dumps(new).encode()) and
            comparison['previous_normalized_sha256'] == sha(json.dumps(old).encode()), 'Normalized kernel comparison differs')
    require(audit['screen']['advance_to_timing'] == (all(types == ['i64'] for types in per_word.values()) and new != old),
            'Actual whole-word static screen differs')
    return {'source_word_calls': len(sites), 'typed_loads_by_llvm_type': counts, 'typed_load_records': len(records),
            'source_callsites_and_IR_debug_chains_verified': True, 'source_claims': declared,
            'comparison': comparison, 'source_lifetime_claim_recomputed': False, 'normalized_comparison_recomputed': True,
            'screen': audit['screen'], 'dynamic_gain_inferred': False}
