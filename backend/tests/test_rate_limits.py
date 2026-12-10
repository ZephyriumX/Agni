"""Rate limits that a caller cannot dodge: the client IP comes from the proxy-added end of X-Forwarded-For,
never from the client-controlled leftmost entry, and sign-in / recovery attempts are also capped per account."""
import pytest
from fastapi.testclient import TestClient
from starlette.requests import Request

import auth
import main
from config import Settings
from storage import MemoryStore

PW = "correct horse 42"


def _req(xff=None, peer="10.0.0.9"):
    headers = [] if xff is None else [(b"x-forwarded-for", v.encode()) for v in ([xff] if isinstance(xff, str) else xff)]
    return Request({"type": "http", "headers": headers, "client": (peer, 1234)})


# ---------------------------------------------------------------- client_ip
@pytest.mark.parametrize("xff,hops,expected", [
    (None, 2, "10.0.0.9"),                                    # no header: the TCP peer
    ("1.2.3.4, 104.22.17.40", 0, "10.0.0.9"),                 # 0 hops: header ignored
    ("99.61.165.29, 104.22.17.40", 2, "99.61.165.29"),        # Render: client, Cloudflare edge
    ("6.6.6.6, 99.61.165.29, 104.22.17.40", 2, "99.61.165.29"),  # spoofed leftmost entry is skipped
    ("6.6.6.6, 7.7.7.7, 99.61.165.29, 104.22.17.40", 2, "99.61.165.29"),
    ("6.6.6.6, 203.0.113.5", 1, "203.0.113.5"),               # one reverse proxy of your own
    ("104.22.17.40", 2, "104.22.17.40"),                      # shorter than the chain: leftmost proxy-written entry
    (["6.6.6.6", "99.61.165.29, 104.22.17.40"], 2, "99.61.165.29"),  # repeated headers are one list
    ("  , 99.61.165.29 ,104.22.17.40, ", 2, "99.61.165.29"),  # blanks and spaces
])
def test_client_ip_uses_trusted_end_of_forwarded_for(xff, hops, expected):
    assert auth.client_ip(_req(xff), hops) == expected


def test_client_ip_without_client():
    assert auth.client_ip(Request({"type": "http", "headers": [], "client": None}), 0) == "?"


def test_negative_hops_rejected():
    with pytest.raises(RuntimeError):
        Settings(env="test", storage="memory", trusted_proxy_hops=-1).validate()


def test_hops_read_from_env(monkeypatch):
    monkeypatch.setenv("AGNI_STORAGE", "memory")
    monkeypatch.setenv("AGNI_TRUSTED_PROXY_HOPS", "2")
    monkeypatch.setenv("AGNI_LOGIN_PER_ACCOUNT_10MIN", "4")
    s = Settings.load()
    assert s.trusted_proxy_hops == 2 and s.login_per_account_10min == 4


# ---------------------------------------------------------------- RateLimiter
def test_rate_limiter_window_and_retry_after(monkeypatch):
    now = [1000.0]
    monkeypatch.setattr(auth.time, "monotonic", lambda: now[0])
    rl = auth.RateLimiter(2, 60, "slow down")
    rl.check("k")
    rl.check("k")
    with pytest.raises(auth.HTTPException) as e:
        rl.check("k")
    assert e.value.status_code == 429 and e.value.detail == "slow down"
    assert 1 <= int(e.value.headers["Retry-After"]) <= 61
    rl.check("other")                                         # keys are independent
    now[0] += 61
    rl.check("k")                                             # window slid


def test_rate_limiter_sweeps_idle_keys(monkeypatch):
    now = [0.0]
    monkeypatch.setattr(auth.time, "monotonic", lambda: now[0])
    rl = auth.RateLimiter(5, 10, sweep_every=50)
    for i in range(49):
        rl.check(f"user{i}@example.com")
    now[0] += 11
    rl.check("fresh")                                         # 50th check sweeps the expired keys
    assert set(rl.hits) == {"fresh"}


# ---------------------------------------------------------------- endpoints
def _app(**kw):
    s = Settings(env="test", storage="memory", **kw)
    return TestClient(main.create_app(s, MemoryStore()))


