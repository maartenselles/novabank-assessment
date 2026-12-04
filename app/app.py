"""NovaBank customer portal API: minimal PoC, synthetic data only.

No customer authentication yet, so the customer endpoints only work where APP_ENV is
"dev" or "local"; everywhere else they refuse every request (fail closed).

Run locally without Azure: `APP_ENV=local USE_SQLITE=1 flask --app app run`
"""

import functools
import logging
import os
import sqlite3
import time
import uuid
from pathlib import Path

# Must run before Flask is imported, or the Flask instrumentation does not trace requests.
if os.getenv("APPLICATIONINSIGHTS_CONNECTION_STRING"):
    from azure.monitor.opentelemetry import configure_azure_monitor

    configure_azure_monitor(logger_name="novabank")

logging.basicConfig(level=logging.WARNING, format="%(asctime)s %(levelname)s %(name)s %(message)s")
logging.getLogger("azure").setLevel(logging.WARNING)
log = logging.getLogger("novabank")
log.setLevel(logging.INFO)

from flask import Flask, jsonify, request  # noqa: E402  (see comment above)

app = Flask(__name__)

USE_SQLITE = os.getenv("USE_SQLITE") == "1"
ENTRA_PG_SCOPE = "https://ossrdbms-aad.database.windows.net/.default"

DEMO_ENVIRONMENTS = {"dev", "local"}

# With least privilege the admin group creates the schema (scripts/db/app-role.sql).
MIGRATE_ON_START = os.getenv("DB_MIGRATE_ON_START", "true" if USE_SQLITE else "false") == "true"
SCHEMA_SQL = (Path(__file__).parent / "schema.sql").read_text(encoding="utf-8")

_credential = None
_token = {"value": None, "expires_on": 0}


def is_demo_environment() -> bool:
    return os.getenv("APP_ENV") in DEMO_ENVIRONMENTS


def _pg_password() -> str:
    """Entra ID access token for PostgreSQL, cached until 5 min before expiry."""
    global _credential
    if _credential is None:
        from azure.identity import DefaultAzureCredential

        _credential = DefaultAzureCredential()
    if time.time() > _token["expires_on"] - 300:
        tok = _credential.get_token(ENTRA_PG_SCOPE)
        _token.update(value=tok.token, expires_on=tok.expires_on)
    return _token["value"]


def get_conn():
    if USE_SQLITE:
        return sqlite3.connect(os.getenv("SQLITE_PATH", "local.db"))
    import psycopg

    return psycopg.connect(
        host=os.environ["PGHOST"],
        dbname=os.environ["PGDATABASE"],
        user=os.environ["PGUSER"],
        port=int(os.getenv("PGPORT", "5432")),
        sslmode=os.getenv("PGSSLMODE", "require"),
        password=_pg_password(),
        connect_timeout=5,
    )


def init_db() -> None:
    with get_conn() as conn:
        conn.execute(SCHEMA_SQL)
    log.info("database schema ready")


_db_ready = False


def ensure_db() -> None:
    global _db_ready
    if not _db_ready:
        if MIGRATE_ON_START:
            init_db()
        _db_ready = True


def customer_auth_required(view):
    """Fail-closed placeholder for customer authentication and authorisation.

    Customer sign-in is not implemented (docs/roadmap.md, Horizon 1 #1). Until it is, customer
    endpoints only run in the synthetic-data environments and refuse every request anywhere else.
    This is NOT authentication. Real token validation replaces this decorator, and
    scripts/release_guard.py blocks a prod deployment until unauthenticated requests get 401.
    """

    @functools.wraps(view)
    def wrapper(*args, **kwargs):
        if not is_demo_environment():
            log.warning("customer endpoint refused: customer authentication not implemented")
            return jsonify(error="customer API disabled: customer authentication is not implemented"), 503
        return view(*args, **kwargs)

    return wrapper


@app.after_request
def security_headers(response):
    response.headers["Strict-Transport-Security"] = "max-age=31536000; includeSubDomains"
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Cache-Control"] = "no-store"
    response.headers["Content-Security-Policy"] = "default-src 'none'; frame-ancestors 'none'"
    return response


@app.get("/")
def index():
    return jsonify(
        service="novabank-portal-api",
        env=os.getenv("APP_ENV", "unset"),
        customer_api="enabled: synthetic data only, no sign-in" if is_demo_environment() else "disabled",
    )


@app.get("/health")
def health():
    """Liveness + DB check, used by the App Service health check. Returns no data."""
    try:
        ensure_db()
        with get_conn() as conn:
            conn.execute("SELECT 1")
        return jsonify(status="healthy", database="ok")
    except Exception:  # noqa: BLE001 - health endpoint must never crash
        log.exception("health check failed: database unreachable")
        return jsonify(status="unhealthy", database="error"), 503


@app.get("/api/customers")
@customer_auth_required
def list_customers():
    ensure_db()
    with get_conn() as conn:
        rows = conn.execute(
            "SELECT id, name, email, created_at FROM customers ORDER BY created_at DESC LIMIT 50"
        ).fetchall()
    log.info("listed customers", extra={"count": len(rows)})
    return jsonify([{"id": r[0], "name": r[1], "email": r[2], "created_at": str(r[3])} for r in rows])


@app.post("/api/customers")
@customer_auth_required
def create_customer():
    ensure_db()
    body = request.get_json(silent=True) or {}
    name, email = body.get("name"), body.get("email")
    if not name or not email or "@" not in email:
        log.warning("customer validation failed")
        return jsonify(error="name and a valid email are required"), 400

    cid = str(uuid.uuid4())
    placeholder = "?" if USE_SQLITE else "%s"
    with get_conn() as conn:
        conn.execute(
            f"INSERT INTO customers (id, name, email) VALUES ({placeholder}, {placeholder}, {placeholder})",
            (cid, name, email),
        )
    # No PII in logs.
    log.info("customer created", extra={"customer_id": cid})
    return jsonify(id=cid, name=name, email=email), 201


@app.get("/api/simulate-error")
def simulate_error():
    """Demo only: generates an exception + 500 so there is something to investigate in the logs."""
    if not is_demo_environment():
        return jsonify(error="not found"), 404
    kind = request.args.get("kind", "payment")
    if kind == "timeout":
        log.error("upstream core-banking call timed out after 30s", extra={"dependency": "core-banking"})
        return jsonify(error="upstream timeout"), 504
    raise RuntimeError("Payment reference validation failed: checksum mismatch (simulated)")


if __name__ == "__main__":
    app.run(debug=False, port=8000)
