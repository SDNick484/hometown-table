"""/healthz and health.problems (spec §12)."""
import pytest

import health
import settings


def add_run(con, started, finished=None, error=None):
    con.execute("INSERT INTO scan_run (started_at, finished_at, error) VALUES (?, ?, ?)", (started, finished, error))


def test_healthz_ok_without_key_and_503_after_a_failed_scan(client, con, monkeypatch):
    r = client.get("/healthz")
    assert r.status_code == 200 and r.get_json() == {"ok": True, "status": "ok"}
    add_run(con, 100, 200, error="Google answered 500")
    assert client.get("/healthz").status_code == 200                 # no key: scanning is off, nothing to report
    monkeypatch.setattr(settings, "GOOGLE_PLACES_KEY", "test-google-key")
    r = client.get("/healthz")
    assert r.status_code == 503 and r.get_json() == {"ok": False, "status": "degraded", "problems": ["last scan failed"]}


def test_scan_age(con, clock, monkeypatch):
    monkeypatch.setattr(settings, "GOOGLE_PLACES_KEY", "test-google-key")
    con.execute("UPDATE meta SET value = ? WHERE key = 'created_at'", (str(clock.t),))
    assert health.problems(con) == []                                 # a new install gets 9 days for its first scan
    clock.advance(9 * 86400 + 1)
    assert health.problems(con) == ["no scan in 9 days"]
    add_run(con, clock.t - 600, clock.t - 60)
    assert health.problems(con) == []
    add_run(con, clock.t - 30, None)                                  # running now: not a failure
    assert health.problems(con) == []
    clock.advance(10 * 86400)
    assert health.problems(con) == ["no scan in 9 days"]


def test_healthz_needs_no_sign_in(client):
    assert client.get("/healthz").status_code == 200


SHA = "0123456789abcdef0123456789abcdef01234567"


@pytest.fixture
def commit_file(tmp_path, monkeypatch):
    path = tmp_path / "COMMIT"
    monkeypatch.setattr(health, "COMMIT_FILE", str(path))
    return path


def test_healthz_reports_the_commit_and_reads_it_on_every_request(client, commit_file):
    assert client.get("/healthz").get_json() == {"ok": True, "status": "ok"}          # no COMMIT file
    commit_file.write_text(f"{SHA}\nexample/hometown-table\n")
    assert client.get("/healthz").get_json() == {"ok": True, "status": "ok", "commit": SHA}
    commit_file.write_text("f" * 40)
    assert client.get("/healthz").get_json()["commit"] == "f" * 40
    commit_file.unlink()
    assert "commit" not in client.get("/healthz").get_json()


@pytest.mark.parametrize("body", [
    b"", b"\n" + SHA.encode(), SHA[:39].encode(), SHA.encode() + b"0\n", SHA.upper().encode(), b" " + SHA.encode(),
    SHA.encode() + b"\r\n", b"main\n", "é".encode() * 20, b"\xff" * 40,
])
def test_healthz_leaves_out_a_malformed_commit(client, commit_file, body):
    commit_file.write_bytes(body)
    r = client.get("/healthz")
    assert r.status_code == 200 and r.get_json() == {"ok": True, "status": "ok"}


def test_a_503_names_the_commit_too(client, con, commit_file, monkeypatch):
    commit_file.write_text(f"{SHA}\nexample/hometown-table\n")
    monkeypatch.setattr(settings, "GOOGLE_PLACES_KEY", "test-google-key")
    add_run(con, 100, 200, error="Google answered 500")
    r = client.get("/healthz")
    assert r.status_code == 503
    assert r.get_json() == {"ok": False, "status": "degraded", "problems": ["last scan failed"], "commit": SHA}
