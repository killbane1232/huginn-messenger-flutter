#!/usr/bin/env python3
"""Sample process counters on macOS, excluding children. One busy core is 100%.

python3 macos-load.py --seconds 60 --csv idle.csv Flutter=1234 Rust=2345
python3 macos-load.py --summary idle.csv --start 10 --end 50

Times in the CSV are cumulative seconds, memory and disk counters are bytes.
Wakeups are kernel counters, not a measure of electrical energy.
"""

import argparse
import csv
import ctypes as C
import datetime
import os
import statistics
import time


class Usage(C.Structure):
    """Darwin sys/resource.h, rusage_info_v4."""

    _fields_ = [
        ("uuid", C.c_ubyte * 16),
        ("user", C.c_uint64),
        ("system", C.c_uint64),
        ("idle", C.c_uint64),
        ("interrupt", C.c_uint64),
        ("pageins", C.c_uint64),
        ("wired", C.c_uint64),
        ("rss", C.c_uint64),
        ("footprint", C.c_uint64),
        ("start", C.c_uint64),
        ("exit", C.c_uint64),
        ("children", C.c_uint64 * 6),
        ("read", C.c_uint64),
        ("written", C.c_uint64),
        ("remaining_v4", C.c_uint64 * 17),
    ]


def counters():
    lib = C.CDLL("/usr/lib/libproc.dylib", use_errno=True)
    lib.proc_pid_rusage.argtypes = [C.c_int, C.c_int, C.POINTER(Usage)]
    base = (C.c_uint32 * 2)()
    if C.CDLL(None).mach_timebase_info(C.byref(base)) != 0:
        raise RuntimeError("Unable to query Mach timebase")
    scale = base[0] / base[1] / 1e9
    starts = {}

    def read(pid):
        u = Usage()
        if lib.proc_pid_rusage(pid, 4, C.byref(u)) != 0:
            err = C.get_errno()
            raise OSError(err, f"PID {pid}: {os.strerror(err)}")
        if u.exit or starts.setdefault(pid, u.start) != u.start:
            raise RuntimeError(f"PID {pid} exited or changed")
        return (u.user * scale, u.system * scale, (u.user + u.system) * scale,
                u.idle, u.interrupt, u.footprint, u.rss, u.read, u.written)

    return read


def sample(targets, path, seconds, interval):
    read = counters()
    for pid in targets.values():
        read(pid)
    with open(path, "x", newline="") as out:
        writer = csv.writer(out)
        writer.writerow("utc elapsed_s name pid user_s system_s cpu_s pkg_idle_wakeups "
                        "interrupt_wakeups footprint_bytes rss_bytes read_bytes written_bytes".split())
        start = time.monotonic()
        index = 0
        while True:
            deadline = min(index * interval, seconds)
            time.sleep(max(0, start + deadline - time.monotonic()))
            elapsed = time.monotonic() - start
            stamp = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="milliseconds")
            for name, pid in targets.items():
                writer.writerow((stamp, elapsed, name, pid, *read(pid)))
            out.flush()
            if elapsed >= seconds:
                break
            index = max(index + 1, int(elapsed / interval) + 1)


def summarize(path, start, end):
    groups = {}
    with open(path, newline="") as src:
        for record in csv.DictReader(src):
            key = (record.pop("name"), record.pop("pid"))
            record.pop("utc")
            groups.setdefault(key, []).append({k: float(v) for k, v in record.items()})
    for (name, pid), rows in groups.items():
        def nearest(t):
            return min(range(len(rows)), key=lambda i: abs(rows[i]["elapsed_s"] - t))

        left = nearest(start)
        right = nearest(end) if end is not None else len(rows) - 1
        if left >= right:
            raise ValueError("Selected window needs at least two samples")
        rows = rows[left:right + 1]

        def delta(k):
            return rows[-1][k] - rows[0][k]

        def memory(k):
            values = [r[k] / 1048576 for r in rows]
            return f"{statistics.mean(values):.1f}/{max(values):.1f}"

        dt = delta("elapsed_s")
        peak = max(100 * (b["cpu_s"] - a["cpu_s"]) / (b["elapsed_s"] - a["elapsed_s"])
                   for a, b in zip(rows, rows[1:]))
        print(f"{name} PID {pid} | {rows[0]['elapsed_s']:.3f}–{rows[-1]['elapsed_s']:.3f}s | "
              f"CPU {delta('cpu_s'):.4f}s, mean {100 * delta('cpu_s') / dt:.3f}%, "
              f"interval peak {peak:.3f}% | mean/max MiB footprint {memory('footprint_bytes')}, "
              f"RSS {memory('rss_bytes')} | wakeups/s interrupt {delta('interrupt_wakeups') / dt:.2f}, "
              f"package idle {delta('pkg_idle_wakeups') / dt:.2f} | disk read/written bytes "
              f"{delta('read_bytes'):.0f}/{delta('written_bytes'):.0f}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--csv", help="New CSV for live sampling")
    mode.add_argument("--summary", help="Existing CSV to summarize")
    parser.add_argument("--seconds", type=float, default=60)
    parser.add_argument("--interval", type=float, default=1)
    parser.add_argument("--start", type=float, default=0, help="Summary start, nearest sample in seconds")
    parser.add_argument("--end", type=float, help="Summary end, nearest sample in seconds")
    parser.add_argument("targets", nargs="*", metavar="NAME=PID")
    args = parser.parse_args()
    if args.csv:
        if not args.targets or args.interval <= 0 or args.seconds <= 0:
            parser.error("Provide NAME=PID targets and positive intervals")
        targets = {}
        for target in args.targets:
            name, _, pid = target.partition("=")
            if not name or name in targets or not pid.isdecimal() or int(pid) <= 0:
                parser.error(f"Invalid target {target}")
            targets[name] = int(pid)
        sample(targets, args.csv, args.seconds, args.interval)
    summarize(args.summary or args.csv, args.start, args.end)


if __name__ == "__main__":
    main()
