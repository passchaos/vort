#!/usr/bin/env python3
"""Reduce physical self samples; wall times remain diagnostic only."""
from collections import Counter
import json
from pathlib import Path
import re
import sys


def main():
    root = Path(sys.argv[1])
    output = {"schema": "vort.zstd.decode-shape-hotspots.v1",
              "performance_acceptance": False,
              "sample_scope": "period-weighted physical self samples of whole paired process",
              "wall_time_scope": "profiled two-pair diagnostic; not a throughput gate",
              "rows": {}}
    for mode in ("cold", "prepared"):
        weights = Counter()
        sample_count = 0
        for line in (root / f"{mode}.samples.txt").read_text().splitlines():
            match = re.fullmatch(r"\s*(\d+)\s+([0-9a-f]+)\s+(.+)\s+\(([^()]*)\)\s*", line)
            if match:
                sample_count += 1
                weights[match[3], match[4]] += int(match[1])
        if sample_count < 500 or not weights:
            raise ValueError(f"Insufficient physical samples: {mode}: {sample_count}")
        total_period = sum(weights.values())
        paired = json.loads((root / f"{mode}.paired.json").read_text())
        if paired["schema"] != "vort.decode-compare.v1" or paired["lifecycle_match"] != f"matched-{mode}":
            raise ValueError("Unmatched paired report")
        if not all(paired["validation"].get(key) is True for key in (
            "every_iteration_count", "full_output_per_batch", "guards_per_batch", "input_unchanged_per_batch",
        )) or paired["validation"]["prepared_priming"] != (mode == "prepared"):
            raise ValueError("Paired decode validation failed")
        output["rows"][mode] = {
            "sample_count": sample_count, "total_period": total_period,
            "provenance": paired["provenance"],
            "symbols": [{"symbol": symbol, "dso": dso, "period": period,
                         "self_percent": 100 * period / total_period}
                        for (symbol, dso), period in weights.most_common()],
        }
    (root / "hotspots.json").write_text(json.dumps(output, indent=2) + "\n")
    print("zstd_shape_hotspots=ok lifecycles=2 performance_acceptance=false")


if __name__ == "__main__":
    main()
