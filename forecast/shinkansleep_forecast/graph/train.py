"""Offline training job for the delay-propagation GNN (.github/workflows/graph-train.yml).

    python -m shinkansleep_forecast.graph                         # export from SHINKANSLEEP_URL, train, upload
    python -m shinkansleep_forecast.graph --out upload.json --dry-run && python -m shinkansleep_forecast.graph --post upload.json
    python -m shinkansleep_forecast.graph --synthetic --out upload.json   # prove the pipeline offline (never posts)

Steps: export line bins (GET /v1/admin/history-export) and position bins (GET /v1/admin/history-export/positions);
hold out the last --holdout-days; train on origins before that (masked BCE, Adam); score the held-out origins
against the gate's baseline ("delayed now persists" + per-line prior) for the record; POST the weights with
`trainedThrough` = the hold-out start to /v1/admin/graph-weights. The server re-runs the backtest on its own
history with the TypeScript forward pass and serves the model only if it beats the baseline at 15, 30 and 60 min.
"""

from __future__ import annotations

import argparse
import json
import logging
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from typing import Sequence

import numpy as np
import torch

from .data import HEAD_LINE_FEATURES, HORIZONS_MIN, STEP_MIN, STEP_S, StateGrid, fit_baseline, grid_from_csv, iso
from .model import ARCH, STGNN, count_parameters, export_weights
from .network import DEFAULT_PATH, load_network
from .synthetic import generate

log = logging.getLogger("shinkansleep_forecast.graph")
USER_AGENT = "shinkansleep-graph-train/1 (+github actions)"
UPLOAD_PATH = "/v1/admin/graph-weights"
SEED = 20261218


def origins_with_labels(grid: StateGrid, lo: int, hi: int, delayed: np.ndarray, stride: int = 1) -> list[int]:
    """Origin bins b in [lo, hi) whose labels all fall before hi and have at least one known label."""
    s_max = max(HORIZONS_MIN) // STEP_MIN
    out = []
    for b in range(max(lo, 0), hi - s_max, stride):
        fut = delayed[:, [b + h // STEP_MIN for h in HORIZONS_MIN]]
        if not np.all(np.isnan(fut)):
            out.append(b)
    return out


def batch(grid: StateGrid, steps: np.ndarray, delayed: np.ndarray, bs: Sequence[int]) -> tuple[torch.Tensor, torch.Tensor]:
    x = np.stack([grid.window(b, steps) for b in bs])
    y = np.stack([grid.labels(b, delayed) for b in bs])
    return torch.from_numpy(x), torch.from_numpy(y)


def train_model(grid: StateGrid, train_end: int, epochs: int = 8, batch_size: int = 32, lr: float = 0.01, seed: int = SEED, freeze_baseline: bool = True) -> STGNN:
    torch.manual_seed(seed)
    rng = np.random.default_rng(seed)
    steps = grid.step_features()
    delayed = grid.delayed()
    origins = origins_with_labels(grid, 0, train_end, delayed)
    if not origins:
        raise ValueError("no training origins")
    model = STGNN(grid.net)
    q, pi = fit_baseline(grid, train_end)
    model.init_at_baseline(q, pi)  # start at the gate's baseline
    if freeze_baseline:
        # Keep the baseline's part fixed (per-line rates, persistence weight, head bias) and learn only the residual
        # the network adds: the GCN, the GRU and the head's weights on the hidden state.
        model.line_bias.requires_grad_(False)
        model.head.bias.requires_grad_(False)
        keep = torch.ones_like(model.head.weight)
        keep[:, -len(HEAD_LINE_FEATURES) :] = 0.0
        model.head.weight.register_hook(lambda g: g * keep)
    params = [p for p in model.parameters() if p.requires_grad]
    opt = torch.optim.Adam(params, lr=lr, weight_decay=0.0 if freeze_baseline else 1e-4)
    loss_fn = torch.nn.BCEWithLogitsLoss(reduction="sum")
    for ep in range(epochs):
        t0 = time.time()
        order = rng.permutation(origins)
        total, count = 0.0, 0
        for i in range(0, len(order), batch_size):
            x, y = batch(grid, steps, delayed, order[i : i + batch_size])
            mask = ~torch.isnan(y)
            logits = model.logits(x)
            loss = loss_fn(logits[mask], y[mask]) / mask.sum().clamp(min=1)
            opt.zero_grad()
            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), 5.0)
            opt.step()
            total += loss.item() * int(mask.sum())
            count += int(mask.sum())
        log.info("epoch %d: loss %.4f (%d origins, %.1f s)", ep + 1, total / max(1, count), len(origins), time.time() - t0)
    return model


