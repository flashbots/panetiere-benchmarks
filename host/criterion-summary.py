"""Print a summary of Criterion's results as CSV.

Reads the latest estimates of each benchmark in a Criterion output directory,
such as target/criterion, and prints one line per benchmark, sorted by name:
the median with the bounds of its confidence interval, the mean and the
standard deviation, all in nanoseconds.

Usage: criterion-summary.py <criterion directory>
"""

import csv
import json
import sys
from pathlib import Path

COLUMNS = [
    "benchmark",
    "median_ns",
    "median_lower_ns",
    "median_upper_ns",
    "mean_ns",
    "standard_deviation_ns",
]


def summary(root):
    rows = []
    for path in root.glob("**/new/benchmark.json"):
        benchmark = json.loads(path.read_text())
        estimates = json.loads((path.parent / "estimates.json").read_text())
        median = estimates["median"]
        rows.append(
            [
                benchmark["full_id"],
                median["point_estimate"],
                median["confidence_interval"]["lower_bound"],
                median["confidence_interval"]["upper_bound"],
                estimates["mean"]["point_estimate"],
                estimates["std_dev"]["point_estimate"],
            ]
        )
    return sorted(rows)


def main():
    if len(sys.argv) != 2:
        sys.exit("Usage: criterion-summary.py <criterion directory>")
    rows = summary(Path(sys.argv[1]))
    if not rows:
        sys.exit(f"No Criterion results in {sys.argv[1]}")
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow(COLUMNS)
    out.writerows(rows)


if __name__ == "__main__":
    main()
