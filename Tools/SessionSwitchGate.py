"""Check three complete switch-tabs logs from the release benchmark."""

from decimal import Decimal
from pathlib import Path
import re
from statistics import median
import sys


# Pooled median ceilings in ms. See docs/performance.md, Open session tabs.
BUDGETS = {
    ("repeat-long", "strip"): 160,
    ("repeat-short", "strip"): 160,
    ("repeat-long", "bitmap"): 200,
    ("repeat-short", "bitmap"): 195,
    ("repeat-long-with-inspector", "bitmap"): 285,
    ("first-long", "bitmap"): 475,
}

TIME = r"([0-9]+\.[0-9]{2})"
READING = re.compile(
    rf"([a-z-]+\[[1-5]\]) selected {TIME} ms, layout {TIME} ms, "
    rf"strip {TIME} ms, data {TIME} ms, bitmap {TIME} ms"
)


def expected_events():
    for trial in range(1, 6):
        yield f"first-long[{trial}]"
        for _ in range(4):
            yield f"repeat-short[{trial}]"
            yield f"repeat-long[{trial}]"
        yield f"repeat-short-from-inspector[{trial}]"
        yield f"repeat-long-with-inspector[{trial}]"
    yield "leave-before-history-update[5]"
    yield "return-after-history-update[5]"


def read_run(path):
    expected = iter(expected_events())
    size_checked = completed = False
    for line in path.read_text().splitlines():
        if line.startswith("Session switch bitmap "):
            if size_checked or line != "Session switch bitmap 2840x1700":
                raise ValueError(f"{path}: invalid capture size: {line}")
            size_checked = True
        elif line == "switch-tabs complete":
            # The probe checks the 3,601st activity after printing the last timing.
            if completed or not size_checked or next(expected, None) is not None:
                raise ValueError(f"{path}: incomplete or duplicate run")
            completed = True
        elif match := READING.fullmatch(line):
            event, *values = match.groups()
            if event != next(expected, None):
                raise ValueError(f"{path}: unexpected event {event}")
            times = list(map(Decimal, values))
            if times != sorted(times) or times[2] <= 0:
                raise ValueError(f"{path}: invalid cumulative times for {event}")
            yield event.split("[")[0], {"strip": times[2], "bitmap": times[4]}
        elif re.match(r"^[a-z-]+\[", line) or line.startswith("Session switch check failed"):
            raise ValueError(f"{path}: invalid result: {line}")
    if not completed:
        raise ValueError(f"{path}: missing switch-tabs completion")


def check(paths):
    if len(paths) != 3 or len({path.resolve() for path in paths}) != 3:
        raise ValueError("Expected three separate switch-tabs logs")
    samples = {key: [] for key in BUDGETS}
    for path in paths:
        for phase, times in read_run(path):
            for stage, value in times.items():
                if (phase, stage) in samples:
                    samples[phase, stage].append(value)

    passed = True
    for key, limit in BUDGETS.items():
        values = samples[key]
        result = median(values)
        ok = result <= limit
        print(f"{'PASS' if ok else 'FAIL'} {key[0]} {key[1]} median {result} ms "
              f"(limit {limit} ms, n={len(values)})")
        passed &= ok
    return 0 if passed else 2


if __name__ == "__main__":
    try:
        sys.exit(check([Path(arg) for arg in sys.argv[1:]]))
    except (ValueError, OSError) as error:
        sys.exit(f"Invalid session switch evidence: {error}")
