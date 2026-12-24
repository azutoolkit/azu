#!/usr/bin/env python3
"""Measures the HTTP/2 servers in bin/ with h2load. See README.md.

    run.py [--set servers,frameworks,one-core,two-cores,two-processes] [--runs 5] [--cases small-20,upload] [--out results/x.json]
    run.py --report results/x.json      # the same result as Markdown, on stdout

The servers of a set take turns, each run on a fresh process. A server runs on CPU 0 (CPUs 0 and 1 for two-cores
and two-processes), h2load on CPUs 2 and 3. The main figure is the CPU time the server used for a request or a megabyte: h2load is close to
its own limit against the fastest servers, which makes requests per second flatter than they should be.
"""
import argparse, datetime, glob, json, os, platform, re, resource, socket, statistics, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
BIN, TMP = os.path.join(HERE, "bin"), os.path.join(HERE, "tmp")
WINDOWS = "-w 24 -W 24"  # 16 MB flow-control windows
UPLOAD = 10_000_000

# name: label, scheme, h2load options, path, units of one run, unit
CASES = {
    "small-1": ("Small responses, one at a time", "http", "-n 80000 -c {c} -t 2 -m 1", "/", 80_000, "request"),
    "small-20": ("Small responses, 20 at a time", "http", "-n 400000 -c {c} -t 2 -m 20", "/", 400_000, "request"),
    "small-100": ("Small responses, 100 at a time", "http", "-n 500000 -c {c} -t 2 -m 100", "/", 500_000, "request"),
    "headers-30": ("30 response headers, 20 at a time", "http", "-n 150000 -c {c} -t 2 -m 20", "/headers", 150_000, "request"),
    "body-100k": ("100 KB responses", "http", f"-n 10000 -c 4 -t 2 -m 5 {WINDOWS}", "/bytes?n=100000", 1000, "MB"),
    "download": ("Downloads of 200 MB", "http", f"-n 10 -c 1 {WINDOWS}", "/bytes?n=200000000", 2000, "MB"),
    "upload": ("Uploads of 10 MB", "http", f"-n 60 -c 1 -m 1 -d {TMP}/upload", "/upload", 600, "MB"),
    "small-1-tls": ("Small responses, one at a time, TLS", "https", "-n 60000 -c {c} -t 2 -m 1", "/", 60_000, "request"),
    "small-20-tls": ("Small responses, 20 at a time, TLS", "https", "-n 320000 -c {c} -t 2 -m 20", "/", 320_000, "request"),
    "download-tls": ("Downloads of 200 MB, TLS", "https", f"-n 5 -c 1 {WINDOWS}", "/bytes?n=200000000", 1000, "MB"),
    "upload-tls": ("Uploads of 10 MB, TLS", "https", f"-n 40 -c 1 -m 1 -d {TMP}/upload", "/upload", 400, "MB"),
}

# name: label, program, environment, environment with two threads
SERVERS = {
    "http2": ("http2 shard", "http2", {}, {"CRYSTAL_WORKERS": "2"}),
    "azu": ("Azu, default handlers", "azu", {"AZU_STACK": "default"}, {"SERVER_THREADS": "2"}),
    "azu-min": ("Azu, minimal", "azu", {"AZU_STACK": "min"}, {"SERVER_THREADS": "2"}),
    "azu-log": ("Azu, default handlers and request logger", "azu", {"AZU_STACK": "log"}, {"SERVER_THREADS": "2"}),
    "axum": ("Axum", "axum", {}, {"WORKERS": "2"}),
    "actix": ("Actix Web", "actix", {}, {"WORKERS": "2"}),
    "hyper": ("hyper", "hyper", {}, {"WORKERS": "2"}),
    "go": ("Go net/http", "go", {}, {"GOMAXPROCS": "2"}),
    "h2o": ("h2o", "h2o", {}, {"WORKERS": "2"}),
}

FRAMEWORKS = ["http2", "azu", "azu-min", "axum", "actix"]
# name: label, servers, cases, connections, threads
SETS = {
    "servers": ("HTTP/2 servers, one core", ["http2", "h2o", "hyper", "go"], list(CASES), 10, 1),
    "frameworks": ("Web frameworks, one core", FRAMEWORKS + ["azu-log"], list(CASES), 10, 1),
    "one-core": ("Web frameworks, 40 connections, one core", FRAMEWORKS, ["small-20", "headers-30"], 40, 1),
    "two-cores": ("Web frameworks, 40 connections, two threads on two cores", FRAMEWORKS, ["small-20", "headers-30"], 40, 2),
    "two-processes": ("Azu, 40 connections, two processes on one port, a core each", ["azu", "azu-min"], ["small-20", "headers-30"], 40, 1),
}