def _signup(c, email="asha@example.com"):
    r = c.post("/api/v1/auth/signup", json={"email": email, "password": PW})
    assert r.status_code == 200, r.text
    return r.json()


def test_spoofed_forwarded_for_does_not_reset_ip_limit():
    """The bypass: a fresh fake leftmost XFF entry per request used to give a fresh rate-limit bucket."""
    c = _app(trusted_proxy_hops=2, login_per_10min=3, login_per_account_10min=100, max_failed_logins=100)
    for i in range(3):
        h = {"X-Forwarded-For": f"6.6.6.{i}, 99.61.165.29, 104.22.17.40"}
        assert c.post("/api/v1/auth/login", json={"email": f"x{i}@example.com", "password": "nope-nope"},
                      headers=h).status_code == 401
    h = {"X-Forwarded-For": "6.6.6.250, 99.61.165.29, 104.22.17.40"}
    assert c.post("/api/v1/auth/login", json={"email": "y@example.com", "password": "nope-nope"},
                  headers=h).status_code == 429
    # a different real client (as Cloudflare saw it) has its own budget
    h = {"X-Forwarded-For": "6.6.6.250, 99.61.165.30, 104.22.17.40"}
    assert c.post("/api/v1/auth/login", json={"email": "y@example.com", "password": "nope-nope"},
                  headers=h).status_code == 401


def test_signup_ip_limit_also_uses_trusted_hop():
    c = _app(trusted_proxy_hops=2, register_per_hour=1)

    def signup(email, xff):
        return c.post("/api/v1/auth/signup", json={"email": email, "password": PW},
                      headers={"X-Forwarded-For": xff}).status_code

    assert signup("a@example.com", "99.61.165.29, 104.22.17.40") == 200
    assert signup("b@example.com", "6.6.6.6, 99.61.165.29, 104.22.17.40") == 429   # same client, spoofed prefix
    assert signup("c@example.com", "99.61.165.30, 104.22.17.40") == 200            # another real client


def test_per_account_login_limit_across_ips():
    c = _app(trusted_proxy_hops=1, login_per_account_10min=3, max_failed_logins=100)
    _signup(c)
    for i in range(3):
        r = c.post("/api/v1/auth/login", json={"email": "asha@example.com", "password": "wrong-pass"},
                   headers={"X-Forwarded-For": f"203.0.113.{i}"})
        assert r.status_code == 401
    r = c.post("/api/v1/auth/login", json={"email": " ASHA@example.com", "password": PW},
               headers={"X-Forwarded-For": "198.51.100.7"})
    assert r.status_code == 429 and "Retry-After" in r.headers   # new IP, normalised e-mail: still limited
    # other accounts are unaffected
    _signup(c, "ravi@example.com")
    assert c.post("/api/v1/auth/login", json={"email": "ravi@example.com", "password": PW}).status_code == 200


def test_per_account_limit_covers_unknown_emails():
    c = _app(login_per_account_10min=2)
    for _ in range(2):
        assert c.post("/api/v1/auth/login", json={"email": "ghost@example.com", "password": PW}).status_code == 401
    assert c.post("/api/v1/auth/login", json={"email": "ghost@example.com", "password": PW}).status_code == 429


def test_per_account_recovery_limit_across_ips():
    c = _app(trusted_proxy_hops=1, recover_per_account_hour=2)
    _signup(c)
    body = {"email": "asha@example.com", "recovery_code": "AAAA-BBBB-CCCC-DDDD", "new_password": "brand new pass 1"}
    for i in range(2):
        assert c.post("/api/v1/auth/recover", json=body, headers={"X-Forwarded-For": f"203.0.113.{i}"}).status_code == 401
    assert c.post("/api/v1/auth/recover", json=body, headers={"X-Forwarded-For": "198.51.100.7"}).status_code == 429
    reset = {"email": "asha@example.com", "code": "123456", "new_password": "brand new pass 1"}
    assert c.post("/api/v1/auth/reset", json=reset, headers={"X-Forwarded-For": "198.51.100.8"}).status_code == 429
