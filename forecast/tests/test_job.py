import json
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

import numpy as np

from shinkansleep_forecast import job
from shinkansleep_forecast.models import QUANTILE_LEVELS, SeasonalQuantileModel
from shinkansleep_forecast.series import HOUR_S, parse_time

from .synthetic import stamp, synthetic_csv

NOW = parse_time("2026-12-15T06:20Z")
START = NOW - 30 * 24 * HOUR_S


def upload(**kw):
    csv = synthetic_csv(["chuoRapid", "keiyo"], START, NOW, rush="chuoRapid", **kw)
    return job.build_upload(SeasonalQuantileModel(), csv, NOW)


def test_clean_clips_orders_and_rounds():
    q = np.array([[[-1.0, 3.04, 2.0, np.nan, 2000.0]]])
    assert job.clean(q[0]) == [[0.0, 3.0, 3.0, 3.0, 1440.0]]


def test_upload_shape_matches_the_backend_contract():
    u = upload()
    assert u["schemaVersion"] == 1 and u["model"] == "seasonal-quantile" and u["stepMinutes"] == 60
    assert u["quantileLevels"] == QUANTILE_LEVELS
    fc = u["forecast"]
    assert fc["issuedAt"] == "2026-12-15T06:00:00.000Z"  # floor of now to the hour
    assert sorted(fc["lines"]) == ["chuoRapid", "keiyo"]
    for rows in fc["lines"].values():
        assert len(rows) == job.HORIZON_H
        for r in rows:
            assert len(r) == 9 and all(b >= a for a, b in zip(r, r[1:])) and r[0] >= 0
    assert len(u["hindcasts"]) == job.DEFAULT_HINDCASTS
    issued = parse_time(fc["issuedAt"])
    for h in u["hindcasts"]:
        t0 = parse_time(h["issuedAt"])
        assert t0 % HOUR_S == 0
        assert all(len(rows) == job.HINDCAST_H for rows in h["lines"].values())
        assert t0 + job.HINDCAST_H * HOUR_S <= issued  # out of sample w.r.t. the live forecast
    json.dumps(u)  # serialisable, no NaN
    assert "NaN" not in json.dumps(u)


def test_the_stub_learns_the_daily_pattern():
    u = upload()
    rows = u["forecast"]["lines"]["chuoRapid"]
    # Step k covers 06:00 + k h UTC; 23:00 UTC (k = 17) is the daily rush delay.
    assert rows[17][4] == 15.0
    assert rows[3][4] == 0.0


def test_hindcasts_do_not_see_the_future():
    # Everything after the first hindcast origin is suspended; that origin's hindcast must not know it.
    origin = parse_time("2026-12-01T06:00Z")
    csv = synthetic_csv(["keiyo"], START, origin, seed=2)
    after = "\n".join(f"keiyo,{stamp(s)},60,suspended" for s in range(origin, NOW, 900))
    u = job.build_upload(SeasonalQuantileModel(), csv + after + "\n", NOW)
    first = next(h for h in u["hindcasts"] if h["issuedAt"] == "2026-12-01T06:00:00.000Z")
    assert max(max(r) for r in first["lines"]["keiyo"]) <= 15.0
    assert u["forecast"]["lines"]["keiyo"][0][8] == 60.0  # the live forecast does


def test_lines_with_too_little_history_are_left_out():
    csv = synthetic_csv(["keiyo"], NOW - 2 * 24 * HOUR_S, NOW)
    u = job.build_upload(SeasonalQuantileModel(), csv, NOW, hindcasts=3)
    assert u["forecast"]["lines"] == {} and u["hindcasts"] == []


def test_main_skips_cleanly_without_secrets(monkeypatch, capsys):
    monkeypatch.delenv("SHINKANSLEEP_URL", raising=False)
    monkeypatch.delenv("ADMIN_TOKEN", raising=False)
    assert job.main(["--model", "seasonal-quantile"]) == 0
    assert "skipping" in capsys.readouterr().out


def test_main_offline_dry_run_writes_the_upload(tmp_path, monkeypatch):
    monkeypatch.delenv("ADMIN_TOKEN", raising=False)
    src = tmp_path / "bins.csv"
    src.write_text(synthetic_csv(["keiyo"], START, NOW))
    out = tmp_path / "upload.json"
    assert job.main(["--csv", str(src), "--model", "seasonal-quantile", "--dry-run", "--out", str(out), "--now", "2026-12-15T06:20:00Z"]) == 0
    u = json.loads(out.read_text())
    assert list(u["forecast"]["lines"]) == ["keiyo"]


def test_main_exports_and_posts_with_the_admin_token(monkeypatch):
    csv = synthetic_csv(["keiyo"], START, NOW).encode()
    seen: dict = {}

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def _auth(self):
            return self.headers.get("Authorization") == "Bearer tok"

        def do_GET(self):
            seen.setdefault("get", []).append(self.path)
            body = b'{"ok":true}' if self.path == "/healthz" else csv
            self.send_response(200 if self._auth() else 401)
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            n = int(self.headers["Content-Length"])
            seen["post"] = json.loads(self.rfile.read(n))
            seen["path"] = self.path
            body = json.dumps({"ok": True, "modelVersion": "foundation-seasonal-quantile-2026-12-15", "forecast": {"servedLines": []},
                               "gate": {"lines": {"keiyo": {"n": 300, "events15": 4, "model": {}, "prior": {}, "useModel": False, "reason": "x"}}}}).encode()
            self.send_response(200 if self._auth() else 401)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    srv = HTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        monkeypatch.setenv("ADMIN_TOKEN", "tok")
        url = f"http://127.0.0.1:{srv.server_port}"
        assert job.main(["--url", url, "--model", "seasonal-quantile", "--now", "2026-12-15T06:20:00Z"]) == 0
    finally:
        srv.shutdown()
    assert seen["get"][0] == "/healthz"
    assert seen["get"][1].startswith("/v1/admin/history-export?days=35&lines=commuter")
    assert seen["path"] == "/v1/admin/foundation-forecast"
    assert seen["post"]["forecast"]["issuedAt"] == "2026-12-15T06:00:00.000Z"
