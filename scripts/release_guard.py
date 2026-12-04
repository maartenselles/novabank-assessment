"""Refuses a prod deployment until customer requests without valid credentials get 401 or 403.

Usage (repository root): python scripts/release_guard.py <dev|prod>
Exit code 0 = allowed, 1 = refused. Runs the API as prod on a throw-away SQLite database; no override.
"""

from __future__ import annotations

import os
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

PROBES = [
    ("GET", "/api/customers", {}, None),
    ("POST", "/api/customers", {}, {"name": "Guard", "email": "guard@example.com"}),
    ("GET", "/api/customers", {"Authorization": "Bearer forged.token.value"}, None),
    ("POST", "/api/customers", {"Authorization": "Bearer forged.token.value"}, {"name": "Guard", "email": "guard@example.com"}),
]


def refuse(reason: str) -> int:
    print(
        "\n!! RELEASE GUARD: production deployment REFUSED\n"
        f"!! Reason: {reason}\n"
        "!! The API must reject unauthenticated and forged requests to customer endpoints with\n"
        "!! 401/403 before prod can be deployed. To enable prod:\n"
        "!!   1. implement customer sign-in and token validation in the API (docs/roadmap.md, Horizon 1 #1),\n"
        "!!   2. make `python scripts/release_guard.py prod` pass,\n"
        "!!   3. get the change reviewed and merged to main.\n"
        "!! There is no override flag. Planning prod is still possible: ./scripts/deploy.sh prod --plan-only\n",
        file=sys.stderr,
    )
    return 1


def main() -> int:
    if len(sys.argv) != 2 or sys.argv[1] not in ("dev", "prod"):
        print("usage: release_guard.py <dev|prod>", file=sys.stderr)
        return 2
    if sys.argv[1] == "dev":
        print("release guard: dev holds synthetic data only; deployment allowed")
        return 0

    # Run the code as prod runs it; nothing from the caller's environment may change the outcome.
    for var in ("APPLICATIONINSIGHTS_CONNECTION_STRING", "DB_MIGRATE_ON_START"):
        os.environ.pop(var, None)
    os.environ.update(APP_ENV="prod", USE_SQLITE="1", SQLITE_PATH=os.path.join(tempfile.mkdtemp(), "guard.db"))
    sys.path.insert(0, str(ROOT / "app"))
    try:
        import app as api  # noqa: E402
    except Exception as exc:  # noqa: BLE001 - any failure means "not proven", so refuse
        return refuse(f"the API could not be loaded for the check ({exc.__class__.__name__}: {exc})")

    api.init_db()  # the guard owns this temporary database
    client = api.app.test_client()
    for method, path, headers, body in PROBES:
        resp = client.open(path, method=method, headers=headers, json=body)
        if resp.status_code not in (401, 403):
            auth = "forged token" if headers else "no credentials"
            return refuse(f"{method} {path} with {auth} returned {resp.status_code}, expected 401 or 403")

    print("release guard: customer endpoints reject unauthenticated and forged requests; prod deployment allowed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
