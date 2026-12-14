"""Pure v3 closest-specific-inline-source projection of conservative v2 records.

The policy is documented in projection-policy.json. This module reads no files,
executes no tools, and never accepts or recomputes period/sample weights.
"""
import re

POLICY_SCHEMA = "vort.zstd.sao-specific-inline-projection-policy.v3"
POLICY_VERSION = 3
FALLBACK_GROUPS = frozenset(("other", "unattributed"))
_OFFSET = re.compile(r"\+(?:0x[0-9a-fA-F]+|[0-9]+)(?:/(?:0x[0-9a-fA-F]+|[0-9]+))?$")


def _suppressed(source_v2):
    symbol = _OFFSET.sub("", str(source_v2.get("symbol") or "").strip())
    return (bool(source_v2.get("source_attribution_suppressed"))
            or symbol == "compiler_rt.memcpy"
            or symbol.startswith("compiler_rt.memcpy."))


def project(source_v2, rules):
    """Project one v2 record using its exact original source-group rules.

    The first inline frame with a specific decoder rule wins over every fallback
    other/outer-owner context. At that frame, explicit line ranges outrank file
    rules. Equal-ranked distinct groups remain ambiguous. Native symbols provide
    no category hints and compiler_rt.memcpy self always remains unattributed.
    """
    rule_by_id = {rule["id"]: rule for rule in rules["rules"]}
    if len(rule_by_id) != len(rules["rules"]):
        raise ValueError("Duplicate source-group rule IDs")
    frames = source_v2.get("frames", [])
    contexts = []
    for candidate in source_v2.get("candidates", []):
        rule = rule_by_id.get(candidate["rule_id"])
        if rule is None:
            raise ValueError("Candidate references unknown rule: " + candidate["rule_id"])
        index = candidate["frame_index"]
        if (not isinstance(index, int) or isinstance(index, bool)
                or not 0 <= index < len(frames)):
            raise ValueError("Candidate frame index is outside inline frames")
        if (candidate["group"] != rule["group"]
                or candidate["decoder_only"] != rule["decoder_only"]):
            raise ValueError("Candidate and original source-group rule differ")
        specific = bool(candidate["decoder_only"] and candidate["group"] not in FALLBACK_GROUPS)
        contexts.append({**candidate, "specific": specific,
                         "specificity_rank": 2 if rule.get("line_ranges") else 1})
    specific = [candidate for candidate in contexts if candidate["specific"]]
    suppressed = _suppressed(source_v2)
    selected_index = source_v2.get("selected_frame_index")
    selected_frame = source_v2.get("selected_frame")
    selected_rule = source_v2.get("selected_rule_id")
    group = source_v2.get("group", "unattributed")
    decoder_only = bool(source_v2.get("decoder_only"))
    ambiguity = bool(source_v2.get("ambiguity"))
    confidence = source_v2.get("confidence", "unattributed")
    categories = list(source_v2.get("categories", []))
    competing = []
    discarded = False
    if suppressed:
        group, decoder_only, ambiguity, confidence = "unattributed", False, False, "unattributed"
        selected_index, selected_frame, selected_rule = None, None, None
        categories = []
        reason = "native compiler_rt.memcpy self suppression overrides source contexts"
    elif specific:
        selected_index = min(candidate["frame_index"] for candidate in specific)
        closest = [candidate for candidate in specific if candidate["frame_index"] == selected_index]
        rank = max(candidate["specificity_rank"] for candidate in closest)
        competing = [candidate for candidate in closest if candidate["specificity_rank"] == rank]
        categories = sorted({candidate["group"] for candidate in competing})
        ambiguity = len(categories) > 1
        group = "ambiguous" if ambiguity else categories[0]
        decoder_only = True
        selected_frame = dict(frames[selected_index])
        selected_rule = None if ambiguity else competing[0]["rule_id"]
        confidence = "ambiguous_specific_source" if ambiguity else "closest_specific_inline_source"
        discarded = any(candidate["group"] == "other" for candidate in contexts)
        reason = ("equal specificity groups conflict at the first specific inline frame" if ambiguity
                  else "first specific inline source frame selected; fallback and outer context do not compete")
    else:
        reason = "no specific decoder source candidate; conservative v2 fallback retained"
    for candidate in contexts:
        candidate["competes"] = candidate in competing
    changed = (group != source_v2.get("group", "unattributed")
               or decoder_only != bool(source_v2.get("decoder_only"))
               or ambiguity != bool(source_v2.get("ambiguity"))
               or selected_index != source_v2.get("selected_frame_index")
               or selected_rule != source_v2.get("selected_rule_id"))
    return {"schema": "vort.zstd.sao-specific-inline-source.v3",
            "projection_policy_schema": POLICY_SCHEMA, "projection_policy_version": POLICY_VERSION,
            "source_rules_version": rules.get("version"),
            "ip": source_v2.get("ip"), "symbol": source_v2.get("symbol"),
            "group": group, "decoder_only": decoder_only, "confidence": confidence,
            "selected_frame": selected_frame, "selected_frame_index": selected_index,
            "selected_rule_id": selected_rule, "competing_rules": competing,
            "categories": categories, "ambiguity": ambiguity, "reason": reason,
            "candidate_contexts": contexts,
            "source_context": source_v2.get("source_context", []),
            "native_symbol_flags": source_v2.get("native_symbol_flags", {}),
            "source_attribution_suppressed": suppressed,
            "fallback_other_discarded_from_competition": discarded,
            "source_v2_group": source_v2.get("group"),
            "source_v2_decoder_only": bool(source_v2.get("decoder_only")),
            "source_v2_ambiguity": bool(source_v2.get("ambiguity")),
            "source_v2_selected_frame_index": source_v2.get("selected_frame_index"),
            "source_v2_categories": source_v2.get("categories", []),
            "projection_changed": changed,
            "cost_scope": "actual self sample IP source projection only; no inclusive/caller or causal component costs"}
