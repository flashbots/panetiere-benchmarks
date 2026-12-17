"""Summarize the results of an A/B run of bench.sh.

Usage: summary.py <results folder>

Reads the commits from commits.txt, in order, and for each commit, setting and
role the medians that paper_bench measured in each round. It prints the median
over the rounds with their range, and the change against the first commit. It
also says whether the wire sizes are the same at every commit, and summarizes
setup.csv the same way, if there is one. A commit without results for a
setting is marked as missing, and without results for the first commit, there
is no change to show.

The CSV columns were renamed in Panetière (for example msg_bytes to
message_bytes and client_wall_med_ms to client_wall_median_ms); both names are
read, so commits from before and after the rename can be compared.
"""

import csv
import statistics
import sys
from pathlib import Path

ROLES = ("client", "server", "recipient")
SIZES = (
    "post_bytes",
    "opening_bytes",
    "commitment_bytes",
    "server_entry_bytes",
    "client_upload_bytes",
    "server_download_bytes",
    "recipient_download_bytes",
)
OLD_NAMES = {
    "msg_bytes": "message_bytes",
    "post_b": "post_bytes",
    "opening_b": "opening_bytes",
    "comm_b": "commitment_bytes",
    "server_entry_b": "server_entry_bytes",
    "client_upload_b": "client_upload_bytes",
    "server_download_b": "server_download_bytes",
    "recipient_download_b": "recipient_download_bytes",
} | {
    f"{role}_{kind}_med_ms": f"{role}_{kind}_median_ms"
    for role in ROLES
    for kind in ("wall", "cpu")
}


def rows(path):
    """The rows of a paper_bench CSV file, with the current column names."""
    with path.open() as file:
        lines = [line for line in file if not line.startswith("#")]
    for row in csv.DictReader(lines):
        yield {OLD_NAMES.get(name, name): value for name, value in row.items()}


def lines(label, values, commits):
    """One line per commit: the median of its values, their range, and the
    change against the first commit's median."""
    base = commits[0]
    for commit in commits:
        if commit not in values:
            yield f"{label}  {commit}  missing"
            continue
        median = statistics.median(values[commit])
        change = ""
        if commit != base and base in values:
            change = f"  {median / statistics.median(values[base]) - 1:+6.1%}"
        spread = f"({min(values[commit]):.2f}-{max(values[commit]):.2f})"
        yield f"{label}  {commit}  {median:9.2f} ms {spread}{change}"


def main():
    if len(sys.argv) != 2:
        sys.exit("Usage: summary.py <results folder>")
    folder = Path(sys.argv[1])
    commits = (folder / "commits.txt").read_text().split()
    base = commits[0]

    cells, wire = {}, {}
    for commit in commits:
        for path in sorted(folder.glob(f"{commit}-*.csv")):
            for row in rows(path):
                setting = (
                    row["encoding"],
                    int(row["rho"]),
                    int(row["capacity"]),
                    int(row["gamma"]),
                    int(row["message_bytes"]),
                )
                for role in ROLES:
                    for kind in ("wall", "cpu"):
                        values = cells.setdefault((setting, role, kind), {})
                        values.setdefault(commit, []).append(
                            float(row[f"{role}_{kind}_median_ms"])
                        )
                sizes = tuple(row[size] for size in SIZES)
                wire.setdefault(setting, set()).add(sizes)

    print(
        "paper_bench: median over the rounds of each run's median, range, "
        f"change against {base}"
    )
    for setting, role, kind in sorted(
        cells, key=lambda cell: (cell[0], ROLES.index(cell[1]), cell[2] == "cpu")
    ):
        encoding, rho, capacity, gamma, message_bytes = setting
        clients = str(rho) if capacity == rho else f"{rho}x{capacity}"
        label = (
            f"{encoding:5} {clients:>7} {gamma:3} {message_bytes:6}  {role:9} {kind:4}"
        )
        for text in lines(label, cells[(setting, role, kind)], commits):
            print(text)
    identical = all(len(sizes) == 1 for sizes in wire.values())
    print("wire sizes identical across commits:", identical)

    path = folder / "setup.csv"
    if path.exists():
        setup = {}
        with path.open() as file:
            for row in csv.reader(file):
                threads, commit, name, what, polys, median = row[:6]
                key = (int(threads), name, what, int(polys))
                setup.setdefault(key, {}).setdefault(commit, []).append(float(median))
        print("\nsetup: median over the rounds of each run's median of 11 calls, range")
        for key in sorted(setup, key=lambda key: (-key[0], key[1], key[2])):
            threads, name, what, polys = key
            label = f"{threads:3} thread(s)  {name:10} {what:12} mu={polys:6}"
            for text in lines(label, setup[key], commits):
                print(text)


if __name__ == "__main__":
    main()