def cpu_seconds(pid):
    """CPU time of all threads of a process, from the scheduler's own nanosecond counters."""
    total = 0
    for path in glob.glob(f"/proc/{pid}/task/*/schedstat"):
        try:
            with open(path) as file:
                total += int(file.read().split()[0])
        except OSError:
            pass
    return total / 1e9


def start(server, scheme, threads, processes):
    """Starts the server's processes; answers them and the port they listen on."""
    _, program, env, threaded = SERVERS[server]
    env = {**os.environ, **env, **(threaded if threads == 2 else {})}
    if program == "go":
        env["GOMAXPROCS"] = str(threads)
    if processes > 1:
        with socket.socket() as free:
            free.bind(("127.0.0.1", 0))
            env["PORT"] = str(free.getsockname()[1])
    command = [os.path.join(BIN, program)]
    if scheme == "https":
        command += [f"{TMP}/cert.pem", f"{TMP}/key.pem"]
    started = []
    for number in range(processes):
        cpus = "0-1" if threads == 2 else str(number)
        started.append(subprocess.Popen(["taskset", "-c", cpus, *command], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env))
    ports = [process.stdout.readline().strip() for process in started]
    if not all(ports):
        stop(started)
        raise SystemExit(f"{server} stopped before it printed its port")
    return started, int(ports[0])


def stop(processes):
    for process in processes:
        process.terminate()
    for process in processes:
        process.wait()


def load(options, url):
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    out = subprocess.run(["taskset", "-c", "2,3", "h2load", *options.split(), url], capture_output=True, text=True, timeout=60).stdout
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    if " 0 failed, 0 errored, 0 timeout" not in out:
        raise SystemExit(f"h2load failed: {options} {url}\n{out}")
    number, unit = re.search(r"finished in ([\d.]+)(us|ms|s),", out).groups()
    cpu = after.ru_utime + after.ru_stime - before.ru_utime - before.ru_stime
    return float(number) * {"us": 1e-6, "ms": 1e-3, "s": 1}[unit], cpu


def measure(server, case, connections, threads, processes):
    _, scheme, options, path, units, _ = CASES[case]
    options = options.format(c=connections)
    started, port = start(server, scheme, threads, processes)
    url = f"{scheme}://127.0.0.1:{port}{path}"
    try:
        least = 1 if "-c 1 " in options else connections
        load(re.sub(r"-n (\d+)", lambda n: f"-n {max(int(n[1]) // 10, least)}", options), url)  # warm up
        before = sum(cpu_seconds(process.pid) for process in started)
        seconds, load_cpu = load(options, url)
        cpu = sum(cpu_seconds(process.pid) for process in started) - before
        return {"rate": units / seconds, "cpu_us": cpu * 1e6 / units, "busy": cpu / seconds, "load": load_cpu / seconds}
    finally:
        stop(started)


def summary(runs):
    cpu = [run["cpu_us"] for run in runs]
    median = statistics.median(cpu)
    return {
        "cpu_us": median,
        "spread": (max(cpu) - min(cpu)) / median * 50,
        "rate": statistics.median(run["rate"] for run in runs),
        "load": statistics.median(run["load"] for run in runs),
    }


def command_output(*command):
    try:
        return subprocess.run(command, capture_output=True, text=True).stdout.strip().split("\n")[0]
    except OSError:
        return "unknown"


def environment():
    with open("/proc/cpuinfo") as file:
        cpu = next((line.split(":", 1)[1].strip() for line in file if line.startswith("model name")), "unknown")
    return {
        "date": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
        "kernel": f"{platform.system()} {platform.release()}",
        "cpu": cpu,
        "cpus": os.cpu_count(),
        "h2load": command_output("h2load", "--version"),
        "git": command_output("git", "-C", HERE, "rev-parse", "--short", "HEAD"),
    }


