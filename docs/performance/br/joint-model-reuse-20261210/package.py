#!/usr/bin/env python3
"""Archive completed retained-model campaigns; never run builds or measurements."""
import argparse
import datetime as dt
import hashlib
import json
import lzma
from pathlib import Path
import runpy
import subprocess
import sys

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[3]
PRIOR = HERE.parent / "prepared-joint-literal-20261210"
RUN = runpy.run_path(str(PRIOR / "run.py"))
need, identify = RUN["require"], RUN["identify"]
ARCHIVES = ("campaigns.raw.json.xz", "resources.raw.json.xz", "sources.raw.json.xz")


def encoded(value):
    return json.dumps(value, separators=(",", ":"), ensure_ascii=False, allow_nan=False).encode()


def git(*args):
    return subprocess.check_output(["git", *args], cwd=REPO).decode().strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    root, output = args.root.resolve(strict=True), args.output.resolve()
    bundles = {name: {} for name in ARCHIVES}
    members = {}

    def add(archive, name, path=None, text=None):
        need(name not in members, "duplicate archived member " + name)
        if path is not None:
            text = Path(path).read_bytes().decode("utf8")
        data = text.encode("utf8")
        bundles[archive][name] = text
        members[name] = dict(archive=archive, sha256=hashlib.sha256(data).hexdigest(), bytes=len(data),
                             original_path=str(Path(path).resolve()) if path else None)
        return name

    initial = json.loads((root / "initial.json").read_text())
    baseline = identify(initial["baseline_binary"])
    need(baseline["sha256"] == initial["baseline_binary_sha256"], "baseline executable changed")
    prior_manifest = json.loads((PRIOR / "manifest.json").read_text())
    prior_raw_path = PRIOR / "samples.raw.json.xz"
    prior_raw = json.loads(lzma.decompress(prior_raw_path.read_bytes()))
    prior_campaign = prior_raw["campaigns"]["full-ab-v2"]
    need(prior_campaign["binaries"]["candidate"] == baseline, "prior baseline executable binding")
    changed = git("diff", "--name-only", prior_manifest["candidate_revision"], initial["base"]).splitlines()
    need(changed and all(name.startswith("docs/") for name in changed), "baseline interval must be docs-only")
    add(ARCHIVES[2], "baseline/initial.json", root / "initial.json")
    add(ARCHIVES[2], "baseline/prior-manifest.json", PRIOR / "manifest.json")
    add(ARCHIVES[2], "baseline/prior-campaign.json", text=encoded(prior_campaign).decode())
    benchmark = "tools/br/planned_encode_bench.zig"
    benchmark_identity = identify(REPO / benchmark)
    base_bytes = subprocess.check_output(["git", "show", initial["base"] + ":" + benchmark], cwd=REPO)
    need(hashlib.sha256(base_bytes).hexdigest() == benchmark_identity["sha256"], "benchmark source changed")
    add(ARCHIVES[2], "benchmark/source.zig", REPO / benchmark)
    binding = dict(base_revision=git("rev-parse", initial["base"]),
                   prior_candidate_revision=prior_manifest["candidate_revision"], docs_only_paths=changed,
                   prior_samples=identify(prior_raw_path), benchmark_source=benchmark_identity)
    add(ARCHIVES[2], "baseline/binding.json", text=encoded(binding).decode())
    binaries = {"baseline": baseline}
    for variant in ("variant-a", "variant-b"):
        directory = root / variant
        binaries[variant] = identify(directory / "bench")
        for name in ("source.json", "source.patch"):
            add(ARCHIVES[2], f"{variant}/{name}", directory / name)
        if (directory / "sections.json").exists():
            add(ARCHIVES[2], f"{variant}/sections.json", directory / "sections.json")
    frozen = json.loads((root / "variant-b/source.json").read_text())
    implementation_revision = git("log", "-1", "--format=%H", "--", *frozen["files"])
    for name, sha in frozen["files"].items():
        blob = subprocess.run(["git", "show", implementation_revision + ":" + name], cwd=REPO, capture_output=True)
        if blob.returncode or hashlib.sha256(blob.stdout).hexdigest() != sha:
            implementation_revision = None
            break
    implementation = dict(revision=implementation_revision, source_manifest_sha256=members["variant-b/source.json"]["sha256"],
                          method="Recorded source files matched git blobs" if implementation_revision else "Frozen uncommitted source identity only")
    add(ARCHIVES[2], "variant-b/implementation-binding.json", text=encoded(implementation).decode())
    memory_paths = {"baseline": Path(baseline["path"]).parent / "candidate-q11-memory.json",
                    **{variant: root / variant / "memory.json" for variant in ("variant-a", "variant-b")}}
    for role, path in memory_paths.items():
        add(ARCHIVES[1], f"{role}/memory.json", path)
    producers_path = root / "resource-producers.json"
    producers = json.loads(producers_path.read_text())
    add(ARCHIVES[2], "resources/producers.json", producers_path)
    probe = producers["producer"]["baseline"]["probe_source"]
    add(ARCHIVES[2], "resources/probe.zig", probe["path"])
    for producer in producers["producer"].values():
        for field in ("binary", "data", "probe_source", "source_binding"):
            if field in producer:
                item = producer[field]
                need(RUN["digest"](item["path"]) == item["sha256"], "resource producer association " + field)
    host_path = root / "host-measurement.json"
    host = json.loads(host_path.read_text()) if host_path.exists() else None
    if host is not None:
        add(ARCHIVES[2], "host-measurement.json", host_path)

    campaigns, incomplete = {}, []
    found = [("variant-a", p) for p in root.glob("pilot-*/manifest.json")]
    for variant in ("variant-a", "variant-b"):
        found.extend((variant, p) for p in (root / variant).glob("*/manifest.json"))
    for variant, path in sorted(found, key=lambda item: (item[0], str(item[1]))):
        campaign = json.loads(path.read_text())
        label = f"{variant}/{path.parent.name}"
        need(label not in campaigns, "duplicate campaign " + label)
        if campaign["status"] != "complete_informational_only":
            incomplete.append(dict(label=label, path=str(path), status=campaign["status"]))
            continue
        entry = dict(variant=variant, original_directory=str(path.parent), argv=campaign["argv"],
                     manifest=add(ARCHIVES[0], label + "/manifest.json", path),
                     summary=add(ARCHIVES[0], label + "/summary.json", path.parent / "summary.json"), samples=[])
        for sample in sorted((path.parent / "raw").glob("*.json")):
            entry["samples"].append(add(ARCHIVES[0], label + "/raw/" + sample.name, sample))
        campaigns[label] = entry
    need(campaigns and any(c["variant"] == "variant-b" for c in campaigns.values()), "no completed variant B campaign")
    tooling = {str(path.relative_to(REPO)): identify(path) for path in
               (HERE / "package.py", HERE / "verify.py", PRIOR / "run.py", PRIOR / "verify.py")}
    manifest = dict(schema="vort.br.joint_model_reuse.package.v1", created=dt.datetime.now(dt.timezone.utc).isoformat(),
                    root=str(root), argv=sys.argv, cwd=str(Path.cwd()), acceptance="informational_only",
                    exclusions=[], binaries=binaries, base_revision=binding["base_revision"], build_flags=initial["build_flags"],
                    candidate_implementation_revision=implementation_revision,
                    campaigns=campaigns, incomplete_campaigns=incomplete, members=members, tooling=tooling,
                    resource_binding=producers["association"], host_measurement=host,
                    archives=list(ARCHIVES), files={})
    verifier = runpy.run_path(str(HERE / "verify.py"))
    summary, resources = verifier["replay"](manifest, bundles, check_current=True)
    manifest["scope"] = summary["scope"]
    manifest["counts"] = summary["counts"]
    manifest["formal_confirmation"] = {k: summary["formal_confirmation"][k] for k in ("scope", "campaign_ids", "available", "exclusions")}
    output.mkdir(parents=True, exist_ok=True)
    generated = {name: lzma.compress(encoded(files), preset=6) for name, files in bundles.items()}
    generated.update({"summary.json": json.dumps(summary, indent=2, allow_nan=False).encode() + b"\n",
                      "resources.json": json.dumps(resources, indent=2, allow_nan=False).encode() + b"\n"})
    for name, data in generated.items():
        manifest["files"][name] = dict(sha256=hashlib.sha256(data).hexdigest(), bytes=len(data))
    generated["manifest.json"] = json.dumps(manifest, indent=2, allow_nan=False).encode() + b"\n"
    for name, data in generated.items():
        temporary = output / (name + ".tmp")
        temporary.write_bytes(data)
        temporary.replace(output / name)
    print(json.dumps(dict(output=str(output), scope=manifest["scope"], counts=manifest["counts"],
                          bytes=sum(len(data) for data in generated.values())), sort_keys=True))


if __name__ == "__main__":
    main()
