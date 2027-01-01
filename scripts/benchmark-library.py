#!/usr/bin/env python3
"""Measure production library projections with a fresh in-memory store on macOS.

Run from a graphical login with the project's Xcode selected. The optimized Swift
driver uses an offscreen three-column SwiftUI Table. It never opens the app's
store. Each run starts a new process and checks order, row counts and scrolling.

Examples
    ./scripts/benchmark-library.py --revision be6ebc0 --runs 3
    ./scripts/benchmark-library.py --sizes 10000 50000 100000 --runs 3

The printed directory contains the compiled sources, environment.json, raw
samples.jsonl and summary.csv. requestMS ends at publication. Separate *-draw
rows time rendering, except for import, which includes drawing and scrolling.
scrollWaitMS measures dispatch-to-main latency. peakMiB is the process high
water mark including fixture generation. A run inserts 500 models in ten saved
batches, excluding file decoding and SwiftUI @Query refresh. The projection's
coalescing interval is zero so both versions receive the same batch boundaries.
"""

import argparse
import csv
import hashlib
import json
import math
from pathlib import Path
import platform
import statistics
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCES = [
    "Support/Localization", "Settings/AppSettings", "Views/Top/MainView",
    "Models/MediaItem", "Models/LibraryListSnapshot", "Models/LibraryListProjection",
    "Models/LibraryListSourceObservation", "Models/LibrarySearchFilter",
    "Models/PlaylistAddCandidateProjection", "Models/PlaylistAddCandidateFilter",
]


def read(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True).strip()


def instrument(name, text):
    # Fail on renamed or ambiguous sites rather than silently reporting zero work.
    def insert(marker, code, *, returns_expression=False):
        nonlocal text
        if text.count(marker) != 1:
            raise ValueError(f"{name}: expected one {marker!r} for instrumentation")
        before, after = text.split(marker)
        tail = "return " + after.lstrip() if returns_expression else "\n" + after
        text = before + marker + "\n" + code + tail

    if name == "AppSettings":
        # MainView's sort field refers to this column type. Other settings need the full app.
        text = "import SwiftUI\n" + text[text.index("enum MediaListColumn:"):text.index("enum AppearanceMode:")]
    if name == "MainView":
        insert("let comparison = compare(lhs, rhs)", "Probe.comparisons.wrappingAdd(1, ordering: .relaxed)")
    if name == "SmartPlaylist":
        insert("guard let smartRulesData else { return nil }",
               "Probe.ruleDecodes.wrappingAdd(1, ordering: .relaxed)")
    if name == "TrackAnalysisSummary":
        insert("var analysisSummary: TrackAnalysisSummary? {\n        get {",
               "Probe.summaryReads.wrappingAdd(1, ordering: .relaxed)")
    if name == "LibraryListSnapshot":
        insert("@MainActor init(item: MediaItem) {", "Probe.sample.capturedItems += 1")
    if name in ("LibraryListProjection", "PlaylistAddCandidateProjection"):
        if name == "LibraryListProjection":
            insert("private func captureSource() {", "Probe.sample.fullCaptures += 1")
            publish = "func publish(_ result: LibraryListResult) {"
        else:
            publish = "func publish(_ identifiers: [UUID]) {"
        insert(publish, """
            let publishStart = Probe.now
            defer {
                let duration = Probe.elapsed(publishStart)
                Probe.sample.publishMS += duration
                Probe.sample.maxSyncMS = max(Probe.sample.maxSyncMS, duration)
            }
        """)
        insert("Task.detached(priority: .userInitiated) {", """
            let workerStart = Probe.now
            defer { Probe.workerNS.wrappingAdd(Probe.now - workerStart, ordering: .relaxed) }
            """, returns_expression=True)
    return text


def build(directory, revision):
    sources = []
    # Keep prior revisions measurable with the current driver.
    smart = "SimpleMediaPlayer/Models/SmartPlaylist.swift"
    has_smart_lists = (bool(read("git", "ls-tree", "--name-only", revision, smart))
                       if revision else (ROOT / smart).exists())
    extra = ["Models/SmartPlaylist", "Models/TrackAnalysisSummary"] if has_smart_lists else []
    for stem in SOURCES + extra:
        relative = f"SimpleMediaPlayer/{stem}.swift"
        source = (read("git", "show", f"{revision}:{relative}") if revision
                  else (ROOT / relative).read_text())
        destination = directory / Path(relative).name
        destination.write_text(instrument(destination.stem, source))
        sources.append(destination)
    driver = directory / "LibraryBenchmark.swift"
    driver.write_bytes((ROOT / "scripts" / driver.name).read_bytes())
    sources.append(driver)
    binary = directory / "benchmark"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-O", "-whole-module-optimization",
                    "-module-cache-path", ROOT / ".build/LibraryBenchmarkModules",
                    *(["-D", "SMART_PLAYLISTS"] if has_smart_lists else []), *sources, "-o", binary], check=True)
    return binary, {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sources}


def summarize(rows, path):
    groups = {}
    for row in rows:
        group = groups.setdefault((row["size"], row["operation"]), {})
        for metric, value in row.items():
            if metric.endswith(("MS", "MiB")) or metric in (
                "comparisons", "capturedItems", "fullCaptures", "ruleDecodes", "summaryReads"
            ):
                group.setdefault(metric, []).extend(value if isinstance(value, list) else [value])
    with path.open("w") as output:
        writer = csv.writer(output)
        writer.writerow(["size", "operation", "metric", "samples", "median", "p95", "max"])
        for key, metrics in sorted(groups.items()):
            for metric, values in sorted(metrics.items()):
                if values:
                    p95 = sorted(values)[math.ceil(0.95 * len(values)) - 1]
                    writer.writerow([*key, metric, len(values), statistics.median(values), p95, max(values)])


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--revision", help="Git commit to measure (default: working tree)")
    parser.add_argument("--sizes", nargs="+", type=int, choices=[10000, 50000, 100000],
                        default=[10000, 50000, 100000])
    parser.add_argument("--runs", type=int, default=3)
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    (ROOT / ".build").mkdir(exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="library-", dir=ROOT / ".build"))
    print("Results:", directory, flush=True)
    revision = read("git", "rev-parse", "--verify", "--end-of-options", (args.revision or "HEAD") + "^{commit}")
    binary, hashes = build(directory, revision if args.revision else None)
    meta = dict(commit=revision, workingTree=not args.revision, sha256=hashes, runs=args.runs, sizes=args.sizes,
                platform="macOS hardware", architecture=platform.machine(), os=read("sw_vers"),
                model=read("sysctl", "-n", "hw.model"), cpu=read("sysctl", "-n", "machdep.cpu.brand_string"),
                xcode=read("xcodebuild", "-version"), swift=read("xcrun", "swiftc", "-version"),
                cache="fresh process and in-memory SwiftData store per run, seeded before first fetch, no artwork")
    (directory / "environment.json").write_text(json.dumps(meta, indent=2))
    rows = []
    with (directory / "samples.jsonl").open("w") as output:
        for size in args.sizes:
            for run in range(1, args.runs + 1):
                print(f"{size} tracks, run {run}/{args.runs}", flush=True)
                samples = read(binary, str(size)).splitlines()
                for sample in samples:
                    row = dict(json.loads(sample), size=size, run=run)
                    print(json.dumps(row), file=output, flush=True)
                    rows.append(row)
                summarize(rows, directory / "summary.csv")


if __name__ == "__main__":
    main()
