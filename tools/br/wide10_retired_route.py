"""Exact DWARF witness for the retired native false/false wide10 route.

This identifies one specialization, not a family or a performance release. The
caller must bind the witness to the actual ELF and complete symbol extent.
"""
import re


def parse_dies(text):
    dies, parents = {}, {}
    current = None
    for line in text.splitlines():
        match = re.match(r"\s*<(\d+)><([0-9a-fA-F]+)>:.*Abbrev Number: (\d+)(?: \((DW_TAG_\w+)\))?", line)
        if match:
            depth, address, number, tag = match.groups()
            depth, address = int(depth), int(address, 16)
            for level in list(parents):
                if level >= depth:
                    del parents[level]
            if int(number) == 0:
                current = None
                continue
            if tag is None or address in dies:
                raise ValueError("missing or duplicate DWARF DIE identity")
            current = {"address": address, "depth": depth, "tag": tag,
                       "parent": parents.get(depth - 1), "attributes": {}, "raw": [line]}
            dies[address] = current
            parents[depth] = address
            continue
        match = re.match(r"\s*<[0-9a-fA-F]+>\s+(DW_AT_\w+)\s*:\s*(.*)", line)
        if current and match:
            key, value = match.groups()
            if key in current["attributes"]:
                raise ValueError("duplicate DWARF attribute")
            current["attributes"][key] = value
            current["raw"].append(line)
    return dies


def string_value(raw):
    if raw is None:
        return None
    match = re.match(r"\((?:strp|line_strp)\) \(offset: 0x[0-9a-fA-F]+\): (.*)$", raw)
    if match:
        return match.group(1)
    match = re.match(r"\(string\) (.*)$", raw)
    return match.group(1) if match else None


def reference(raw):
    match = re.match(r"\(ref4\) <0x([0-9a-fA-F]+)>(?:,.*)?$", raw or "")
    return int(match.group(1), 16) if match else None


def origin(dies, node):
    seen = set()
    while "DW_AT_abstract_origin" in node["attributes"]:
        if node["address"] in seen:
            raise ValueError("cyclic DWARF abstract origin")
        seen.add(node["address"])
        key = reference(node["attributes"]["DW_AT_abstract_origin"])
        if key is None or key not in dies:
            raise ValueError("missing DWARF abstract origin")
        node = dies[key]
    return node


def ancestors(dies, node):
    result, seen = [], set()
    key = node["parent"]
    while key is not None:
        if key in seen or key not in dies:
            raise ValueError("invalid DWARF parent chain")
        seen.add(key)
        result.append(dies[key])
        key = dies[key]["parent"]
    return result


def address_value(raw):
    match = re.fullmatch(r"\(addr\) 0x([0-9a-fA-F]+)", raw or "")
    return int(match.group(1), 16) if match else None


def offset_value(raw):
    match = re.fullmatch(r"\(data[1248]\) (0x[0-9a-fA-F]+|[0-9]+)", raw or "")
    return int(match.group(1), 0) if match else None


def identify(text, symbol, address, size):
    """Return a narrow witness, or an unknown reason; never authorize timing."""
    if not re.fullmatch(r"br\.processWideExternalLiteralLookupCompressedPayloadNative__anon_[0-9]+", symbol):
        return None, "not the exact native wide10 specialization naming form"
    try:
        dies = parse_dies(text)
        candidates = [node for node in dies.values() if node["tag"] == "DW_TAG_subprogram"
                      and string_value(node["attributes"].get("DW_AT_linkage_name")) == symbol]
        if len(candidates) != 1:
            return None, "native specialization DIE is not unique"
        function = candidates[0]
        low = address_value(function["attributes"].get("DW_AT_low_pc"))
        high_raw = function["attributes"].get("DW_AT_high_pc")
        high = offset_value(high_raw)
        if high is None:
            absolute = address_value(high_raw)
            high = absolute - low if absolute is not None and low is not None else None
        if low != address or high != size or size <= 0:
            return None, "DWARF function extent differs from the complete ELF symbol"
        descendants = [node for node in dies.values() if function in ancestors(dies, node)]
        formals = [node for node in descendants if node["parent"] == function["address"]
                   and node["tag"] == "DW_TAG_formal_parameter"]
        parameter_types = {string_value(node["attributes"].get("DW_AT_name")):
                           node["attributes"].get("DW_AT_type", "") for node in formals}
        if parameter_types.get("reader", "").split(", ")[-1] != "*br.fast_bit_reader.Reader" or \
                parameter_types.get("header", "").split(", ")[-1] != "*br.decoder.decode_types.MinimalCompressedHeader":
            return None, "native reader or standard header type is not established"
        values = {}
        evidence = []
        for node in descendants:
            if node["tag"] != "DW_TAG_formal_parameter" or "DW_AT_const_value" not in node["attributes"]:
                continue
            abstract = origin(dies, node)
            name = string_value(abstract["attributes"].get("DW_AT_name"))
            if name not in ("auxiliary_tail_lookups", "fixed_nine_bit_peek"):
                continue
            if abstract["attributes"].get("DW_AT_type", "").split(", ")[-1] != "bool":
                return None, "specialization parameter is not a boolean"
            owner = next((parent for parent in ancestors(dies, abstract)
                          if parent["tag"] == "DW_TAG_subprogram"), None)
            owner_name = string_value(owner["attributes"].get("DW_AT_name")) if owner else None
            if not owner_name or not re.fullmatch(r"processWideExternalLiteralLookupCompressedPayloadCore(?:__anon_[0-9]+)?", owner_name):
                continue
            if name in values:
                return None, "constant specialization parameter is ambiguous"
            values[name] = node["attributes"]["DW_AT_const_value"]
            evidence.append({"name": name, "concrete_die": node["raw"], "abstract_die": abstract["raw"],
                             "abstract_owner": owner["raw"]})
        if values != {"auxiliary_tail_lookups": "(udata) 0", "fixed_nine_bit_peek": "(udata) 0"}:
            return None, "both core specialization parameters are not proven false"
        return {"symbol": symbol, "address": address, "size": size, "function_die": function["raw"],
                "reader_type": parameter_types["reader"], "header_type": parameter_types["header"],
                "parameters": evidence, "scope": "one exact native false/false specialization; not a family",
                "performance_authorized": False}, None
    except (ValueError, KeyError) as error:
        return None, str(error)
