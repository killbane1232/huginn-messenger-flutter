#!/usr/bin/env python3
"""Profile the release render_probe example on macOS, with no user profile."""
import argparse
import csv
import itertools
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import threading
import time


def summarize(samples):
    for phase, group in itertools.groupby(samples, key=lambda row: row[1]):
        data = list(group)
        if len(data) < 2:
            continue
        start, end = data[0], data[-1]
        elapsed = end[0] - start[0]
        cpu = (end[2] - start[2]) * 100 / elapsed
        footprint = [row[4] / 2**20 for row in data]
        print(f"{phase:10} {elapsed:5.1f}s CPU {cpu:6.3f}% "
              f"footprint mean/last {sum(footprint)/len(data):.1f}/{footprint[-1]:.1f} MiB")


def measure(binary, backend, batches, output):
    read = runpy.run_path(str(Path(__file__).with_name("macos-load.py")))["counters"]()
    env = dict(os.environ, SLINT_BACKEND=backend)
    env.pop("SLINT_DEBUG_PERFORMANCE", None)
    phase = "startup"
    samples = []
    failed = False
    with subprocess.Popen([binary, str(batches)], stdout=subprocess.PIPE,
                          text=True, env=env) as proc:
        def watch():
            while proc.poll() is None:
                try:
                    row = read(proc.pid)
                except (OSError, RuntimeError):
                    break
                samples.append((time.time(), phase, row[2], row[4], row[5], row[6]))
                time.sleep(0.2)

        thread = threading.Thread(target=watch)
        thread.start()
        for line in proc.stdout:
            print(line.strip(), flush=True)
            fields = line.split()
            if len(fields) != 3 or fields[0] != str(proc.pid):
                continue
            phase = fields[2]
            if phase == "warm" or phase.startswith("rest-"):
                time.sleep(1)
                report = subprocess.run(["leaks", "--noContent", "--nostacks", str(proc.pid)],
                                        text=True, capture_output=True)
                (output / f"{phase}.leaks").write_text(report.stdout + report.stderr)
                for entry in report.stdout.splitlines():
                    if "nodes malloced" in entry or "total leaked bytes" in entry:
                        print(entry, flush=True)
                failed |= report.returncode != 0 or "0 leaks for 0 total leaked bytes" not in report.stdout
        thread.join()
        if proc.wait() or phase != "done" or not samples:
            raise SystemExit("Incomplete probe. Check the process and permissions.")
    with (output / "samples.csv").open("w", newline="") as out:
        writer = csv.writer(out)
        writer.writerow("epoch phase cpu_s interrupt_wakeups footprint rss".split())
        writer.writerows(samples)
    summarize(samples)
    if failed:
        raise SystemExit(f"Check leaks reports in {output}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("backend", choices=["winit-software", "winit-skia-wgpu"])
    parser.add_argument("--batches", type=int, default=3, help="50 cycles each")
    args = parser.parse_args()
    if args.batches < 0:
        parser.error("Number of batches must be non-negative")
    target = Path(os.environ.get("CARGO_TARGET_DIR", "target"))
    dest = Path(tempfile.mkdtemp(prefix=f"probe-{args.backend}-", dir=target))
    print(dest, flush=True)
    measure(target / "release/examples/render_probe", args.backend, args.batches, dest)
