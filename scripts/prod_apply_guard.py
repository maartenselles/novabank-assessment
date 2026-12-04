"""Prod apply guard: no prod apply without a named Entra log-reader group.

Terraform check blocks only warn, so the supported deployment paths (scripts/deploy.sh and
.github/workflows/deploy-env.yml) run this before `terraform apply` in prod. Plans are not affected.

  python scripts/prod_apply_guard.py inputs <env>          TF_VAR_log_reader_group_object_ids is a
                                                           JSON list of at least one group object ID
  python scripts/prod_apply_guard.py plan <env> <plan.json> the saved plan (terraform show -json) gives
                                                           those groups Log Analytics Reader on the workspace

Exit code 0 = apply allowed, 1 = refused. Dev always passes.
"""

from __future__ import annotations

import json
import os
import re
import sys

GUID = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
NIL_GUID = "00000000-0000-0000-0000-000000000000"
VAR = "TF_VAR_log_reader_group_object_ids"
ROLE = "Log Analytics Reader"
ADDRESS = "azurerm_role_assignment.log_readers"
WORKSPACE_REF = "azurerm_log_analytics_workspace.main.id"

FIX = (
    "   Fix: create the Entra security group for prod log readers (e.g. NovaBank-Log-Readers), then\n"
    "   set its object ID as a JSON list:\n"
    "     GitHub: Environment 'prod' variable LOG_READER_GROUP_OBJECT_IDS = [\"<group-object-id>\"]\n"
    "     Local:  export TF_VAR_log_reader_group_object_ids='[\"<group-object-id>\"]'\n"
    "   Look it up with: az ad group show --group NovaBank-Log-Readers --query id -o tsv\n"
    "   A prod plan (--plan-only / plan_only) works without it."
)


def refuse(reason: str) -> int:
    print(f"!! PROD APPLY GUARD: refused. {reason}\n{FIX}", file=sys.stderr)
    return 1


def group_ids(raw: str | None) -> list[str]:
    """Parse and validate the reader group list; raises ValueError with a readable reason."""
    if raw is None or not raw.strip():
        raise ValueError(f"{VAR} is not set: prod has no log reader group.")
    try:
        ids = json.loads(raw)
    except json.JSONDecodeError:
        raise ValueError(f"{VAR} is not a JSON list (got {raw!r}).") from None
    if not isinstance(ids, list) or not all(isinstance(i, str) for i in ids):
        raise ValueError(f"{VAR} must be a JSON list of strings (got {raw!r}).")
    if not ids:
        raise ValueError(f"{VAR} is an empty list: prod has no log reader group.")
    bad = [i for i in ids if not GUID.match(i) or i == NIL_GUID]
    if bad:
        raise ValueError(f"not an Entra group object ID (GUID): {', '.join(map(repr, bad))}.")
    return ids


def check_plan(plan: dict, ids: list[str] | None = None) -> list[str]:
    """Problems with the planned reader role assignments; empty list = OK."""
    resources = [r for r in plan.get("planned_values", {}).get("root_module", {}).get("resources", [])
                 if r.get("address", "").startswith(ADDRESS + "[")]
    if not resources:
        return [f"the plan has no {ADDRESS}: nobody would get read access to the prod workspace."]
    problems = []
    for r in resources:
        v = r.get("values", {})
        if v.get("role_definition_name") != ROLE:
            problems.append(f"{r['address']}: role is {v.get('role_definition_name')!r}, expected {ROLE!r}.")
        if v.get("principal_type") != "Group":
            problems.append(f"{r['address']}: principal_type is {v.get('principal_type')!r}, expected 'Group'.")
        if not GUID.match(str(v.get("principal_id", ""))):
            problems.append(f"{r['address']}: principal_id is not a GUID.")
    if ids is not None:
        planned = {r.get("values", {}).get("principal_id") for r in resources}
        missing = set(ids) - planned
        if missing:
            problems.append(f"supplied groups not in the plan: {', '.join(sorted(missing))}.")
    config = next((c for c in plan.get("configuration", {}).get("root_module", {}).get("resources", [])
                   if c.get("address") == ADDRESS), {})
    if WORKSPACE_REF not in config.get("expressions", {}).get("scope", {}).get("references", []):
        problems.append(f"{ADDRESS} is not scoped to the log workspace ({WORKSPACE_REF}).")
    return problems


def main(argv: list[str]) -> int:
    if len(argv) < 2 or argv[0] not in ("inputs", "plan") or (argv[0] == "plan" and len(argv) != 3):
        print(__doc__, file=sys.stderr)
        return 2
    mode, env = argv[0], argv[1]
    if env != "prod":
        print(f">> Prod apply guard: not required for {env}.")
        return 0
    try:
        ids = group_ids(os.environ.get(VAR))
    except ValueError as exc:
        return refuse(str(exc))
    if mode == "plan":
        with open(argv[2], encoding="utf-8") as fh:
            problems = check_plan(json.load(fh), ids)
        if problems:
            return refuse("The saved plan does not grant the reader group(s) as required:\n   - " + "\n   - ".join(problems))
    print(f">> Prod apply guard: {len(ids)} log reader group(s) with {ROLE} on the workspace.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
