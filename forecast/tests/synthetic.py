"""Synthetic 15-min CSV exports shaped like the backend's (tests only)."""

from __future__ import annotations

import random

from shinkansleep_forecast.series import BIN_S, HOUR_S

HEADER = "line,t,maxDelayMin,kind"


def stamp(ts: int) -> str:
    import time

    return time.strftime("%Y-%m-%dT%H:%MZ", time.gmtime(ts))


def synthetic_csv(lines: list[str], start: int, end: int, seed: int = 1, rush: str | None = None, gap: tuple[int, int] | None = None) -> str:
    """Bins in [start, end). Each day an incident with p = 0.5 (15 min, 1-3 h); `rush` is delayed 15 min every
    day 23:00-24:00 UTC (08:00 JST); `gap` is a recorder outage (no rows)."""
    r = random.Random(seed)
    incidents: dict[str, list[tuple[int, int]]] = {l: [] for l in lines}
    for l in lines:
        for d in range(start, end, 24 * HOUR_S):
            if r.random() < 0.5:
                s = d + r.randrange(0, 24 * 4) * BIN_S
                incidents[l].append((s, s + r.randrange(4, 12) * BIN_S))
    rows = [HEADER]
    for t in range(start, end, BIN_S):
        if gap and gap[0] <= t < gap[1]:
            continue
        for l in lines:
            v, kind = 0, "normal"
            if any(a <= t < b for a, b in incidents[l]):
                v, kind = 15, "delayed"
            if l == rush and (t // HOUR_S) % 24 == 23:
                v, kind = 15, "delayed"
            rows.append(f"{l},{stamp(t)},{v},{kind}")
    return "\n".join(rows) + "\n"