def backtest(model: STGNN, grid: StateGrid, start: int, stride: int = 4) -> dict:
    """Held-out Brier scores, model vs the gate's baseline (fitted before `start`), per horizon."""
    steps = grid.step_features()
    delayed = grid.delayed()
    q, pi = fit_baseline(grid, start)
    origins = origins_with_labels(grid, start, grid.n_bins, delayed, stride)
    acc = np.zeros((len(HORIZONS_MIN), 4))  # n, events, brier model, brier baseline
    model.eval()
    with torch.no_grad():
        for i in range(0, len(origins), 64):
            bs = origins[i : i + 64]
            x, y = batch(grid, steps, delayed, bs)
            p = model(x).numpy()
            yy = y.numpy()
            for j, b in enumerate(bs):
                now = delayed[:, b]
                base = np.where(now[:, None] == 1, pi[None, :], q)  # [L, H]
                ok = ~np.isnan(yy[j])
                acc[:, 0] += ok.sum(axis=0)
                acc[:, 1] += np.where(ok, yy[j], 0).sum(axis=0)
                acc[:, 2] += np.where(ok, (p[j] - np.nan_to_num(yy[j])) ** 2, 0).sum(axis=0)
                acc[:, 3] += np.where(ok, (base - np.nan_to_num(yy[j])) ** 2, 0).sum(axis=0)
    model.train()
    hs = []
    for k, h in enumerate(HORIZONS_MIN):
        n, ev, bm, bb = acc[k]
        hs.append({"horizonMin": h, "n": int(n), "events": int(ev), "brierModel": round(bm / n, 5) if n else None, "brierBaseline": round(bb / n, 5) if n else None})
    wins = all(h["n"] and h["brierModel"] < h["brierBaseline"] for h in hs)
    return {"origins": len(origins), "from": iso(grid.t0 + start * STEP_S), "to": iso(grid.t0 + grid.n_bins * STEP_S), "horizons": hs, "modelBeatsBaseline": bool(wins)}


def build_upload(model: STGNN, trained_through_s: float, job_backtest: dict) -> dict:
    return {
        "schemaVersion": 1,
        "model": ARCH,
        "createdAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z"),
        "trainedThrough": datetime.fromtimestamp(trained_through_s, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z"),
        "weights": export_weights(model),
        "jobBacktest": job_backtest,
    }


def _request(url: str, token: str, method: str = "GET", body: bytes | None = None, timeout: float = 300) -> tuple[int, bytes]:
    req = urllib.request.Request(url, data=body, method=method)
    req.add_header("Authorization", f"Bearer {token}")
    req.add_header("User-Agent", USER_AGENT)
    if body is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as res:
            return res.status, res.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def _retry(fn, attempts: int = 4, wait_s: float = 30):
    last: Exception | None = None
    for i in range(attempts):
        try:
            code, body = fn()
            if code < 500:
                return code, body
            last = RuntimeError(f"HTTP {code}: {body[:300]!r}")
        except (urllib.error.URLError, TimeoutError, ConnectionError) as e:
            last = e
        log.warning("attempt %d failed: %s", i + 1, last)
        if i + 1 < attempts:
            time.sleep(wait_s)
    raise RuntimeError(f"giving up after {attempts} attempts: {last}")


def fetch_exports(url: str, token: str, days: int, position_days: int) -> tuple[str, str]:
    base = url.rstrip("/")
    code, lines = _retry(lambda: _request(f"{base}/v1/admin/history-export?{urllib.parse.urlencode({'days': days})}", token))
    if code != 200:
        raise RuntimeError(f"history export: HTTP {code} {lines[:300]!r}")
    code, pos = _retry(lambda: _request(f"{base}/v1/admin/history-export/positions?{urllib.parse.urlencode({'days': position_days})}", token))
    if code != 200:
        log.warning("positions export: HTTP %s; training without positions", code)
        pos = b""
    return lines.decode("utf-8"), pos.decode("utf-8")


