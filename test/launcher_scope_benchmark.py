#!/usr/bin/env python3
"""Compare linear startswith checks with the current JVide path index.

    python3 test/launcher_scope_benchmark.py
    python3 test/launcher_scope_benchmark.py --paths 50000 --queries 10000
    python3 test/launcher_scope_benchmark.py --overlap --rounds 5

Each round checks every decision on the same shuffled inclusion list and
candidate names. The JSON reports median wall times in milliseconds for
construction, matching and their sum. No Git checkout, files on disk or
external search process are needed for the synthetic data.
"""

import argparse
import json
import random
import runpy
from pathlib import Path
from statistics import median
from time import perf_counter_ns


LAUNCHER = runpy.run_path(str(Path(__file__).resolve().parents[1] / "utils/jvide"))
SEED = 732


def linear(paths):
    key, location = LAUNCHER["rg_path_key"], LAUNCHER["location"]
    prefixes = tuple(key(location(p, literal=True)[0]) for p in paths)
    return lambda name: key(name).startswith(prefixes), len(prefixes)


def indexed(paths):
    args = argparse.Namespace(include_path=paths, exclude_path=[], glob=[], exclude_glob=[], change_mode=None)
    scope = LAUNCHER["FileScope"](args)
    return scope.accepts, len(scope.included)


def measure(build, paths, names):
    start = perf_counter_ns()
    accepts, size = build(paths)
    ready = perf_counter_ns()
    results = [accepts(name) for name in names]
    end = perf_counter_ns()
    return results, size, (ready - start, end - ready, end - start)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--paths", type=int, default=5000, help="number of input paths (default 5000)")
    parser.add_argument("--queries", type=int, default=10000, help="candidate names per round (default 10000)")
    parser.add_argument("--rounds", type=int, default=3, help="rounds per implementation (default 3)")
    parser.add_argument("--overlap", action="store_true", help="include a parent covering every other path")
    args = parser.parse_args()
    if not 1 <= args.paths <= 50000 or args.queries < 1 or args.rounds < 1:
        parser.error("Use 1 to 50000 paths and positive query and round counts")

    rng = random.Random(SEED)
    paths = [f"src/module-{i:05d}" for i in range(args.paths)]
    if args.overlap:
        paths[0] = "src"
    rng.shuffle(paths)
    names = [f"src/module-{rng.randrange(2 * args.paths):05d}/main.py" for _ in range(args.queries)]
    if args.overlap:
        # A parent must not match a sibling whose name starts the same way.
        names[1::2] = [name.replace("src/", "src0/") for name in names[1::2]]

    samples = {"linear": [], "indexed": []}
    sizes = {}
    reference = None
    for i in range(args.rounds):
        for build in ((indexed, linear) if i % 2 else (linear, indexed)):
            results, sizes[build.__name__], times = measure(build, paths, names)
            if reference is None:
                reference = results
            elif results != reference:
                j = next(j for j, hit in enumerate(results) if hit != reference[j])
                raise ValueError(f"Different decisions for {names[j]!r} in round {i + 1}")
            samples[build.__name__].append(times)
    labels = ("build", "match", "total")
    timings = {name: {label: round(median(values) / 1_000_000, 3)
                      for label, values in zip(labels, zip(*rows))}
               for name, rows in samples.items()}
    print(json.dumps(dict(vars(args), seed=SEED, prefixes=sizes, hits=sum(reference), median_ms=timings)))


if __name__ == "__main__":
    main()
