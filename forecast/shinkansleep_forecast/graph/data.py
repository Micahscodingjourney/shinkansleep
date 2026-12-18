"""Network state on a 15-minute grid, model inputs and targets. Mirrors backend/src/ml/graph/features.ts exactly.

Inputs come from the backend's admin exports:
  GET /v1/admin/history-export             line,t,maxDelayMin,kind              (one row per line and bin with a known state)
  GET /v1/admin/history-export/positions   line,t,station,maxDelayMin,trains    (one row per line, catalog station and bin)

Node features per step (F = 6): line delay min(d, 60)/60 (0 when unknown), line suspended, line state unknown,
node delay min(train delay at the station, 30)/30 (0 when none), positions available for the line in the bin,
line delayed now (10+ min or suspended).
Target: the line shows a 10+ min delay (or is suspended) in the bin 15 / 30 / 60 min after the origin bin.
"""

from __future__ import annotations

from datetime import datetime, timezone

import numpy as np

from .network import Network

STEP_MIN = 15
STEP_S = STEP_MIN * 60
WINDOW_STEPS = 4
HORIZONS_MIN = (15, 30, 60)
TARGET_DELAY_MIN = 10
NUM_FEATURES = 6
HEAD_LINE_FEATURES = (0, 1, 2, 5)
KIND_CODE = {"normal": 0, "notice": 1, "delayed": 2, "suspended": 3}
SUSPENDED = 3


def parse_time(s: str) -> float | None:
    """ISO time -> epoch seconds (accepts the export's minute precision "2026-12-01T00:15Z")."""
    s = s.strip()
    if not s:
        return None
    if s.endswith("Z"):
        s = s[:-1] + "+00:00"
    try:
        d = datetime.fromisoformat(s)
    except ValueError:
        return None
    if d.tzinfo is None:
        d = d.replace(tzinfo=timezone.utc)
    return d.timestamp()


def iso(t: float) -> str:
    return datetime.fromtimestamp(t, tz=timezone.utc).strftime("%Y-%m-%dT%H:%MZ")