def main(argv: Sequence[str] | None = None) -> int:
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--url", default=os.environ.get("SHINKANSLEEP_URL", ""))
    ap.add_argument("--network", default=DEFAULT_PATH)
    ap.add_argument("--days", type=int, default=35, help="line history to export (days)")
    ap.add_argument("--position-days", type=int, default=7)
    ap.add_argument("--holdout-days", type=int, default=5)
    ap.add_argument("--epochs", type=int, default=8)
    ap.add_argument("--synthetic", action="store_true", help="train on synthetic history (no server)")
    ap.add_argument("--synthetic-days", type=int, default=21)
    ap.add_argument("--lines-csv")
    ap.add_argument("--positions-csv")
    ap.add_argument("--out", help="write the upload JSON here")
    ap.add_argument("--dry-run", action="store_true", help="do not POST")
    ap.add_argument("--post", metavar="FILE", help="only POST an upload JSON written earlier with --out (after the CI parity check)")
    args = ap.parse_args(argv)
    torch.set_num_threads(max(1, min(4, os.cpu_count() or 1)))
    token = os.environ.get("ADMIN_TOKEN", "")
    if args.post:
        if not args.url or not token:
            log.error("SHINKANSLEEP_URL and ADMIN_TOKEN are required to post")
            return 2
        with open(args.post, "rb") as f:
            body = json.dumps(json.load(f), separators=(",", ":")).encode("utf-8")
        code, res = _retry(lambda: _request(args.url.rstrip("/") + UPLOAD_PATH, token, "POST", body))
        log.info("upload: HTTP %d %s", code, res[:2000].decode("utf-8", "replace"))
        return 0 if code == 200 else 1
    net = load_network(args.network)
    if args.synthetic:
        lines_csv, pos_csv, start, end = generate(net, days=args.synthetic_days, position_days=args.position_days)
        grid = grid_from_csv(net, lines_csv, pos_csv, start, end)
    elif args.lines_csv:
        with open(args.lines_csv, encoding="utf-8") as f:
            lines_csv = f.read()
        pos_csv = ""
        if args.positions_csv:
            with open(args.positions_csv, encoding="utf-8") as f:
                pos_csv = f.read()
        grid = grid_from_csv(net, lines_csv, pos_csv)
    else:
        if not args.url or not token:
            log.error("SHINKANSLEEP_URL and ADMIN_TOKEN are required (or --synthetic / --lines-csv)")
            return 2
        lines_csv, pos_csv = fetch_exports(args.url, token, args.days, args.position_days)
        grid = grid_from_csv(net, lines_csv, pos_csv)
    if grid.n_bins < 96 * (args.holdout_days + 2):
        log.warning("only %d bins of history; not enough to train and hold out %d days. Nothing uploaded.", grid.n_bins, args.holdout_days)
        return 0
    train_end = grid.n_bins - args.holdout_days * 96
    log.info("network %s: %d nodes, %d lines; %d bins (%s .. %s), training before %s", net.hash, net.num_nodes, len(net.lines), grid.n_bins, iso(grid.t0), iso(grid.t0 + grid.n_bins * STEP_S), iso(grid.t0 + train_end * STEP_S))
    model = train_model(grid, train_end, epochs=args.epochs)
    log.info("parameters: %d", count_parameters(model))
    bt = backtest(model, grid, train_end)
    log.info("held-out backtest: %s", json.dumps(bt))
    upload = build_upload(model, grid.t0 + train_end * STEP_S, bt)
    body = json.dumps(upload, separators=(",", ":")).encode("utf-8")
    log.info("upload: %d bytes", len(body))
    if args.out:
        with open(args.out, "w", encoding="utf-8") as f:
            json.dump(upload, f, indent=1)
    if args.dry_run or args.synthetic or not args.url or not token:
        return 0
    code, res = _retry(lambda: _request(args.url.rstrip("/") + UPLOAD_PATH, token, "POST", body))
    log.info("upload: HTTP %d %s", code, res[:2000].decode("utf-8", "replace"))
    return 0 if code == 200 else 1


if __name__ == "__main__":
    sys.exit(main())