def report(result):
    lines = ["# HTTP/2 benchmark results", "", "Same-session numbers from one machine. Read them as relative to each other and never compare them across machines, sessions or sets; see benchmark/http2/README.md.", "", "## Environment", ""]
    for key, value in result["environment"].items():
        if isinstance(value, dict):
            value = ", ".join(f"{name} {version}" for name, version in value.items())
        lines.append(f"- {key}: {value}")
    lines += ["", "In each cell: the work the server does in a second of CPU time, as a percentage of the http2 shard's in the same row; the CPU time in µs for a request or a MB, with half the distance between the best and the worst run; and the requests or MB per second. * h2load was near its own limit, so the requests per second say little."]
    for data in result["sets"]:
        measured = {entry["server"] for case in data["cases"] for entry in case["results"]}
        servers = [server for server in SERVERS if server in measured]
        lines += ["", f"## {data['label']}", "", f"{data['threads']} server thread(s), {data.get('processes', 1)} process(es), {data['connections']} connections for small responses.", "", "| Load | " + " | ".join(SERVERS[server][0] for server in servers) + " |", "|---|" + "---:|" * len(servers)]
        for case in data["cases"]:
            label, _, options, _, _, unit = CASES[case["case"]]
            limit = 0.95 if "-t 2" not in options else 1.35
            found = {entry["server"]: summary(entry["runs"]) for entry in case["results"]}
            runs = {entry["server"]: len(entry["runs"]) for entry in case["results"]}
            cells = []
            for server in servers:
                if server not in found:
                    cells.append("")
                    continue
                own = found[server]
                rate = f"{own['rate']:,.0f} {'req/s' if unit == 'request' else 'MB/s'}{'*' if own['load'] > limit else ''}"
                percent = f"**{100 * found['http2']['cpu_us'] / own['cpu_us']:.0f}** " if "http2" in found else ""
                cells.append(f"{percent}({own['cpu_us']:.2f} µs ±{own['spread']:.0f} %, {rate})")
            lines.append(f"| {label} ({max(runs.values())} runs) | " + " | ".join(cells) + " |")
    if result.get("notes"):
        lines += ["", "## Notes", ""] + [f"- {note}" for note in result["notes"]]
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--set", default=",".join(SETS))
    parser.add_argument("--cases", help="only these cases")
    parser.add_argument("--runs", type=int, default=5)
    parser.add_argument("--out")
    parser.add_argument("--report", metavar="FILE")
    options = parser.parse_args()
    if options.report:
        with open(options.report) as file:
            sys.stdout.write(report(json.load(file)))
        return
    if (os.cpu_count() or 0) < 4:
        raise SystemExit("needs four CPUs: two for the servers, two for h2load")
    os.makedirs(TMP, exist_ok=True)
    if not os.path.exists(f"{TMP}/upload"):
        with open(f"{TMP}/upload", "wb") as file:
            file.write(b"x" * UPLOAD)
    if not os.path.exists(f"{TMP}/cert.pem"):
        subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes", "-days", "30", "-subj", "/CN=localhost", "-keyout", f"{TMP}/key.pem", "-out", f"{TMP}/cert.pem"], check=True, stderr=subprocess.DEVNULL)

    result = {"environment": environment(), "sets": []}
    for name in options.set.split(","):
        label, servers, cases, connections, threads = SETS[name]
        processes = 2 if name == "two-processes" else 1
        data = {"name": name, "label": label, "connections": connections, "threads": threads, "processes": processes, "cases": []}
        for case in [case for case in cases if not options.cases or case in options.cases.split(",")]:
            runs = {server: [] for server in servers}
            for turn in range(options.runs):
                for server in servers if turn % 2 == 0 else servers[::-1]:
                    runs[server].append(measure(server, case, connections, threads, processes))
            data["cases"].append({"case": case, "results": [{"server": server, "runs": runs[server]} for server in servers]})
            print(f"{name} {case}: " + ", ".join(f"{server} {summary(runs[server])['cpu_us']:.2f} us" for server in servers), file=sys.stderr, flush=True)
        if data["cases"]:
            result["sets"].append(data)
    out = options.out or os.path.join(HERE, "results", result["environment"]["date"].replace(":", "") + ".json")
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    with open(out, "w") as file:
        json.dump(result, file, indent=1)
        file.write("\n")
    print(out)


if __name__ == "__main__":
    main()
