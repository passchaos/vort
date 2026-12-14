"""Pure raw-IP addr2line parser and conservative inline-source attribution.

No perf, ELF, probes, filesystem reads, process execution, or period accounting.
The caller supplies versioned rules and keeps all-binary and decoder-only totals
separate. addr2line -a -f -i lists inline frames from innermost to outermost.
"""
import posixpath
import re

_ADDRESS = re.compile(r"^(?:0[xX][0-9a-fA-F]+|[0-9a-fA-F]{8,})$")
_LOCATION = re.compile(r"^(.*?):(\d+|\?)(?::(\d+|\?))?(?: \(discriminator (\d+)\))?$")
_OFFSET = re.compile(r"\+(?:0x[0-9a-fA-F]+|[0-9]+)(?:/(?:0x[0-9a-fA-F]+|[0-9]+))?$")


def canonical_ip(ip):
    """Return a lower-case, unpadded hex IP; reject malformed/negative input."""
    if isinstance(ip, bool):
        raise ValueError("IP must be an integer or hex string")
    value = ip if isinstance(ip, int) else int(str(ip).strip(), 16)
    if value < 0:
        raise ValueError("IP must be nonnegative")
    return "0x" + format(value, "x")


def _location(raw):
    match = _LOCATION.fullmatch(raw)
    if not match:
        raise ValueError("Malformed addr2line source location: " + raw)
    path, line, column, discriminator = match.groups()
    number = lambda value: int(value) if value not in (None, "?", "0") else None
    return {"path": None if path == "??" else path, "line": number(line),
            "column": number(column), "discriminator": number(discriminator),
            "raw_location": raw}


def parse_addr2line(text):
    """Parse -a -f -i output into canonical-IP -> ordered inline-frame lists.

    Blank lines are ignored. Unknown ??/??:0 is retained explicitly. Malformed,
    truncated, or conflicting duplicate records fail instead of dropping data.
    Identical duplicate records are accepted (e.g. repeated input sample IPs).
    """
    result, ip, frames, function = {}, None, [], None

    def finish():
        if ip is None:
            return
        if function is not None or not frames:
            raise ValueError("Incomplete addr2line record for " + ip)
        if ip in result and result[ip] != frames:
            raise ValueError("Conflicting addr2line records for " + ip)
        result[ip] = frames

    for raw in text.splitlines():
        item = raw.strip()
        if not item:
            continue
        if _ADDRESS.fullmatch(item):
            finish()
            ip, frames, function = canonical_ip(item), [], None
        elif ip is None:
            raise ValueError("addr2line text before first address: " + item)
        elif function is None:
            function = item
        else:
            frame = {"function": None if function == "??" else function,
                     "inline_depth": len(frames), **_location(item)}
            frames.append(frame)
            function = None
    finish()
    return result


def _path_matches(path, expected):
    if not path:
        return False
    path, expected = posixpath.normpath(path), posixpath.normpath(expected)
    return path == expected or path.endswith("/" + expected)


def _in_ranges(line, ranges):
    return not ranges or (isinstance(line, int) and not isinstance(line, bool)
                          and any(start <= line <= stop for start, stop in ranges))


def _native_name(symbol):
    return _OFFSET.sub("", str(symbol or "").strip())


def attribute(ip, symbol, frames, rules):
    """Return source evidence for one actual self sample IP, without costs.

    frames must be that IP's addr2line inline frames, not LBR/call-stack frames.
    Choose the closest explicitly classified decoder frame when present; other
    classified frames remain candidate context. A native symbol alone cannot
    produce decoder_only=True. compiler_rt.memcpy overrides source selection.
    """
    if rules.get("schema") != "vort.zstd.sao-source-group-rules.v1" or rules.get("version") not in (1, 2):
        raise ValueError("Unsupported source-group rule version")
    frames = [dict(frame) for frame in frames]
    candidates, contexts = [], []
    for depth, frame in enumerate(frames):
        for rule in rules["rules"]:
            if (any(_path_matches(frame.get("path"), path) for path in rule["paths"])
                    and _in_ranges(frame.get("line"), rule.get("line_ranges"))):
                candidates.append({"frame_index": depth, "group": rule["group"],
                                   "decoder_only": rule["decoder_only"], "rule_id": rule["id"]})
        for context in rules.get("source_context_rules", []):
            if (_path_matches(frame.get("path"), context["path"])
                    and _in_ranges(frame.get("line"), [context["line_range"]])):
                contexts.append({"frame_index": depth, "id": context["id"],
                                 "description": context["description"]})
    native = _native_name(symbol)
    flags = {name: native in members for name, members in rules.get("native_symbol_flags", {}).items()}
    decoder = [item for item in candidates if item["decoder_only"]]
    eligible = decoder or candidates
    selected = min(eligible, key=lambda item: item["frame_index"]) if eligible else None
    categories = sorted({item["group"] for item in candidates})
    ambiguity = len(categories) > 1
    suppressed = (native in rules.get("unattributed_native_symbols", [])
                  or any(native == prefix or native.startswith(prefix + ".")
                         for prefix in rules.get("unattributed_native_symbol_prefixes", [])))
    if suppressed:
        selected = None
        confidence, reason = "unattributed", "native compiler_rt.memcpy self remains unattributed"
    elif selected is None:
        confidence, reason = "unattributed", "no explicit source rule matched; no native-symbol or address inference"
    elif ambiguity:
        confidence, reason = "ambiguous_source_context", "closest explicit decoder frame selected; multiple candidate categories retained"
    elif selected["frame_index"]:
        confidence, reason = "source_context", "closest explicit source frame is an outer inline context"
    else:
        confidence, reason = "source_inline", "innermost inline frame matches an explicit source rule"
    return {"ip": canonical_ip(ip), "symbol": symbol, "group": selected["group"] if selected else "unattributed",
            "decoder_only": bool(selected and selected["decoder_only"]), "confidence": confidence,
            "reason": reason, "frames": frames, "categories": categories, "ambiguity": ambiguity,
            "candidates": candidates, "selected_frame": frames[selected["frame_index"]] if selected else None,
            "selected_frame_index": selected["frame_index"] if selected else None,
            "selected_rule_id": selected["rule_id"] if selected else None,
            "source_context": contexts, "native_symbol_flags": flags,
            "source_attribution_suppressed": suppressed, "rules_version": rules["version"],
            "cost_scope": "actual self sample IP only; source context is not exact component cycles"}
