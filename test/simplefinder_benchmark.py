#!/usr/bin/env python3
"""Measure warm SimpleFinder file queries with a temporary 50,000-file tree.

    python3 test/simplefinder_benchmark.py
    python3 test/simplefinder_benchmark.py --daemon PATH --baseline OTHER_PATH

Each value is the median wall time in milliseconds from writing one JSON
request to reading its reply. Excludes file creation, initial walk, decoding
and Vim rendering. With --baseline, alternate the two daemons each round
and compare every response except elapsed_ms. No timing thresholds apply.
"""

import argparse
import json
import os
import subprocess
import tempfile
from collections import defaultdict
from contextlib import ExitStack
from pathlib import Path
from statistics import median
from time import perf_counter_ns


DEFAULT_DAEMON = Path(__file__).resolve().parents[1] / "target/release/jvide-daemon"
ROUNDS = 41


def queries():
    # Each tuple carries the query, expected total and optional measured case.
    yield "", 50_000, None
    for i in range(ROUNDS):
        yield "qz", 5_000, None
        yield f"quartz-{i * 10:03d}", 100, "rewrite"
    for _ in range(ROUNDS):
        yield "quartz", 5_000, None
        yield "quartz-01", 100, None
        yield "quartz", 5_000, "backspace"
    yield "component", 45_000, None
    for _ in range(ROUNDS):
        yield "component", 45_000, "repeat_broad"
    for i in range(ROUNDS):
        yield f"pkg-{i:02d}/comp", 450, "fresh"


def measure(root, processes):
    samples = {name: defaultdict(list) for name in processes}
    order = list(processes)
    for number, (query, total, case) in enumerate(queries(), 1):
        request = dict(type="files", id=number, root=str(root), query=query,
                       max=30, threads=4, no_ignore=True)
        data = (json.dumps(request) + "\n").encode()
        reference = None
        if case:
            order.reverse()
        for name in order:
            daemon = processes[name]
            start = perf_counter_ns()
            daemon.stdin.write(data)
            daemon.stdin.flush()
            raw = daemon.stdout.readline()
            elapsed = (perf_counter_ns() - start) / 1_000_000
            if not raw:
                raise RuntimeError(f"{name} stopped during {query!r}")
            answer = json.loads(raw)
            if (answer.get("type") != "files_result" or answer["id"] != number
                    or not answer["done"] or answer["total"] != total
                    or not answer["capped"] or len(answer["items"]) != 30):
                raise ValueError(f"Unexpected {name} response for {query!r}: {answer}")
            del answer["elapsed_ms"]
            if reference is not None and answer != reference:
                raise ValueError(f"Different results for request {number}, {query!r}")
            reference = answer
            if case:
                samples[name][case].append(elapsed)
    return {name: {case: round(median(values), 4) for case, values in cases.items()}
            for name, cases in samples.items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--daemon", type=Path, default=DEFAULT_DAEMON,
                        help="executable to measure (default: target/release/jvide-daemon)")
    parser.add_argument("--baseline", type=Path, help="optional second executable to compare")
    paths = {name: path.resolve() for name, path in vars(parser.parse_args()).items() if path}
    for path in paths.values():
        if not path.is_file() or not os.access(path, os.X_OK):
            parser.error(f"Build or select an executable jvide-daemon: {path}")

    with tempfile.TemporaryDirectory() as tmp, ExitStack() as stack:
        root = Path(tmp).resolve()
        for i in range(100):
            package = root / f"pkg-{i:02d}"
            package.mkdir()
            for j in range(500):
                stem = "component" if j % 10 else "quartz"
                (package / f"{stem}-{j:03d}.rs").touch()
        processes = {}
        for name, path in paths.items():
            processes[name] = stack.enter_context(subprocess.Popen(
                [path, "simplefinder"], cwd=root, stdin=subprocess.PIPE, stdout=subprocess.PIPE))
        result = measure(root, processes)
    print(json.dumps(dict(rounds=ROUNDS, files=50_000, threads=4, max=30, median_ms=result)))


if __name__ == "__main__":
    main()
