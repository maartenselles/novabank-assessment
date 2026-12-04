"""Small API check without Azure. Run from app/: python ../scripts/ci_app_check.py"""

import os
import sys
import tempfile

os.environ["USE_SQLITE"] = "1"
os.environ["APP_ENV"] = "dev"
os.environ["SQLITE_PATH"] = os.path.join(tempfile.mkdtemp(), "ci.db")
os.environ.pop("DB_MIGRATE_ON_START", None)
sys.path.insert(0, os.getcwd())

import app  # noqa: E402

client = app.app.test_client()

# dev: synthetic-data demo works end to end
assert client.get("/health").status_code == 200
assert client.post("/api/customers", json={}).status_code == 400
assert client.post("/api/customers", json={"name": "A", "email": "a@example.com"}).status_code == 201
assert len(client.get("/api/customers").get_json()) == 1
headers = client.get("/health").headers
assert headers["Strict-Transport-Security"].startswith("max-age=")
assert headers["Cache-Control"] == "no-store"

# prod, or APP_ENV missing: customer endpoints and the demo error endpoint fail closed
for env in ("prod", None):
    if env:
        os.environ["APP_ENV"] = env
    else:
        os.environ.pop("APP_ENV")
    assert client.get("/api/customers").status_code == 503, f"customer list must be disabled ({env})"
    assert client.post("/api/customers", json={"name": "A", "email": "a@example.com"}).status_code == 503
    assert client.get("/api/simulate-error").status_code == 404, f"demo endpoint must be off ({env})"
    assert client.get("/health").status_code == 200
print("app OK")
