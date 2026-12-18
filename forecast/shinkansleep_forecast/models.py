"""Forecast models: Chronos-Bolt (the real one, zero-shot) and a seasonal stub (tests, offline runs).

Every model maps a batch of 1-D contexts (NaN = missing) to quantiles of shape
``(batch, horizon, len(levels))``. Post-processing (clip, monotone, rounding) happens in ``job.py``.
"""

from __future__ import annotations

import logging
import os
from typing import Protocol, Sequence

import numpy as np

log = logging.getLogger(__name__)

QUANTILE_LEVELS = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9]
CHRONOS_REPO = "amazon/chronos-bolt-small"


class ForecastModel(Protocol):
    name: str
    revision: str | None
    max_context: int

    def predict(self, contexts: Sequence[np.ndarray], horizon: int, levels: Sequence[float]) -> np.ndarray: ...


class SeasonalQuantileModel:
    """Same hour of day over the last `days` days: the empirical quantiles of those values (NaNs ignored).

    A deliberately simple, deterministic stand-in with the same interface as the foundation model. It is used by
    the tests and for offline dry runs; it is never posted as "chronos".
    """

    name = "seasonal-quantile"
    revision = None

    def __init__(self, days: int = 28):
        self.days = days
        self.max_context = days * 24

    def predict(self, contexts: Sequence[np.ndarray], horizon: int, levels: Sequence[float]) -> np.ndarray:
        out = np.zeros((len(contexts), horizon, len(levels)))
        for b, ctx in enumerate(contexts):
            n = len(ctx)
            for h in range(horizon):
                # Positions in the context with the same hour of day as step h (period 24).
                idx = np.arange((n + h) % 24, n, 24)[-self.days :]
                vals = ctx[idx] if idx.size else np.empty(0)
                vals = vals[~np.isnan(vals)]
                if vals.size:
                    out[b, h] = np.quantile(vals, levels)
        return out


class ChronosBoltModel:
    """Chronos-Bolt small (Ansari et al. 2024, "Chronos: Learning the Language of Time Series", TMLR; Bolt:
    direct multi-step quantile decoder over patches), zero-shot on CPU. 48 M parameters, context up to 2048
    steps, horizon 64 steps natively, quantile levels 0.1..0.9. It takes no covariates (weather), so none are
    passed. Weights come from the Hugging Face Hub (cached by the workflow), pinned by `CHRONOS_REVISION` when set.
    """

    name = "chronos-bolt-small"
    max_context = 2048

    def __init__(self, repo: str = CHRONOS_REPO, revision: str | None = None, pipeline=None):
        if pipeline is not None:  # tests: an in-memory pipeline
            self.pipeline = pipeline
            self.revision = revision
            return
        import torch
        from chronos import BaseChronosPipeline
        from huggingface_hub import snapshot_download

        torch.set_num_threads(max(1, os.cpu_count() or 1))
        path = snapshot_download(repo, revision=revision or os.environ.get("CHRONOS_REVISION") or None)
        # The snapshot folder is named after the commit: record exactly which weights produced the set.
        self.revision = os.path.basename(os.path.normpath(path))
        self.pipeline = BaseChronosPipeline.from_pretrained(path, device_map="cpu", torch_dtype=torch.float32)
        log.info("loaded %s at %s", repo, self.revision)

    def predict(self, contexts: Sequence[np.ndarray], horizon: int, levels: Sequence[float]) -> np.ndarray:
        import torch

        if not contexts:
            return np.zeros((0, horizon, len(levels)))
        tensors = [torch.tensor(c[-self.max_context :], dtype=torch.float32) for c in contexts]
        with torch.no_grad():
            q, _mean = self.pipeline.predict_quantiles(tensors, prediction_length=horizon, quantile_levels=list(levels))
        return q.detach().cpu().numpy().astype(float)


def load_model(name: str) -> ForecastModel:
    if name == ChronosBoltModel.name:
        return ChronosBoltModel()
    if name == SeasonalQuantileModel.name:
        return SeasonalQuantileModel()
    raise ValueError(f"unknown model {name!r} (chronos-bolt-small | seasonal-quantile)")
