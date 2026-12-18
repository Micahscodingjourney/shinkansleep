"""Hourly delay series from the backend's 15-min CSV export (GET /v1/admin/history-export).

CSV columns: ``line,t,maxDelayMin,kind`` with ``t`` like ``2026-12-01T00:15Z``. ``maxDelayMin`` is the
observed lower bound of the worst delay in the 15-min bin (normal 0, commuter "delayed" without minutes 15,
suspended 60). Missing bins (recorder down, status unknown) are absent from the CSV and become NaN here.

The model runs on hourly steps: each hour is the max over its four bins (NaN only when all four are missing).
36 hourly steps fit inside Chronos-Bolt's native 64-step horizon, so no autoregressive roll-out is needed.
"""

from __future__ import annotations

import csv
import io
import math
from dataclasses import dataclass
from datetime import datetime, timezone

import numpy as np

HOUR_S = 3600
BIN_S = 15 * 60
EXPECTED_HEADER = ["line", "t", "maxDelayMin", "kind"]


def parse_time(s: str) -> int:
    """'2026-12-01T00:15Z' (or full ISO) -> epoch seconds (UTC)."""
    s = s.strip()
    if s.endswith("Z"):
        s = s[:-1] + "+00:00"
    dt = datetime.fromisoformat(s)
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return int(dt.timestamp())


def iso(ts: int) -> str:
    return datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")


def floor_hour(ts: float) -> int:
    return int(ts // HOUR_S) * HOUR_S


@dataclass
class HourlySeries:
    """Per line, values for hours start, start + 1 h, ... (NaN = missing)."""

    start: int
    values: dict[str, np.ndarray]

    def hours(self) -> int:
        return max((len(v) for v in self.values.values()), default=0)

    def context(self, line: str, origin: int, max_len: int) -> np.ndarray:
        """Values strictly before `origin` (epoch seconds, hour aligned), the last `max_len` of them,
        with leading NaNs removed. Empty when there is nothing."""
        v = self.values.get(line)
        if v is None:
            return np.empty(0)
        end = (origin - self.start) // HOUR_S
        if end <= 0:
            return np.empty(0)
        ctx = v[max(0, end - max_len) : min(end, len(v))]
        finite = np.flatnonzero(~np.isnan(ctx))
        if finite.size == 0:
            return np.empty(0)
        return ctx[finite[0] :]


def read_bins(text: str) -> dict[str, dict[int, float]]:
    """Parse the CSV into line -> {bin start (epoch s): maxDelayMin}. Bad rows are skipped."""
    reader = csv.reader(io.StringIO(text))
    header = next(reader, None)
    if header is None:
        return {}
    if [h.strip() for h in header] != EXPECTED_HEADER:
        raise ValueError(f"unexpected CSV header {header!r}, expected {EXPECTED_HEADER!r}")
    out: dict[str, dict[int, float]] = {}
    for row in reader:
        if len(row) != 4:
            continue
        line, t, v, _kind = row
        try:
            ts = parse_time(t)
            val = float(v)
        except ValueError:
            continue
        if not math.isfinite(val) or val < 0:
            continue
        bins = out.setdefault(line, {})
        bins[ts] = max(val, bins.get(ts, 0.0))
    return out


def hourly(bins: dict[str, dict[int, float]], end: int | None = None) -> HourlySeries:
    """Hourly max per line on a common hour grid from the earliest bin to `end` (exclusive, default: last bin)."""
    all_ts = [ts for b in bins.values() for ts in b]
    if not all_ts:
        return HourlySeries(start=0, values={})
    start = floor_hour(min(all_ts))
    stop = floor_hour(max(all_ts)) + HOUR_S if end is None else end
    n = max(0, (stop - start) // HOUR_S)
    values: dict[str, np.ndarray] = {}
    for line, b in bins.items():
        arr = np.full(n, np.nan)
        for ts, v in b.items():
            i = (ts - start) // HOUR_S
            if 0 <= i < n:
                arr[i] = v if np.isnan(arr[i]) else max(arr[i], v)
        values[line] = arr
    return HourlySeries(start=start, values=values)
