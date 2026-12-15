"""Recompute the per-block 56-bit census summary from its raw CSV."""
import csv
import json
from pathlib import Path
from tarfile import open as open_archive

ROOT = Path(__file__).resolve().parent
NUMERIC = ("total_sequences", "all_fse_blocks", "all_fse_sequences",
           "bounded_blocks", "bounded_sequences", "max_group_bits")
EXAMPLES = {("nci", "65536", 19), ("sao", "full", 3),
            ("mozilla", "full", 3), ("dickens", "1048576", 3)}


def main():
    with open_archive(ROOT / "raw.tar.xz", "r:xz") as archive:
        def read(name):
            with archive.extractfile(name) as artifact:
                return artifact.read()
        assert read("run.exit").strip() == b"0"
        manifest = json.loads(read("native-frozen.json"))
        argv = json.loads(read("command.json"))
        fixtures = {item["encoded_input_path"]: item for item in manifest["fixtures"]}
        wires = argv[argv.index("--") + 1:]
        rows = list(csv.DictReader(read("widths.csv").decode().splitlines()))
        assert len(rows) == len(fixtures) == 72 and [item["wire"] for item in rows] == wires == list(fixtures)
        values = [{key: int(item[key]) for key in NUMERIC} for item in rows]
        for row in values:
            assert 0 <= row["bounded_blocks"] <= row["all_fse_blocks"]
            assert 0 <= row["bounded_sequences"] <= row["all_fse_sequences"] <= row["total_sequences"]
        summary = {"wire_count": len(rows), "max_group_bits": max(row["max_group_bits"] for row in values)}
        summary.update({key: sum(row[key] for row in values) for key in NUMERIC[:-1]})
        examples = {}
        for path, values_in_row in zip(wires, values, strict=True):
            fixture = fixtures[path]
            name, size, level = fixture["name"], fixture["size"], fixture["level"]
            if (name, size, level) in EXAMPLES:
                examples[f"{name}-{size}-L{level}"] = values_in_row
        assert len(examples) == len(EXAMPLES)
        summary["examples"] = examples
        assert summary == json.loads((ROOT / "result.json").read_text())
        print(json.dumps(summary))


if __name__ == "__main__":
    main()
