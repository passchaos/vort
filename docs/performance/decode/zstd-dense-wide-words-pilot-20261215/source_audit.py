"""Pure replay of the exact frozen Dense/Wide source normalization audit."""
import hashlib


def sha(s): return hashlib.sha256(s.encode()).hexdigest()

def block(s,prefix):
    start=s.index(prefix); opening=s.index('{',start); depth=1; i=opening+1
    while depth:
        depth += (s[i]=='{')-(s[i]=='}'); i+=1
    return s[start:i]

def fn(s,name):
    # noinline/inline modifiers are included in the source identity.
    for prefix in ['noinline fn '+name+'(', 'inline fn '+name+'(', 'fn '+name+'(']:
        if prefix in s: return block(s,prefix)
    raise ValueError(name)


def audit(before, after, module):
    checks={}; identities={}
    for name in ['tryDecodeAllFseSplitDenseHuffmanSequencesImpl','tryDecodeAllFseSplitDenseHuffmanSequencesPortable','tryDecodeAllFseSplitWideHuffmanSequences','tryDecodeMediumSplitHuffmanSequencesNative','tryDecodeMediumSplitHuffmanSequencesPortable','tryDecodeMediumSplitHuffmanSequencesImpl','executeSplitHuffmanSequenceCold','readUngroupedSequenceFields','shouldUseSplitSequenceWildcopy','sequenceSymbolBase','sequenceSymbolNextState','sequenceSymbolAdditionalBits','sequenceSymbolStateBits','resolveSequenceOffset','copyMatchFromHistory','initSequenceDecodeState']:
        old=fn(before,name); new=fn(after,name); checks[name+'_byte_identical']=old==new; identities[name]={'before_sha256':sha(old),'after_sha256':sha(new)}
    for name in ['SequenceFseTable','SequenceDecodeState','SequenceModeSpec']:
        old=block(before,'const '+name+' = struct {'); new=block(after,'const '+name+' = struct {'); checks[name+'_byte_identical']=old==new
    # Shared false specialization normalizes exactly to the original body.
    shared_before=fn(before,'decodeAllFseSplitHuffmanSequences')
    shared_after=fn(after,'decodeAllFseSplitHuffmanSequencesImpl')
    normalized=shared_after.replace('inline fn decodeAllFseSplitHuffmanSequencesImpl(', 'inline fn decodeAllFseSplitHuffmanSequences(',1).replace('    comptime late_fields: bool,\n','',1)
    normalized=normalized.replace('if (late_fields) @as(usize, 0) else if (use_grouped_fields)', 'if (use_grouped_fields)')
    for var,word,accessor in [('literal_base_value','ll_word','Base'),('offset_base_value','of_word','Base'),('match_base_value','ml_word','Base'),('ll_next_state','ll_word','NextState'),('of_next_state','of_word','NextState'),('ml_next_state','ml_word','NextState')]:
        normalized=normalized.replace(f'(if (late_fields) sequenceSymbol{accessor}({word}) else {var})',var)
    checks['shared_false_specialization_normalizes_byte_identical']=normalized==shared_before
    # Normalize only word/field sources, preserving complete Dense order and copies.
    dense_before=fn(before,'tryDecodeAllFseSplitDenseHuffmanSequencesImpl')
    dense_after=block(module,'pub inline fn execute(')
    dense_normalized=dense_after.replace('pub inline fn execute(\n    comptime S: type,','inline fn tryDecodeAllFseSplitDenseHuffmanSequencesImpl(',1)
    for new,old in [('S.Section','LiteralOnlySection'),('S.FrameState','SequenceFrameState'),('S.Continuation','sequence_continuation.Context'),('S.State','SequenceDecodeState'),('S.DecodeError!bool','Error!bool'),('S.literal_capacity','split_huffman_literal_capacity'),('S.decodeHuffman','decodeLargeFourStreamHuffman'),('S.readUngrouped','readUngroupedSequenceFields'),('S.resolveOffset','resolveSequenceOffset'),('S.executeCold','executeSplitHuffmanSequenceCold')]: dense_normalized=dense_normalized.replace(new,old)
    dense_normalized=dense_normalized.replace('if (builtin.is_test) S.recordDecode();','if (builtin.is_test) test_atomic_counter.add(&test_split_huffman_decode_hits, 1);').replace('if (builtin.is_test and fields_are_grouped) S.recordGrouped();','if (builtin.is_test and fields_are_grouped) test_atomic_counter.add(&test_split_huffman_field_group_hits, 1);')
    old_first=dense_before.index('        const ll_entry ='); old_last=dense_before.index('        remaining -= 1;',old_first)
    new_first=dense_normalized.index('        const ll_word ='); new_last=dense_normalized.index('        remaining -= 1;',new_first)
    dense_normalized=dense_normalized[:new_first]+dense_before[old_first:old_last]+dense_normalized[new_last:]
    for new,old in [('S.symbolNextState(ll_word)','ll_next_state'),('S.symbolNextState(ml_word)','ml_next_state'),('S.symbolNextState(of_word)','of_next_state'),('S.symbolBase(ll_word)','literal_base_value'),('S.symbolBase(ml_word)','match_base_value'),('S.symbolBase(of_word)','offset_base_value')]: dense_normalized=dense_normalized.replace(new,old)
    checks['dense_word_sources_normalize_byte_identical']=dense_normalized==dense_before
    # Restore only the declared owned changes and compare the complete root.
    restored=after
    start=restored.index('const DenseWideWordTestSupport = struct {'); end=restored.index('noinline fn tryDecodeAllFseSplitDenseHuffmanSequencesNative(',start); restored=restored[:start]+restored[end:]
    restored=restored.replace(fn(restored,'tryDecodeAllFseSplitDenseHuffmanSequencesNative'),fn(before,'tryDecodeAllFseSplitDenseHuffmanSequencesNative'),1)
    newwide=fn(restored,'tryDecodeAllFseSplitWideHuffmanSequencesWords'); restored=restored.replace(newwide+'\n\n','',1)
    start=restored.index('inline fn decodeAllFseSplitHuffmanSequences('); end=restored.index('\ninline fn shouldUseSplitSequenceWildcopy(',start); old_start=before.index('inline fn decodeAllFseSplitHuffmanSequences('); old_end=before.index('\ninline fn shouldUseSplitSequenceWildcopy(',old_start); restored=restored[:start]+before[old_start:old_end]+restored[end:]
    restored=restored.replace('} else if (try tryDecodeAllFseSplitWideHuffmanSequencesWords(', '} else if (try tryDecodeAllFseSplitWideHuffmanSequences(')
    # Remove only the two named bounded contract test registrations.
    for name in ['Zstd Dense Wide word real cache Repeat error and publication contracts','Zstd Dense Wide word grouped high state and field boundary contracts']:
        reg=block(restored,'test "'+name+'" {'); restored=restored.replace(reg+'\n\n','',1)
    checks['whole_root_only_declared_changes']=restored==before
    checks['two_production_wide_routes']=after.count('} else if (try tryDecodeAllFseSplitWideHuffmanSequencesWords(')==2
    checks['old_prepared_diagnostic_wide_call_unchanged']='try tryDecodeAllFseSplitWideHuffmanSequences(prepared.section, output, &written, 0, &frame_state, .terminal, &state, true)' in after
    checks['dense_three_source_word_reads']=dense_after.count('S.symbolWordUnchecked(')==3
    checks['dense_terminal_before_base_and_resolver']=dense_after.index('if (remaining == 0) try reader.expectEnd();')<dense_after.index('const match_len = S.symbolBase(ml_word)')<dense_after.index('try S.resolveOffset(')
    checks['dense_reps_after_fse_publication']=dense_after.index('state.of_state = of_state;')<dense_after.index('frame_state.repeated_offsets = state.repeated_offsets;')
    checks['wide_reps_before_fse_publication']=shared_after.rindex('frame_state.repeated_offsets = state.repeated_offsets;')<shared_after.rindex('state.ll_state = ll_state;')
    checks['new_module_no_noalias']='noalias' not in module
    checks['new_candidates_x86_64_comptime_only']=fn(after,'tryDecodeAllFseSplitDenseHuffmanSequencesNative').count('if (comptime builtin.cpu.arch != .x86_64) return tryDecodeAllFseSplitDenseHuffmanSequencesImpl(')==1 and fn(after,'tryDecodeAllFseSplitWideHuffmanSequencesWords').count('if (comptime builtin.cpu.arch != .x86_64) return tryDecodeAllFseSplitWideHuffmanSequences(')==1
    checks['shared_group_and_shifting_policy_identical']=normalized.count('sequence_field_group.Group')==shared_before.count('sequence_field_group.Group') and normalized.count('sequence_field_group.ShiftingGroup')==shared_before.count('sequence_field_group.ShiftingGroup')
    checks['new_wide_same_runtime_signature']=fn(after,'tryDecodeAllFseSplitWideHuffmanSequencesWords').split(') linksection')[0].replace('SequencesWords(', 'Sequences(')==fn(before,'tryDecodeAllFseSplitWideHuffmanSequences').split(') linksection')[0]
    checks['new_dense_same_runtime_signature']=fn(after,'tryDecodeAllFseSplitDenseHuffmanSequencesNative').split(') align')[0]==fn(before,'tryDecodeAllFseSplitDenseHuffmanSequencesNative').split(') align')[0]
    return {"checks": checks, "function_identities": identities, "normalized": {"wide": normalized, "dense": dense_normalized, "root": restored}}
