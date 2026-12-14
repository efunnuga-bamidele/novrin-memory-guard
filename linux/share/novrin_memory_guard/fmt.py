"""Plain-English formatting of sizes, percentages and lists."""

GB = 1024 ** 3


def gb(n):
    return f"{(n or 0) / GB:.1f}"


def size(n):
    return f"{gb(n)} GB"


def pct(x):
    return "unknown" if x is None else f"{round(x)}%"


def num(x):
    """50.0 -> '50', 37.5 -> '37.5'."""
    return f"{x:g}"


def plural(n, one, many):
    return f"{n} {one if n == 1 else many}"


def join(items):
    items = list(items)
    if len(items) <= 1:
        return "".join(items)
    return ", ".join(items[:-1]) + " and " + items[-1]
