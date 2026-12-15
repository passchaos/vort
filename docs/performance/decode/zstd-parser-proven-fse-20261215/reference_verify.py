#!/usr/bin/env python3
"""Pure archived reference-IP/source/LBR verification; never execute producers."""
import collections
import hashlib
import io
import json
import lzma
import re
import tarfile

PARENT_SHA = 'b475fa51941bbdb2cbdf2809f0672ff0858f1640091d704408816e6d6466b7d1'
PINNED_SHA = 'ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8'
DEBUG_SHA = 'b24a57b84836e79e43d13fc91837c00019e26728b55972b08c1768ed8b6865c3'
ORDER = [f'{life}-draw{draw}' for draw in range(3) for life in ('cold', 'prepared')]
GENERIC = 'zstd.tryDecodeGenericSplitHuffmanSequences'
SAMPLE = re.compile(r'\s*(\d+)\s+(?:0x)?([0-9a-fA-F]+)\s+(.*?)\s+\((/[^()]*|\[[^()]*\])\)(.*)')
BRANCH = re.compile(r'0x([0-9a-fA-F]+) \(([^()]*)\)/0x([0-9a-fA-F]+) \(([^()]*)\)')


def need(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def unpack(data):
    out = {}
    with tarfile.open(fileobj=io.BytesIO(data), mode='r:xz') as archive:
        total = 0
        for member in archive:
            parts = member.name.split('/')
            total += member.size
            need(member.isfile() and not member.name.startswith('/') and all(p not in ('', '.', '..') for p in parts)
                 and member.name not in out and total <= 512 * 1024**2, 'Unsafe parent tar member')
            out[member.name] = archive.extractfile(member).read()
    return out


def samples(data, mmaps=False):
    out = []
    for line in data.decode().splitlines():
        if not line.strip() or (mmaps and line.startswith('PERF_RECORD_MMAP2 ')):
            continue
        m = SAMPLE.fullmatch(line)
        need(m is not None and int(m[1]) > 0 and not m[5].strip(), 'Malformed decoded sample tuple')
        out.append((int(m[1]), hex(int(m[2], 16)), m[3], m[4]))
    need(out, 'Empty decoded samples')
    return out


def add(counts, key, period):
    value = counts.setdefault(key, [0, 0]); value[0] += period; value[1] += 1


def metrics(counts, denominator):
    return {key: {'self_periods': p, 'samples': n, 'pct_library_self_periods': 100 * p / denominator}
            for key, (p, n) in counts.items()}


def group(frames):
    for f in frames:
        function = f['function']
        if function == 'ZSTD_execSequence':
            return ('literal_copy' if 1052 <= f['line'] <= 1056 else
                    'match_copy' if 1080 <= f['line'] <= 1103 else 'sequence_execution_other')
        if function.startswith('ZSTD_execSequenceSplitLitBuffer'): return 'sequence_execution_split'
        if function in ('ZSTD_decodeSequence', 'ZSTD_updateFseStateWithDInfo'): return 'sequence_fields'
        if function.startswith('HUF_decompress4X1'): return 'HUF_X1'
        if function.startswith('HUF_'): return 'HUF_other'
        if function == 'ZSTD_buildFSETable': return 'FSE_builder'
        if function.startswith('FSE_readNCount'): return 'normalized_counts'
        if function.startswith('FSE_'): return 'FSE_other'
    return 'other'


def source_map(blobs, plan):
    result = {}
    for chunk in plan['chunks']:
        stem = chunk['stem']; need(blobs[stem + '.exit'].strip() == b'0', 'addr2line not terminal zero')
        lines = blobs[stem + '.stdout'].decode().splitlines(); observed = []; i = 0
        while i < len(lines):
            need(re.fullmatch(r'0x[0-9a-fA-F]+', lines[i]), 'Malformed addr2line address')
            ip = hex(int(lines[i], 16)); need(ip not in result, 'Duplicate addr2line IP')
            observed.append(ip); i += 1; frames = []
            while i < len(lines) and not re.fullmatch(r'0x[0-9a-fA-F]+', lines[i]):
                need(i + 1 < len(lines), 'Truncated addr2line frame')
                function, location = lines[i:i + 2]; i += 2
                m = re.fullmatch(r'(.*):(\d+)(?: \(discriminator \d+\))?', location)
                need(m is not None, 'Malformed source location')
                frames.append({'function': function, 'location': location, 'path': m[1], 'line': int(m[2])})
            need(frames, 'Empty addr2line frames'); result[ip] = frames
        need(observed == chunk['ips'], 'addr2line chunk IP order differs')
    return result


def verify(blobs, parent=None, index=None):
    """Verify a mapping of prefix-stripped reference members to bytes."""
    read = lambda name: json.loads(blobs[name])
    need(sha(blobs['parent-profile/raw.tar.xz']) == PARENT_SHA, 'Original parent archive SHA differs')
    parent = unpack(blobs['parent-profile/raw.tar.xz']) if parent is None else parent
    archived_index = read('parent-profile/archive-index.json')
    if index is not None:
        need(index == archived_index, 'Supplied parent index differs')
    need(set(parent) == set(archived_index['files']) and archived_index['omissions'] == [], 'Parent inventory differs')
    for name, record in archived_index['files'].items():
        need(len(parent[name]) == record['bytes'] and sha(parent[name]) == record['sha256'], 'Parent member identity: ' + name)
    pr = lambda name: json.loads(parent[name])
    state, origin, frozen = pr('origin/state.json'), read('origin-binding.json'), pr('origin/frozen.json')
    need(state['terminal'] is True and state['phase'] == 'complete' and parent['origin/run.exit'].strip() == b'0', 'Parent state not complete')
    need([d['label'] for d in state['draws']] == ORDER, 'Parent draw order differs')
    need(origin['parent_raw_sha256'] == PARENT_SHA and origin['recording_executions'] == 0, 'Origin binding differs')
    need(origin['sample_data_sha256'] == sha(parent['origin/cold-draw0.data']), 'Origin representative perf identity differs')
    need(pr('origin/identity-before.json') == pr('origin/identity-after.json'), 'Parent runtime identity changed')
    library = frozen['references']['zstd']['path']; native = frozen['probe']
    linkage, binding, code = read('reference-ip-linkage.json'), read('debug-executable-binding.json'), read('executable-code-index.json')
    need(linkage['library_sha256'] == binding['pinned_library_sha256'] == PINNED_SHA and
         binding['debug_library_sha256'] == DEBUG_SHA and PINNED_SHA != DEBUG_SHA, 'Whole ELF identity binding differs')
    need(pr('origin/identity-before.json')['library'] == PINNED_SHA and
         frozen['references']['zstd']['file_sha256'][library] == PINNED_SHA and read('original-reference-build.json')['sha256'] == PINNED_SHA, 'Pinned reference provenance differs')
    need(linkage['elf_PT_LOAD_vaddr_equals_offset'] is True and linkage['source_recording_executions'] == 0 and
         linkage['sample_order_preserved'] is True and linkage['memory_mapping_applied_to_every_library_sample'] is True and
         linkage['throughput_or_causal_claim'] is False, 'IP-linkage scope differs')
    need(blobs['readelf-program.exit'].strip() == b'0' and read('readelf-program.command.json') == ['readelf', '-lW', library], 'readelf program headers not terminal zero or command differs')
    loads = re.findall(r'^\s*LOAD\s+(0x\w+)\s+(0x\w+)\s+(0x\w+)\s+(0x\w+)\s+(0x\w+)\s+([REW ]+)\s+(0x\w+)\s*$', blobs['readelf-program.stdout'].decode(), re.M)
    executable = [row for row in loads if 'E' in row[5]]
    need(len(loads) == 4 and len(executable) == 1 and all(int(loads[0][i], 16) == 0 for i in range(3)), 'ELF LOAD inventory differs')
    load = executable[0]; exec_start, exec_size = int(load[1], 16), int(load[4], 16)
    need(int(load[0], 16) == exec_start == 0x8000 and int(load[3], 16) == exec_size == 0xabbdd and load[5].strip() == 'R E', 'Executable PT_LOAD bias/extent differs')
    need(set(code['pinned']) == set(code['debug']) == {'.init', '.plt', '.plt.got', '.plt.sec', '.text', '.fini'}, 'Executable section inventory differs')
    for section, p in code['pinned'].items():
        d = code['debug'][section]
        need(exec_start <= p['address'] and p['address'] + p['bytes'] <= exec_start + exec_size, 'Code section outside executable PT_LOAD')
        need(all(p[k] == d[k] for k in ('address', 'bytes', 'sha256')) and blobs[p['member']] == blobs[d['member']], 'Executable code differs')
        for kind, entry in (('pinned', p), ('debug', d)):
            record = binding[kind + '_executable_sections'][section]
            need(len(blobs[entry['member']]) == entry['bytes'] and sha(blobs[entry['member']]) == entry['sha256'] and
                 record == {'address': entry['address'], 'size': entry['bytes'], 'sha256': entry['sha256']}, 'Executable code hash/address differs')
    need(binding['all_executable_sections_identical'] is True, 'Code binding flag differs')
    plan, mapping, projection = read('reference-address-plan.json'), read('reference-source-mapping.json'), read('reference-source-projection.json')
    need(read('reference-group-rules.json') == {
        'traversal': 'Walk stored inline frames in order; return first matching rule, otherwise other.',
        'rules': [{'function': 'ZSTD_execSequence', 'line_ranges': {'1052..1056': 'literal_copy', '1080..1103': 'match_copy'}, 'otherwise': 'sequence_execution_other'},
                  {'prefix': 'ZSTD_execSequenceSplitLitBuffer', 'group': 'sequence_execution_split'},
                  {'functions': ['ZSTD_decodeSequence', 'ZSTD_updateFseStateWithDInfo'], 'group': 'sequence_fields'},
                  {'prefix': 'HUF_decompress4X1', 'group': 'HUF_X1'}, {'prefix': 'HUF_', 'group': 'HUF_other'},
                  {'function': 'ZSTD_buildFSETable', 'group': 'FSE_builder'}, {'prefix': 'FSE_readNCount', 'group': 'normalized_counts'},
                  {'prefix': 'FSE_', 'group': 'FSE_other'}],
        'denominator': 'Only all libzstd DSO self periods; no causal or performance inference'}, 'Stored reference grouping rules differ')
    need(plan['debug_library_sha256'] == DEBUG_SHA and plan['executable_sections_identical_to_pinned'] is True and
         plan['new_sampling_executions'] == 0 and mapping['debug_executable_sections_identical'] is True, 'Source auxiliary identity differs')
    frames = source_map(blobs, plan); need(frames == mapping['ips'], 'Source frames differ from addr2line')
    for path, record in mapping['source_bindings'].items():
        data = blobs['reference-source/' + path]
        need(len(data) == record['bytes'] and sha(data) == record['sha256'], 'Reference source snapshot hash differs')
    linked_rows, projected_rows, callers, all_ips = [], [], [], set()
    calls = read('native-readmode-calls.json'); callmap = {c['source_ip']: c for c in calls}
    need(len(callmap) == 6 and callmap['0x12b697d']['caller_symbol'] == GENERIC and
         all(c['instruction'] == 'call   124d710 <zstd.readModeSequence>' for c in calls), 'Direct-call disassembly differs')
    for label, receipt in zip(ORDER, state['draws']):
        digest = sha(parent['origin/' + label + '.data'])
        need(receipt == pr('origin/' + label + '-receipt.json') and receipt['perf_data_sha256'] == digest and
             receipt['exit'] == 0 and receipt['validated'] is True, 'Parent original perf receipt differs')
        need(parent['decoded/' + label + '.exit'].strip() == parent['origin/' + label + '.exit'].strip() == b'0', 'Parent draw not terminal zero')
        need(blobs[label + '-mmaps.exit'].strip() == blobs[label + '-readmode-lbr.exit'].strip() == b'0', 'Reference static decode not terminal zero')
        original = samples(parent['decoded/' + label + '.stdout'])
        need(samples(blobs[label + '-original.stdout']) == samples(blobs[label + '-mmaps.stdout'], True) == original, 'Decoded sample tuple/order differs')
        dsos, native_symbols = collections.Counter(), collections.Counter()
        for period, ip, symbol, dso in original:
            dsos[dso] += period
            if dso == native: native_symbols[symbol] += period
        summary = {'label': label, 'samples': len(original), 'periods_all_dsos': sum(dsos.values()), 'dso_periods': dict(dsos),
                   'native_symbols': dict(native_symbols), 'raw_perf_data_sha256': digest, 'raw_text_sha256': sha(parent['decoded/' + label + '.stdout']), 'raw_sample_IP_only': True}
        need(summary == pr('decoded/' + label + '.summary.json'), 'Original decoded summary differs')
        mm = [line for line in blobs[label + '-mmaps.stdout'].decode().splitlines() if line.startswith('PERF_RECORD_MMAP2 ') and line.endswith(' ' + library)]
        need(len(mm) == 1, 'Expected one reference executable MMAP2')
        m = re.fullmatch(r'PERF_RECORD_MMAP2 (\d+)/(\d+): \[0x([0-9a-f]+)\(0x([0-9a-f]+)\) @ 0x([0-9a-f]+) [^]]+\]: (r-xp) .*', mm[0])
        need(m is not None and int(m[5], 16) == 0x8000, 'Reference executable MMAP2 offset differs')
        mmap = dict(zip(('pid', 'tid', 'start', 'length', 'file_offset'), [int(m[1]), int(m[2]), int(m[3], 16), int(m[4], 16), int(m[5], 16)]))
        mmap.update(permissions=m[6], original_line=mm[0]); bias = mmap['start'] - mmap['file_offset']
        need(mmap['length'] == (exec_size + 0xfff) & ~0xfff, 'MMAP2 length differs from executable PT_LOAD')
        ips, symbols, groups = [], {}, {}
        for period, ip, symbol, dso in original:
            if dso != library: continue
            address = int(ip, 16); need(mmap['start'] <= address < mmap['start'] + mmap['length'], 'Library IP outside executable mapping')
            link_ip = hex(address - bias); all_ips.add(link_ip)
            need(link_ip in frames, 'Rebased library IP absent from source address plan')
            ips.append({'period': period, 'runtime_ip': ip, 'link_ip': link_ip, 'symbol': symbol})
            add(symbols, symbol, period); add(groups, group(frames[link_ip]), period)
        den = dsos[library]; symmetrics = metrics(symbols, den)
        linked = {'label': label, 'mapping': mmap, 'load_bias': hex(bias), 'original_sample_data_sha256': digest,
                  'all_decoded_sample_tuples_identical': True, 'samples_all_dsos': len(original), 'library_samples': len(ips),
                  'library_self_periods': den, 'library_symbols': [dict(symbol=k, **symmetrics[k]) for k in sorted(symbols, key=lambda k: -symbols[k][0])]}
        need(read(label + '-linked.json') == dict(linked, library_ip_samples=ips), 'Linked library IP rows/summary differ')
        linked_rows.append(linked)
        projected_rows.append({'label': label, 'denominator_scope': 'all libzstd DSO self periods, no Vort/harness or other DSOs', 'library_self_periods': den, 'groups': metrics(groups, den)})
        expected = [s for s in original if s[2] == 'zstd.readModeSequence' and s[3] == native]; relations, observed, counts = [], [], {}
        for line in lzma.decompress(blobs[label + '-readmode-lbr.stdout.xz']).decode().splitlines():
            m = SAMPLE.fullmatch(line); need(m is not None, 'Malformed LBR sample')
            period, ip = int(m[1]), hex(int(m[2], 16)); observed.append((period, ip, m[3], m[4]))
            branches = list(BRANCH.finditer(m[5])); entries = [(i, b) for i, b in enumerate(branches) if int(b[3], 16) == 0x124d710 and b[4] == native]
            need(entries, 'Missing nearest readMode entry branch'); i, b = entries[0]; source = hex(int(b[1], 16))
            need(b[2] == native and source in callmap and source == '0x12b697d', 'LBR direct-call source differs')
            call = callmap[source]; add(counts, call['caller_symbol'], period)
            relations.append({'period': period, 'sample_ip': ip, 'nearest_readmode_entry_branch': {'from': source, 'from_dso': b[2], 'to': hex(int(b[3], 16)), 'to_dso': b[4]},
                              'branch_index': i, 'direct_call_instruction': call, 'sampled_relation_only': True})
        need(observed == expected, 'LBR original native sample tuple/order differs')
        caller = {'label': label, 'samples': len(expected), 'unresolved_samples': 0, 'by_direct_caller': counts}
        need(read(label + '-readmode-callers.json') == dict(caller, relations=relations, inclusive_cost_attribution=False), 'LBR caller rows/summary differ')
        callers.append(dict(caller, inclusive_cost_attribution=False))
    need(linkage['draws'] == linked_rows, 'Reference IP-linkage summary differs')
    need(len(all_ips) == 1159 and plan['unique_library_ips'] == sorted(all_ips, key=lambda x: int(x, 16)) and set(frames) == all_ips, 'Reference unique address plan differs')
    need(projection == {'schema': 'vort.zstd-reference-source-projection.v1', 'draws': projected_rows, 'library_DSO_denominator_only': True,
                        'native_percentages_not_divided_by_reference_percentages': True, 'causal_cycle_or_gain_claim': False, 'new_sampling_executions': 0}, 'Source projection/DSO denominator differs')
    need(read('readmode-caller-summary.json') == {'schema': 'vort.zstd-readmode-sampled-direct-callers.v1', 'draws': callers,
         'perfs_data_redecoded': True, 'new_sampling_executions': 0, 'dynamic_total_call_counts_inferred': False, 'inclusive_cost_attribution': False}, 'Caller summary/scope differs')
    need(sum(c['samples'] for c in callers) == 7755, 'Total sampled direct-call relations differs')
    return {'schema': 'vort.zstd-reference-pure-verification.v1', 'verified': True, 'parent_raw_sha256': PARENT_SHA,
            'parent_members': len(parent), 'original_profiles': 6, 'linked_library_samples': sum(x['library_samples'] for x in linked_rows),
            'source_ips': len(all_ips), 'identical_executable_sections': 6, 'sampled_direct_generic_relations': 7755,
            'whole_ELFs_identical': False, 'DSO_denominators_preserved': True, 'causal_cycles_or_total_calls_inferred': False, 'new_producer_executions': 0}


def negative_tests(blobs, parent=None, index=None):
    """Ten semantic mutations in copies; original artifacts remain unchanged."""
    parent = unpack(blobs['parent-profile/raw.tar.xz']) if parent is None else parent
    changes = []
    def change_json(label, name, mutate):
        value = json.loads(blobs[name]); mutate(value); changes.append((label, name, json.dumps(value).encode()))
    name = 'cold-draw0-mmaps.stdout'; text = blobs[name].decode()
    changes.append(('mmap_bias', name, text.replace('[0x751645b0a000(', '[0x751645b0b000(', 1).encode()))
    change_json('linked_ip', 'cold-draw0-linked.json', lambda v: v['library_ip_samples'][0].update(link_ip='0xa32ea'))
    lines = text.splitlines(); row = next(i for i, line in enumerate(lines) if line.lstrip().startswith('4648347 '))
    altered = list(lines); altered[row] = altered[row].replace('4648347', '4648348', 1)
    changes.append(('tuple_period', name, '\n'.join(altered).encode()))
    altered = list(lines); altered[row], altered[row + 1] = altered[row + 1], altered[row]
    changes.append(('tuple_order', name, '\n'.join(altered).encode()))
    name = 'executable-code/debug/.text.code'; data = bytearray(blobs[name]); data[0] ^= 1
    changes.append(('code_bytes', name, bytes(data)))
    name = 'reference-addr2line-3.stdout'; changes.append(('source_frame', name, blobs[name].replace(b'ZSTD_execSequence\n', b'ZSTD_execSequenceSplit\n', 1)))
    change_json('source_projection', 'reference-source-projection.json', lambda v: v['draws'][0]['groups']['literal_copy'].update(samples=204))
    name = 'cold-draw0-readmode-lbr.stdout.xz'; text = lzma.decompress(blobs[name]).decode()
    changes.append(('lbr_call_source', name, lzma.compress(text.replace('0x12b697d (', '0x11a0a4f (', 1).encode())))
    change_json('DSO_denominator', 'reference-source-projection.json', lambda v: v['draws'][0].update(library_self_periods=v['draws'][0]['library_self_periods'] + 1))
    lines = text.splitlines(); lines[0], lines[1] = lines[1], lines[0]
    changes.append(('lbr_sample_order', name, lzma.compress('\n'.join(lines).encode())))
    results = []
    for label, name, data in changes:
        need(data != blobs[name], 'Mutation had no effect: ' + label); copied = dict(blobs); copied[name] = data
        try: verify(copied, parent, index)
        except (ValueError, KeyError) as error: results.append({'mutation': label, 'rejected': True, 'reason': str(error)})
        else: raise ValueError('Semantic mutation was accepted: ' + label)
    return {'terminal': True, 'mutations': len(results), 'all_rejected': True, 'results': results}