class StateGrid:
    def __init__(self, net: Network, start_s: float, n_bins: int):
        self.net = net
        self.t0 = int(start_s // STEP_S) * STEP_S
        self.n_bins = int(n_bins)
        L, N = len(net.lines), net.num_nodes
        self.line_delay = np.full((L, self.n_bins), np.nan, dtype=np.float32)
        self.line_kind = np.full((L, self.n_bins), -1, dtype=np.int8)
        self.node_delay = np.full((N, self.n_bins), np.nan, dtype=np.float32)
        self.line_pos = np.zeros((L, self.n_bins), dtype=np.uint8)

    def bin(self, t_s: float) -> int:
        return int((t_s - self.t0) // STEP_S)

    def set_line(self, line: str, t_s: float, max_delay: float, kind: str) -> None:
        li = self.net.line_index.get(line)
        b = self.bin(t_s)
        if li is None or b < 0 or b >= self.n_bins or not np.isfinite(max_delay) or kind not in KIND_CODE:
            return
        self.line_delay[li, b] = max(0.0, max_delay)
        self.line_kind[li, b] = KIND_CODE[kind]

    def set_node(self, line: str, station: str, t_s: float, max_delay: float) -> None:
        li = self.net.line_index.get(line)
        b = self.bin(t_s)
        if li is None or b < 0 or b >= self.n_bins:
            return
        self.line_pos[li, b] = 1
        ni = self.net.node_index.get(f"{line}:{station}")
        if ni is None or not np.isfinite(max_delay):
            return
        prev = self.node_delay[ni, b]
        self.node_delay[ni, b] = max(0.0, max_delay) if np.isnan(prev) else max(prev, max_delay)

    # --- loading -------------------------------------------------------------------------------------------
    def load_line_csv(self, text: str) -> int:
        n = 0
        for raw in text.split("\n"):
            parts = raw.strip().split(",")
            if len(parts) != 4 or parts[0] == "line":
                continue
            t = parse_time(parts[1])
            try:
                d = float(parts[2])
            except ValueError:
                continue
            if t is None:
                continue
            self.set_line(parts[0], t, d, parts[3])
            n += 1
        return n

    def load_position_csv(self, text: str) -> int:
        n = 0
        for raw in text.split("\n"):
            parts = raw.strip().split(",")
            if len(parts) != 5 or parts[0] == "line":
                continue
            t = parse_time(parts[1])
            if t is None:
                continue
            try:
                d = float(parts[3]) if parts[3] != "" else float("nan")
            except ValueError:
                continue
            self.set_node(parts[0], parts[2], t, d)
            n += 1
        return n

    # --- model inputs ----------------------------------------------------------------------------------------
    def delayed(self) -> np.ndarray:
        """[L, n_bins] float: 1 delayed (>= 10 min or suspended), 0 not, NaN unknown."""
        known = (self.line_kind >= 0) & ~np.isnan(self.line_delay)
        d = ((self.line_kind == SUSPENDED) | (np.nan_to_num(self.line_delay, nan=0.0) >= TARGET_DELAY_MIN)).astype(np.float32)
        d[~known] = np.nan
        return d

    def step_features(self, dtype=np.float32) -> np.ndarray:
        """[n_bins, N, F] features of every bin (each origin's window is 4 consecutive bins). float32 for training;
        the parity fixture uses float64 like the TypeScript side."""
        nl = self.net.node_line
        delay = self.line_delay[nl].astype(np.float64)  # [N, B]
        kind = self.line_kind[nl]
        known = (kind >= 0) & ~np.isnan(delay)
        f0 = np.where(known, np.minimum(np.nan_to_num(delay, nan=0.0), 60.0) / 60.0, 0.0)
        f1 = (kind == SUSPENDED).astype(np.float32)
        f2 = (~known).astype(np.float32)
        nd = self.node_delay.astype(np.float64)
        f3 = np.where(np.isnan(nd), 0.0, np.minimum(np.nan_to_num(nd, nan=0.0), 30.0) / 30.0)
        f4 = self.line_pos[nl].astype(np.float32)
        f5 = (known & ((kind == SUSPENDED) | (np.nan_to_num(delay, nan=0.0) >= TARGET_DELAY_MIN))).astype(np.float32)
        x = np.stack([f0, f1, f2, f3, f4, f5], axis=-1)  # [N, B, F]
        return np.ascontiguousarray(x.transpose(1, 0, 2)).astype(dtype)

    def window(self, b: int, steps: np.ndarray | None = None) -> np.ndarray:
        """Features [W, N, F] for the window ending at bin b; bins outside the grid count as unknown."""
        steps = self.step_features() if steps is None else steps
        out = np.zeros((WINDOW_STEPS, self.net.num_nodes, NUM_FEATURES), dtype=steps.dtype)
        for s in range(WINDOW_STEPS):
            bb = b - (WINDOW_STEPS - 1 - s)
            if 0 <= bb < self.n_bins:
                out[s] = steps[bb]
            else:
                out[s, :, 2] = 1.0
        return out

    def labels(self, b: int, delayed: np.ndarray | None = None) -> np.ndarray:
        """[L, H] float: 1/0, NaN when unknown or past the grid."""
        delayed = self.delayed() if delayed is None else delayed
        out = np.full((len(self.net.lines), len(HORIZONS_MIN)), np.nan, dtype=np.float32)
        for k, h in enumerate(HORIZONS_MIN):
            bb = b + h // STEP_MIN
            if 0 <= bb < self.n_bins:
                out[:, k] = delayed[:, bb]
        return out


def grid_from_csv(net: Network, lines_csv: str, positions_csv: str = "", start_s: float | None = None, end_s: float | None = None) -> StateGrid:
    """Grid spanning the exports (or [start_s, end_s))."""
    times = []
    for text in (lines_csv, positions_csv):
        for raw in text.split("\n"):
            parts = raw.split(",")
            if len(parts) >= 4 and parts[0] != "line":
                t = parse_time(parts[1])
                if t is not None:
                    times.append(t)
    if start_s is None:
        start_s = min(times) if times else 0.0
    if end_s is None:
        end_s = (max(times) + STEP_S) if times else start_s
    t0 = int(start_s // STEP_S) * STEP_S
    grid = StateGrid(net, t0, max(0, int(np.ceil((end_s - t0) / STEP_S))))
    grid.load_line_csv(lines_csv)
    if positions_csv:
        grid.load_position_csv(positions_csv)
    return grid


def fit_baseline(grid: StateGrid, end_bin: int) -> tuple[np.ndarray, np.ndarray]:
    """The gate's baseline (backend/src/ml/graph/gate.ts fitBaseline): q[L, H] = P(delayed at +h | not delayed now)
    per line, smoothed to the network rate with 20 pseudo-windows; pi[H] = P(delayed at +h | delayed now)."""
    d = grid.delayed()
    L = d.shape[0]
    H = len(HORIZONS_MIN)
    ev = np.zeros((L, H))
    n = np.zeros((L, H))
    pe = np.zeros(H)
    pn = np.zeros(H)
    for k, h in enumerate(HORIZONS_MIN):
        s = h // STEP_MIN
        last = end_bin - s  # origins b with b + s < end_bin
        if last <= 0:
            continue
        now = d[:, :last]
        fut = d[:, s : s + last]
        ok = ~np.isnan(now) & ~np.isnan(fut)
        nd = ok & (now == 0)
        dd = ok & (now == 1)
        n[:, k] = nd.sum(axis=1)
        ev[:, k] = (nd & (fut == 1)).sum(axis=1)
        pn[k] = dd.sum()
        pe[k] = (dd & (fut == 1)).sum()
    net_rate = (ev.sum(axis=0) + 0.5) / (n.sum(axis=0) + 1)
    q = (ev + 20 * net_rate[None, :]) / (n + 20)
    pi = (pe + 1) / (pn + 2)
    return q, pi
