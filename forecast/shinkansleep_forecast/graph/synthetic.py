"""Synthetic network history on the real graph, for tests and for proving the pipeline without the backend.

Incidents start on each line at random (a per-line rate in `rate` per bin) and last a geometric number of 15-min
bins (mean `mean_bins`). Each spreads to every coupled line with probability SPREAD_P (through-running far more
than plain transfers), arriving one or two bins later, and spreads again up to `depth` levels. In the position window (the last `position_days`), the incident's station shows
late trains a bin before the official status turns. Both are signals a graph model can use and "delayed now
persists" + a per-line prior cannot.
The output is the two admin export CSVs, so training runs through the same parsing as production.
"""

from __future__ import annotations

import numpy as np

from .data import STEP_S, iso
from .network import Network

POSITION_PREFIXES = ("metro", "toei")
# Probability that an incident spreads to a coupled line (1 or 2 bins later), by the strongest edge between them.
SPREAD_P = {"through": 0.6, "transfer": 0.2, "walk": 0.1}


def _line_links(net: Network) -> dict[int, list[tuple[int, str]]]:
    kinds = net.raw["edgeKinds"]
    out: dict[int, dict[int, str]] = {}
    rank = {"through": 3, "transfer": 2, "walk": 1, "line": 0}
    for a, b, k in net.raw["edges"]:
        la, lb = int(net.node_line[a]), int(net.node_line[b])
        if la == lb:
            continue
        kind = kinds[k]
        cur = out.setdefault(la, {}).get(lb)
        if cur is None or rank[kind] > rank[cur]:
            out[la][lb] = kind
    return {la: sorted(d.items()) for la, d in out.items()}


def generate(net: Network, days: int = 21, start_s: float = 1_796_083_200.0, seed: int = 7, position_days: int = 7, missing: float = 0.01, spread: dict[str, float] | None = None, rate: tuple[float, float] = (0.002, 0.008), mean_bins: float = 4.0, depth: int = 2) -> tuple[str, str, float, float]:
    """Returns (lines_csv, positions_csv, start_s, end_s). start default 2026-12-01T00:00Z."""
    rng = np.random.default_rng(seed)
    spread_p = SPREAD_P if spread is None else spread
    L = len(net.lines)
    B = days * 96
    links = _line_links(net)
    rates = rng.uniform(rate[0], rate[1], size=L)
    delay = np.zeros((L, B))
    susp = np.zeros((L, B), dtype=bool)
    origin_node = np.full((L, B), -1, dtype=np.int64)

    def incident(li: int, b: int, dur: int, d: float, s: bool, node: int, level: int) -> None:
        if b >= B:
            return
        end = min(B, b + dur)
        delay[li, b:end] = np.maximum(delay[li, b:end], d)
        susp[li, b:end] |= s
        origin_node[li, b:end] = np.where(origin_node[li, b:end] < 0, node, origin_node[li, b:end])
        if level >= depth:
            return
        if level == 0 and b > 0 and origin_node[li, b - 1] < 0:
            origin_node[li, b - 1] = node  # precursor: trains at the incident station are late a bin early
        for lj, kind in links.get(li, []):
            if rng.random() < spread_p.get(kind, 0.0):
                lag = int(rng.integers(1, 3))
                incident(lj, b + lag, max(1, dur - lag), max(10.0, d * 0.7), False, int(rng.choice(net.line_nodes[lj])), level + 1)

    for b in range(B):
        for li in np.nonzero(rng.random(L) < rates)[0]:
            s = bool(rng.random() < 0.1)
            incident(int(li), b, int(rng.geometric(1.0 / mean_bins)), 60.0 if s else float(rng.integers(10, 41)), s, int(rng.choice(net.line_nodes[int(li)])), 0)

    rows = []
    for b in range(B):
        t = iso(start_s + b * STEP_S)
        for li, line in enumerate(net.lines):
            if rng.random() < missing:
                continue
            if susp[li, b]:
                rows.append(f"{line},{t},60,suspended")
            elif delay[li, b] >= 10:
                rows.append(f"{line},{t},{int(delay[li, b])},delayed")
            else:
                rows.append(f"{line},{t},0,normal")
    lines_csv = "line,t,maxDelayMin,kind\n" + "\n".join(rows) + "\n"

    prow = []
    pos_lines = [li for li, l in enumerate(net.lines) if l.startswith(POSITION_PREFIXES) or l in ("yamanote", "keihinTohoku", "chuoRapid", "saikyo")]
    first = max(0, B - position_days * 96)
    for b in range(first, B):
        t = iso(start_s + b * STEP_S)
        for li in pos_lines:
            line = net.lines[li]
            # The incident station shows late trains; a bin before a spontaneous onset it already does
            # (origin_node is set one bin early for those), while the official status is still normal.
            cur = origin_node[li, b]
            for ni in net.line_nodes[li]:
                station = net.nodes[ni].split(":", 1)[1]
                if ni == cur:
                    d = int(delay[li, b]) if delay[li, b] > 0 else int(rng.integers(5, 9))
                else:
                    d = int(rng.integers(0, 2))
                prow.append(f"{line},{t},{station},{d},2")
    positions_csv = "line,t,station,maxDelayMin,trains\n" + "\n".join(prow) + "\n"
    return lines_csv, positions_csv, start_s, start_s + B * STEP_S
