import math

import numpy as np
import pytest

from shinkansleep_forecast.series import HOUR_S, hourly, parse_time, read_bins


def test_parse_time_accepts_export_and_iso_forms():
    assert parse_time("2026-12-01T00:15Z") == parse_time("2026-12-01T00:15:00.000Z") == 1796084100


def test_read_bins_and_hourly_max_with_missing_hours():
    text = "\n".join(
        [
            "line,t,maxDelayMin,kind",
            "yamanote,2026-12-01T00:00Z,0,normal",
            "yamanote,2026-12-01T00:15Z,15,delayed",
            "yamanote,2026-12-01T00:30Z,0,normal",
            "yamanote,2026-12-01T02:00Z,60,suspended",
            "keiyo,2026-12-01T01:45Z,0,notice",
            "keiyo,bad-time,0,normal",
            "keiyo,2026-12-01T01:30Z,-3,normal",
        ]
    )
    bins = read_bins(text)
    assert sorted(bins) == ["keiyo", "yamanote"]
    s = hourly(bins)
    assert s.start == parse_time("2026-12-01T00:00Z")
    y = s.values["yamanote"]
    assert y[0] == 15 and math.isnan(y[1]) and y[2] == 60
    k = s.values["keiyo"]
    assert math.isnan(k[0]) and k[1] == 0 and math.isnan(k[2])


def test_rejects_an_unexpected_header():
    with pytest.raises(ValueError):
        read_bins("a,b,c,d\n1,2,3,4\n")


def test_context_is_cut_at_the_origin_and_trimmed():
    bins = {"yamanote": {parse_time("2026-12-01T05:00Z") + i * HOUR_S: float(i) for i in range(10)}}
    s = hourly(bins, end=parse_time("2026-12-01T20:00Z"))
    s.values["yamanote"][:5] = np.nan  # leading missing hours are dropped
    origin = parse_time("2026-12-01T13:00Z")
    ctx = s.context("yamanote", origin, 2048)
    assert list(ctx) == [5.0, 6.0, 7.0]
    assert list(s.context("yamanote", origin, 2)) == [6.0, 7.0]
    assert s.context("nope", origin, 10).size == 0
    assert s.context("yamanote", parse_time("2026-12-01T00:00Z"), 10).size == 0
