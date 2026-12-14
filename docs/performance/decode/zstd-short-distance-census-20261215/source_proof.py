"""Bind original, corrected and incremental census text source patches in memory."""
import hashlib
import re


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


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


def sections(patch):
    lines = patch.decode().splitlines(keepends=True)
    result, name, block = {}, None, []
    for line in lines:
        if line.startswith('diff --git '):
            if name is not None:
                result[name] = ''.join(block)
            match = re.fullmatch(r'diff --git a/(\S+) b/(\S+)\n?', line)
            require(match is not None and match[1] == match[2] and match[1] not in result,
                    'Unsupported source patch rename, quoted path or duplicate')
            name, block = match[1], [line]
        else:
            require(name is not None, 'Source patch lacks file header')
            block.append(line)
    if name is not None:
        require(name not in result, 'Duplicate source patch path')
        result[name] = ''.join(block)
    return result


def patch_proof(files, patch_name, before_prefix, after_prefix):
    for name, section in sections(files[patch_name]).items():
        before = files.get(before_prefix + name, b''); after = files[after_prefix + name]
        hunks, hunk = [], None
        for line in section.splitlines(keepends=True)[1:]:
            if line.startswith('@@ '):
                hunk = (line, []); hunks.append(hunk)
            elif line.startswith('\\ No newline at end of file'):
                require(hunk is not None and hunk[1], 'Misplaced census patch newline marker')
                hunk[1][-1] = hunk[1][-1].removesuffix('\n')
            elif hunk is not None and line[:1] in (' ', '-', '+'):
                hunk[1].append(line)
            else:
                require(line.startswith(('index ', '--- ', '+++ ', 'new file mode ', 'deleted file mode ')),
                        'Unsupported census text patch content')
        require(apply_patch(before, hunks) == after, 'Census source patch does not reconstruct snapshot: ' + name)


def verify_source(files):
    patch_proof(files, 'validation/source/source.patch', 'validation/source/baseline-source/', 'validation/source/candidate-source/')
    patch_proof(files, 'validation/corrected-source/source.patch', 'validation/source/baseline-source/', 'validation/corrected-source/candidate-source/')
    patch_proof(files, 'validation/corrected-source/increment.patch', 'validation/corrected-source/before-source/', 'validation/corrected-source/candidate-source/')
    names = ('build.zig', 'src/zstd.zig', 'build/zstd_short_distance_census.zig', 'tools/zstd/short_distance_census.zig')
    for name in names:
        require(files['validation/source/candidate-source/' + name] == files['validation/corrected-source/before-source/' + name],
                'Corrected census preimage differs from retained first source')
    for name in names[:3]:
        require(files['validation/source/candidate-source/' + name] == files['validation/corrected-source/candidate-source/' + name],
                'Read boundary correction changed production/counter or build modules')
    return {'original_and_corrected_full_patches_reconstruct_snapshots': True,
            'increment_patch_reconstructs_snapshot': True, 'production_and_counter_modules_byte_identical': True}
