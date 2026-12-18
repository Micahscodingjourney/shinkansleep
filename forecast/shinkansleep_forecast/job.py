"""Nightly job: export -> zero-shot forecasts (+ rolling-origin hindcasts) -> POST to the backend.

    python -m shinkansleep_forecast                      # uses SHINKANSLEEP_URL and ADMIN_TOKEN
    python -m shinkansleep_forecast --csv bins.csv --model seasonal-quantile --out upload.json   # offline

The upload (docs/API.md, `POST /v1/admin/foundation-forecast`) carries
  - `forecast`: quantiles for the next 36 h per line from the current hour (the live set);
  - `hindcasts`: the same model run from each of the last N daily origins, with the context cut at the origin,
    24 h each. The backend scores these against its history and the empirical prior (the rolling backtest gate)
    and serves the model per line only where it wins. No scoring happens here: one implementation, server side.
"""

from __future__ import annotations

import argparse
import json
import logging
import os
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from typing import Sequence

import numpy as np

from .models import QUANTILE_LEVELS, ForecastModel, load_model
from .series import HOUR_S, HourlySeries, floor_hour, hourly, iso, read_bins

log = logging.getLogger("shinkansleep_forecast")

HORIZON_H = 36
HINDCAST_H = 24
DEFAULT_HINDCASTS = 14
DEFAULT_DAYS = 35
# Lines need at least this many observed hours in their context to be forecast.
MIN_OBSERVED_H = 72
MAX_VALUE_MIN = 24 * 60
USER_AGENT = "shinkansleep-forecast/1 (+github actions)"


def clean(q: np.ndarray) -> list[list[float]]:
    """Clip to [0, 1440], make each row non-decreasing across levels, round to 0.1 min."""
    q = np.nan_to_num(np.asarray(q, dtype=float), nan=0.0, posinf=MAX_VALUE_MIN, neginf=0.0)
    q = np.clip(q, 0.0, MAX_VALUE_MIN)
    q = np.maximum.accumulate(q, axis=-1)
    q = np.round(q, 1)
    # Rounding keeps order (it is monotone), but repeat the accumulate to be safe against float noise.
    q = np.maximum.accumulate(q, axis=-1)
    return [[float(v) for v in row] for row in q]


def forecast_run(model: ForecastModel, series: HourlySeries, origin: int, horizon: int, lines: Sequence[str], levels: Sequence[float]) -> dict:
    """One run from `origin` (hour-aligned epoch s): {issuedAt, lines: {line: [[q...] x horizon]}}."""
    ctxs: list[np.ndarray] = []
    names: list[str] = []
    for line in lines:
        ctx = series.context(line, origin, model.max_context)
        if int(np.sum(~np.isnan(ctx))) < MIN_OBSERVED_H:
            continue
        ctxs.append(ctx)
        names.append(line)
    out: dict[str, list[list[float]]] = {}
    if names:
        q = model.predict(ctxs, horizon, levels)
        if q.shape != (len(names), horizon, len(levels)):
            raise ValueError(f"model returned shape {q.shape}, expected {(len(names), horizon, len(levels))}")
        for i, line in enumerate(names):
            out[line] = clean(q[i])
    return {"issuedAt": iso(origin), "lines": out}


def build_upload(model: ForecastModel, csv_text: str, now: float, hindcasts: int = DEFAULT_HINDCASTS, levels: Sequence[float] = QUANTILE_LEVELS) -> dict:
    origin = floor_hour(now)
    series = hourly(read_bins(csv_text), end=origin)
    lines = sorted(series.values)
    t0 = time.time()
    fc = forecast_run(model, series, origin, HORIZON_H, lines, levels)
    hcs = []
    for d in range(hindcasts, 0, -1):
        h = forecast_run(model, series, origin - d * 24 * HOUR_S, HINDCAST_H, lines, levels)
        if h["lines"]:
            hcs.append(h)
    log.info("model %s: %d lines forecast, %d hindcasts in %.1f s", model.name, len(fc["lines"]), len(hcs), time.time() - t0)
    return {
        "schemaVersion": 1,
        "model": model.name,
        "modelRevision": model.revision,
        "createdAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z"),
        "stepMinutes": 60,
        "quantileLevels": list(levels),
        "forecast": fc,
        "hindcasts": hcs,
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


def with_retries(fn, attempts: int = 4, wait_s: float = 30):
    """Retry connection errors and 5xx (a free Render instance takes ~1 min to wake). 4xx are final."""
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


def main(argv: Sequence[str] | None = None) -> int:
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--url", default=os.environ.get("SHINKANSLEEP_URL", ""))
    ap.add_argument("--model", default="chronos-bolt-small")
    ap.add_argument("--days", type=int, default=DEFAULT_DAYS, help="history to export (days)")
    ap.add_argument("--hindcasts", type=int, default=DEFAULT_HINDCASTS)
    ap.add_argument("--csv", help="read the export from this file instead of the server")
    ap.add_argument("--out", help="also write the upload JSON here")
    ap.add_argument("--dry-run", action="store_true", help="do not POST")
    ap.add_argument("--now", help="ISO time to use as now (tests, replays)")
    args = ap.parse_args(argv)
    token = os.environ.get("ADMIN_TOKEN", "")
    base = args.url.rstrip("/")
    online = not args.csv
    if (online or not args.dry_run) and (not base or not token):
        print("::notice::SHINKANSLEEP_URL or ADMIN_TOKEN not set; skipping the foundation forecast.")
        return 0
    now = datetime.fromisoformat(args.now.replace("Z", "+00:00")).timestamp() if args.now else time.time()

    if args.csv:
        with open(args.csv, encoding="utf-8") as f:
            csv_text = f.read()
    else:
        with_retries(lambda: _request(f"{base}/healthz", token, timeout=120))
        code, body = with_retries(lambda: _request(f"{base}/v1/admin/history-export?days={args.days}&lines=commuter", token))
        if code != 200:
            print(f"::error::history export answered {code}: {body[:300]!r}")
            return 1
        csv_text = body.decode("utf-8")
    log.info("export: %d bytes", len(csv_text))

    model = load_model(args.model)
    upload = build_upload(model, csv_text, now, hindcasts=args.hindcasts)
    payload = json.dumps(upload, separators=(",", ":")).encode("utf-8")
    log.info("upload: %d lines, %d hindcasts, %d bytes", len(upload["forecast"]["lines"]), len(upload["hindcasts"]), len(payload))
    if args.out:
        with open(args.out, "wb") as f:
            f.write(payload)
    if not upload["forecast"]["lines"]:
        print(f"::notice::no line has {MIN_OBSERVED_H} h of history yet; nothing to post.")
        return 0
    if args.dry_run:
        return 0
    code, body = with_retries(lambda: _request(f"{base}/v1/admin/foundation-forecast", token, "POST", payload))
    if code != 200:
        print(f"::error::foundation-forecast upload answered {code}: {body[:2000]!r}")
        return 1
    res = json.loads(body)
    served = res.get("forecast", {}).get("servedLines", [])
    print(f"stored {res.get('modelVersion')}: model serves {len(served)} line(s): {', '.join(served) or 'none'}")
    for line, g in sorted(res.get("gate", {}).get("lines", {}).items()):
        print(f"  {line:16s} n={g['n']:4d} events={g['events15']:3d} model={g['model']} prior={g['prior']} -> {'MODEL' if g['useModel'] else 'prior'} ({g['reason']})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
