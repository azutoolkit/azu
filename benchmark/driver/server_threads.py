#!/usr/bin/env python3
"""Requests per second of one or more builds with 1, 2 and 4 server threads.

Usage: python3 benchmark/driver/server_threads.py [options] BINARY[:HANDLERS] ...
HANDLERS is default, nologger or none (see benchmark/micro/server_threads.cr). Needs h2load (nghttp2) in PATH.

Every combination runs once per round, in an order drawn anew each round, each time in a new process, so that a machine
that gets slower or faster meanwhile changes all of them alike. Prints the median and the range of all rounds.
"""

import argparse
import os
import random
import re
import socket
import statistics
import subprocess
import sys
import time


def options():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("cases", nargs="+", metavar="BINARY[:HANDLERS]")
    parser.add_argument("--threads", default="1,2,4",
                        help="values of SERVER_THREADS; 4x1 is four processes of one thread on one port (default: 1,2,4)")
    parser.add_argument("--load", default="1,10",
                        help="requests at once on each HTTP/2 connection; h1 is HTTP/1.1, one at once (default: 1,10)")
    parser.add_argument("--connections", type=int, default=48)
    parser.add_argument("--rounds", type=int, default=7)
    parser.add_argument("--seconds", type=int, default=2, help="measured, after one second to warm up (default: 2)")
    parser.add_argument("--port", type=int, default=5100)
    parser.add_argument("--log", default=os.devnull, help="where the servers write their log (default: nowhere)")
    return parser.parse_args()


def wait_for(port):
    for _ in range(200):
        try:
            socket.create_connection(("127.0.0.1", port), 1).close()
            return
        except OSError:
            time.sleep(0.05)
    raise SystemExit(f"nothing listens on port {port}")


def measure(case, servers, load, port, args):
    binary, _, handlers = case.partition(":")
    processes, _, threads = servers.rpartition("x")
    processes = int(processes or 1)
    env = dict(os.environ, CRYSTAL_ENV="production", HANDLERS=handlers or "default", PORT=str(port),
               PORT_REUSE="true" if processes > 1 else "false", SERVER_THREADS=threads)
    with open(args.log, "w") as log:
        running = [subprocess.Popen([os.path.abspath(binary)], env=env, stdout=log, stderr=log)
                   for _ in range(processes)]
    try:
        wait_for(port)
        time.sleep(0.2 if processes > 1 else 0)
        if any(server.poll() is not None for server in running):
            raise SystemExit(f"{case} has ended: is port {port} taken?")
        command = ["h2load", "-t2", f"-c{args.connections}", f"-D{args.seconds}", "--warm-up-time=1"]
        command += ["--h1"] if load == "h1" else [f"-m{load}"]
        output = subprocess.run(command + [f"http://127.0.0.1:{port}/users/42"], capture_output=True, text=True,
                                check=True).stdout
        counts = re.search(r"(\d+) succeeded, (\d+) failed, (\d+) errored, (\d+) timeout", output)
        if not counts or counts[1] == "0" or any(int(counts[index]) for index in (2, 3, 4)):
            raise SystemExit(f"{case}, {servers}: requests failed\n{output}")
        return float(re.search(r"([\d.]+) req/s", output)[1]) / 1000
    finally:
        for server in running:
            server.terminate()
        for server in running:
            server.wait(15)


def main():
    args = options()
    counts, loads = args.threads.split(","), args.load.split(",")
    cells = {(case, count, load): [] for load in loads for case in args.cases for count in counts}
    port = args.port
    for number in range(args.rounds):
        for cell in random.sample(list(cells), len(cells)):
            port += 1
            cells[cell].append(measure(*cell, port, args))
        print(f"round {number + 1} of {args.rounds}", file=sys.stderr)

    names = {case: os.path.basename(case) for case in args.cases}
    width = max(map(len, names.values())) + 2
    for load in loads:
        what = "HTTP/1.1" if load == "h1" else f"HTTP/2, {load} at once on each connection"
        print(f"\n1000 requests/s, {args.connections} connections, {what}: median [range]")
        print(" " * width + "".join(f"{count + ' threads':>22}" for count in counts))
        for case, name in names.items():
            rates = [cells[case, count, load] for count in counts]
            print(name.ljust(width) + "".join(
                f"{f'{statistics.median(v):.1f} [{min(v):.1f}-{max(v):.1f}]':>22}" for v in rates))


if __name__ == "__main__":
    main()
