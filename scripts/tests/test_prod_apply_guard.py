"""Offline tests for scripts/prod_apply_guard.py. The plan fixtures follow the `terraform show -json`
format; the group IDs are test placeholders, not real Entra objects.

Run: python -m unittest discover -s scripts/tests -v
"""

from __future__ import annotations

import io
import json
import re
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import prod_apply_guard as g  # noqa: E402

GROUP = "22222222-2222-2222-2222-222222222222"


def plan(*principals, role="Log Analytics Reader", principal_type="Group", scope_ref=g.WORKSPACE_REF):
    return {
        "planned_values": {"root_module": {"resources": [
            {"address": f'{g.ADDRESS}["{p}"]', "values": {
                "role_definition_name": role, "principal_id": p, "principal_type": principal_type}}
            for p in principals
        ]}},
        "configuration": {"root_module": {"resources": [
            {"address": g.ADDRESS, "expressions": {"scope": {"references": [scope_ref, scope_ref.rsplit(".", 1)[0]]}}},
        ]}},
    }


def run(argv, value=None):
    env = {} if value is None else {g.VAR: value}
    with mock.patch.dict("os.environ", env, clear=True), \
            mock.patch("sys.stdout", io.StringIO()), mock.patch("sys.stderr", io.StringIO()) as err:
        return g.main(argv), err.getvalue()


class InputGuard(unittest.TestCase):
    def test_dev_needs_no_reader_group(self):
        self.assertEqual(run(["inputs", "dev"])[0], 0)

    def test_prod_without_group_is_refused_with_instructions(self):
        for value in (None, "", "[]"):
            code, err = run(["inputs", "prod"], value)
            self.assertEqual(code, 1, value)
            self.assertIn("LOG_READER_GROUP_OBJECT_IDS", err)
            self.assertIn("plan", err)

    def test_prod_with_valid_group_is_allowed(self):
        self.assertEqual(run(["inputs", "prod"], json.dumps([GROUP]))[0], 0)
        self.assertEqual(run(["inputs", "prod"], json.dumps([GROUP.upper(), GROUP.replace("2", "3")]))[0], 0)

    def test_invalid_ids_are_refused(self):
        for value in ('["NovaBank-Log-Readers"]', f'["{GROUP[:-1]}"]', f'["{g.NIL_GUID}"]',
                      f'["{GROUP}", "x"]', GROUP, '"' + GROUP + '"', "[1]", "{not json"):
            code, err = run(["inputs", "prod"], value)
            self.assertEqual(code, 1, value)
            self.assertIn("PROD APPLY GUARD", err)


class PlanGuard(unittest.TestCase):
    def test_correct_role_assignment_passes(self):
        self.assertEqual(g.check_plan(plan(GROUP), [GROUP]), [])

    def test_missing_assignment_is_refused(self):
        self.assertTrue(g.check_plan(plan(), [GROUP]))

    def test_wrong_role_type_or_scope_is_refused(self):
        for bad in (plan(GROUP, role="Contributor"), plan(GROUP, role="Owner"),
                    plan(GROUP, principal_type="User"),
                    plan(GROUP, scope_ref="azurerm_resource_group.main.id")):
            self.assertTrue(g.check_plan(bad, [GROUP]))

    def test_supplied_group_must_be_in_plan(self):
        other = GROUP.replace("2", "4")
        self.assertTrue(g.check_plan(plan(other), [GROUP]))

    def test_plan_mode_end_to_end(self):
        import tempfile

        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as fh:
            json.dump(plan(GROUP), fh)
        self.assertEqual(run(["plan", "prod", fh.name], json.dumps([GROUP]))[0], 0)
        self.assertEqual(run(["plan", "prod", fh.name], "[]")[0], 1)
        self.assertEqual(run(["plan", "dev", fh.name])[0], 0)
        Path(fh.name).unlink()


class TerraformAssignment(unittest.TestCase):
    def test_reader_assignment_is_workspace_scoped_reader_for_groups(self):
        tf = (Path(__file__).resolve().parents[2] / "iac" / "monitoring.tf").read_text(encoding="utf-8")
        block = re.search(r'resource "azurerm_role_assignment" "log_readers" \{(.*?)\n\}', tf, re.S).group(1)
        attrs = dict(re.findall(r'^\s*(\w+)\s*=\s*(.+?)\s*$', block, re.M))
        self.assertEqual(attrs["scope"], g.WORKSPACE_REF)
        self.assertEqual(attrs["role_definition_name"], f'"{g.ROLE}"')
        self.assertEqual(attrs["principal_type"], '"Group"')
        self.assertEqual(attrs["for_each"], "toset(var.log_reader_group_object_ids)")


if __name__ == "__main__":
    unittest.main()
