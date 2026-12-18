"""Write the TypeScript parity fixture: weights + a small network history + PyTorch's outputs on it.

    python -m shinkansleep_forecast.graph.parity --out ../backend/test/fixtures/graph/parity.json
    python -m shinkansleep_forecast.graph.parity --weights upload.json --out /tmp/parity.json   # trained weights (CI)

backend/test/graph/parity.test.ts rebuilds the features from the same CSV rows with features.ts, runs infer.ts and
requires every probability within 1e-6 of PyTorch's (computed in float64 from the exported, rounded weights).
"""

from __future__ import annotations

import argparse
import json
import sys
from typing import Sequence

import numpy as np
import torch

from .data import STEP_S, grid_from_csv
from .model import STGNN, export_weights, load_weights
from .network import DEFAULT_PATH, load_network
from .synthetic import generate

N_BINS = 12
# Lines whose positions go into the fixture (keeps it small; the rest of the network has none).
POSITION_LINES = ("metroGinza,", "toeiAsakusa,", "metroFukutoshin,", "yamanote,")


def build_fixture(net, weights: dict | None = None, seed: int = 3) -> dict:
    lines_csv, pos_csv, start, _ = generate(net, days=1, seed=seed, position_days=1, missing=0.05)
    end = start + N_BINS * STEP_S
    keep = lambda text, header: header + "\n" + "\n".join(  # noqa: E731
        r for r in text.split("\n")[1:] if r and _t(r) < end
    ) + "\n"
    lines_csv = keep(lines_csv, "line,t,maxDelayMin,kind")
    pos_csv = keep(pos_csv, "line,t,station,maxDelayMin,trains")
    pos_csv = "\n".join(r for r in pos_csv.split("\n") if not r or r.startswith(("line,", *POSITION_LINES))) + "\n"
    grid = grid_from_csv(net, lines_csv, pos_csv, start, end)
    if weights is None:
        torch.manual_seed(seed)
        m = STGNN(net)
        with torch.no_grad():  # non-trivial line biases
            m.line_bias.copy_(torch.randn_like(m.line_bias) * 0.5)
        weights = export_weights(m)
    model = load_weights(net, weights).double()
    steps = grid.step_features(np.float64)
    origins = [0, 2, 5, N_BINS - 1]
    cases = []
    with torch.no_grad():
        for b in origins:
            x = grid.window(b, steps).astype(np.float64)
            p = model(torch.from_numpy(x)[None])[0].numpy()
            cases.append({"bin": b, "featureSums": x.sum(axis=1).round(9).tolist(), "p": [[float(v) for v in row] for row in p]})
    return {
        "networkHash": net.hash,
        "start": grid.t0 * 1000,
        "nBins": grid.n_bins,
        "linesCsv": lines_csv,
        "positionsCsv": pos_csv,
        "weights": weights,
        "cases": cases,
    }


def _t(row: str) -> float:
    from .data import parse_time

    return parse_time(row.split(",")[1]) or 0.0


def main(argv: Sequence[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--network", default=DEFAULT_PATH)
    ap.add_argument("--weights", help="upload JSON (or bare weights JSON) to check instead of random weights")
    ap.add_argument("--out", required=True)
    args = ap.parse_args(argv)
    net = load_network(args.network)
    weights = None
    if args.weights:
        with open(args.weights, encoding="utf-8") as f:
            w = json.load(f)
        weights = w.get("weights", w)
    fx = build_fixture(net, weights)
    with open(args.out, "w", encoding="utf-8") as f:
        json.dump(fx, f, separators=(",", ":"))
        f.write("\n")
    print(f"parity fixture: {len(fx['cases'])} cases, network {fx['networkHash']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
