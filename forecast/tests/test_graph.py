"""Delay-propagation GNN (shinkansleep_forecast.graph): network, data rules, training, export, parity fixture.

The numpy parts run everywhere; the torch parts are skipped when torch is not installed.
"""

from __future__ import annotations

import json
import os

import numpy as np
import pytest

from shinkansleep_forecast.graph.data import HORIZONS_MIN, NUM_FEATURES, WINDOW_STEPS, StateGrid, fit_baseline, grid_from_csv, parse_time
from shinkansleep_forecast.graph.network import DEFAULT_PATH, load_network
from shinkansleep_forecast.graph.synthetic import generate

NET = load_network()
T0 = parse_time("2026-12-01T00:00Z")


def test_network_loads_the_checked_in_graph():
    assert os.path.exists(DEFAULT_PATH)
    assert len(NET.lines) == 49 and NET.lines[0] == "tokaido"
    assert NET.num_nodes == len(set(NET.nodes)) > 600
    a = NET.adjacency()
    assert np.allclose(a, a.T)
    assert (np.diag(a) > 0).all()
    i, j = NET.node_index["metroFukutoshin:shibuya"], NET.node_index["tokyuToyoko:shibuya"]
    assert a[i, j] > 0


def test_features_follow_the_typescript_rules():
    g = StateGrid(NET, T0, 6)
    g.load_line_csv("line,t,maxDelayMin,kind\nyamanote,2026-12-01T00:15Z,90,delayed\nyamanote,2026-12-01T00:30Z,60,suspended\nchuoRapid,2026-12-01T00:15Z,0,normal\nnarnia,2026-12-01T00:15Z,0,normal\n")
    g.load_position_csv("line,t,station,maxDelayMin,trains\nyamanote,2026-12-01T00:15Z,shibuya,45,3\nyamanote,2026-12-01T00:15Z,,,1\nmetroGinza,2026-12-01T00:30Z,ginza,,2\n")
    x = g.window(2)
    assert x.shape == (WINDOW_STEPS, NET.num_nodes, NUM_FEATURES)
    y = NET.node_index["yamanote:shibuya"]
    c = NET.node_index["chuoRapid:tokyo"]
    gz = NET.node_index["metroGinza:ginza"]
    # step 0 = bin -1 (outside the grid): unknown.
    assert list(x[0, y]) == [0, 0, 1, 0, 0, 0]
    # step 1 = bin 0: no row -> unknown.
    assert list(x[1, y]) == [0, 0, 1, 0, 0, 0]
    # step 2 = bin 1: delay capped at 60, node delay capped at 30, positions on.
    assert list(x[2, y]) == [1, 0, 0, 1, 1, 1]
    assert list(x[2, c]) == [0, 0, 0, 0, 0, 0]
    # step 3 = bin 2: suspended; Ginza positions without a delay number: covered, node delay 0.
    assert list(x[3, y]) == [1, 1, 0, 0, 0, 1]
    assert list(x[3, gz]) == [0, 0, 1, 0, 1, 0]
    lab = g.labels(0)
    assert lab[NET.line_index["yamanote"]].tolist() == [1, 1, pytest.approx(np.nan, nan_ok=True)]
    assert lab[NET.line_index["chuoRapid"], 0] == 0


def test_baseline_rates_are_smoothed_probabilities():
    lines, pos, s, e = generate(NET, days=4, position_days=1)
    g = grid_from_csv(NET, lines, pos, s, e)
    q, pi = fit_baseline(g, g.n_bins)
    assert q.shape == (49, len(HORIZONS_MIN)) and pi.shape == (len(HORIZONS_MIN),)
    assert ((q > 0) & (q < 1)).all() and ((pi > 0) & (pi < 1)).all()
    assert pi[0] > pi[2]  # a delay is more likely still there after 15 min than after 60


def test_synthetic_exports_parse_like_production():
    lines, pos, s, e = generate(NET, days=2, position_days=1)
    assert lines.startswith("line,t,maxDelayMin,kind\n") and pos.startswith("line,t,station,maxDelayMin,trains\n")
    g = grid_from_csv(NET, lines, pos, s, e)
    assert g.n_bins == 192
    assert np.nanmean(g.delayed()) > 0.01
    assert g.line_pos[:, -1].sum() > 5 and g.line_pos[:, 0].sum() == 0


torch = pytest.importorskip("torch")


def test_model_shapes_and_parameter_budget():
    from shinkansleep_forecast.graph.model import STGNN, count_parameters

    m = STGNN(NET)
    x = torch.zeros(2, WINDOW_STEPS, NET.num_nodes, NUM_FEATURES)
    p = m(x)
    assert p.shape == (2, 49, 3)
    assert 1000 < count_parameters(m) < 5000


def test_export_roundtrip_is_exact_after_rounding():
    from shinkansleep_forecast.graph.model import STGNN, export_weights, load_weights

    torch.manual_seed(0)
    m = STGNN(NET)
    w = export_weights(m)
    assert w["networkHash"] == NET.hash and w["arch"] == "stgnn-v1"
    json.dumps(w)  # plain JSON
    m2 = load_weights(NET, w)
    assert export_weights(m2) == w


def test_training_beats_the_baseline_on_held_out_synthetic_days():
    from shinkansleep_forecast.graph.train import backtest, build_upload, train_model

    lines, pos, s, e = generate(NET, days=14, position_days=7, seed=7)
    g = grid_from_csv(NET, lines, pos, s, e)
    train_end = g.n_bins - 4 * 96
    torch.set_num_threads(min(4, os.cpu_count() or 1))
    m = train_model(g, train_end, epochs=5)
    bt = backtest(m, g, train_end)
    assert bt["origins"] > 72
    assert bt["modelBeatsBaseline"], bt
    up = build_upload(m, g.t0 + train_end * 900, bt)
    assert up["trainedThrough"] == "2026-12-11T00:00:00.000Z"
    assert len(json.dumps(up, separators=(",", ":"))) < 60_000  # fits the server's 64 KB body limit


def test_parity_fixture_is_reproducible(tmp_path):
    from shinkansleep_forecast.graph.parity import main

    out = tmp_path / "parity.json"
    assert main(["--out", str(out)]) == 0
    fresh = json.loads(out.read_text())
    checked_in = os.path.join(os.path.dirname(DEFAULT_PATH), "..", "..", "..", "test", "fixtures", "graph", "parity.json")
    old = json.loads(open(checked_in, encoding="utf-8").read())
    assert fresh["networkHash"] == old["networkHash"]
    assert fresh["linesCsv"] == old["linesCsv"] and fresh["positionsCsv"] == old["positionsCsv"]
    for a, b in zip(fresh["cases"], old["cases"]):
        assert np.allclose(a["p"], b["p"], atol=1e-6)
