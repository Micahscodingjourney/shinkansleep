"""The Chronos-Bolt adapter on a randomly initialised network (no weight download): shapes, NaN contexts and
the quantile levels go through the real chronos-forecasting code. Skipped when chronos is not installed."""

import numpy as np
import pytest

chronos = pytest.importorskip("chronos")
torch = pytest.importorskip("torch")


def tiny_pipeline():
    from chronos.chronos_bolt import ChronosBoltModelForForecasting, ChronosBoltPipeline
    from transformers import T5Config

    cfg = T5Config(d_model=32, d_kv=8, d_ff=64, num_layers=1, num_decoder_layers=1, num_heads=2, vocab_size=2, pad_token_id=0, decoder_start_token_id=0)
    cfg.chronos_config = {
        "context_length": 512,
        "prediction_length": 64,
        "input_patch_size": 16,
        "input_patch_stride": 16,
        "quantiles": [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9],
        "use_reg_token": True,
    }
    torch.manual_seed(0)
    return ChronosBoltPipeline(model=ChronosBoltModelForForecasting(cfg).eval())


def test_adapter_runs_the_chronos_bolt_pipeline():
    from shinkansleep_forecast.job import clean
    from shinkansleep_forecast.models import QUANTILE_LEVELS, ChronosBoltModel

    m = ChronosBoltModel(pipeline=tiny_pipeline(), revision="test")
    a = np.zeros(300)
    a[100:110] = 15
    b = np.full(200, np.nan)
    b[50:] = 0.0
    q = m.predict([a, b], 36, QUANTILE_LEVELS)
    assert q.shape == (2, 36, 9)
    assert np.isfinite(q).all()
    rows = clean(q[0])
    assert all(all(y >= x for x, y in zip(r, r[1:])) for r in rows)
